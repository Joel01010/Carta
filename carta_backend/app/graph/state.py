"""LangGraph state definition and shared Pydantic models for the Carta pipeline.

Uses Annotated[list, operator.add] for events and places so parallel nodes
can both append without overwriting each other.
"""

from __future__ import annotations

import operator
import re
from datetime import datetime, timedelta, timezone
from typing import Annotated, TypedDict

from pydantic import BaseModel, Field, field_validator


# ---------------------------------------------------------------------------
# Pydantic models (used as structured outputs and in the state)
# ---------------------------------------------------------------------------

class ParsedIntent(BaseModel):
    """Output of Node 1 — intent_parser (fully resolved, never null)."""

    parsed_date: str = Field(
        description="ISO-format date string, e.g. '2026-03-28'"
    )
    parsed_time_of_day: str = Field(
        description="Time of day bucket: 'morning', 'afternoon', 'evening', or 'night'"
    )
    parsed_budget: int = Field(
        description="Maximum budget in INR"
    )
    parsed_constraints: list[str] = Field(
        default_factory=list,
        description="Dietary or preference constraints, e.g. ['vegetarian', 'no alcohol']",
    )
    detected_city: str = Field(
        default="Chennai",
        description="City detected from user message",
    )
    mood: str = Field(default="", description="Vibe of the outing, e.g. 'chill', 'romantic'")
    area: str = Field(default="", description="Neighbourhood / locality, e.g. 'Indiranagar'")
    is_followup: bool = Field(
        default=False,
        description="True when the message asks to change the previous plan",
    )
    mentioned_cuisines: list[str] = Field(default_factory=list)
    mentioned_event_types: list[str] = Field(default_factory=list)

    @field_validator("parsed_budget", mode="before")
    @classmethod
    def _budget_int(cls, v):
        return to_int(v, 0)


class EventResult(BaseModel):
    """A single event returned by Node 2 — event_search."""

    id: str = ""
    name: str = ""
    type: str = ""
    venue: str = ""
    address: str = ""
    lat: float = 0.0
    lng: float = 0.0
    start_time: str = ""
    price: int = 0
    booking_url: str = ""
    source: str = "predicthq"


class PlaceResult(BaseModel):
    """A single place returned by Node 3 — map_scraper."""

    name: str = ""
    place_type: str = ""  # restaurant | attraction | fuel
    address: str = ""
    lat: float = 0.0
    lng: float = 0.0
    rating: float | None = None
    price_level: int | None = None
    source: str = ""  # overpass | serper
    category: str = ""  # OSM amenity/tourism value, e.g. restaurant | cafe | bar | museum
    cuisine: str = ""  # OSM cuisine tag, e.g. "south_indian;vegetarian"


class ItineraryStop(BaseModel):
    """A single stop within a planned itinerary."""

    time: str = ""
    stop_type: str = ""  # meal | event | drinks | fuel  (DB enum stop_type_enum)
    name: str = ""
    address: str = ""
    lat: float = 0.0
    lng: float = 0.0
    cost_estimate: int = 0
    duration_mins: int = 60
    notes: str | None = None
    external_url: str | None = None

    # LLMs return "₹450", 450.0, "1,200", null … — coerce instead of failing.
    @field_validator("cost_estimate", mode="before")
    @classmethod
    def _cost_int(cls, v):
        return max(0, to_int(v, 0))

    @field_validator("duration_mins", mode="before")
    @classmethod
    def _duration_int(cls, v):
        return to_int(v, 60) or 60

    @field_validator("lat", "lng", mode="before")
    @classmethod
    def _coord_float(cls, v):
        try:
            return float(v)
        except (TypeError, ValueError):
            return 0.0

    @field_validator("time", "stop_type", "name", "address", mode="before")
    @classmethod
    def _str_or_empty(cls, v):
        return "" if v is None else str(v)


class ItineraryOutput(BaseModel):
    """Structured output from Node 4 — planner."""

    title: str = ""
    date: str = ""
    total_cost_estimate: int = 0
    summary: str = ""
    stops: list[ItineraryStop] = Field(default_factory=list)

    @field_validator("total_cost_estimate", mode="before")
    @classmethod
    def _total_int(cls, v):
        return max(0, to_int(v, 0))

    @field_validator("title", "date", "summary", mode="before")
    @classmethod
    def _str_or_empty(cls, v):
        return "" if v is None else str(v)


# Values allowed in itinerary_stops.stop_type (stop_type_enum in supabase_migration.sql).
VALID_STOP_TYPES: tuple[str, ...] = ("meal", "event", "drinks", "fuel")

# Canonical preference vocabulary — must match the onboarding chips in the
# Flutter app (lib/screens/onboarding_screen.dart) so learned values show up
# as selected chips and map onto PredictHQ categories.
CUISINE_VOCAB: tuple[str, ...] = (
    "Biryani", "South Indian", "Chinese", "Italian",
    "Street Food", "Seafood", "Desserts", "Japanese",
    "North Indian", "Continental", "Cafe", "Thai", "Korean", "Mexican",
)
EVENT_TYPE_VOCAB: tuple[str, ...] = (
    "Concerts", "Festivals", "Theatre", "Sports",
    "Exhibitions", "Stand-up", "Workshops", "Nightlife",
)


def to_int(value, default: int = 0) -> int:
    """Best-effort int from LLM output: 450, 450.0, "₹1,200", "1.5k", None."""
    if value is None or isinstance(value, bool):
        return default
    if isinstance(value, (int, float)):
        try:
            return int(round(value))
        except (OverflowError, ValueError):
            return default
    text = str(value).strip().lower().replace(",", "")
    m = re.search(r"(\d+(?:\.\d+)?)\s*(k)?", text)
    if not m:
        return default
    num = float(m.group(1))
    if m.group(2):
        num *= 1000
    return int(round(num))


# ---------------------------------------------------------------------------
# City coordinates lookup
# ---------------------------------------------------------------------------

CITY_COORDINATES: dict[str, tuple[float, float]] = {
    "chennai": (13.0827, 80.2707),
    "mumbai": (19.0760, 72.8777),
    "delhi": (28.6139, 77.2090),
    "bangalore": (12.9716, 77.5946),
    "bengaluru": (12.9716, 77.5946),
    "hyderabad": (17.3850, 78.4867),
    "kolkata": (22.5726, 88.3639),
    "pune": (18.5204, 73.8567),
    "ahmedabad": (23.0225, 72.5714),
    "jaipur": (26.9124, 75.7873),
    "goa": (15.2993, 74.1240),
    "kochi": (9.9312, 76.2673),
    "coimbatore": (11.0168, 76.9558),
    "lucknow": (26.8467, 80.9462),
    "chandigarh": (30.7333, 76.7794),
    "indore": (22.7196, 75.8577),
    "vizag": (17.6868, 83.2185),
    "visakhapatnam": (17.6868, 83.2185),
    "mysore": (12.2958, 76.6394),
    "mysuru": (12.2958, 76.6394),
}


def get_city_coords(city: str) -> tuple[float, float]:
    """Return (lat, lng) for a city name. Defaults to Chennai."""
    return CITY_COORDINATES.get((city or "").lower().strip(), (13.0827, 80.2707))


def canonical_city(city: str | None) -> str | None:
    """Return the supported city's display name, or None if unsupported."""
    key = (city or "").lower().strip()
    if key in CITY_COORDINATES:
        return "Bangalore" if key == "bengaluru" else (
            "Mysore" if key == "mysuru" else (
                "Vizag" if key == "visakhapatnam" else key.title()))
    return None


# Popular neighbourhoods → (lat, lng, city). Used to centre searches on the
# area the user asked for without a network call; anything not listed here is
# geocoded through Overpass (see app/graph/tools/geocode.py).
AREA_COORDINATES: dict[str, tuple[float, float, str]] = {
    # Bangalore
    "indiranagar": (12.9719, 77.6412, "Bangalore"),
    "koramangala": (12.9352, 77.6245, "Bangalore"),
    "hsr layout": (12.9116, 77.6474, "Bangalore"),
    "jayanagar": (12.9250, 77.5938, "Bangalore"),
    "whitefield": (12.9698, 77.7500, "Bangalore"),
    "mg road": (12.9756, 77.6050, "Bangalore"),
    "church street": (12.9752, 77.6030, "Bangalore"),
    "malleshwaram": (13.0035, 77.5710, "Bangalore"),
    "jp nagar": (12.9063, 77.5857, "Bangalore"),
    "btm layout": (12.9166, 77.6101, "Bangalore"),
    # Chennai
    "t nagar": (13.0418, 80.2341, "Chennai"),
    "besant nagar": (12.9989, 80.2672, "Chennai"),
    "adyar": (13.0012, 80.2565, "Chennai"),
    "nungambakkam": (13.0569, 80.2425, "Chennai"),
    "mylapore": (13.0368, 80.2676, "Chennai"),
    "anna nagar": (13.0850, 80.2101, "Chennai"),
    "velachery": (12.9815, 80.2180, "Chennai"),
    "ecr": (12.9010, 80.2279, "Chennai"),
    # Mumbai
    "bandra": (19.0596, 72.8295, "Mumbai"),
    "andheri": (19.1136, 72.8697, "Mumbai"),
    "colaba": (18.9067, 72.8147, "Mumbai"),
    "juhu": (19.1075, 72.8263, "Mumbai"),
    "lower parel": (18.9986, 72.8302, "Mumbai"),
    "powai": (19.1176, 72.9060, "Mumbai"),
    # Delhi
    "hauz khas": (28.5494, 77.2001, "Delhi"),
    "connaught place": (28.6315, 77.2167, "Delhi"),
    "saket": (28.5245, 77.2066, "Delhi"),
    "khan market": (28.6003, 77.2270, "Delhi"),
    # Hyderabad
    "banjara hills": (17.4156, 78.4347, "Hyderabad"),
    "jubilee hills": (17.4326, 78.4071, "Hyderabad"),
    "gachibowli": (17.4401, 78.3489, "Hyderabad"),
    "hitech city": (17.4435, 78.3772, "Hyderabad"),
    # Pune
    "koregaon park": (18.5362, 73.8940, "Pune"),
    "baner": (18.5590, 73.7868, "Pune"),
    # Kolkata
    "park street": (22.5535, 88.3522, "Kolkata"),
    "salt lake": (22.5800, 88.4150, "Kolkata"),
    # Goa
    "panjim": (15.4909, 73.8278, "Goa"),
    "calangute": (15.5439, 73.7553, "Goa"),
    "anjuna": (15.5733, 73.7400, "Goa"),
    # Kochi
    "fort kochi": (9.9658, 76.2421, "Kochi"),
}


# Users are in India — all "today / tonight / Saturday" maths uses IST.
# India has no DST, so a fixed offset is exact and needs no tzdata.
IST = timezone(timedelta(hours=5, minutes=30), name="Asia/Kolkata")


def now_ist() -> datetime:
    """Current wall-clock time in India."""
    return datetime.now(IST)


# ---------------------------------------------------------------------------
# LangGraph TypedDict State
# ---------------------------------------------------------------------------

class GraphState(TypedDict, total=False):
    """Shared state that flows through every node in the LangGraph pipeline.

    events and places use Annotated[list, operator.add] so parallel nodes
    can both append without overwriting each other.
    """

    # --- Inputs (set before graph invocation) ---
    user_id: str
    user_message: str
    user_profile: dict
    previous_itinerary: dict | None
    regenerate: bool  # "Regenerate" tapped — produce a different plan

    # --- Node 1 output ---
    parsed_intent: ParsedIntent | None
    # Where to search: {"lat", "lng", "label", "radius_km", "precise"}
    search_center: dict | None

    # --- Node 2 output (uses reducer for parallel fan-in) ---
    events: Annotated[list[EventResult], operator.add]

    # --- Node 3 output (uses reducer for parallel fan-in) ---
    places: Annotated[list[PlaceResult], operator.add]

    # --- Node 4 output ---
    itinerary: ItineraryOutput | None
    reply_text: str

    # --- Control ---
    error: str | None
