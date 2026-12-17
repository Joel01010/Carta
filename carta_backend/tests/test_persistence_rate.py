"""POST /api/rate: ownership check, rating storage and preference learning.

Supabase is replaced by an in-memory fake — these tests run offline.
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient

import app.db.queries as queries
from app.api.auth import clear_auth_caches, get_current_user_id
from app.main import app
from app.utils.rate_limiter import reset_rate_limits

client = TestClient(app)

USER_ID = "11111111-1111-4111-8111-111111111111"
OTHER_ID = "22222222-2222-4222-8222-222222222222"
ITIN_ID = "33333333-3333-4333-8333-333333333333"
OTHER_ITIN_ID = "44444444-4444-4444-8444-444444444444"
MEAL_STOP = "55555555-5555-4555-8555-555555555555"
EVENT_STOP = "66666666-6666-4666-8666-666666666666"
DRINKS_STOP = "77777777-7777-4777-8777-777777777777"
FOREIGN_STOP = "88888888-8888-4888-8888-888888888888"


class _Result:
    def __init__(self, data):
        self.data = data


class _Query:
    def __init__(self, db: "FakeSupabase", table: str):
        self.db, self.table = db, table
        self.filters: list[tuple[str, object]] = []
        self.action = "select"
        self.payload = None
        self.on_conflict = None

    def select(self, *_args, **_kwargs):
        return self

    def eq(self, col, value):
        self.filters.append((col, value))
        return self

    def update(self, payload):
        self.action, self.payload = "update", payload
        return self

    def upsert(self, payload, on_conflict=None, **_kwargs):
        self.action, self.payload, self.on_conflict = "upsert", payload, on_conflict
        return self

    def _matches(self, row):
        return all(str(row.get(c)) == str(v) for c, v in self.filters)

    def execute(self):
        if self.table in self.db.fail_tables:
            raise RuntimeError(f"relation {self.table} does not exist")
        rows = self.db.tables.setdefault(self.table, [])
        if self.action == "select":
            return _Result([dict(r) for r in rows if self._matches(r)])
        if self.action == "update":
            hit = [r for r in rows if self._matches(r)]
            for r in hit:
                r.update(self.payload)
            return _Result([dict(r) for r in hit])
        # upsert keyed on the on_conflict columns
        keys = (self.on_conflict or "id").split(",")
        for r in rows:
            if all(r.get(k) == self.payload.get(k) for k in keys):
                r.update(self.payload)
                return _Result([dict(r)])
        rows.append(dict(self.payload))
        return _Result([dict(self.payload)])


class FakeSupabase:
    def __init__(self):
        self.fail_tables: set[str] = set()
        self.tables: dict[str, list[dict]] = {
            "user_profiles": [{
                "id": "p-1",
                "user_id": USER_ID,
                "city": "Chennai",
                "preferred_cuisines": ["biryani"],
                "liked_event_types": ["Concerts"],
            }],
            "itineraries": [
                {"id": ITIN_ID, "user_id": USER_ID},
                {"id": OTHER_ITIN_ID, "user_id": OTHER_ID},
            ],
            "itinerary_stops": [
                {"id": MEAL_STOP, "itinerary_id": ITIN_ID, "stop_type": "meal",
                 "name": "Sushi Bay", "notes": "Fresh Japanese sushi bar"},
                {"id": EVENT_STOP, "itinerary_id": ITIN_ID, "stop_type": "event",
                 "name": "Saturday Stand-up Comedy Night", "notes": None},
                {"id": DRINKS_STOP, "itinerary_id": ITIN_ID, "stop_type": "drinks",
                 "name": "Rooftop Lounge", "notes": None},
                {"id": FOREIGN_STOP, "itinerary_id": OTHER_ITIN_ID, "stop_type": "meal",
                 "name": "Pizza Place", "notes": None},
            ],
            "stop_ratings": [],
        }

    def table(self, name):
        return _Query(self, name)

    def profile(self):
        return self.tables["user_profiles"][0]


@pytest.fixture
def db(monkeypatch):
    fake = FakeSupabase()
    monkeypatch.setattr(queries, "get_supabase_client", lambda: fake)
    clear_auth_caches()
    reset_rate_limits()
    app.dependency_overrides[get_current_user_id] = lambda: USER_ID
    yield fake
    app.dependency_overrides.clear()


def _rate(stop_id, rating, **extra):
    return client.post("/api/rate", json={"stop_id": stop_id, "rating": rating, **extra})


def test_liked_meal_adds_cuisine_and_records_rating(db):
    response = _rate(MEAL_STOP, "liked")
    assert response.status_code == 200
    assert response.json() == {"success": True}
    assert db.profile()["preferred_cuisines"] == ["biryani", "Japanese"]
    assert db.tables["stop_ratings"] == [
        {"user_id": USER_ID, "itinerary_stop_id": MEAL_STOP, "rating": "liked",
         "updated_at": db.tables["stop_ratings"][0]["updated_at"]},
    ]


def test_liked_event_adds_event_type(db):
    assert _rate(EVENT_STOP, "liked").json() == {"success": True}
    assert db.profile()["liked_event_types"] == ["Concerts", "Stand-up"]


def test_liked_drinks_counts_as_nightlife(db):
    assert _rate(DRINKS_STOP, "liked").json() == {"success": True}
    assert db.profile()["liked_event_types"] == ["Concerts", "Nightlife"]


def test_skipped_is_recorded_without_changing_preferences(db):
    before = dict(db.profile())
    assert _rate(MEAL_STOP, "skipped").json() == {"success": True}
    assert db.profile() == before
    assert db.tables["stop_ratings"][0]["rating"] == "skipped"


def test_rerating_overwrites_previous_rating(db):
    _rate(MEAL_STOP, "skipped")
    _rate(MEAL_STOP, "liked")
    assert [r["rating"] for r in db.tables["stop_ratings"]] == ["liked"]


def test_liking_twice_does_not_duplicate_preference(db):
    _rate(MEAL_STOP, "liked")
    _rate(MEAL_STOP, "liked")
    assert db.profile()["preferred_cuisines"] == ["biryani", "Japanese"]


def test_existing_preference_matched_case_insensitively(db):
    db.profile()["preferred_cuisines"] = ["japanese"]
    _rate(MEAL_STOP, "liked")
    assert db.profile()["preferred_cuisines"] == ["japanese"]


def test_other_users_stop_is_not_found(db):
    before = dict(db.profile())
    response = _rate(FOREIGN_STOP, "liked")
    assert response.status_code == 404
    assert db.profile() == before
    assert db.tables["stop_ratings"] == []


@pytest.mark.parametrize("stop_id", ["s1", "not-a-uuid", "99999999-9999-4999-8999-999999999999"])
def test_unknown_or_invalid_stop_is_not_found(db, stop_id):
    assert _rate(stop_id, "liked").status_code == 404


def test_body_user_id_is_ignored(db):
    response = _rate(MEAL_STOP, "liked", user_id=OTHER_ID)
    assert response.status_code == 200
    assert db.tables["stop_ratings"][0]["user_id"] == USER_ID


def test_invalid_rating_rejected(db):
    assert _rate(MEAL_STOP, "loved").status_code == 422


def test_missing_stop_id_rejected(db):
    assert _rate("", "liked").status_code == 400


def test_preferences_still_learned_without_ratings_table(db):
    """Databases without migration 003 have no stop_ratings table."""
    db.fail_tables.add("stop_ratings")
    assert _rate(MEAL_STOP, "liked").json() == {"success": True}
    assert "Japanese" in db.profile()["preferred_cuisines"]


def test_nothing_stored_reports_failure(db):
    db.fail_tables.add("stop_ratings")
    assert _rate(MEAL_STOP, "skipped").json() == {"success": False}


def test_preference_updates_for_rating_word_boundaries():
    profile = {"preferred_cuisines": [], "liked_event_types": []}
    # "art" must not match inside "party"; no event category → no change
    assert queries.preference_updates_for_rating(
        profile, {"stop_type": "event", "name": "Rooftop party"}, "liked") == {}
    assert queries.preference_updates_for_rating(
        profile, {"stop_type": "event", "name": "Modern Art Gallery walk"}, "liked"
    ) == {"liked_event_types": ["Exhibitions"]}
    assert queries.preference_updates_for_rating(
        profile, {"stop_type": "fuel", "name": "Pizza fuel stop"}, "liked") == {}


def test_handler_passes_token_user_id(monkeypatch):
    """Replacement for test_api.py::test_rate_uses_token_user_id."""
    import app.api.routes as routes

    calls = []
    monkeypatch.setattr(routes, "apply_stop_rating", lambda uid, sid, r: calls.append((uid, sid, r)) or "ok")
    app.dependency_overrides[get_current_user_id] = lambda: USER_ID
    try:
        response = client.post("/api/rate", json={"user_id": OTHER_ID, "stop_id": "s1", "rating": "liked"})
    finally:
        app.dependency_overrides.clear()
    assert response.status_code == 200
    assert response.json() == {"success": True}
    assert calls == [(USER_ID, "s1", "liked")]
