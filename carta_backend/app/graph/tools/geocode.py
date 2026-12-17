"""Resolve a neighbourhood name ("Indiranagar") to coordinates.

Order: built-in table of popular areas → Overpass (OpenStreetMap ``place``
nodes near the city centre; same free service map_scraper already uses) →
None. Never raises.
"""

from __future__ import annotations

import re

import httpx

from app.graph.state import AREA_COORDINATES, get_city_coords
from app.utils.logger import get_logger

logger = get_logger(__name__)

OVERPASS_URL = "https://overpass-api.de/api/interpreter"


def lookup_known_area(text: str) -> tuple[str, float, float, str] | None:
    """Find a known neighbourhood mentioned in ``text`` → (name, lat, lng, city)."""
    lowered = (text or "").lower()
    # Longest names first so "jp nagar" wins over a shorter overlapping name.
    for name in sorted(AREA_COORDINATES, key=len, reverse=True):
        if re.search(rf"\b{re.escape(name)}\b", lowered):
            lat, lng, city = AREA_COORDINATES[name]
            return name.title() if name != "ecr" else "ECR", lat, lng, city
    return None


def _safe_area(area: str) -> str:
    """Keep only characters that are safe inside an Overpass regex literal."""
    return re.sub(r"[^A-Za-z0-9 .\-']", "", area).strip()[:60]


async def geocode_area(area: str, city: str) -> tuple[float, float] | None:
    """Return (lat, lng) for ``area`` in ``city``, or None if not found."""
    if not area or not area.strip():
        return None

    known = lookup_known_area(area)
    if known:
        return known[1], known[2]

    safe = _safe_area(area)
    if not safe:
        return None
    pattern = re.sub(r"[.\-']", ".", safe)  # tolerate punctuation differences
    city_lat, city_lng = get_city_coords(city)
    query = f"""
[out:json][timeout:8];
(
  node["place"~"suburb|neighbourhood|quarter|locality|village|town"]["name"~"^{pattern}$",i](around:40000,{city_lat},{city_lng});
  node["place"~"suburb|neighbourhood|quarter|locality|village|town"]["name:en"~"^{pattern}$",i](around:40000,{city_lat},{city_lng});
);
out 1;
"""
    try:
        async with httpx.AsyncClient(timeout=10.0) as client:
            resp = await client.post(OVERPASS_URL, data={"data": query})
            resp.raise_for_status()
            data = resp.json()
        for el in data.get("elements", []):
            if "lat" in el and "lon" in el:
                logger.info("Geocoded area '%s' via Overpass", safe)
                return float(el["lat"]), float(el["lon"])
    except Exception as exc:
        logger.warning("Area geocoding failed for '%s': %s", safe, str(exc)[:200])
    return None
