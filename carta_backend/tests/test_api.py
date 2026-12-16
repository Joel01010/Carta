"""Tests for the FastAPI endpoints.

All Supabase / Gemini access is mocked — these tests run offline.
"""

from __future__ import annotations

import time
from types import SimpleNamespace
from unittest.mock import MagicMock

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi.testclient import TestClient

import app.api.auth as auth
import app.api.routes as routes
import app.db.queries as queries
from app.api.auth import clear_auth_caches, get_current_user_id
from app.main import app
from app.utils import cache as response_cache
from app.utils.rate_limiter import (
    MAX_REQUESTS_PER_MINUTE,
    SlidingWindowLimiter,
    get_client_ip,
    reset_rate_limits,
)

client = TestClient(app)

USER_ID = "11111111-1111-4111-8111-111111111111"
OTHER_ID = "22222222-2222-4222-8222-222222222222"
JWT_SECRET = "test-jwt-secret-that-is-long-enough-for-hs256"

PROFILE = {
    "id": "p-1",
    "user_id": USER_ID,
    "city": "Chennai",
    "preferred_cuisines": ["biryani"],
    "liked_event_types": [],
    "budget_max": 1500,
    "max_distance_km": 10.0,
    "home_lat": None,
    "home_lng": None,
}


@pytest.fixture(autouse=True)
def _reset_state():
    clear_auth_caches()
    reset_rate_limits()
    response_cache._cache.clear()
    app.dependency_overrides.clear()
    yield
    app.dependency_overrides.clear()


@pytest.fixture
def authed():
    """Bypass token verification: every request is USER_ID."""
    app.dependency_overrides[get_current_user_id] = lambda: USER_ID
    return USER_ID


@pytest.fixture
def jwt_secret(monkeypatch):
    """Enable local HS256 verification with a known secret."""
    monkeypatch.setattr(
        auth,
        "get_settings",
        lambda: SimpleNamespace(supabase_jwt_secret=JWT_SECRET, supabase_url="https://x.supabase.co"),
    )


def _hs256_token(sub: str | None = USER_ID, exp_offset: int = 3600, **extra) -> str:
    claims = {"aud": "authenticated", "role": "authenticated", "exp": int(time.time()) + exp_offset, **extra}
    if sub is not None:
        claims["sub"] = sub
    return jwt.encode(claims, JWT_SECRET, algorithm="HS256")


def _bearer(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


# ---------------------------------------------------------------------------
# Public
# ---------------------------------------------------------------------------

def test_health_endpoint():
    """Health check is public and returns 200 with status and version."""
    response = client.get("/health")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] in ("ok", "degraded")
    assert data["version"] == "1.0.0"
    assert "checks" in data


# ---------------------------------------------------------------------------
# Authentication
# ---------------------------------------------------------------------------

@pytest.mark.parametrize(
    "method,path,body",
    [
        ("post", "/api/chat", {"message": "hi"}),
        ("post", "/api/rate", {"stop_id": "s", "rating": "liked"}),
        ("get", "/api/profile", None),
        ("get", f"/api/profile/{USER_ID}", None),
        ("post", "/api/report", {"reason": "bad"}),
        ("delete", "/api/account", None),
    ],
)
def test_routes_require_token(method, path, body):
    """Every /api/* route returns 401 {"error": "unauthorized"} without a token."""
    kwargs = {"json": body} if body is not None else {}
    response = getattr(client, method)(path, **kwargs)
    assert response.status_code == 401
    assert response.json() == {"error": "unauthorized"}


@pytest.mark.parametrize(
    "header",
    ["Bearer not-a-jwt", "Bearer ", "Basic abc", "bearer a.b.c", "Token xyz"],
)
def test_bad_token_returns_401(header):
    response = client.get("/api/profile", headers={"Authorization": header})
    assert response.status_code == 401
    assert response.json() == {"error": "unauthorized"}


def test_expired_token_returns_401(jwt_secret):
    response = client.get("/api/profile", headers=_bearer(_hs256_token(exp_offset=-3600)))
    assert response.status_code == 401


def test_wrong_signature_returns_401(jwt_secret):
    token = jwt.encode(
        {"sub": USER_ID, "aud": "authenticated", "exp": int(time.time()) + 3600},
        "some-other-secret-that-is-long-enough!!",
        algorithm="HS256",
    )
    assert client.get("/api/profile", headers=_bearer(token)).status_code == 401


def test_project_api_key_is_rejected(jwt_secret):
    """The anon/service_role API keys (no sub, no 'authenticated' aud) are not user tokens."""
    token = jwt.encode(
        {"iss": "supabase", "role": "service_role", "exp": int(time.time()) + 3600},
        JWT_SECRET,
        algorithm="HS256",
    )
    assert client.get("/api/profile", headers=_bearer(token)).status_code == 401


def test_valid_hs256_token_uses_sub(jwt_secret, monkeypatch):
    """A valid token (incl. anonymous guest users) authenticates as its sub."""
    seen = []
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: seen.append(uid) or PROFILE)
    token = _hs256_token(is_anonymous=True)
    response = client.get("/api/profile", headers=_bearer(token))
    assert response.status_code == 200
    assert response.json()["user_id"] == USER_ID
    assert seen == [USER_ID]


def test_asymmetric_token_verified_via_jwks(monkeypatch):
    """ES256 tokens (newer Supabase projects) are verified against the JWKS key."""
    private_key = ec.generate_private_key(ec.SECP256R1())
    token = jwt.encode(
        {"sub": USER_ID, "aud": "authenticated", "exp": int(time.time()) + 3600},
        private_key,
        algorithm="ES256",
        headers={"kid": "k1"},
    )
    jwks_client = MagicMock()
    jwks_client.get_signing_key_from_jwt.return_value = SimpleNamespace(key=private_key.public_key())
    monkeypatch.setattr(auth, "_get_jwks_client", lambda url: jwks_client)
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: PROFILE)

    assert client.get("/api/profile", headers=_bearer(token)).status_code == 200

    # Tampered token fails signature verification.
    assert client.get("/api/profile", headers=_bearer(token[:-4] + "AAAA")).status_code == 401


def test_falls_back_to_supabase_get_user_and_caches(monkeypatch):
    """HS256 token without a configured secret → verified by Supabase, then cached."""
    sb = MagicMock()
    sb.auth.get_user.return_value = SimpleNamespace(user=SimpleNamespace(id=USER_ID))
    monkeypatch.setattr(auth, "get_supabase_client", lambda: sb)
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: PROFILE)
    token = _hs256_token()

    for _ in range(3):
        assert client.get("/api/profile", headers=_bearer(token)).status_code == 200
    assert sb.auth.get_user.call_count == 1  # TTL cache hit afterwards


def test_supabase_rejects_token_returns_401(monkeypatch):
    sb = MagicMock()
    sb.auth.get_user.side_effect = Exception("invalid JWT")
    monkeypatch.setattr(auth, "get_supabase_client", lambda: sb)
    assert client.get("/api/profile", headers=_bearer(_hs256_token())).status_code == 401


# ---------------------------------------------------------------------------
# POST /api/chat
# ---------------------------------------------------------------------------

def test_chat_missing_message_returns_400(authed):
    response = client.post("/api/chat", json={"message": "", "previous_itinerary": None})
    assert response.status_code == 400
    assert response.json()["error"] == "message required"


def test_chat_uses_token_user_id_not_body(authed, monkeypatch):
    """A user_id in the body is ignored; the graph runs as the token's user."""
    captured = {}

    async def fake_ainvoke(state):
        captured.update(state)
        return {"reply_text": "Here's a plan", "itinerary": None}

    monkeypatch.setattr(routes.carta_graph, "ainvoke", fake_ainvoke)
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: captured.setdefault("profile_uid", uid) and None)

    response = client.post(
        "/api/chat",
        json={"user_id": OTHER_ID, "message": "Plan Saturday evening", "previous_itinerary": None},
    )
    assert response.status_code == 200
    assert response.json() == {"reply": "Here's a plan", "itinerary": None}
    assert captured["user_id"] == USER_ID
    assert captured["profile_uid"] == USER_ID


def test_chat_never_returns_500(authed, monkeypatch):
    """Graph failures still produce 200 with an error reply."""
    async def boom(state):
        raise RuntimeError("graph exploded")

    monkeypatch.setattr(routes.carta_graph, "ainvoke", boom)
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: None)
    response = client.post("/api/chat", json={"message": "Plan Saturday evening in Chennai"})
    assert response.status_code == 200
    assert "reply" in response.json()


def test_chat_per_user_rate_limit(authed, monkeypatch):
    async def fake_ainvoke(state):
        return {"reply_text": "ok", "itinerary": None}

    monkeypatch.setattr(routes.carta_graph, "ainvoke", fake_ainvoke)
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: PROFILE)

    for i in range(MAX_REQUESTS_PER_MINUTE):
        assert client.post("/api/chat", json={"message": f"msg {i}"}).json()["reply"] == "ok"
    limited = client.post("/api/chat", json={"message": "one more"})
    assert limited.status_code == 200
    assert "too quickly" in limited.json()["reply"]


def test_get_client_ip_uses_proxy_appended_hop():
    # A client can forge earlier entries; the proxy appends the real address last.
    req = SimpleNamespace(headers={"x-forwarded-for": "1.2.3.4, 203.0.113.7"}, client=SimpleNamespace(host="10.0.0.2"))
    assert get_client_ip(req) == "203.0.113.7"
    req = SimpleNamespace(headers={"x-forwarded-for": "203.0.113.7"}, client=SimpleNamespace(host="10.0.0.2"))
    assert get_client_ip(req) == "203.0.113.7"
    req = SimpleNamespace(headers={}, client=SimpleNamespace(host="10.0.0.2"))
    assert get_client_ip(req) == "10.0.0.2"


def test_sliding_window_limiter():
    limiter = SlidingWindowLimiter(max_requests=3, window_seconds=60)
    assert [limiter.hit("ip") for _ in range(4)] == [False, False, False, True]
    assert limiter.hit("other-ip") is False


# ---------------------------------------------------------------------------
# POST /api/rate
# ---------------------------------------------------------------------------

def test_rate_uses_token_user_id(authed, monkeypatch):
    updated = []
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: PROFILE if uid == USER_ID else None)
    monkeypatch.setattr(routes, "update_user_profile", lambda uid, upd: updated.append(uid))
    response = client.post("/api/rate", json={"user_id": OTHER_ID, "stop_id": "s1", "rating": "liked"})
    assert response.status_code == 200
    assert response.json() == {"success": True}
    assert updated == [USER_ID]


# ---------------------------------------------------------------------------
# GET /api/profile
# ---------------------------------------------------------------------------

def test_profile_not_found(authed, monkeypatch):
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: None)
    assert client.get("/api/profile").status_code == 404
    assert client.get(f"/api/profile/{USER_ID}").status_code == 404


def test_profile_path_mismatch_returns_403(authed, monkeypatch):
    lookup = MagicMock(return_value=PROFILE)
    monkeypatch.setattr(routes, "get_user_profile", lookup)
    response = client.get(f"/api/profile/{OTHER_ID}")
    assert response.status_code == 403
    assert response.json() == {"error": "forbidden"}
    lookup.assert_not_called()


def test_profile_path_own_id_ok(authed, monkeypatch):
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: PROFILE)
    response = client.get(f"/api/profile/{USER_ID.upper()}")
    assert response.status_code == 200
    assert response.json()["user_id"] == USER_ID


# ---------------------------------------------------------------------------
# POST /api/report
# ---------------------------------------------------------------------------

@pytest.mark.parametrize(
    "body,error",
    [
        ({}, "reason required"),
        ({"reason": "   "}, "reason required"),
        ({"reason": "x" * 501}, "reason too long"),
        ({"reason": "bad", "message_text": "m" * 4001}, "message_text too long"),
        ({"reason": "bad", "itinerary_title": "t" * 301}, "itinerary_title too long"),
    ],
)
def test_report_validation_returns_400(authed, monkeypatch, body, error):
    store = MagicMock(return_value=True)
    monkeypatch.setattr(routes, "create_ai_report", store)
    response = client.post("/api/report", json=body)
    assert response.status_code == 400
    assert response.json() == {"error": error}
    store.assert_not_called()


def test_report_success_stores_token_user(authed, monkeypatch):
    store = MagicMock(return_value=True)
    monkeypatch.setattr(routes, "create_ai_report", store)
    response = client.post(
        "/api/report",
        json={"user_id": OTHER_ID, "reason": "Offensive", "message_text": "reply text", "itinerary_title": None},
    )
    assert response.status_code == 200
    assert response.json() == {"success": True}
    store.assert_called_once_with(
        {"user_id": USER_ID, "reason": "Offensive", "message_text": "reply text", "itinerary_title": None}
    )


def test_report_storage_failure(authed, monkeypatch):
    monkeypatch.setattr(routes, "create_ai_report", lambda payload: False)
    response = client.post("/api/report", json={"reason": "bad"})
    assert response.status_code == 500
    assert response.json() == {"error": "report_failed"}


# ---------------------------------------------------------------------------
# DELETE /api/account
# ---------------------------------------------------------------------------

def _mock_supabase(itinerary_ids=("it-1", "it-2")):
    sb = MagicMock()
    tables: list[str] = []
    table = MagicMock()
    table.select.return_value.eq.return_value.execute.return_value.data = [{"id": i} for i in itinerary_ids]
    sb.table.side_effect = lambda name: tables.append(name) or table
    return sb, tables, table


def test_delete_account_deletes_data_then_auth_user(authed, monkeypatch):
    sb, tables, table = _mock_supabase()
    monkeypatch.setattr(queries, "get_supabase_client", lambda: sb)

    response = client.delete("/api/account")
    assert response.status_code == 200
    assert response.json() == {"deleted": True}

    sb.auth.admin.delete_user.assert_called_once_with(USER_ID)
    assert tables == [
        "itineraries",  # select ids
        "booking_status",
        "cached_places",
        "itinerary_stops",
        "itineraries",
        "ai_reports",
        "user_profiles",
    ]
    table.delete.return_value.in_.assert_any_call("itinerary_id", ["it-1", "it-2"])
    table.delete.return_value.eq.assert_any_call("user_id", USER_ID)


def test_delete_account_failure_returns_500(authed, monkeypatch):
    sb, _, _ = _mock_supabase()
    sb.auth.admin.delete_user.side_effect = Exception("admin api down")
    monkeypatch.setattr(queries, "get_supabase_client", lambda: sb)
    response = client.delete("/api/account")
    assert response.status_code == 500
    assert response.json() == {"error": "delete_failed"}


def test_deleted_users_token_is_revoked(jwt_secret, monkeypatch):
    sb, _, _ = _mock_supabase(itinerary_ids=())
    monkeypatch.setattr(queries, "get_supabase_client", lambda: sb)
    monkeypatch.setattr(routes, "get_user_profile", lambda uid: PROFILE)
    headers = _bearer(_hs256_token())

    assert client.get("/api/profile", headers=headers).status_code == 200
    assert client.delete("/api/account", headers=headers).status_code == 200
    assert client.get("/api/profile", headers=headers).status_code == 401
