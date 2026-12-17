"""Request / Response Pydantic schemas for the FastAPI endpoints."""

from __future__ import annotations

from pydantic import BaseModel, Field


# ---------------------------------------------------------------------------
# POST /api/chat
# ---------------------------------------------------------------------------

class ChatRequest(BaseModel):
    """Request body for the chat endpoint."""
    # Deprecated: accepted for backward compatibility but ignored — the user
    # id always comes from the verified bearer token.
    user_id: str = Field(default="", description="Ignored; user id comes from the auth token")
    message: str = Field(default="", description="User's chat message")
    # The itinerary currently on screen (ItineraryModel.toJson in the app).
    # Lets the user ask for changes ("make it cheaper"); its
    # ``request_context`` carries the original budget / area / mood / date.
    previous_itinerary: dict | None = None
    # True when the user tapped Regenerate: bypass the response cache and
    # build a different plan for the same request (previous venues avoided).
    regenerate: bool = False


class ItineraryStopResponse(BaseModel):
    """A single stop in the itinerary response."""
    time: str = ""
    stop_type: str = ""
    name: str = ""
    address: str = ""
    lat: float = 0.0
    lng: float = 0.0
    cost_estimate: int = 0
    duration_mins: int = 60
    notes: str | None = None
    external_url: str | None = None


class ItineraryResponse(BaseModel):
    """Full itinerary in the chat response."""
    title: str = ""
    date: str = ""
    total_cost_estimate: int = 0
    summary: str = ""
    stops: list[ItineraryStopResponse] = []
    # What the plan was built for — the app echoes it back inside
    # previous_itinerary so follow-ups / Regenerate keep the same request.
    # Keys: city, area, mood, budget (int ₹), time_of_day, date, constraints,
    # center_lat, center_lng.
    request_context: dict | None = None


class ChatResponse(BaseModel):
    """Response body for the chat endpoint — always 200."""
    reply: str
    itinerary: ItineraryResponse | None = None


# ---------------------------------------------------------------------------
# POST /api/rate
# ---------------------------------------------------------------------------

class RateRequest(BaseModel):
    """Request body for the rate endpoint."""
    # Deprecated: accepted for backward compatibility but ignored — the user
    # id always comes from the verified bearer token.
    user_id: str = Field(default="", description="Ignored; user id comes from the auth token")
    stop_id: str = ""
    rating: str = Field(default="", pattern=r"^(liked|skipped)$")


class RateResponse(BaseModel):
    """Response body for the rate endpoint."""
    success: bool


# ---------------------------------------------------------------------------
# GET /api/profile and GET /api/profile/{user_id}
# ---------------------------------------------------------------------------

class UserProfileResponse(BaseModel):
    """Response body for the profile endpoint."""
    id: str = ""
    user_id: str | None = None
    city: str = "Chennai"
    preferred_cuisines: list[str] = []
    liked_event_types: list[str] = []
    budget_max: int = 2000
    max_distance_km: float = 15.0
    home_lat: float | None = None
    home_lng: float | None = None


# ---------------------------------------------------------------------------
# POST /api/report
# ---------------------------------------------------------------------------

REPORT_REASON_MAX = 500
REPORT_MESSAGE_MAX = 4000
REPORT_TITLE_MAX = 300


class ReportRequest(BaseModel):
    """Request body for reporting AI-generated content.

    Length limits are enforced in the route so violations return 400.
    """
    reason: str = ""
    message_text: str | None = None
    itinerary_title: str | None = None


class ReportResponse(BaseModel):
    """Response body for the report endpoint."""
    success: bool


# ---------------------------------------------------------------------------
# DELETE /api/account
# ---------------------------------------------------------------------------

class DeleteAccountResponse(BaseModel):
    """Response body for the account deletion endpoint."""
    deleted: bool
