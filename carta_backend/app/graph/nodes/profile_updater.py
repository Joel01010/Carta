"""Node 5: profile_updater — Learns from what the user asks for.

When the user explicitly asks for a cuisine or event type ("biryani", "a
stand-up show"), it is added to their saved preferences so future plans lean
that way. Values are canonical names from the app's onboarding chips
(state.CUISINE_VOCAB / EVENT_TYPE_VOCAB), so they show up as selected chips
and map onto PredictHQ categories.

It deliberately does NOT learn from the AI-generated stop names: substring
matching on venue names produced junk ("art" in "Martini") and fed the
model's own guesses back into the profile.
"""

from __future__ import annotations

import asyncio

from app.graph.state import GraphState
from app.db.queries import get_user_profile, update_user_profile
from app.utils.logger import get_logger

logger = get_logger(__name__)

MAX_PREFERENCES = 12


def _merge(existing: list[str], additions: list[str]) -> tuple[list[str], bool]:
    merged = list(existing)
    lowered = {str(v).strip().lower() for v in merged}
    changed = False
    for value in additions:
        if value.lower() not in lowered and len(merged) < MAX_PREFERENCES:
            merged.append(value)
            lowered.add(value.lower())
            changed = True
    return merged, changed


async def profile_updater(state: GraphState) -> dict:
    """Add explicitly requested cuisines / event types to the user's profile.

    Always runs last. Catches its own exceptions — never blocks the pipeline.
    """
    user_id = state.get("user_id")
    intent = state.get("parsed_intent")

    if not user_id or not intent or not state.get("itinerary"):
        return {}
    cuisines_new = list(intent.mentioned_cuisines or [])
    events_new = list(intent.mentioned_event_types or [])
    if not cuisines_new and not events_new:
        return {}

    try:
        # Supabase client is synchronous — keep it off the event loop.
        profile = await asyncio.to_thread(get_user_profile, user_id)
        if not profile:
            logger.warning("profile_updater: no profile found for user %s", user_id[:8])
            return {}

        cuisines, c_changed = _merge(list(profile.get("preferred_cuisines") or []), cuisines_new)
        event_types, e_changed = _merge(list(profile.get("liked_event_types") or []), events_new)

        if c_changed or e_changed:
            await asyncio.to_thread(
                update_user_profile,
                user_id,
                {"preferred_cuisines": cuisines, "liked_event_types": event_types},
            )
            logger.info(
                "Updated profile for %s — cuisines: %s, event_types: %s",
                user_id[:8], cuisines, event_types,
            )

    except Exception as exc:
        logger.error("profile_updater error: %s", exc)

    return {}
