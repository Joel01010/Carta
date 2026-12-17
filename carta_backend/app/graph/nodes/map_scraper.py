"""Node 3: map_scraper — Fetches nearby places using Overpass API (free, no key).

Replaces the ReAct agent approach with direct Overpass queries for reliability.
Runs in parallel with event_search (Node 2).
Returns empty list on failure — never prevents the planner from running.
"""

from __future__ import annotations

import math

import httpx

from app.config import get_settings
from app.graph.state import GraphState, PlaceResult, get_city_coords
from app.utils.logger import get_logger

logger = get_logger(__name__)

OVERPASS_URL = "https://overpass-api.de/api/interpreter"
SERPER_URL = "https://google.serper.dev/search"


def _haversine_km(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    """Return the Haversine distance in km between two lat/lng pairs."""
    R = 6371.0
    dlat = math.radians(lat2 - lat1)
    dlng = math.radians(lng2 - lng1)
    a = (
        math.sin(dlat / 2) ** 2
        + math.cos(math.radians(lat1))
        * math.cos(math.radians(lat2))
        * math.sin(dlng / 2) ** 2
    )
    return R * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))


async def _query_overpass(client: httpx.AsyncClient, query: str) -> list[dict]:
    """Execute an Overpass API query and return parsed results. Never raises."""
    try:
        resp = await client.post(
            OVERPASS_URL,
            data={"data": query},
            timeout=15.0,
        )
        resp.raise_for_status()
        data = resp.json()

        results = []
        for element in data.get("elements", []):
            tags = element.get("tags", {}) or {}
            name = tags.get("name:en") or tags.get("name", "")
            if not name:
                continue
            # Nodes carry lat/lon; ways/relations carry a "center" with "out center".
            lat = element.get("lat", (element.get("center") or {}).get("lat"))
            lon = element.get("lon", (element.get("center") or {}).get("lon"))
            if lat is None or lon is None:
                continue

            address_parts = [
                tags.get("addr:housenumber", ""),
                tags.get("addr:street", ""),
                tags.get("addr:suburb", ""),
                tags.get("addr:city", ""),
            ]
            address = " ".join(p for p in address_parts if p).strip()
            if not address:
                address = tags.get("addr:full", "")

            results.append({
                "name": name,
                "address": address,
                "lat": float(lat),
                "lng": float(lon),
                "amenity": tags.get("amenity", ""),
                "tourism": tags.get("tourism", ""),
                "cuisine": tags.get("cuisine", ""),
                "diet_vegetarian": tags.get("diet:vegetarian", ""),
            })

        return results
    except Exception as exc:
        logger.error("Overpass query failed: %s", str(exc)[:200])
        return []


def _places_query(lat: float, lng: float, food_radius_m: int, sight_radius_m: int) -> str:
    """One Overpass request for food/drink + attractions (Overpass allows
    only ~2 concurrent requests per IP, so don't fan out)."""
    return f"""
[out:json][timeout:12];
(
  node["amenity"~"^(restaurant|cafe|bar|pub|fast_food|ice_cream)$"](around:{food_radius_m},{lat},{lng});
  node["tourism"~"^(attraction|museum|viewpoint|gallery)$"](around:{sight_radius_m},{lat},{lng});
  node["leisure"="park"]["name"](around:{sight_radius_m},{lat},{lng});
);
out body 60;
"""


def _rank_food(places: list[dict], cuisines: list[str], constraints: list[str]) -> list[dict]:
    """Prefer places matching the user's cuisines and dietary constraints."""
    wanted = [c.lower().replace(" ", "_") for c in cuisines]
    veg = any("veg" in c.lower() and "non" not in c.lower() for c in constraints)

    def score(p: dict) -> int:
        cuisine = (p.get("cuisine") or "").lower()
        s = 0
        if any(w and (w in cuisine or w.replace("_", " ") in p["name"].lower()) for w in wanted):
            s += 2
        if veg and (p.get("diet_vegetarian") in ("yes", "only") or "vegetarian" in cuisine):
            s += 2
        return s

    return sorted(places, key=score, reverse=True)


async def _fetch_places(
    client: httpx.AsyncClient,
    lat: float,
    lng: float,
    precise: bool,
    cuisines: list[str],
    constraints: list[str],
) -> list[PlaceResult]:
    """Restaurants / cafes / bars and attractions around the search centre."""
    food_radius = 1500 if precise else 3000
    sight_radius = 3000 if precise else 5000
    raw = await _query_overpass(client, _places_query(lat, lng, food_radius, sight_radius))

    food = [r for r in raw if r["amenity"]]
    sights = [r for r in raw if not r["amenity"]]
    bars = [r for r in food if r["amenity"] in ("bar", "pub")]
    eats = _rank_food([r for r in food if r["amenity"] not in ("bar", "pub")], cuisines, constraints)

    def to_place(r: dict, place_type: str) -> PlaceResult:
        return PlaceResult(
            name=r["name"],
            place_type=place_type,
            address=r["address"],
            lat=r["lat"],
            lng=r["lng"],
            source="overpass",
            category=r["amenity"] or r["tourism"] or "park",
            cuisine=r["cuisine"],
        )

    # Bars are restaurants for the DB enum but keep category="bar" so the
    # planner can use them for a drinks stop.
    return (
        [to_place(r, "restaurant") for r in eats[:10]]
        + [to_place(r, "restaurant") for r in bars[:4]]
        + [to_place(r, "attraction") for r in sights[:5]]
    )


async def fetch_fuel_stops(lat: float, lng: float) -> list[PlaceResult]:
    """Fuel stations near a point (used by the planner for long drives)."""
    query = f"""
[out:json][timeout:10];
node["amenity"="fuel"](around:2000,{lat},{lng});
out body 3;
"""
    async with httpx.AsyncClient() as client:
        results = await _query_overpass(client, query)
    return [
        PlaceResult(
            name=r["name"],
            place_type="fuel",
            address=r["address"],
            lat=r["lat"],
            lng=r["lng"],
            source="overpass",
            category="fuel",
        )
        for r in results
    ]


async def _search_serper(api_key: str, query: str) -> list[PlaceResult]:
    """Search for context enrichment using Serper web search."""
    try:
        async with httpx.AsyncClient(timeout=10.0) as client:
            resp = await client.post(
                SERPER_URL,
                json={
                    "q": query,
                    "gl": "in",
                    "hl": "en",
                    "num": 3,
                },
                headers={
                    "X-API-KEY": api_key,
                    "Content-Type": "application/json",
                },
            )
            resp.raise_for_status()
            data = resp.json()

        results = []
        for item in data.get("organic", [])[:3]:
            results.append(
                PlaceResult(
                    name=item.get("title", "Unknown"),
                    place_type="attraction",
                    address=item.get("snippet", ""),
                    lat=0.0,  # web result — no coordinates
                    lng=0.0,
                    source="serper",
                    category="web",
                )
            )
        logger.info("Serper returned %d results", len(results))
        return results
    except Exception as exc:
        logger.error("Serper search failed: %s", str(exc)[:200])
        return []


async def map_scraper(state: GraphState) -> dict:
    """Fetch nearby places using Overpass API (free, no key needed).

    Runs in parallel with event_search (Node 2), centred on the area resolved
    by intent_parser (``search_center``), and biased toward the user's
    cuisines / dietary constraints. Every failure degrades to fewer places.
    Fuel stops are looked up by the planner once the event is known (events
    are not available here — this node runs in parallel with event_search).
    """
    settings = get_settings()
    profile = state.get("user_profile") or {}
    intent = state.get("parsed_intent")

    city = "Chennai"
    if intent and intent.detected_city:
        city = intent.detected_city
    elif profile.get("city"):
        city = profile["city"]

    center = state.get("search_center") or {}
    if center.get("lat") is not None and center.get("lng") is not None:
        search_lat, search_lng = float(center["lat"]), float(center["lng"])
        precise = bool(center.get("precise"))
    else:
        search_lat, search_lng = get_city_coords(city)
        precise = False

    cuisines = list(intent.mentioned_cuisines if intent else []) + list(
        profile.get("preferred_cuisines") or []
    )
    constraints = list(intent.parsed_constraints if intent else [])

    places: list[PlaceResult] = []
    try:
        async with httpx.AsyncClient() as client:
            places.extend(
                await _fetch_places(client, search_lat, search_lng, precise, cuisines, constraints)
            )
    except Exception as exc:
        logger.error("map_scraper error: %s", str(exc)[:200])

    # Optionally enrich with Serper web search
    if settings.serper_api_key:
        area = intent.area if intent and intent.area else ""
        mood = intent.mood if intent and intent.mood else ""
        query = f"best {mood + ' ' if mood else ''}places to hang out in {area + ' ' if area else ''}{city}"
        try:
            places.extend(await _search_serper(settings.serper_api_key, query))
        except Exception as exc:
            logger.error("Serper enrichment failed: %s", exc)

    logger.info("map_scraper returned %d places for %s", len(places), center.get("label", city))
    return {"places": places}
