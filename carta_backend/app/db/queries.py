"""Database query helpers for all Supabase tables.

All queries are wrapped in try/except to prevent DB errors from crashing the app.
"""

from __future__ import annotations

import re
import uuid
from datetime import datetime, timezone
from typing import Any

from app.db.supabase_client import get_supabase_client
from app.utils.logger import get_logger

logger = get_logger(__name__)


# ---------------------------------------------------------------------------
# User Profiles
# ---------------------------------------------------------------------------

def get_user_profile(user_id: str) -> dict | None:
    """Fetch the profile for a given user_id, or None if not found."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return None
        result = sb.table("user_profiles").select("*").eq("user_id", user_id).execute()
        if result.data:
            return result.data[0]
        return None
    except Exception as exc:
        logger.error("get_user_profile error for %s: %s", user_id[:8], exc)
        return None


def update_user_profile(user_id: str, updates: dict[str, Any]) -> dict | None:
    """Patch fields on the user_profiles row for the given user_id."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return None
        result = (
            sb.table("user_profiles")
            .update(updates)
            .eq("user_id", user_id)
            .execute()
        )
        if result.data:
            return result.data[0]
        return None
    except Exception as exc:
        logger.error("update_user_profile error for %s: %s", user_id[:8], exc)
        return None


# ---------------------------------------------------------------------------
# Itineraries
# ---------------------------------------------------------------------------

def create_itinerary(payload: dict[str, Any]) -> dict | None:
    """Insert a new itinerary row and return the created record."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return None
        result = sb.table("itineraries").insert(payload).execute()
        logger.info("Created itinerary %s for user %s", payload.get("id"), str(payload.get("user_id", ""))[:8])
        return result.data[0] if result.data else None
    except Exception as exc:
        logger.error("create_itinerary error: %s", exc)
        return None


def get_itineraries_for_user(user_id: str) -> list[dict]:
    """Return all current/future itineraries for a user, ordered by date."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return []
        result = (
            sb.table("itineraries")
            .select("*")
            .eq("user_id", user_id)
            .order("date")
            .execute()
        )
        return result.data or []
    except Exception as exc:
        logger.error("get_itineraries_for_user error: %s", exc)
        return []


# ---------------------------------------------------------------------------
# Itinerary Stops
# ---------------------------------------------------------------------------

def create_itinerary_stops(stops: list[dict[str, Any]]) -> list[dict]:
    """Bulk-insert a list of itinerary stop rows."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return []
        result = sb.table("itinerary_stops").insert(stops).execute()
        logger.info("Inserted %d itinerary stops", len(stops))
        return result.data or []
    except Exception as exc:
        logger.error("create_itinerary_stops error: %s", exc)
        return []


def get_stops_for_itinerary(itinerary_id: str) -> list[dict]:
    """Return all stops for an itinerary, ordered by sequence_order."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return []
        result = (
            sb.table("itinerary_stops")
            .select("*")
            .eq("itinerary_id", itinerary_id)
            .order("sequence_order")
            .execute()
        )
        return result.data or []
    except Exception as exc:
        logger.error("get_stops_for_itinerary error: %s", exc)
        return []


def get_stop_for_user(stop_id: str, user_id: str) -> dict | None:
    """Return the itinerary_stops row ``stop_id`` if its itinerary belongs to
    ``user_id``; None if it doesn't exist, isn't theirs, or the id is invalid.

    The service client bypasses RLS, so ownership is checked here.
    """
    try:
        uuid.UUID(str(stop_id))
    except ValueError:
        return None
    try:
        sb = get_supabase_client()
        if sb is None:
            return None
        stops = sb.table("itinerary_stops").select("*").eq("id", stop_id).execute()
        if not stops.data:
            return None
        stop = stops.data[0]
        itins = (
            sb.table("itineraries")
            .select("id, user_id")
            .eq("id", stop.get("itinerary_id"))
            .execute()
        )
        if not itins.data or str(itins.data[0].get("user_id", "")).lower() != user_id.lower():
            return None
        return stop
    except Exception as exc:
        logger.error("get_stop_for_user error: %s", exc)
        return None


# ---------------------------------------------------------------------------
# Stop ratings (POST /api/rate)
# ---------------------------------------------------------------------------

def record_stop_rating(user_id: str, stop_id: str, rating: str) -> bool:
    """Upsert the user's 'liked' / 'skipped' rating for a stop. True on success."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return False
        sb.table("stop_ratings").upsert(
            {
                "user_id": user_id,
                "itinerary_stop_id": stop_id,
                "rating": rating,
                "updated_at": datetime.now(timezone.utc).isoformat(),
            },
            on_conflict="user_id,itinerary_stop_id",
        ).execute()
        return True
    except Exception as exc:
        logger.error("record_stop_rating error: %s", exc)
        return False


# Keyword → preference label. Labels match the onboarding chips so learned
# preferences look like chosen ones; event labels are keys of
# event_search.PREDICTHQ_CATEGORY_MAP (matched case-insensitively there).
_CUISINE_KEYWORDS: list[tuple[str, str]] = [
    ("biryani", "Biryani"),
    ("south indian", "South Indian"), ("dosa", "South Indian"), ("idli", "South Indian"),
    ("chettinad", "South Indian"),
    ("north indian", "North Indian"), ("punjabi", "North Indian"), ("tandoor", "North Indian"),
    ("chinese", "Chinese"), ("szechuan", "Chinese"), ("dim sum", "Chinese"),
    ("italian", "Italian"), ("pizza", "Italian"), ("pasta", "Italian"),
    ("street food", "Street Food"), ("chaat", "Street Food"),
    ("seafood", "Seafood"), ("fish", "Seafood"), ("prawn", "Seafood"),
    ("dessert", "Desserts"), ("ice cream", "Desserts"), ("bakery", "Desserts"),
    ("japanese", "Japanese"), ("sushi", "Japanese"), ("ramen", "Japanese"),
    ("thai", "Thai"), ("korean", "Korean"), ("mexican", "Mexican"),
    ("continental", "Continental"), ("burger", "Burgers"), ("cafe", "Cafe"), ("café", "Cafe"),
    ("coffee", "Cafe"),
]
_EVENT_KEYWORDS: list[tuple[str, str]] = [
    ("concert", "Concerts"), ("live music", "Concerts"), ("gig", "Concerts"),
    ("jazz", "Concerts"), ("music", "Concerts"),
    ("festival", "Festivals"), ("carnival", "Festivals"), ("fest", "Festivals"),
    ("theatre", "Theatre"), ("theater", "Theatre"), ("drama", "Theatre"), ("play", "Theatre"),
    ("stand-up", "Stand-up"), ("standup", "Stand-up"), ("stand up", "Stand-up"),
    ("comedy", "Stand-up"),
    ("sports", "Sports"), ("match", "Sports"), ("cricket", "Sports"), ("football", "Sports"),
    ("stadium", "Sports"),
    ("exhibition", "Exhibitions"), ("expo", "Exhibitions"), ("gallery", "Exhibitions"),
    ("museum", "Exhibitions"), ("art", "Exhibitions"),
    ("workshop", "Workshops"), ("masterclass", "Workshops"),
    ("nightlife", "Nightlife"), ("club", "Nightlife"), ("dj", "Nightlife"),
]
_MAX_PREFERENCES = 20


def _match_keyword(text: str, table: list[tuple[str, str]]) -> str | None:
    for keyword, label in table:
        if re.search(rf"(?<!\w){re.escape(keyword)}(?!\w)", text):
            return label
    return None


def _with_label(values: list[str], label: str) -> list[str] | None:
    """``values`` plus ``label`` (case-insensitive dedupe), or None if unchanged."""
    if any(v.lower() == label.lower() for v in values) or len(values) >= _MAX_PREFERENCES:
        return None
    return [*values, label]


def preference_updates_for_rating(profile: dict, stop: dict, rating: str) -> dict[str, list[str]]:
    """Profile fields to update after the user rated ``stop``.

    A 'liked' meal / drinks stop adds the cuisine it matches (name, then
    notes) to preferred_cuisines; a 'liked' event adds its category to
    liked_event_types; a liked drinks stop also counts as Nightlife.
    'skipped' only gets recorded (stop_ratings) and changes no preference.
    Returns {} when nothing changes.
    """
    if rating != "liked":
        return {}
    text = f"{stop.get('name') or ''} {stop.get('notes') or ''}".lower()
    stop_type = str(stop.get("stop_type") or "")
    cuisines = list(profile.get("preferred_cuisines") or [])
    event_types = list(profile.get("liked_event_types") or [])
    updates: dict[str, list[str]] = {}

    if stop_type in ("meal", "drinks"):
        label = _match_keyword(text, _CUISINE_KEYWORDS)
        new = _with_label(cuisines, label) if label else None
        if new is not None:
            updates["preferred_cuisines"] = new
    if stop_type == "event":
        label = _match_keyword(text, _EVENT_KEYWORDS)
        new = _with_label(event_types, label) if label else None
        if new is not None:
            updates["liked_event_types"] = new
    if stop_type == "drinks":
        new = _with_label(event_types, "Nightlife")
        if new is not None:
            updates["liked_event_types"] = new
    return updates


def apply_stop_rating(user_id: str, stop_id: str, rating: str) -> str:
    """Record a rating and learn from it.

    Returns "not_found" if the stop doesn't exist or isn't the user's,
    "ok" if the rating was recorded and/or the profile updated, and
    "failed" if nothing could be stored.
    """
    stop = get_stop_for_user(stop_id, user_id)
    if stop is None:
        return "not_found"

    recorded = record_stop_rating(user_id, stop_id, rating)

    learned = False
    profile = get_user_profile(user_id)
    if profile:
        updates = preference_updates_for_rating(profile, stop, rating)
        if updates:
            learned = update_user_profile(user_id, updates) is not None
            logger.info("Learned from rating for %s: %s", user_id[:8], updates)

    return "ok" if (recorded or learned) else "failed"


# ---------------------------------------------------------------------------
# Cached Places
# ---------------------------------------------------------------------------

def create_cached_places(places: list[dict[str, Any]]) -> list[dict]:
    """Bulk-insert cached place rows."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return []
        result = sb.table("cached_places").insert(places).execute()
        logger.info("Cached %d places", len(places))
        return result.data or []
    except Exception as exc:
        logger.error("create_cached_places error: %s", exc)
        return []


# ---------------------------------------------------------------------------
# Booking Status
# ---------------------------------------------------------------------------

def get_bookings_for_user(user_id: str, limit: int = 20) -> list[dict]:
    """Return recent bookings for a user."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return []
        result = (
            sb.table("booking_status")
            .select("*")
            .eq("user_id", user_id)
            .order("created_at", desc=True)
            .limit(limit)
            .execute()
        )
        return result.data or []
    except Exception as exc:
        logger.error("get_bookings_for_user error: %s", exc)
        return []


def update_booking_status(booking_id: str, status: str) -> dict | None:
    """Update the status of a booking record."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return None
        result = (
            sb.table("booking_status")
            .update({"status": status})
            .eq("id", booking_id)
            .execute()
        )
        if result.data:
            return result.data[0]
        return None
    except Exception as exc:
        logger.error("update_booking_status error: %s", exc)
        return None


# ---------------------------------------------------------------------------
# AI content reports
# ---------------------------------------------------------------------------

def create_ai_report(payload: dict[str, Any]) -> bool:
    """Insert a row into ai_reports. Returns True on success."""
    try:
        sb = get_supabase_client()
        if sb is None:
            return False
        sb.table("ai_reports").insert(payload).execute()
        logger.info("Stored AI report for user %s", str(payload.get("user_id", ""))[:8])
        return True
    except Exception as exc:
        logger.error("create_ai_report error: %s", exc)
        return False


# ---------------------------------------------------------------------------
# Account deletion
# ---------------------------------------------------------------------------

# Max ids per PostgREST "in.(...)" filter to keep request URLs short.
_IN_CHUNK = 100


def delete_user_account(user_id: str) -> None:
    """Delete every row belonging to ``user_id`` and then the Supabase auth user.

    Unlike the other helpers this RAISES on failure so the caller can report it.

    Children are deleted before parents so the order is safe even if the
    ON DELETE CASCADE constraints in supabase_migration.sql are missing:
    booking_status → cached_places / itinerary_stops → itineraries →
    ai_reports → user_profiles → auth.users.
    Deleting the auth user last means a partial failure can be retried with
    the same (still valid) token.
    """
    sb = get_supabase_client()
    if sb is None:
        raise RuntimeError("Supabase client unavailable")

    itineraries = sb.table("itineraries").select("id").eq("user_id", user_id).execute()
    itinerary_ids = [row["id"] for row in (itineraries.data or []) if row.get("id")]

    sb.table("booking_status").delete().eq("user_id", user_id).execute()

    for i in range(0, len(itinerary_ids), _IN_CHUNK):
        chunk = itinerary_ids[i:i + _IN_CHUNK]
        sb.table("cached_places").delete().in_("itinerary_id", chunk).execute()
        sb.table("itinerary_stops").delete().in_("itinerary_id", chunk).execute()

    sb.table("itineraries").delete().eq("user_id", user_id).execute()
    sb.table("ai_reports").delete().eq("user_id", user_id).execute()
    sb.table("user_profiles").delete().eq("user_id", user_id).execute()

    try:
        sb.auth.admin.delete_user(user_id)
    except Exception as exc:
        # Already gone (e.g. a retried request) counts as success.
        if getattr(exc, "status", None) == 404:
            logger.info("Auth user %s already deleted", user_id[:8])
        else:
            raise

    logger.info(
        "Deleted account %s (%d itineraries)", user_id[:8], len(itinerary_ids)
    )
