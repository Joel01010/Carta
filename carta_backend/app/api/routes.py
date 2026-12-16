"""FastAPI route handlers for the Carta backend API.

Key contract:
- Every route requires ``Authorization: Bearer <Supabase access token>``;
  missing / invalid / expired → 401 {"error": "unauthorized"} (see app/api/auth.py).
- The user id ALWAYS comes from the verified token. Any ``user_id`` in a
  request body is ignored.
- POST /api/chat → always returns 200 with {"reply": str, "itinerary": obj|null}
  (never 500; missing message → 400)
- POST /api/rate → {"success": bool}
- GET /api/profile → current user's profile (404 if none)
- GET /api/profile/{user_id} → 403 {"error": "forbidden"} unless it is the caller
- POST /api/report → stores an AI-content report, {"success": true}
- DELETE /api/account → deletes all user data + the auth user, {"deleted": true}
"""

from __future__ import annotations

import traceback

from fastapi import APIRouter, Depends, Request
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import JSONResponse

from app.api.auth import AuthError, get_current_user_id, revoke_user
from app.api.schemas import (
    REPORT_MESSAGE_MAX,
    REPORT_REASON_MAX,
    REPORT_TITLE_MAX,
    ChatRequest,
    ChatResponse,
    DeleteAccountResponse,
    ItineraryResponse,
    ItineraryStopResponse,
    RateRequest,
    RateResponse,
    ReportRequest,
    ReportResponse,
    UserProfileResponse,
)
from app.graph.graph import carta_graph
from app.db.queries import (
    create_ai_report,
    delete_user_account,
    get_user_profile,
    update_user_profile,
)
from app.utils.logger import get_logger, generate_request_id, hash_message, sanitize_input
from app.utils.cache import get_cached_response, set_cached_response
from app.utils.rate_limiter import (
    get_client_ip,
    is_ip_rate_limited,
    is_rate_limited,
    is_report_rate_limited,
)

logger = get_logger(__name__)

# Every route on this router requires a verified Supabase access token.
router = APIRouter(prefix="/api", dependencies=[Depends(get_current_user_id)])

_RATE_LIMITED_REPLY = "You're sending messages too quickly. Please wait a moment and try again."


# --------------------------------------------------------------------------
# POST /api/chat
# --------------------------------------------------------------------------

@router.post("/chat", response_model=ChatResponse)
async def chat(
    request: ChatRequest,
    http_request: Request,
    user_id: str = Depends(get_current_user_id),
):
    """Handle a user chat message and return an AI-generated itinerary.

    Always returns HTTP 200 with {"reply": str, "itinerary": obj|null}.
    Never returns 500. ``request.user_id`` is ignored.
    """
    request_id = generate_request_id()

    message = request.message.strip() if request.message else ""

    if not message:
        return JSONResponse(
            status_code=400,
            content={"error": "message required"},
        )

    logger.info(
        "[%s] POST /api/chat user=%s msg_hash=%s",
        request_id,
        user_id[:8],
        hash_message(message),
    )

    # Rate limiting — per client IP first, then per verified user
    if is_ip_rate_limited(get_client_ip(http_request)):
        logger.warning("[%s] Rate limited by IP user=%s", request_id, user_id[:8])
        return ChatResponse(reply=_RATE_LIMITED_REPLY, itinerary=None)
    if is_rate_limited(user_id):
        logger.warning("[%s] Rate limited user=%s", request_id, user_id[:8])
        return ChatResponse(reply=_RATE_LIMITED_REPLY, itinerary=None)

    # Check cache
    cached = get_cached_response(user_id, message)
    if cached:
        logger.info("[%s] Returning cached response", request_id)
        return cached

    # Sanitize input
    clean_message = sanitize_input(message)

    # Fetch user profile — if not found, create a minimal default
    profile = get_user_profile(user_id)
    if not profile:
        logger.info("[%s] No profile for user %s, using defaults", request_id, user_id[:8])
        profile = {
            "id": user_id,
            "user_id": user_id,
            "city": "Chennai",
            "preferred_cuisines": [],
            "liked_event_types": [],
            "budget_max": 2000,
            "max_distance_km": 15.0,
            "home_lat": None,
            "home_lng": None,
        }

    # Build initial graph state
    initial_state = {
        "user_id": user_id,
        "user_message": clean_message,
        "user_profile": profile,
        "previous_itinerary": request.previous_itinerary,
        "parsed_intent": None,
        "events": [],
        "places": [],
        "itinerary": None,
        "reply_text": "",
        "error": None,
    }

    try:
        result = await carta_graph.ainvoke(initial_state)
    except Exception as exc:
        logger.error("[%s] Graph execution error: %s\n%s", request_id, exc, traceback.format_exc())
        return ChatResponse(
            reply="Carta is having trouble right now. Try again.",
            itinerary=None,
        )

    # Build response
    itinerary_resp = None
    if result.get("itinerary"):
        itin = result["itinerary"]
        try:
            itinerary_resp = ItineraryResponse(
                title=itin.title,
                date=itin.date,
                total_cost_estimate=itin.total_cost_estimate,
                summary=itin.summary,
                stops=[
                    ItineraryStopResponse(
                        time=s.time,
                        stop_type=s.stop_type,
                        name=s.name,
                        address=s.address,
                        lat=s.lat,
                        lng=s.lng,
                        cost_estimate=s.cost_estimate,
                        duration_mins=s.duration_mins,
                        notes=s.notes,
                        external_url=s.external_url,
                    )
                    for s in itin.stops
                ],
            )
        except Exception as exc:
            logger.error("[%s] Error building itinerary response: %s", request_id, exc)

    reply = result.get("reply_text") or "I couldn't put a plan together this time. Could you try again?"

    response = ChatResponse(reply=reply, itinerary=itinerary_resp)

    # Cache the response
    set_cached_response(user_id, message, response)

    logger.info("[%s] Response sent, itinerary=%s", request_id, itinerary_resp is not None)
    return response


# --------------------------------------------------------------------------
# POST /api/rate
# --------------------------------------------------------------------------

@router.post("/rate", response_model=RateResponse)
async def rate_stop(request: RateRequest, user_id: str = Depends(get_current_user_id)):
    """Rate a stop as 'liked' or 'skipped' — feeds the profile updater.

    ``request.user_id`` is ignored.
    """
    try:
        profile = get_user_profile(user_id)
        if not profile:
            return JSONResponse(status_code=404, content={"error": "User profile not found."})

        cuisines: list[str] = list(profile.get("preferred_cuisines") or [])
        event_types: list[str] = list(profile.get("liked_event_types") or [])

        update_user_profile(
            user_id,
            {
                "preferred_cuisines": cuisines,
                "liked_event_types": event_types,
            },
        )
        logger.info(
            "Recorded rating '%s' for stop %s (user %s)",
            request.rating,
            request.stop_id,
            user_id[:8],
        )
        return RateResponse(success=True)

    except Exception as exc:
        logger.error("Rate endpoint error: %s", exc)
        return RateResponse(success=False)


# --------------------------------------------------------------------------
# GET /api/profile  and  GET /api/profile/{user_id}
# --------------------------------------------------------------------------

def _profile_response(user_id: str):
    profile = get_user_profile(user_id)
    if not profile:
        return JSONResponse(status_code=404, content={"error": "User profile not found."})

    return UserProfileResponse(
        id=profile.get("id", ""),
        user_id=profile.get("user_id"),
        city=profile.get("city", "Chennai"),
        preferred_cuisines=profile.get("preferred_cuisines", []),
        liked_event_types=profile.get("liked_event_types", []),
        budget_max=profile.get("budget_max", 2000),
        max_distance_km=profile.get("max_distance_km", 15.0),
        home_lat=profile.get("home_lat"),
        home_lng=profile.get("home_lng"),
    )


@router.get("/profile", response_model=UserProfileResponse)
async def get_my_profile(user_id: str = Depends(get_current_user_id)):
    """Return the profile of the authenticated user."""
    return _profile_response(user_id)


@router.get("/profile/{user_id}", response_model=UserProfileResponse)
async def get_profile(user_id: str, current_user_id: str = Depends(get_current_user_id)):
    """Return the profile for ``user_id`` — only allowed for the caller's own id."""
    if user_id.strip().lower() != current_user_id:
        raise AuthError(403, "forbidden")
    return _profile_response(current_user_id)


# --------------------------------------------------------------------------
# POST /api/report
# --------------------------------------------------------------------------

def _bad_request(error: str) -> JSONResponse:
    return JSONResponse(status_code=400, content={"error": error})


@router.post("/report", response_model=ReportResponse)
async def report_content(request: ReportRequest, user_id: str = Depends(get_current_user_id)):
    """Store a user report about AI-generated content (Play AI-content policy)."""
    reason = (request.reason or "").strip()
    message_text = request.message_text
    itinerary_title = request.itinerary_title

    if not reason:
        return _bad_request("reason required")
    if len(reason) > REPORT_REASON_MAX:
        return _bad_request("reason too long")
    if message_text is not None and len(message_text) > REPORT_MESSAGE_MAX:
        return _bad_request("message_text too long")
    if itinerary_title is not None and len(itinerary_title) > REPORT_TITLE_MAX:
        return _bad_request("itinerary_title too long")

    if is_report_rate_limited(user_id):
        logger.warning("Report rate limited user=%s", user_id[:8])
        return JSONResponse(status_code=429, content={"error": "rate_limited"})

    stored = create_ai_report(
        {
            "user_id": user_id,
            "reason": reason,
            "message_text": message_text,
            "itinerary_title": itinerary_title,
        }
    )
    if not stored:
        return JSONResponse(status_code=500, content={"error": "report_failed"})

    return ReportResponse(success=True)


# --------------------------------------------------------------------------
# DELETE /api/account
# --------------------------------------------------------------------------

@router.delete("/account", response_model=DeleteAccountResponse)
async def delete_account(user_id: str = Depends(get_current_user_id)):
    """Delete all of the caller's data and their Supabase auth user.

    ai_reports rows are deleted too (not anonymised): they can contain the
    user's own chat text, so keeping them would retain personal data.
    """
    try:
        # Several blocking Supabase calls — keep them off the event loop.
        await run_in_threadpool(delete_user_account, user_id)
    except Exception as exc:
        logger.error("Account deletion failed for user %s: %s", user_id[:8], exc)
        return JSONResponse(status_code=500, content={"error": "delete_failed"})

    # Block the deleted user's still-unexpired tokens on this instance.
    revoke_user(user_id)
    return DeleteAccountResponse(deleted=True)
