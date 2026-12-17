"""Node 1: intent_parser — Extracts structured intent from natural language.

Uses Gemini with model fallback chain for the fuzzy parts, but resolves the
final intent deterministically:

* dates are computed in India time (Asia/Kolkata), "today/tonight/tomorrow/
  <weekday>" are resolved in code, and LLM dates in the past are rejected;
* anything the message does not mention is inherited from the previous plan
  (follow-up / Regenerate) and then from the user's saved profile;
* the area ("near Indiranagar") is geocoded so searches are centred on it.

Never raises — if the LLM is down, keyword/regex fallbacks fill the intent.
"""

from __future__ import annotations

import re
from datetime import date, timedelta

from pydantic import BaseModel, Field, field_validator

from app.graph.state import (
    CITY_COORDINATES,
    CUISINE_VOCAB,
    EVENT_TYPE_VOCAB,
    GraphState,
    ParsedIntent,
    canonical_city,
    get_city_coords,
    now_ist,
    to_int,
)
from app.graph.tools.geocode import geocode_area, lookup_known_area
from app.utils.gemini import invoke_with_fallback
from app.utils.logger import get_logger

logger = get_logger(__name__)

SYSTEM_PROMPT = """\
You are an intent parser for Carta, a hyper-local evening planner app for Indian cities.

Today is {weekday}, {today} (India time, now {now_time}).

Extract ONLY what the user's latest message says. Use null for anything the
message does not mention — do NOT fill in profile defaults, the app does that.
- date: the date they want to go out, YYYY-MM-DD, computed from today
  ("Saturday" = the coming Saturday, today if today is Saturday; "tonight" = today).
- time_of_day: "morning", "afternoon", "evening" or "night".
- budget_inr: maximum total budget in Indian rupees as an integer
  ("under ₹1500" → 1500, "1.5k" → 1500).
- constraints: explicit dietary / preference constraints, e.g. ["vegetarian", "no alcohol"].
- city: city explicitly mentioned (one of: Chennai, Mumbai, Delhi, Bangalore,
  Hyderabad, Kolkata, Pune, Ahmedabad, Jaipur, Goa, Kochi, Coimbatore, Lucknow,
  Chandigarh, Indore, Vizag, Mysore).
- area: neighbourhood / locality mentioned, e.g. "Indiranagar", "Bandra".
- mood: the vibe in 1-3 words, e.g. "chill", "romantic", "lively".
- is_followup: true if the message asks to change or tweak the previous plan
  shown below (e.g. "make it cheaper", "swap dinner for street food");
  false if it is a brand-new request.
- cuisines: cuisines the user explicitly asks for.
- event_types: kinds of events the user explicitly asks for.

User profile (context only):
- City: {city}
- Preferred cuisines: {cuisines}
- Liked event types: {event_types}
- Default budget: {budget_max} INR

Previous plan currently on screen: {previous}
"""

_WEEKDAYS = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
_TIMES_OF_DAY = ("morning", "afternoon", "evening", "night")

_FOLLOWUP_WORDS = (
    "instead", "change", "swap", "replace", "cheaper", "pricier", "more", "less",
    "earlier", "later", "skip", "remove", "add", "different", "another", "else",
    "without", "rather", "make it", "move", "regenerate", "tweak", "same",
)

_MOOD_WORDS = (
    "chill", "relaxed", "romantic", "lively", "adventurous", "fun", "quiet",
    "cozy", "cosy", "party", "family", "casual", "fancy", "laid-back", "energetic",
)

_CUISINE_SYNONYMS: dict[str, str] = {
    "biryani": "Biryani", "south indian": "South Indian", "dosa": "South Indian",
    "idli": "South Indian", "chettinad": "South Indian", "chinese": "Chinese",
    "italian": "Italian", "pizza": "Italian", "pasta": "Italian",
    "street food": "Street Food", "chaat": "Street Food", "seafood": "Seafood",
    "fish": "Seafood", "dessert": "Desserts", "desserts": "Desserts",
    "ice cream": "Desserts", "japanese": "Japanese", "sushi": "Japanese",
    "ramen": "Japanese", "north indian": "North Indian", "punjabi": "North Indian",
    "continental": "Continental", "cafe": "Cafe", "café": "Cafe", "coffee": "Cafe",
    "thai": "Thai", "korean": "Korean", "mexican": "Mexican", "tacos": "Mexican",
}

_EVENT_SYNONYMS: dict[str, str] = {
    "concert": "Concerts", "concerts": "Concerts", "gig": "Concerts",
    "live music": "Concerts", "music": "Concerts", "festival": "Festivals",
    "festivals": "Festivals", "theatre": "Theatre", "theater": "Theatre",
    "drama": "Theatre", "sports": "Sports", "match": "Sports",
    "cricket": "Sports", "football": "Sports", "exhibition": "Exhibitions",
    "exhibitions": "Exhibitions", "art show": "Exhibitions", "gallery": "Exhibitions",
    "museum": "Exhibitions", "stand-up": "Stand-up", "standup": "Stand-up",
    "stand up": "Stand-up", "comedy": "Stand-up", "open mic": "Stand-up",
    "workshop": "Workshops", "workshops": "Workshops",
    "nightlife": "Nightlife", "club": "Nightlife", "clubbing": "Nightlife",
    "pub": "Nightlife", "dj": "Nightlife",
}


class IntentLLMOutput(BaseModel):
    """What the LLM is asked to return — null means 'not mentioned'."""

    date: str | None = None
    time_of_day: str | None = None
    budget_inr: int | None = None
    constraints: list[str] = Field(default_factory=list)
    city: str | None = None
    area: str | None = None
    mood: str | None = None
    is_followup: bool = False
    cuisines: list[str] = Field(default_factory=list)
    event_types: list[str] = Field(default_factory=list)

    @field_validator("budget_inr", mode="before")
    @classmethod
    def _budget(cls, v):
        if v is None:
            return None
        n = to_int(v, 0)
        return n if n > 0 else None

    @field_validator("constraints", "cuisines", "event_types", mode="before")
    @classmethod
    def _list(cls, v):
        if v is None:
            return []
        if isinstance(v, str):
            return [p.strip() for p in v.split(",") if p.strip()]
        return [str(x) for x in v if x]

    @field_validator("is_followup", mode="before")
    @classmethod
    def _bool(cls, v):
        if isinstance(v, str):
            return v.strip().lower() in ("true", "yes", "1")
        return bool(v)


# ---------------------------------------------------------------------------
# Deterministic helpers
# ---------------------------------------------------------------------------

def _next_saturday(today: date) -> date:
    """Return the coming Saturday (today if today is Saturday)."""
    return today + timedelta(days=(5 - today.weekday()) % 7)


def _detect_city(message: str, profile_city: str | None = None) -> str | None:
    """Detect an explicitly mentioned city. Returns ``profile_city`` if none."""
    msg_lower = (message or "").lower()
    for city_name in CITY_COORDINATES:
        if re.search(rf"\b{re.escape(city_name)}\b", msg_lower):
            return canonical_city(city_name)
    return profile_city


def _resolve_date_keyword(message: str, today: date) -> date | None:
    """Resolve relative date words in India time."""
    m = (message or "").lower()
    if re.search(r"\bday after tomorrow\b", m):
        return today + timedelta(days=2)
    if re.search(r"\b(tomorrow|tmrw|tmr)\b", m):
        return today + timedelta(days=1)
    if re.search(r"\b(today|tonight|this evening|this afternoon|right now)\b", m):
        return today
    if re.search(r"\b(this weekend|weekend)\b", m):
        return _next_saturday(today)
    for idx, day in enumerate(_WEEKDAYS):
        if re.search(rf"\b{day}\b", m):
            ahead = (idx - today.weekday()) % 7
            if re.search(rf"\bnext\s+{day}\b", m) and ahead == 0:
                ahead = 7
            return today + timedelta(days=ahead)
    return None


def _valid_future_date(value: str | None, today: date) -> date | None:
    """Parse an ISO date; reject past dates and dates > 1 year out."""
    if not value:
        return None
    try:
        d = date.fromisoformat(str(value).strip()[:10])
    except ValueError:
        return None
    if d < today or d > today + timedelta(days=366):
        return None
    return d


def _time_of_day_keyword(message: str) -> str | None:
    m = (message or "").lower()
    if re.search(r"\b(late night|midnight|night out|night)\b", m):
        return "night"
    if re.search(r"\b(evening|tonight|dinner|sunset)\b", m):
        return "evening"
    if re.search(r"\b(afternoon|lunch)\b", m):
        return "afternoon"
    if re.search(r"\b(morning|breakfast|brunch|sunrise)\b", m):
        return "morning"
    return None


_BUDGET_RE = re.compile(
    r"(?:₹|rs\.?|inr)\s*([\d,]+(?:\.\d+)?)\s*(k)?\b"
    r"|([\d,]+(?:\.\d+)?)\s*(k)?\s*(?:rupees|rs\b|inr\b|/-)"
    r"|(?:under|below|within|budget(?: of)?|max|upto|up to|less than)\s*([\d,]+(?:\.\d+)?)\s*(k)?\b",
    re.IGNORECASE,
)


def _budget_from_text(message: str) -> int | None:
    m = _BUDGET_RE.search(message or "")
    if not m:
        return None
    groups = m.groups()
    for num, k in ((groups[0], groups[1]), (groups[2], groups[3]), (groups[4], groups[5])):
        if num:
            value = float(num.replace(",", "")) * (1000 if k else 1)
            return int(value) if value >= 100 else None  # "under 2 hours" is not a budget
    return None


def _mood_keyword(message: str) -> str:
    m = (message or "").lower()
    for word in _MOOD_WORDS:
        if re.search(rf"\b{re.escape(word)}\b", m):
            return word
    return ""


def _canonical_terms(values: list[str], message: str, synonyms: dict[str, str], vocab: tuple[str, ...]) -> list[str]:
    """Map LLM-extracted values + keyword hits in ``message`` onto ``vocab``."""
    found: list[str] = []

    def add(term: str | None) -> None:
        if term and term in vocab and term not in found:
            found.append(term)

    m = (message or "").lower()
    # "no chinese", "not into theatre", "without alcohol" → never learn these.
    negated = {
        term for word, term in synonyms.items()
        if re.search(rf"\b(no|not|without|avoid|except|skip|hate|don't|dont)\b(\s+[a-z']+){{0,1}}\s+{re.escape(word)}\b", m)
    }

    lowered_vocab = {v.lower(): v for v in vocab}
    for v in values or []:
        key = str(v).strip().lower()
        term = lowered_vocab.get(key) or synonyms.get(key)
        if term not in negated:
            add(term)
    for word, term in synonyms.items():
        if term not in negated and re.search(rf"\b{re.escape(word)}\b", m):
            add(term)
    return found


def _looks_like_followup(message: str) -> bool:
    m = (message or "").lower()
    return any(re.search(rf"\b{re.escape(w)}\b", m) for w in _FOLLOWUP_WORDS)


def previous_context(previous: dict | None) -> dict:
    """Request context carried by the previous itinerary (see ChatResponse).

    Uses ``request_context`` when the client echoes it back; otherwise derives
    the date and a centre point from the itinerary itself.
    """
    if not isinstance(previous, dict):
        return {}
    ctx = previous.get("request_context")
    ctx = dict(ctx) if isinstance(ctx, dict) else {}
    if not ctx.get("date") and previous.get("date"):
        ctx["date"] = previous.get("date")
    if "center_lat" not in ctx:
        pts = []
        for s in previous.get("stops") or []:
            if not isinstance(s, dict):
                continue
            try:
                lat, lng = float(s.get("lat") or 0), float(s.get("lng") or 0)
            except (TypeError, ValueError):
                continue
            if lat and lng:
                pts.append((lat, lng))
        if pts:
            ctx["center_lat"] = sum(p[0] for p in pts) / len(pts)
            ctx["center_lng"] = sum(p[1] for p in pts) / len(pts)
    return ctx


def _previous_summary(previous: dict | None) -> str:
    if not isinstance(previous, dict):
        return "none"
    stops = ", ".join(
        f"{s.get('stop_type', '')}: {s.get('name', '')}"
        for s in (previous.get("stops") or [])[:6]
        if isinstance(s, dict)
    )
    return f"\"{previous.get('title', '')}\" on {previous.get('date', '')} — {stops or 'no stops'}"


# ---------------------------------------------------------------------------
# Node
# ---------------------------------------------------------------------------

async def intent_parser(state: GraphState) -> dict:
    """Parse the user's natural-language message into a resolved intent.

    Returns ``parsed_intent`` and ``search_center``.
    """
    profile = state.get("user_profile") or {}
    message = state.get("user_message", "") or ""
    previous = state.get("previous_itinerary")
    regenerate = bool(state.get("regenerate"))

    now = now_ist()
    today = now.date()
    profile_city = canonical_city(profile.get("city")) or "Chennai"
    profile_budget = to_int(profile.get("budget_max"), 2000) or 2000

    system = SYSTEM_PROMPT.format(
        weekday=today.strftime("%A"),
        today=today.isoformat(),
        now_time=now.strftime("%H:%M"),
        city=profile_city,
        cuisines=", ".join(profile.get("preferred_cuisines") or []) or "not set",
        event_types=", ".join(profile.get("liked_event_types") or []) or "not set",
        budget_max=profile_budget,
        previous=_previous_summary(previous),
    )

    llm: IntentLLMOutput | None = None
    try:
        llm = await invoke_with_fallback(
            messages=[
                {"role": "system", "content": system},
                {"role": "user", "content": message},
            ],
            temperature=0,
            structured_output=IntentLLMOutput,
        )
    except Exception as exc:
        logger.error("Intent parsing LLM failed, using keyword fallback: %s", exc)

    # --- follow-up / regenerate: inherit what the message doesn't say ---
    is_followup = regenerate or (
        bool(previous) and (llm.is_followup if llm else _looks_like_followup(message))
    )
    inherit = previous_context(previous) if is_followup else {}

    # --- city & area ---
    known_area = lookup_known_area(message)
    city = (
        _detect_city(message)
        or canonical_city(llm.city if llm else None)
        or (known_area[3] if known_area else None)
        or canonical_city(inherit.get("city"))
        or profile_city
    )
    area = (known_area[0] if known_area else "") or ((llm.area or "").strip() if llm else "")
    if area and canonical_city(area):  # LLM put the city in the area field
        area = ""
    if not area and inherit.get("area") and (canonical_city(inherit.get("city")) or city) == city:
        area = str(inherit["area"])

    # --- date ---
    resolved_date = (
        _resolve_date_keyword(message, today)
        or _valid_future_date(llm.date if llm else None, today)
        or _valid_future_date(inherit.get("date"), today)
        or _next_saturday(today)
    )

    # --- time of day ---
    tod = (llm.time_of_day or "").strip().lower() if llm else ""
    if tod not in _TIMES_OF_DAY:
        tod = _time_of_day_keyword(message) or str(inherit.get("time_of_day") or "") or "evening"
    if tod not in _TIMES_OF_DAY:
        tod = "evening"

    # --- budget (₹) ---
    budget = (
        (llm.budget_inr if llm else None)
        or _budget_from_text(message)
        or (to_int(inherit.get("budget"), 0) or None)
        or profile_budget
    )

    # --- constraints, mood, preferences mentioned ---
    constraints: list[str] = []
    for c in list(llm.constraints if llm else []) + list(inherit.get("constraints") or []):
        c = str(c).strip()
        if c and c.lower() not in (x.lower() for x in constraints):
            constraints.append(c)
    mood = ((llm.mood or "").strip() if llm else "") or _mood_keyword(message) or str(inherit.get("mood") or "")

    parsed = ParsedIntent(
        parsed_date=resolved_date.isoformat(),
        parsed_time_of_day=tod,
        parsed_budget=budget,
        parsed_constraints=constraints,
        detected_city=city,
        mood=mood,
        area=area,
        is_followup=is_followup,
        mentioned_cuisines=_canonical_terms(
            llm.cuisines if llm else [], message, _CUISINE_SYNONYMS, CUISINE_VOCAB
        ),
        mentioned_event_types=_canonical_terms(
            llm.event_types if llm else [], message, _EVENT_SYNONYMS, EVENT_TYPE_VOCAB
        ),
    )

    # --- where to search ---
    radius_km = float(profile.get("max_distance_km") or 15.0)
    radius_km = max(2.0, min(radius_km, 50.0))
    center = None
    if area:
        coords = await geocode_area(area, city)
        if coords:
            center = {"lat": coords[0], "lng": coords[1], "label": area, "precise": True}
    if center is None and inherit.get("center_lat") and (canonical_city(inherit.get("city")) or city) == city:
        center = {
            "lat": float(inherit["center_lat"]), "lng": float(inherit["center_lng"]),
            "label": area or city, "precise": True,
        }
    if center is None and profile.get("home_lat") and profile.get("home_lng") and city == profile_city:
        center = {
            "lat": float(profile["home_lat"]), "lng": float(profile["home_lng"]),
            "label": "home", "precise": True,
        }
    if center is None:
        lat, lng = get_city_coords(city)
        center = {"lat": lat, "lng": lng, "label": city, "precise": False}
    center["radius_km"] = radius_km

    logger.info(
        "Parsed intent: date=%s tod=%s city=%s area=%s budget=%d mood=%s followup=%s",
        parsed.parsed_date, tod, city, area or "-", budget, mood or "-", is_followup,
    )
    return {"parsed_intent": parsed, "search_center": center}
