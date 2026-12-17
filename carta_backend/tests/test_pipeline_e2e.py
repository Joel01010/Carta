"""End-to-end tests of POST /api/chat through the real compiled LangGraph.

Nothing touches the network:
* the LLM seam ``app.utils.gemini._call_model`` returns canned text chosen by
  inspecting the prompt (intent parser vs planner);
* ``httpx.AsyncClient`` is replaced by a router that serves canned
  Overpass / PredictHQ / Ticketmaster / Serper responses (or fails);
* the Supabase query helpers are replaced by an in-memory fake.

Set UPDATE_FIXTURES=1 to rewrite tests/fixtures/chat_response_example.json
(the example response handed to the Flutter side).
"""

from __future__ import annotations

import json
import os
import re
from datetime import timedelta
from pathlib import Path
from types import SimpleNamespace

import httpx
import pytest
from fastapi.testclient import TestClient

import app.api.routes as routes
import app.graph.nodes.event_search as event_search
import app.graph.nodes.map_scraper as map_scraper
import app.graph.nodes.planner as planner
import app.graph.nodes.profile_updater as profile_updater
import app.utils.gemini as gemini
from app.api.auth import get_current_user_id
from app.graph.nodes.map_scraper import _haversine_km
from app.graph.state import VALID_STOP_TYPES, now_ist
from app.main import app
from app.utils import cache as response_cache
from app.utils.rate_limiter import reset_rate_limits

USER_ID = "33333333-3333-4333-8333-333333333333"
FIXTURE = Path(__file__).parent / "fixtures" / "chat_response_example.json"
INDIRANAGAR = (12.9719, 77.6412)
FRESH_MESSAGE = "chill Saturday evening near Indiranagar under ₹1500"

PROFILE = {
    "id": "p-3",
    "user_id": USER_ID,
    "city": "Bangalore",
    "preferred_cuisines": ["South Indian"],
    "liked_event_types": ["Stand-up", "comedy"],
    "budget_max": 3000,
    "max_distance_km": 10.0,
    # Home is in Whitefield — the area in the message must win.
    "home_lat": 12.9698,
    "home_lng": 77.7500,
}

# ---------------------------------------------------------------------------
# Canned external data (all around Indiranagar)
# ---------------------------------------------------------------------------

OVERPASS_PLACES = {
    "elements": [
        {"type": "node", "lat": 12.9784, "lon": 77.6408,
         "tags": {"amenity": "restaurant", "name": "Nagarjuna", "cuisine": "south_indian;andhra",
                  "addr:street": "100 Feet Road"}},
        {"type": "node", "lat": 12.9711, "lon": 77.6389,
         "tags": {"amenity": "fast_food", "name": "Chaat Street", "cuisine": "street_food;indian",
                  "addr:street": "12th Main"}},
        {"type": "node", "lat": 12.9722, "lon": 77.6436,
         "tags": {"amenity": "cafe", "name": "Glen's Bakehouse", "cuisine": "coffee_shop"}},
        {"type": "node", "lat": 12.9790, "lon": 77.6402,
         "tags": {"amenity": "pub", "name": "Toit", "addr:street": "100 Feet Road"}},
        {"type": "node", "lat": 12.9716, "lon": 77.6411,
         "tags": {"amenity": "bar", "name": "Indiranagar Social"}},
        {"type": "node", "lat": 12.9592, "lon": 77.6680,
         "tags": {"tourism": "museum", "name": "HAL Heritage Centre"}},
        {"type": "node", "lat": 12.97, "lon": 77.64, "tags": {"amenity": "restaurant"}},  # no name
    ]
}
OVERPASS_FUEL = {"elements": [{"type": "node", "lat": 12.97, "lon": 77.70,
                               "tags": {"amenity": "fuel", "name": "Indian Oil"}}]}
PREDICTHQ = {
    "results": [
        {"id": "phq1", "title": "Sunset Jazz at Courtyard", "category": "concerts",
         "start": "2026-12-19T13:00:00Z",
         "geo": {"geometry": {"coordinates": [77.6400, 12.9750]}},
         "entities": [{"type": "venue", "name": "The Courtyard", "formatted_address": "CMH Road"}]},
    ]
}
TICKETMASTER = {
    "_embedded": {"events": [
        {"id": "tm1", "name": "Stand-up Night at Fandom", "url": "https://tickets.example/standup",
         "dates": {"start": {"localDate": "2026-12-19", "localTime": "20:00:00"}},
         "priceRanges": [{"min": 499.0}],
         "classifications": [{"segment": {"name": "Arts & Theatre"}}],
         "_embedded": {"venues": [{"name": "Fandom", "address": {"line1": "Old Airport Road"},
                                   "location": {"latitude": "12.9606", "longitude": "77.6440"}}]}},
        {"id": "tm2", "name": "Pricey Gala Dinner", "url": "https://tickets.example/gala",
         "dates": {"start": {"localDate": "2026-12-19", "localTime": "19:00:00"}},
         "priceRanges": [{"min": 5000}],
         "_embedded": {"venues": [{"name": "Leela", "location": {"latitude": "12.96", "longitude": "77.65"}}]}},
    ]}
}
SERPER = {"organic": [{"title": "12 chill spots in Indiranagar", "snippet": "Rooftops and cafes", "link": "https://x"}]}


class FakeHTTP:
    """Stands in for httpx.AsyncClient; records requests, serves canned data."""

    calls: list[dict] = []
    fail: bool = False

    def __init__(self, *args, **kwargs):
        pass

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    def _respond(self, method: str, url: str, **kwargs) -> httpx.Response:
        FakeHTTP.calls.append({"method": method, "url": url, **kwargs})
        request = httpx.Request(method, url)
        if FakeHTTP.fail:
            raise httpx.ConnectError("network unreachable", request=request)
        if "overpass" in url:
            query = (kwargs.get("data") or {}).get("data", "")
            if '"place"~' in query:
                body = {"elements": [{"type": "node", "lat": 12.9610, "lon": 77.6387}]}
            elif '"amenity"="fuel"' in query:
                body = OVERPASS_FUEL
            else:
                body = OVERPASS_PLACES
        elif "predicthq" in url:
            body = PREDICTHQ
        elif "ticketmaster" in url:
            body = TICKETMASTER
        elif "serper" in url:
            body = SERPER
        else:
            return httpx.Response(404, request=request)
        return httpx.Response(200, json=body, request=request)

    async def get(self, url, **kwargs):
        return self._respond("GET", url, **kwargs)

    async def post(self, url, **kwargs):
        return self._respond("POST", url, **kwargs)


# ---------------------------------------------------------------------------
# Fake LLM
# ---------------------------------------------------------------------------

MEALS = ["Nagarjuna", "Chaat Street", "Glen's Bakehouse"]
EVENTS = ["Stand-up Night at Fandom", "Sunset Jazz at Courtyard", "HAL Heritage Centre"]
DRINKS = ["Toit", "Indiranagar Social"]


class FakeLLM:
    def __init__(self):
        self.calls: list[dict] = []
        self.intent_override: str | None = None
        self.planner_override = None  # callable(model_name, system) -> str
        self.down = False

    @staticmethod
    def _system(messages) -> str:
        return next((m["content"] for m in messages if m["role"] == "system"), "")

    async def __call__(self, model_name, messages, temperature, json_mode):
        system = self._system(messages)
        user = next((m["content"] for m in messages if m["role"] == "user"), "")
        kind = "intent" if system.startswith("You are an intent parser") else "planner"
        self.calls.append({"kind": kind, "model": model_name, "system": system, "user": user,
                           "json_mode": json_mode, "temperature": temperature})
        if self.down:
            raise RuntimeError("503 Service Unavailable")
        if kind == "intent":
            return self.intent_override or self._intent(user)
        if self.planner_override:
            return self.planner_override(model_name, system)
        return self._plan(system)

    @staticmethod
    def _intent(user: str) -> str:
        u = user.lower()
        if u.startswith("regenerate"):
            return json.dumps({"is_followup": True})
        if "cheaper" in u:
            return json.dumps({"is_followup": True, "cuisines": ["street food"], "date": None,
                               "budget_inr": None, "area": None})
        # Deliberately wrong date: the backend must resolve "Saturday" itself.
        return json.dumps({
            "date": "2020-01-01", "time_of_day": "evening", "budget_inr": "₹1,500",
            "constraints": [], "city": None, "area": "Indiranagar", "mood": "chill",
            "is_followup": False, "cuisines": [], "event_types": [],
        })

    @staticmethod
    def _plan(system: str) -> str:
        if "REGENERATE" in system:
            avoid_line = re.search(r"Do NOT reuse any of these venues: (.*)\.", system).group(1)

            def pick(options):
                return next(o for o in options if o not in avoid_line)

            plan = {
                "title": "Round two in Indiranagar", "date": "2026-01-01", "total_cost_estimate": 900,
                "summary": "A different spin.",
                "stops": [
                    {"time": "7:00 PM", "stop_type": "meal", "name": pick(MEALS), "address": "",
                     "lat": None, "lng": None, "cost_estimate": 400, "duration_mins": 60},
                    {"time": "8:30 PM", "stop_type": "event", "name": pick(EVENTS), "address": "",
                     "lat": None, "lng": None, "cost_estimate": 500, "duration_mins": 90},
                ],
                "reply": "Here's a fresh take — about ₹900 all in.",
            }
            return json.dumps(plan)
        if "CHANGE REQUEST" in system:
            plan = {
                "title": "Cheaper chill evening", "date": "2026-12-19", "total_cost_estimate": 699,
                "summary": "Street food then stand-up.",
                "stops": [
                    {"time": "7:00 PM", "stop_type": "meal", "name": "Chaat Street", "address": "12th Main",
                     "lat": 12.9711, "lng": 77.6389, "cost_estimate": 200, "duration_mins": 45},
                    {"time": "8:00 PM", "stop_type": "event", "name": "Stand-up Night at Fandom",
                     "address": "Old Airport Road", "lat": 12.9606, "lng": 77.6440,
                     "cost_estimate": 499, "duration_mins": 90},
                ],
                "reply": "Swapped dinner for chaat — now just ₹699 all in.",
            }
            return json.dumps(plan)
        # Fresh plan: messy but realistic LLM output — fenced, trailing prose,
        # non-enum stop types, rupee strings, float ints, missing time/coords.
        plan = {
            "title": "Chill Saturday in Indiranagar", "date": "2025-01-01", "total_cost_estimate": 1300,
            "summary": "Andhra meals, stand-up, then a craft beer at Toit.",
            "stops": [
                {"time": "6:30 PM", "stop_type": "Dinner", "name": "Nagarjuna", "address": "",
                 "lat": None, "lng": None, "cost_estimate": "₹450", "duration_mins": 75},
                {"time": "", "stop_type": "event", "name": "Stand-up Night at Fandom", "address": "",
                 "lat": 0, "lng": 0, "cost_estimate": 499, "duration_mins": 90.0},
                {"time": "10:15 PM", "stop_type": "bar", "name": "Toit", "address": "100 Feet Road",
                 "lat": 12.979, "lng": 77.6402, "cost_estimate": 400.0, "duration_mins": 60,
                 "notes": "Try the Tintin Toit"},
            ],
            "reply": "I've mapped out your evening — about ₹1300.",
        }
        return "Here you go!\n```json\n" + json.dumps(plan, ensure_ascii=False) + "\n```\nEnjoy your night!"


# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

class FakeDB:
    def __init__(self):
        self.profile = dict(PROFILE)
        self.profile_updates: list[dict] = []
        self.itineraries: list[dict] = []
        self.stops: list[dict] = []
        self.places: list[dict] = []

    def get_user_profile(self, uid):
        return dict(self.profile) if uid == USER_ID else None

    def update_user_profile(self, uid, updates):
        self.profile_updates.append(updates)
        self.profile.update(updates)
        return self.profile

    def create_itinerary(self, row):
        assert row["date"], "itineraries.date is NOT NULL"
        self.itineraries.append(row)
        return row

    def create_itinerary_stops(self, rows):
        for r in rows:
            assert r["stop_type"] in VALID_STOP_TYPES, r
        self.stops.extend(rows)
        return rows

    def create_cached_places(self, rows):
        for r in rows:
            assert r["source"] in ("google_maps", "serper"), r
        self.places.extend(rows)
        return rows


@pytest.fixture
def env(monkeypatch):
    reset_rate_limits()
    response_cache._cache.clear()
    FakeHTTP.calls = []
    FakeHTTP.fail = False
    monkeypatch.setattr(httpx, "AsyncClient", FakeHTTP)

    llm = FakeLLM()
    monkeypatch.setattr(gemini, "_call_model", llm)
    monkeypatch.setattr(gemini, "BASE_BACKOFF_SECONDS", 0.0)

    keys = SimpleNamespace(predicthq_api_key="phq", ticketmaster_api_key="tm", serper_api_key="sp",
                           openrouteservice_api_key="")
    monkeypatch.setattr(event_search, "get_settings", lambda: keys)
    monkeypatch.setattr(map_scraper, "get_settings", lambda: keys)

    db = FakeDB()
    monkeypatch.setattr(routes, "get_user_profile", db.get_user_profile)
    monkeypatch.setattr(profile_updater, "get_user_profile", db.get_user_profile)
    monkeypatch.setattr(profile_updater, "update_user_profile", db.update_user_profile)
    monkeypatch.setattr(planner, "create_itinerary", db.create_itinerary)
    monkeypatch.setattr(planner, "create_itinerary_stops", db.create_itinerary_stops)
    monkeypatch.setattr(planner, "create_cached_places", db.create_cached_places)

    app.dependency_overrides[get_current_user_id] = lambda: USER_ID
    yield SimpleNamespace(llm=llm, db=db, client=TestClient(app))
    app.dependency_overrides.clear()
    response_cache._cache.clear()


def _coming_saturday():
    today = now_ist().date()
    return (today + timedelta(days=(5 - today.weekday()) % 7)).isoformat()


def assert_matches_flutter_model(body: dict) -> None:
    """Key-by-key check against lib/models/chat_response.dart (fromJson casts)."""
    assert set(body) == {"reply", "itinerary"}
    assert isinstance(body["reply"], str) and body["reply"]
    itin = body["itinerary"]
    if itin is None:
        return
    assert isinstance(itin["title"], str) and itin["title"]
    assert isinstance(itin["date"], str) and re.fullmatch(r"\d{4}-\d{2}-\d{2}", itin["date"])
    assert type(itin["total_cost_estimate"]) is int  # Dart: as num → round()
    assert isinstance(itin["summary"], str)
    assert isinstance(itin["stops"], list) and itin["stops"]
    assert itin["request_context"] is None or isinstance(itin["request_context"], dict)
    for s in itin["stops"]:
        assert set(s) == {"time", "stop_type", "name", "address", "lat", "lng", "cost_estimate",
                          "duration_mins", "notes", "external_url"}
        assert isinstance(s["time"], str) and planner.parse_time(s["time"]) is not None
        assert s["stop_type"] in VALID_STOP_TYPES  # DB enum stop_type_enum
        assert isinstance(s["name"], str) and s["name"]
        assert isinstance(s["address"], str)
        assert isinstance(s["lat"], float) and isinstance(s["lng"], float)
        assert s["lat"] != 0.0 and s["lng"] != 0.0
        assert type(s["cost_estimate"]) is int and s["cost_estimate"] >= 0
        assert type(s["duration_mins"]) is int and s["duration_mins"] > 0
        assert s["notes"] is None or isinstance(s["notes"], str)
        assert s["external_url"] is None or isinstance(s["external_url"], str)
    assert itin["total_cost_estimate"] == sum(s["cost_estimate"] for s in itin["stops"])


def _post(env, message, **extra):
    resp = env.client.post("/api/chat", json={"message": message, **extra})
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert_matches_flutter_model(body)
    return body


def _planner_calls(env):
    return [c for c in env.llm.calls if c["kind"] == "planner"]


# ---------------------------------------------------------------------------
# Scenarios
# ---------------------------------------------------------------------------

def test_fresh_request_uses_budget_area_mood_and_profile(env):
    body = _post(env, FRESH_MESSAGE)
    itin = body["itinerary"]

    # Intent: Saturday resolved in IST (LLM's 2020 date rejected), ₹1500, area, mood.
    assert itin["date"] == _coming_saturday()
    ctx = itin["request_context"]
    assert ctx["area"] == "Indiranagar" and ctx["city"] == "Bangalore"
    assert ctx["budget"] == 1500 and ctx["mood"] == "chill" and ctx["time_of_day"] == "evening"

    # Budget respected, in rupees, totals recomputed (LLM said 1300).
    assert itin["total_cost_estimate"] == 450 + 499 + 400 <= 1500

    # stop types mapped onto the DB enum, times filled and ordered.
    assert [s["stop_type"] for s in itin["stops"]] == ["meal", "event", "drinks"]
    times = [planner.parse_time(s["time"]) for s in itin["stops"]]
    assert times == sorted(times)
    assert itin["stops"][1]["time"] == "8:00 PM"  # 6:30 PM + 75 min + 15 min travel → filled

    # Coordinates come from fetched data and sit around Indiranagar, not Whitefield (home).
    for s in itin["stops"]:
        assert _haversine_km(*INDIRANAGAR, s["lat"], s["lng"]) < 5
    assert itin["stops"][0]["lat"] == 12.9784  # Nagarjuna from Overpass
    assert itin["stops"][1]["external_url"] == "https://tickets.example/standup"

    # Searches were centred on Indiranagar with the profile's max distance.
    overpass = [c for c in FakeHTTP.calls if "overpass" in c["url"]]
    assert overpass and "12.9719,77.6412" in overpass[0]["data"]["data"]
    phq = next(c for c in FakeHTTP.calls if "predicthq" in c["url"])
    assert phq["params"]["within"] == "10km@12.9719,77.6412"
    assert phq["params"]["start.tz"] == "Asia/Kolkata"
    assert phq["params"]["category"] == "performing-arts"  # "comedy" no longer sent raw
    tm = next(c for c in FakeHTTP.calls if "ticketmaster" in c["url"])
    sat = _coming_saturday()
    assert tm["params"]["startDateTime"].endswith("T18:30:00Z")  # IST midnight in UTC
    assert tm["params"]["endDateTime"] == f"{sat}T18:29:59Z"

    # Planner prompt carried budget, area, mood, profile prefs and filtered events.
    system = _planner_calls(env)[0]["system"]
    for needle in ("₹1500", "Indiranagar", "chill", "South Indian", "Stand-up", "Saturday"):
        assert needle in system
    assert "Pricey Gala Dinner" not in system  # over budget → filtered out
    assert _planner_calls(env)[0]["json_mode"] is True

    # Draft stored with valid enum values; nothing learned (no cuisine asked for).
    assert env.db.itineraries[0]["date"] == sat
    assert len(env.db.stops) == 3
    assert env.db.profile_updates == []
    assert "₹1349" in body["reply"]

    if os.environ.get("UPDATE_FIXTURES") or not FIXTURE.exists():
        FIXTURE.parent.mkdir(parents=True, exist_ok=True)
        FIXTURE.write_text(json.dumps(body, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def test_fixture_matches_flutter_contract():
    body = json.loads(FIXTURE.read_text(encoding="utf-8"))
    assert_matches_flutter_model(body)


def test_followup_modifies_previous_itinerary_and_learns(env):
    first = _post(env, FRESH_MESSAGE)
    previous = first["itinerary"]  # what ItineraryModel.toJson() sends back

    second = _post(env, "make it cheaper and swap dinner for street food", previous_itinerary=previous)
    itin = second["itinerary"]

    system = _planner_calls(env)[-1]["system"]
    assert "CHANGE REQUEST" in system and "Nagarjuna" in system  # previous plan passed in
    # Unchanged parts of the request are inherited from the previous plan.
    assert "₹1500" in system and "Indiranagar" in system and "chill" in system
    assert itin["date"] == previous["date"]
    assert itin["request_context"]["budget"] == 1500
    assert itin["request_context"]["area"] == "Indiranagar"
    assert [s["name"] for s in itin["stops"]] == ["Chaat Street", "Stand-up Night at Fandom"]
    assert itin["total_cost_estimate"] == 699
    assert second["reply"] == "Swapped dinner for chaat — now just ₹699 all in."

    # The app "learns": the explicitly requested cuisine is saved (chip vocabulary).
    assert env.db.profile_updates == [
        {"preferred_cuisines": ["South Indian", "Street Food"], "liked_event_types": ["Stand-up", "comedy"]}
    ]


def test_same_message_is_cached_but_regenerate_is_not(env):
    first = _post(env, FRESH_MESSAGE)
    assert len(_planner_calls(env)) == 1

    again = _post(env, FRESH_MESSAGE)
    assert again == first and len(_planner_calls(env)) == 1  # cache hit

    regen = _post(env, FRESH_MESSAGE, previous_itinerary=first["itinerary"], regenerate=True)
    assert len(_planner_calls(env)) == 2
    first_names = {s["name"] for s in first["itinerary"]["stops"]}
    regen_names = {s["name"] for s in regen["itinerary"]["stops"]}
    assert first_names.isdisjoint(regen_names)
    system = _planner_calls(env)[-1]["system"]
    assert "REGENERATE" in system and "Nagarjuna" in system
    # Same request: date, area and budget kept; plan date forced to the request's date.
    assert regen["itinerary"]["date"] == first["itinerary"]["date"]
    assert regen["itinerary"]["request_context"]["area"] == "Indiranagar"

    # Tapping Regenerate again yields yet another plan, never a cached copy.
    regen2 = _post(env, FRESH_MESSAGE, previous_itinerary=regen["itinerary"], regenerate=True)
    assert len(_planner_calls(env)) == 3
    assert {s["name"] for s in regen2["itinerary"]["stops"]}.isdisjoint(regen_names)


def test_legacy_regenerate_text_without_flag(env):
    """Older app builds send only the canned text — still a regenerate."""
    first = _post(env, FRESH_MESSAGE)
    msg = "Regenerate this plan with different options"
    a = _post(env, msg, previous_itinerary=first["itinerary"])
    b = _post(env, msg, previous_itinerary=first["itinerary"])
    assert len(_planner_calls(env)) == 3  # neither regenerate came from the cache
    assert a["itinerary"]["request_context"]["budget"] == 1500  # inherited, not profile's 3000
    assert a["itinerary"]["request_context"]["area"] == "Indiranagar"
    assert "REGENERATE" in _planner_calls(env)[-1]["system"]
    assert b["itinerary"] is not None


def test_every_external_api_failing_still_returns_200(env):
    FakeHTTP.fail = True
    env.llm.down = True

    body = _post(env, FRESH_MESSAGE)
    assert body["itinerary"] is None
    assert "try again" in body["reply"].lower()
    calls_before = len(env.llm.calls)

    # Errors are not cached: a retry runs the pipeline again.
    FakeHTTP.fail = False
    env.llm.down = False
    retry = _post(env, FRESH_MESSAGE)
    assert len(env.llm.calls) > calls_before
    assert retry["itinerary"] is not None


def test_data_apis_down_llm_up_still_plans(env):
    FakeHTTP.fail = True
    body = _post(env, FRESH_MESSAGE)
    itin = body["itinerary"]
    assert itin is not None
    system = _planner_calls(env)[0]["system"]
    assert "No events found" in system and "No specific places found" in system
    # Stops without known coordinates are placed at the requested area, not 0,0.
    for s in itin["stops"]:
        assert _haversine_km(*INDIRANAGAR, s["lat"], s["lng"]) < 5


def test_llm_down_builds_rule_based_plan_from_places(env):
    env.llm.down = True
    body = _post(env, FRESH_MESSAGE)
    itin = body["itinerary"]
    assert itin is not None
    types = [s["stop_type"] for s in itin["stops"]]
    assert types[0] == "meal" and "event" in types
    assert itin["stops"][0]["name"] == "Nagarjuna"  # South Indian preference ranked first
    assert itin["total_cost_estimate"] <= 1500
    # Intent was still resolved by the keyword fallback.
    assert itin["request_context"]["budget"] == 1500
    assert itin["request_context"]["area"] == "Indiranagar"
    assert itin["date"] == _coming_saturday()
    # The whole model chain was tried for each call (fallback actually falls back).
    assert {c["model"] for c in env.llm.calls} == set(gemini.get_model_chain())


def test_malformed_llm_json_falls_back_to_next_model(env):
    chain = gemini.get_model_chain()

    def planner_out(model_name, system):
        if model_name == chain[0]:
            return "Sorry, here's your plan: {title: 'oops', stops: [ }"
        return FakeLLM._plan(system)

    env.llm.planner_override = planner_out
    env.llm.intent_override = "not json at all"
    body = _post(env, FRESH_MESSAGE)
    assert body["itinerary"]["stops"][0]["name"] == "Nagarjuna"
    assert [c["model"] for c in _planner_calls(env)] == chain[:2]
    # Intent LLM gave garbage on every model → keyword fallback still got the request right.
    assert body["itinerary"]["request_context"]["budget"] == 1500


def test_malformed_llm_json_on_every_model_uses_rule_based_plan(env):
    env.llm.planner_override = lambda model_name, system: '{"stops": "not a list"'
    body = _post(env, FRESH_MESSAGE)
    assert body["itinerary"] is not None
    assert all(s["stop_type"] in VALID_STOP_TYPES for s in body["itinerary"]["stops"])


def test_profile_without_area_searches_city_and_ist_tonight(env, monkeypatch):
    """'tonight' late in the UTC day is the next day in India."""
    import app.graph.nodes.intent_parser as intent_parser
    from datetime import datetime, timezone
    from app.graph.state import IST

    fake_now = datetime(2026, 12, 18, 20, 0, tzinfo=timezone.utc).astimezone(IST)  # 01:30 IST, 19 Dec
    monkeypatch.setattr(intent_parser, "now_ist", lambda: fake_now)
    monkeypatch.setattr(planner, "now_ist", lambda: fake_now)
    env.llm.intent_override = json.dumps({"time_of_day": "night"})

    body = _post(env, "something fun tonight")
    itin = body["itinerary"]
    assert itin["date"] == "2026-12-19"
    assert itin["request_context"]["budget"] == 3000  # profile default
    # No area → profile home (same city) is the centre.
    overpass = next(c for c in FakeHTTP.calls if "overpass" in c["url"])
    assert "12.9698,77.75" in overpass["data"]["data"]
