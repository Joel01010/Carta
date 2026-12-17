"""Node 4: planner — Builds the final itinerary using Gemini with fallback chain.

Uses gemini-2.5-flash (primary) → gemini-2.0-flash → gemini-2.0-flash-lite.
One LLM call returns both the itinerary and the chat reply.

The LLM output is never trusted blindly — ``finalize_itinerary`` enforces the
contract the app relies on:
* stop_type ∈ {meal, event, drinks, fuel} (DB enum — anything else makes the
  Flutter "Save" fail);
* every stop has a time ("7:00 PM"), integer rupee cost and real lat/lng;
* total_cost_estimate == sum of stops and stays within the budget when
  possible (optional stops are dropped first);
* date == the date the user asked for (India time).

If every model fails, a rule-based plan is built from the events/places that
were found. The generated plan is stored as a draft (``itineraries.saved``
defaults to false; the app inserts its own saved copy on "Save Plan"). DB
failures never affect the response.
"""

from __future__ import annotations

import asyncio
import json
import random
import re
import uuid
from datetime import date

from app.graph.nodes.map_scraper import _haversine_km, fetch_fuel_stops
from app.graph.state import (
    GraphState,
    ItineraryOutput,
    ItineraryStop,
    PlaceResult,
    VALID_STOP_TYPES,
    get_city_coords,
    now_ist,
)
from app.db.queries import create_cached_places, create_itinerary, create_itinerary_stops
from app.utils.gemini import invoke_with_fallback
from app.utils.logger import get_logger

logger = get_logger(__name__)

SYSTEM_PROMPT = """\
You are Carta, a hyper-local evening planner for Indian cities. You talk like a
well-travelled friend recommending spots — warm, opinionated, and specific.
Use "I've mapped out your evening" style language. Reference actual {city}
landmarks and neighbourhoods naturally.

Always generate a plan even if event/place data is sparse.
Use your knowledge of the city's venues if tool data is empty.

THE REQUEST:
- Date: {weekday}, {date}; time of day: {time_of_day}; first stop around {start_time}
- Where: {where} — keep every stop within ~{radius_km:g} km of it
- Mood / vibe: {mood}
- Total budget: ₹{budget} (Indian rupees) for the whole outing
- Constraints: {constraints}

RULES — follow every single one:
1. Start with a MEAL stop BEFORE the main event.
2. The EVENT is the centerpiece stop. Pick the best match from the events list
   (prefer the user's liked event types and the mood). If no events are
   provided, suggest a popular local activity or attraction as the event stop.
3. Add ONE after-stop ONLY if budget allows: drinks/dessert/café
   (stop_type "drinks") or a short attraction visit (stop_type "event").
4. Add a FUEL stop ONLY if one is listed under AVAILABLE PLACES as [fuel].
5. Respect ALL constraints and the mood. Prefer the user's cuisines.
6. Total cost must NOT exceed ₹{budget}. cost_estimate is an integer number of
   rupees per stop; total_cost_estimate is the sum of the stops.
7. stop_type MUST be exactly one of: "meal", "event", "drinks", "fuel".
8. Each stop needs: time (like "7:00 PM", in order), stop_type, name, address,
   lat, lng (copy them from the lists below; for other venues give their real
   coordinates), cost_estimate, duration_mins, and optional notes.
9. Provide a catchy title, a 1-2 sentence summary, and "reply": a friendly
   3-4 sentence chat message to the user about the plan that mentions the
   total in ₹.
10. Output MUST match the exact JSON schema provided.
{mode_rules}
USER PROFILE:
- City: {city}
- Preferred cuisines: {cuisines}
- Liked event types: {event_types}

AVAILABLE EVENTS:
{events_text}

AVAILABLE PLACES (restaurants, bars, attractions, fuel):
{places_text}
"""

FOLLOWUP_RULES = """
CHANGE REQUEST: the user's message asks to change the plan below. Apply exactly
what they ask and keep the other stops (same venues and times) unless the
change requires otherwise.
PREVIOUS PLAN:
{previous_json}
"""

REGENERATE_RULES = """
REGENERATE: the user wants a noticeably DIFFERENT plan for the same request.
Do NOT reuse any of these venues: {avoid}.
PREVIOUS PLAN (for reference only):
{previous_json}
"""

_START_MINUTES = {"morning": 9 * 60, "afternoon": 13 * 60, "evening": 18 * 60 + 30, "night": 20 * 60 + 30}
_TRAVEL_MINS = 15

_STOP_TYPE_SYNONYMS: dict[str, str] = {
    "meal": "meal", "dinner": "meal", "lunch": "meal", "breakfast": "meal",
    "brunch": "meal", "food": "meal", "restaurant": "meal", "eat": "meal",
    "snack": "meal", "street food": "meal",
    "drinks": "drinks", "drink": "drinks", "bar": "drinks", "pub": "drinks",
    "cafe": "drinks", "café": "drinks", "coffee": "drinks", "dessert": "drinks",
    "desserts": "drinks", "nightcap": "drinks", "after-stop": "drinks",
    "fuel": "fuel", "petrol": "fuel", "gas": "fuel", "gas station": "fuel",
    "fuel stop": "fuel",
}


class PlannerLLMOutput(ItineraryOutput):
    """Itinerary plus the chat reply, in one LLM call."""

    reply: str = ""


# ---------------------------------------------------------------------------
# Formatting helpers
# ---------------------------------------------------------------------------

def _format_events(events: list) -> str:
    """Format events list for the planner prompt."""
    if not events:
        return "No events found — suggest a general outing using your city knowledge."
    lines = []
    for i, ev in enumerate(events, 1):
        lines.append(
            f"{i}. {ev.name} ({ev.type}) at {ev.venue}, {ev.address} | "
            f"₹{ev.price} | Starts: {ev.start_time} | lat {ev.lat:.5f}, lng {ev.lng:.5f}"
        )
    return "\n".join(lines)


def _format_places(places: list) -> str:
    """Format places list for the planner prompt."""
    if not places:
        return "No specific places found — use your knowledge of the city."
    lines = []
    for i, p in enumerate(places, 1):
        kind = p.category or p.place_type
        extra = f" cuisine: {p.cuisine.replace(';', ', ')}" if p.cuisine else ""
        rating = f" Rating: {p.rating}" if p.rating else ""
        coords = f" | lat {p.lat:.5f}, lng {p.lng:.5f}" if p.lat and p.lng else " | (web result, no coordinates)"
        lines.append(f"{i}. [{kind}] {p.name}, {p.address}{extra}{rating}{coords}")
    return "\n".join(lines)


def _compact_previous(previous: dict | None) -> str:
    if not isinstance(previous, dict):
        return "{}"
    slim = {
        "title": previous.get("title", ""),
        "date": previous.get("date", ""),
        "total_cost_estimate": previous.get("total_cost_estimate", 0),
        "stops": [
            {k: s.get(k) for k in ("time", "stop_type", "name", "address", "lat", "lng", "cost_estimate", "duration_mins")}
            for s in (previous.get("stops") or [])[:8]
            if isinstance(s, dict)
        ],
    }
    return json.dumps(slim, ensure_ascii=False)[:4000]


def _previous_names(previous: dict | None) -> list[str]:
    if not isinstance(previous, dict):
        return []
    return [str(s.get("name", "")) for s in (previous.get("stops") or []) if isinstance(s, dict) and s.get("name")]


def _same_venue(a: str, b: str) -> bool:
    a, b = a.lower().strip(), b.lower().strip()
    return bool(a and b) and (a in b or b in a)


# ---------------------------------------------------------------------------
# Time helpers
# ---------------------------------------------------------------------------

_TIME_RE = re.compile(r"^\s*(\d{1,2})(?:[:.](\d{2}))?\s*([ap])?\.?\s*m?\.?\s*$", re.IGNORECASE)


def parse_time(text: str | None) -> int | None:
    """'7:00 PM' / '7 pm' / '19:00' / '7.30pm' → minutes after midnight."""
    if not text:
        return None
    m = _TIME_RE.match(str(text))
    if not m:
        return None
    hour, minute, ampm = int(m.group(1)), int(m.group(2) or 0), (m.group(3) or "").lower()
    if minute > 59 or hour > 23:
        return None
    if ampm:
        if hour > 12 or hour == 0:
            return None
        hour = hour % 12 + (12 if ampm == "p" else 0)
    return hour * 60 + minute


def format_time(minutes: int) -> str:
    minutes %= 24 * 60
    h, m = divmod(minutes, 60)
    return f"{h % 12 or 12}:{m:02d} {'AM' if h < 12 else 'PM'}"


def _start_minutes(time_of_day: str, plan_date: str) -> int:
    start = _START_MINUTES.get(time_of_day, _START_MINUTES["evening"])
    now = now_ist()
    if plan_date == now.date().isoformat():
        soon = now.hour * 60 + now.minute + 45
        soon = ((soon + 14) // 15) * 15
        start = max(start, soon)
    return start


# ---------------------------------------------------------------------------
# Post-processing
# ---------------------------------------------------------------------------

def normalize_stop_type(value: str, name: str = "") -> str:
    """Map any LLM stop type onto the DB enum (meal|event|drinks|fuel)."""
    key = (value or "").strip().lower()
    if key in VALID_STOP_TYPES:
        return key
    if key in _STOP_TYPE_SYNONYMS:
        return _STOP_TYPE_SYNONYMS[key]
    for word, mapped in _STOP_TYPE_SYNONYMS.items():
        if word in key:
            return mapped
    return "event"  # attraction, activity, show, walk, …


def finalize_itinerary(
    itinerary: ItineraryOutput,
    *,
    plan_date: str,
    time_of_day: str,
    budget: int,
    center: dict,
    events: list,
    places: list,
    previous: dict | None = None,
) -> tuple[ItineraryOutput, bool, bool]:
    """Enforce the itinerary contract. Returns (itinerary, trimmed, over_budget)."""
    c_lat, c_lng = float(center["lat"]), float(center["lng"])
    max_km = max(float(center.get("radius_km") or 15.0) * 3, 60.0)
    prev_stops = [s for s in ((previous or {}).get("stops") or []) if isinstance(s, dict)]

    stops: list[ItineraryStop] = []
    for stop in itinerary.stops:
        stop.name = stop.name.strip()
        if not stop.name:
            continue
        stop.stop_type = normalize_stop_type(stop.stop_type, stop.name)
        stop.duration_mins = max(15, min(stop.duration_mins or 60, 300))

        # Booking link for the event stop.
        if stop.stop_type == "event" and not stop.external_url:
            for ev in events:
                if _same_venue(ev.name, stop.name) and ev.booking_url:
                    stop.external_url = ev.booking_url
                    break

        # Coordinates: prefer data we fetched, then the previous plan.
        known = None
        for src in list(places) + list(events):
            if src.lat and src.lng and _same_venue(src.name, stop.name):
                known = (src.lat, src.lng, src.address)
                break
        if known is None:
            for ps in prev_stops:
                try:
                    if ps.get("lat") and ps.get("lng") and _same_venue(str(ps.get("name", "")), stop.name):
                        known = (float(ps["lat"]), float(ps["lng"]), str(ps.get("address") or ""))
                        break
                except (TypeError, ValueError):
                    continue
        if known:
            stop.lat, stop.lng = known[0], known[1]
            if not stop.address and known[2]:
                stop.address = known[2]
        if not stop.lat or not stop.lng or _haversine_km(c_lat, c_lng, stop.lat, stop.lng) > max_km:
            stop.lat, stop.lng = c_lat, c_lng
        stops.append(stop)

    # Times: normalise, fill gaps, keep chronological (night plans may cross midnight).
    t = _start_minutes(time_of_day, plan_date)
    first = True
    for stop in stops:
        parsed = parse_time(stop.time)
        if parsed is not None and parsed < 5 * 60 and t >= 12 * 60:
            parsed += 24 * 60  # 12:30 AM after a 10 PM stop
        if parsed is None or (not first and parsed < t):
            parsed = t
        stop.time = format_time(parsed)
        t = parsed + stop.duration_mins + _TRAVEL_MINS
        first = False

    # Budget: drop optional stops from the end until we fit.
    trimmed = False
    budget = max(0, int(budget or 0))

    def total() -> int:
        return sum(s.cost_estimate for s in stops)

    if budget:
        while total() > budget and len(stops) > 1:
            meals = [s for s in stops if s.stop_type == "meal"]
            events_ = [s for s in stops if s.stop_type == "event"]
            victim = None
            for s in reversed(stops):
                if s.stop_type in ("drinks", "fuel"):
                    victim = s
                    break
                if s.stop_type == "event" and len(events_) > 1:
                    victim = s
                    break
                if s.stop_type == "meal" and len(meals) > 1:
                    victim = s
                    break
            if victim is None:
                break
            stops.remove(victim)
            trimmed = True

    itinerary.stops = stops
    itinerary.total_cost_estimate = total()
    itinerary.date = plan_date
    over_budget = bool(budget) and itinerary.total_cost_estimate > budget
    if not itinerary.title.strip():
        itinerary.title = "Your evening, mapped"
    return itinerary, trimmed, over_budget


def _pretty_date(plan_date: str) -> str:
    try:
        return date.fromisoformat(plan_date).strftime("%A, %d %b")
    except ValueError:
        return plan_date


def compose_reply(itinerary: ItineraryOutput, where: str, plan_date: str, time_of_day: str, budget: int, over_budget: bool) -> str:
    names = [s.name for s in itinerary.stops]
    route = " → ".join(names) if names else "a few spots"
    budget_note = (
        f" That's a little over your ₹{budget} budget — ask me to make it cheaper if you like."
        if over_budget
        else f" That fits your ₹{budget} budget." if budget else ""
    )
    return (
        f"I've mapped out your {time_of_day} in {where} for {_pretty_date(plan_date)}: {route}. "
        f"All in, it comes to about ₹{itinerary.total_cost_estimate}.{budget_note} "
        "Want me to change anything?"
    )


def fallback_itinerary(
    *, intent, center: dict, events: list, places: list, avoid: list[str]
) -> ItineraryOutput | None:
    """Rule-based plan from fetched data — used when every LLM call failed."""
    budget = max(int(intent.parsed_budget or 0), 0) or 2000

    def usable(name: str) -> bool:
        return not any(_same_venue(name, a) for a in avoid)

    eats = [p for p in places if p.place_type == "restaurant" and p.category not in ("bar", "pub") and p.lat and usable(p.name)]
    bars = [p for p in places if p.category in ("bar", "pub", "cafe", "ice_cream") and p.lat and usable(p.name)]
    sights = [p for p in places if p.place_type == "attraction" and p.lat and usable(p.name)]
    evs = sorted([e for e in events if usable(e.name) and e.price <= budget], key=lambda e: e.price)

    stops: list[ItineraryStop] = []
    remaining = budget
    if eats:
        p = eats[0]
        cost = min(max(200, int(budget * 0.4) // 50 * 50), 1200, remaining)
        stops.append(ItineraryStop(stop_type="meal", name=p.name, address=p.address, lat=p.lat, lng=p.lng,
                                   cost_estimate=cost, duration_mins=75, notes=p.cuisine.replace(";", ", ") or None))
        remaining -= cost
    if evs:
        e = evs[0]
        stops.append(ItineraryStop(stop_type="event", name=e.name, address=e.address or e.venue, lat=e.lat, lng=e.lng,
                                   cost_estimate=e.price, duration_mins=120, external_url=e.booking_url or None))
        remaining -= e.price
    elif sights:
        s = sights[0]
        stops.append(ItineraryStop(stop_type="event", name=s.name, address=s.address, lat=s.lat, lng=s.lng,
                                   cost_estimate=min(100, max(remaining, 0)), duration_mins=60))
        remaining -= min(100, max(remaining, 0))
    if bars and remaining >= 300:
        b = next((x for x in bars if all(x.name != st.name for st in stops)), None)
        if b:
            stops.append(ItineraryStop(stop_type="drinks", name=b.name, address=b.address, lat=b.lat, lng=b.lng,
                                       cost_estimate=min(500, remaining) // 50 * 50, duration_mins=60))
    if not stops:
        return None
    where = intent.area or intent.detected_city
    mood = f"{intent.mood.title()} " if intent.mood else ""
    return ItineraryOutput(
        title=f"{mood}{intent.parsed_time_of_day.title()} in {where}",
        date=intent.parsed_date,
        summary=f"A {intent.mood or 'relaxed'} {intent.parsed_time_of_day} around {where}, built from places nearby.",
        stops=stops,
    )


async def _maybe_fuel_stop(profile: dict, events: list) -> list[PlaceResult]:
    """Fuel stations on the way when the main event is far (>10 km) from home."""
    try:
        home_lat, home_lng = float(profile.get("home_lat") or 0), float(profile.get("home_lng") or 0)
    except (TypeError, ValueError):
        return []
    if not (home_lat and home_lng and events):
        return []
    ev = events[0]
    if not ev.lat or _haversine_km(home_lat, home_lng, ev.lat, ev.lng) <= 10:
        return []
    try:
        return await fetch_fuel_stops((home_lat + ev.lat) / 2, (home_lng + ev.lng) / 2)
    except Exception as exc:
        logger.warning("Fuel stop lookup failed: %s", exc)
        return []


def _persist_draft(user_id: str, itinerary: ItineraryOutput, places: list) -> None:
    """Store the generated plan as an unsaved draft. Blocking; never raises."""
    try:
        itinerary_id = str(uuid.uuid4())
        created = create_itinerary(
            {
                "id": itinerary_id,
                "user_id": user_id,
                "date": itinerary.date,
                "total_cost_estimate": itinerary.total_cost_estimate,
                "title": itinerary.title,
                "summary": itinerary.summary,
            }
        )
        if not created:
            return  # stops would violate the FK
        create_itinerary_stops([
            {
                "id": str(uuid.uuid4()),
                "itinerary_id": itinerary_id,
                "sequence_order": i + 1,
                "time": stop.time,
                "stop_type": stop.stop_type,
                "name": stop.name,
                "address": stop.address,
                "lat": stop.lat,
                "lng": stop.lng,
                "cost_estimate": stop.cost_estimate,
                "duration_mins": stop.duration_mins,
                "notes": stop.notes,
                "external_url": stop.external_url,
            }
            for i, stop in enumerate(itinerary.stops)
        ])
        # place_source_enum only allows 'google_maps' | 'serper'; OpenStreetMap
        # (overpass) rows would make the whole bulk insert fail.
        place_rows = [
            {
                "id": str(uuid.uuid4()),
                "itinerary_id": itinerary_id,
                "place_type": p.place_type,
                "name": p.name,
                "address": p.address,
                "lat": p.lat,
                "lng": p.lng,
                "rating": p.rating,
                "price_level": p.price_level,
                "source": p.source,
            }
            for p in places
            if p.source in ("google_maps", "serper") and p.place_type in ("restaurant", "attraction", "fuel")
        ]
        if place_rows:
            create_cached_places(place_rows)
    except Exception as exc:
        logger.error("Supabase draft write error (non-fatal): %s", exc)


# ---------------------------------------------------------------------------
# Node
# ---------------------------------------------------------------------------

async def planner(state: GraphState) -> dict:
    """Generate the final itinerary and the chat reply."""
    profile = state.get("user_profile") or {}
    intent = state.get("parsed_intent")
    events = list(state.get("events", []) or [])
    places = list(state.get("places", []) or [])
    previous = state.get("previous_itinerary") if isinstance(state.get("previous_itinerary"), dict) else None
    regenerate = bool(state.get("regenerate"))

    if intent is None:  # intent_parser never returns None, but be safe
        from app.graph.nodes.intent_parser import _next_saturday
        from app.graph.state import ParsedIntent

        intent = ParsedIntent(
            parsed_date=_next_saturday(now_ist().date()).isoformat(),
            parsed_time_of_day="evening",
            parsed_budget=int(profile.get("budget_max") or 2000),
            detected_city=profile.get("city") or "Chennai",
        )

    city = intent.detected_city or profile.get("city") or "Chennai"
    center = dict(state.get("search_center") or {})
    if center.get("lat") is None or center.get("lng") is None:
        lat, lng = get_city_coords(city)
        center = {"lat": lat, "lng": lng, "label": city, "precise": False,
                  "radius_km": float(profile.get("max_distance_km") or 15.0)}
    where = f"{intent.area}, {city}" if intent.area else city

    followup = bool(previous) and intent.is_followup and not regenerate
    avoid = _previous_names(previous) if regenerate else []
    if avoid:
        # Different options: hide last plan's venues and shuffle the rest.
        places = [p for p in places if not any(_same_venue(p.name, a) for a in avoid)]
        events = [e for e in events if not any(_same_venue(e.name, a) for a in avoid)]
        random.shuffle(places)

    places += await _maybe_fuel_stop(profile, events)

    cuisines = list(dict.fromkeys(list(intent.mentioned_cuisines) + list(profile.get("preferred_cuisines") or [])))
    event_types = list(dict.fromkeys(list(intent.mentioned_event_types) + list(profile.get("liked_event_types") or [])))
    budget = int(intent.parsed_budget or profile.get("budget_max") or 2000)
    plan_date = intent.parsed_date
    try:
        weekday = date.fromisoformat(plan_date).strftime("%A")
    except ValueError:
        weekday = ""

    mode_rules = ""
    if regenerate and previous:
        mode_rules = REGENERATE_RULES.format(
            avoid=", ".join(avoid) or "none", previous_json=_compact_previous(previous)
        )
    elif followup:
        mode_rules = FOLLOWUP_RULES.format(previous_json=_compact_previous(previous))

    system = SYSTEM_PROMPT.format(
        city=city,
        weekday=weekday,
        date=plan_date,
        time_of_day=intent.parsed_time_of_day,
        start_time=format_time(_start_minutes(intent.parsed_time_of_day, plan_date)),
        where=where,
        radius_km=float(center.get("radius_km") or 15.0) if not center.get("precise") else 3.0,
        mood=intent.mood or "not specified",
        budget=budget,
        constraints=", ".join(intent.parsed_constraints) if intent.parsed_constraints else "none",
        cuisines=", ".join(cuisines) or "any",
        event_types=", ".join(event_types) or "any",
        mode_rules=mode_rules,
        events_text=_format_events(events),
        places_text=_format_places(places),
    )

    llm_reply = ""
    try:
        result: PlannerLLMOutput = await invoke_with_fallback(
            messages=[
                {"role": "system", "content": system},
                {"role": "user", "content": state.get("user_message", "")},
            ],
            temperature=0.9 if regenerate else 0.7,
            structured_output=PlannerLLMOutput,
        )
        llm_reply = (result.reply or "").strip()
        itinerary = ItineraryOutput.model_validate(result.model_dump(exclude={"reply"}))
        if not itinerary.stops:
            raise ValueError("planner returned no stops")
    except Exception as exc:
        logger.error("Planner LLM error, using rule-based plan: %s", exc)
        itinerary = fallback_itinerary(intent=intent, center=center, events=events, places=places, avoid=avoid)
        llm_reply = ""
        if itinerary is None:
            return {
                "itinerary": None,
                "reply_text": (
                    "I hit a snag putting your plan together — my sources didn't respond. "
                    "Could you try again in a minute?"
                ),
            }

    llm_total = itinerary.total_cost_estimate
    itinerary, trimmed, over_budget = finalize_itinerary(
        itinerary,
        plan_date=plan_date,
        time_of_day=intent.parsed_time_of_day,
        budget=budget,
        center=center,
        events=events,
        places=places,
        previous=previous,
    )
    if not itinerary.stops:
        return {
            "itinerary": None,
            "reply_text": "I couldn't put a plan together this time. Could you try again?",
        }

    if over_budget and "over your" not in itinerary.summary:
        itinerary.summary = (
            f"{itinerary.summary} (≈₹{itinerary.total_cost_estimate}, a little over your ₹{budget} budget.)"
        ).strip()

    # The LLM's reply may describe stops we removed or costs we corrected.
    reply_ok = llm_reply and not trimmed and not over_budget and llm_total == itinerary.total_cost_estimate
    reply_text = llm_reply if reply_ok else compose_reply(
        itinerary, where, plan_date, intent.parsed_time_of_day, budget, over_budget
    )

    if state.get("user_id"):
        await asyncio.to_thread(_persist_draft, state["user_id"], itinerary, places)

    logger.info(
        "Planned %d stops, ₹%d / ₹%d, mode=%s",
        len(itinerary.stops), itinerary.total_cost_estimate, budget,
        "regenerate" if regenerate else ("followup" if followup else "new"),
    )
    return {"itinerary": itinerary, "reply_text": reply_text}
