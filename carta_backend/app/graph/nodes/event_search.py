"""Node 2: event_search — Fetches events from PredictHQ and Ticketmaster.

Runs concurrently with map_scraper (Node 3). Skips API calls if keys are missing.
Returns empty list on failure — never prevents the planner from running.
"""

from __future__ import annotations

import asyncio
from datetime import date, datetime, time, timedelta, timezone
from typing import Any

import httpx

from app.config import get_settings
from app.graph.state import IST, GraphState, EventResult, get_city_coords
from app.utils.logger import get_logger

logger = get_logger(__name__)

PREDICTHQ_BASE_URL = "https://api.predicthq.com/v1/events/"
TICKETMASTER_BASE_URL = "https://app.ticketmaster.com/discovery/v2/events.json"

# Map user-facing liked_event_types to PredictHQ category slugs
PREDICTHQ_CATEGORY_MAP: dict[str, str] = {
    "concerts": "concerts",
    "music": "concerts",
    "festivals": "festivals",
    "performing-arts": "performing-arts",
    "theatre": "performing-arts",
    "sports": "sports",
    "exhibitions": "expos",
    "conferences": "conferences",
    "stand-up": "performing-arts",
    "workshops": "conferences",
    "nightlife": "concerts",
    "stand up": "performing-arts",
    "standup": "performing-arts",
    "comedy": "performing-arts",
    "music festivals": "festivals",
}
DEFAULT_PREDICTHQ_CATEGORIES = "concerts,festivals,performing-arts,sports"


def _predicthq_categories(liked_types: list[str]) -> str:
    """Map profile event types to valid PredictHQ categories.

    Unknown values are dropped — passing them through made PredictHQ reject
    the whole request (400), losing every event.
    """
    cats: list[str] = []
    for t in liked_types or []:
        cat = PREDICTHQ_CATEGORY_MAP.get(str(t).strip().lower())
        if cat and cat not in cats:
            cats.append(cat)
    return ",".join(cats) if cats else DEFAULT_PREDICTHQ_CATEGORIES


def _ist_day_bounds_utc(date_str: str) -> tuple[str, str]:
    """UTC timestamps covering the whole India-time day ``date_str``."""
    d = date.fromisoformat(date_str)
    start = datetime.combine(d, time(0, 0), tzinfo=IST).astimezone(timezone.utc)
    end = start + timedelta(days=1) - timedelta(seconds=1)
    fmt = "%Y-%m-%dT%H:%M:%SZ"
    return start.strftime(fmt), end.strftime(fmt)


async def _no_results() -> list[dict[str, Any]]:
    return []


# ---------------------------------------------------------------------------
# PredictHQ fetch
# ---------------------------------------------------------------------------

async def _fetch_predicthq(
    client: httpx.AsyncClient,
    api_key: str,
    lat: float,
    lng: float,
    date_str: str,
    liked_types: list[str],
    radius_km: float = 15.0,
) -> list[dict[str, Any]]:
    """Fetch events from PredictHQ API (whole India-time day)."""
    categories = _predicthq_categories(liked_types)

    params: dict[str, Any] = {
        "within": f"{radius_km:g}km@{lat},{lng}",
        "start.gte": f"{date_str}T00:00:00",
        "start.lte": f"{date_str}T23:59:59",
        "start.tz": "Asia/Kolkata",
        "category": categories,
        "rank_level": "3,4,5",
        "limit": 8,
    }

    headers = {"Authorization": f"Bearer {api_key}"}

    response = await client.get(PREDICTHQ_BASE_URL, params=params, headers=headers)
    response.raise_for_status()
    data = response.json()

    results: list[dict[str, Any]] = []
    for ev in data.get("results", []):
        try:
            coords = ev.get("geo", {}).get("geometry", {}).get("coordinates", [None, None])
            lat_val = float(coords[1]) if coords[1] is not None else lat
            lng_val = float(coords[0]) if coords[0] is not None else lng

            entities = ev.get("entities", [])
            venue_name = ""
            venue_address = ""
            for entity in entities:
                if entity.get("type") == "venue":
                    venue_name = entity.get("name", "")
                    venue_address = entity.get("formatted_address", "")
                    break

            results.append({
                "id": str(ev.get("id", "")),
                "name": ev.get("title", "Unknown Event"),
                "type": ev.get("category", "general"),
                "venue": venue_name or ev.get("title", ""),
                "address": venue_address,
                "lat": lat_val,
                "lng": lng_val,
                "start_time": ev.get("start", ""),
                "price": 0,
                "booking_url": "",
                "source": "predicthq",
            })
        except Exception as parse_err:
            logger.warning("PredictHQ: skipping unparseable event: %s", parse_err)

    logger.info("PredictHQ returned %d events", len(results))
    return results


# ---------------------------------------------------------------------------
# Ticketmaster fetch
# ---------------------------------------------------------------------------

async def _fetch_ticketmaster(
    client: httpx.AsyncClient,
    api_key: str,
    lat: float,
    lng: float,
    date_str: str,
    radius_km: float = 15.0,
) -> list[dict[str, Any]]:
    """Fetch events from Ticketmaster Discovery API (whole India-time day)."""
    start_utc, end_utc = _ist_day_bounds_utc(date_str)
    params: dict[str, Any] = {
        "apikey": api_key,
        "latlong": f"{lat},{lng}",
        "radius": int(round(radius_km)),
        "unit": "km",
        "startDateTime": start_utc,
        "endDateTime": end_utc,
        "countryCode": "IN",
        "size": 5,
    }

    response = await client.get(TICKETMASTER_BASE_URL, params=params)
    response.raise_for_status()
    data = response.json()

    embedded = data.get("_embedded", {})
    raw_events = embedded.get("events", [])

    results: list[dict[str, Any]] = []
    for ev in raw_events:
        try:
            venues = ev.get("_embedded", {}).get("venues", [{}])
            venue = venues[0] if venues else {}
            location = venue.get("location", {})
            lat_val = float(location.get("latitude", lat))
            lng_val = float(location.get("longitude", lng))

            classifications = ev.get("classifications", [{}])
            segment = classifications[0].get("segment", {}) if classifications else {}
            ev_type = segment.get("name", "general")

            dates = ev.get("dates", {}).get("start", {})
            local_date = dates.get("localDate", date_str)
            local_time = dates.get("localTime", "00:00:00")
            start_time = f"{local_date}T{local_time}"

            price_ranges = ev.get("priceRanges") or []
            price = int(float(price_ranges[0].get("min") or 0)) if price_ranges else 0

            results.append({
                "id": str(ev.get("id", "")),
                "name": ev.get("name", "Unknown Event"),
                "type": ev_type,
                "venue": venue.get("name", ""),
                "address": venue.get("address", {}).get("line1", ""),
                "lat": lat_val,
                "lng": lng_val,
                "start_time": start_time,
                "price": price,
                "booking_url": ev.get("url", ""),
                "source": "ticketmaster",
            })
        except Exception as parse_err:
            logger.warning("Ticketmaster: skipping unparseable event: %s", parse_err)

    logger.info("Ticketmaster returned %d events", len(results))
    return results


# ---------------------------------------------------------------------------
# Public node function
# ---------------------------------------------------------------------------

async def event_search(state: GraphState) -> dict:
    """Search PredictHQ and Ticketmaster concurrently for events.

    - Skips API calls if the corresponding key is missing.
    - Runs both sources concurrently via asyncio.gather(return_exceptions=True).
    - Deduplicates by fuzzy name match.
    - Returns top 8 events sorted by price (lowest first).
    - On total failure, returns empty list (planner still runs).
    """
    settings = get_settings()
    profile = state.get("user_profile") or {}
    intent = state.get("parsed_intent")

    if not intent:
        logger.warning("event_search called without parsed_intent; returning empty.")
        return {"events": []}

    # Event types the user asked for in this message come first.
    liked_types: list[str] = list(intent.mentioned_event_types or []) + list(
        profile.get("liked_event_types") or []
    )
    date_str: str = intent.parsed_date

    # Centre on the requested area (resolved by intent_parser), else the city.
    city = intent.detected_city or profile.get("city") or "Chennai"
    center = state.get("search_center") or {}
    if center.get("lat") is not None and center.get("lng") is not None:
        lat, lng = float(center["lat"]), float(center["lng"])
    else:
        lat, lng = get_city_coords(city)
    radius_km = float(center.get("radius_km") or profile.get("max_distance_km") or 15.0)

    try:
        tasks = []

        async with httpx.AsyncClient(timeout=15.0) as client:
            # Only call PredictHQ if key is configured
            if settings.predicthq_api_key:
                tasks.append(_fetch_predicthq(
                    client, settings.predicthq_api_key, lat, lng, date_str, liked_types, radius_km
                ))
            else:
                logger.info("PredictHQ key not set — skipping.")
                tasks.append(_no_results())

            # Only call Ticketmaster if key is configured
            if settings.ticketmaster_api_key:
                tasks.append(_fetch_ticketmaster(
                    client, settings.ticketmaster_api_key, lat, lng, date_str, radius_km
                ))
            else:
                logger.info("Ticketmaster key not set — skipping.")
                tasks.append(_no_results())

            results = await asyncio.gather(*tasks, return_exceptions=True)

    except Exception as exc:
        logger.error("event_search client error: %s", exc)
        return {"events": []}

    # Collect whichever sources succeeded
    combined: list[dict[str, Any]] = []
    source_names = ["PredictHQ", "Ticketmaster"]
    for i, result in enumerate(results):
        if isinstance(result, list):
            combined.extend(result)
        elif isinstance(result, Exception):
            logger.error("%s fetch failed: %s", source_names[i] if i < len(source_names) else "Unknown", result)

    # Deduplicate by first-20-chars of lowercased name
    seen: set[str] = set()
    deduped: list[dict[str, Any]] = []
    for ev in combined:
        key = str(ev.get("name", "")).lower()[:20]
        if key not in seen:
            seen.add(key)
            deduped.append(ev)

    # Sort ascending by price (cheapest first)
    deduped.sort(key=lambda e: e.get("price", 0))

    # Build EventResult objects, filtering by budget
    events: list[EventResult] = []
    budget = intent.parsed_budget if intent else 2000
    for ev in deduped:
        if ev.get("price", 0) > budget:
            continue
        try:
            events.append(EventResult(**ev))
        except Exception as model_err:
            logger.warning("Skipping event that failed model validation: %s", model_err)

        if len(events) >= 8:
            break

    logger.info(
        "event_search returned %d events for %s (%.4f, %.4f) on %s",
        len(events), city, lat, lng, date_str,
    )
    return {"events": events}
