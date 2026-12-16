"""Supabase access-token authentication for the /api/* routes.

Every protected route depends on ``get_current_user_id``, which reads
``Authorization: Bearer <Supabase access token>`` and returns the verified
user id (the JWT ``sub`` claim). Any ``user_id`` sent by the client in a body
or path is never trusted.

Verification strategy (cheapest first):

1. In-memory TTL cache keyed on SHA-256(token) — a token verified in the last
   ``TOKEN_CACHE_TTL`` seconds is accepted without further work.
2. Local signature check with PyJWT:
   - asymmetric tokens (ES256 / RS256 / EdDSA — the default for newer
     Supabase projects) are verified against the project's JWKS at
     ``<SUPABASE_URL>/auth/v1/.well-known/jwks.json`` (keys are cached);
   - legacy HS256 tokens are verified with ``SUPABASE_JWT_SECRET`` if it is
     configured.
3. Fallback to Supabase Auth (``client.auth.get_user(token)``) when local
   verification is not possible (HS256 without a configured secret, JWKS
   unreachable, unknown key id).

Anonymous (guest) Supabase users carry normal ``authenticated`` JWTs with a
``sub`` and are accepted. Project API keys (anon / service_role JWTs) have no
``sub`` / ``authenticated`` audience and are rejected.

Raw tokens are never logged.
"""

from __future__ import annotations

import hashlib
import threading
import time
import uuid
from functools import lru_cache

import jwt
from fastapi import Header

from app.config import get_settings
from app.db.supabase_client import get_supabase_client
from app.utils.logger import get_logger

try:
    from supabase_auth.errors import AuthRetryableError
except ImportError:  # pragma: no cover - older supabase-py ships it as "gotrue"
    from gotrue.errors import AuthRetryableError  # type: ignore[no-redef]

logger = get_logger(__name__)

# Seconds a successfully verified token is trusted without re-verification.
TOKEN_CACHE_TTL = 60
# Upper bound on cache entries before expired ones are swept.
_TOKEN_CACHE_MAX = 5000
# Seconds a deleted account's still-unexpired tokens stay blocked
# (Supabase access tokens default to a 1 hour lifetime).
REVOKED_USER_TTL = 3600
# Clock-skew tolerance when checking exp / iat.
_LEEWAY_SECONDS = 10

_ASYMMETRIC_ALGS = {"ES256", "RS256", "EdDSA"}
_AUDIENCE = "authenticated"

# NOTE: these caches live in process memory. With multiple instances each
# keeps its own copy, which is harmless for the token cache (it only saves
# work) but means account revocation is only enforced on the instance that
# handled the delete until the token expires.
_token_cache: dict[str, tuple[float, str]] = {}  # sha256(token) → (expires_at, user_id)
_revoked_users: dict[str, float] = {}  # user_id → blocked_until
_lock = threading.Lock()


class AuthError(Exception):
    """Raised by auth helpers; rendered as ``{"error": <error>}`` by main.py."""

    def __init__(self, status_code: int = 401, error: str = "unauthorized") -> None:
        super().__init__(error)
        self.status_code = status_code
        self.error = error


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def _token_key(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


def _extract_bearer(authorization: str | None) -> str:
    """Return the raw token from an ``Authorization: Bearer`` header or raise."""
    if not authorization:
        raise AuthError()
    scheme, _, token = authorization.strip().partition(" ")
    token = token.strip()
    if scheme.lower() != "bearer" or not token:
        raise AuthError()
    return token


def _normalise_user_id(value: object) -> str:
    """Return the canonical (lower-case) UUID string or raise AuthError."""
    try:
        return str(uuid.UUID(str(value)))
    except (ValueError, TypeError):
        raise AuthError() from None


def _cache_get(key: str) -> str | None:
    now = time.time()
    with _lock:
        entry = _token_cache.get(key)
        if entry is None:
            return None
        expires_at, user_id = entry
        if expires_at <= now:
            _token_cache.pop(key, None)
            return None
        return user_id


def _cache_put(key: str, user_id: str, token_exp: float | None) -> None:
    now = time.time()
    expires_at = now + TOKEN_CACHE_TTL
    if token_exp is not None:
        expires_at = min(expires_at, token_exp)
    if expires_at <= now:
        return
    with _lock:
        if len(_token_cache) >= _TOKEN_CACHE_MAX:
            for k in [k for k, (exp, _) in _token_cache.items() if exp <= now]:
                del _token_cache[k]
            if len(_token_cache) >= _TOKEN_CACHE_MAX:
                _token_cache.clear()
        _token_cache[key] = (expires_at, user_id)


def _is_revoked(user_id: str) -> bool:
    now = time.time()
    with _lock:
        until = _revoked_users.get(user_id)
        if until is None:
            return False
        if until <= now:
            del _revoked_users[user_id]
            return False
        return True


def revoke_user(user_id: str) -> None:
    """Block all tokens for ``user_id`` on this instance (used after account deletion)."""
    with _lock:
        _revoked_users[user_id] = time.time() + REVOKED_USER_TTL
        for k in [k for k, (_, uid) in _token_cache.items() if uid == user_id]:
            del _token_cache[k]


def clear_auth_caches() -> None:
    """Reset all in-memory auth state (used by tests)."""
    with _lock:
        _token_cache.clear()
        _revoked_users.clear()


@lru_cache()
def _get_jwks_client(supabase_url: str) -> jwt.PyJWKClient:
    jwks_url = f"{supabase_url.rstrip('/')}/auth/v1/.well-known/jwks.json"
    return jwt.PyJWKClient(jwks_url, cache_keys=True, lifespan=600, timeout=5)


# ---------------------------------------------------------------------------
# Verification
# ---------------------------------------------------------------------------

def _verify_locally(token: str) -> tuple[str, float] | None:
    """Verify ``token`` with PyJWT.

    Returns ``(user_id, exp)`` on success, ``None`` if the token cannot be
    verified locally (caller should fall back to Supabase), and raises
    AuthError if the token is definitely invalid.
    """
    try:
        header = jwt.get_unverified_header(token)
    except jwt.InvalidTokenError:
        raise AuthError() from None

    alg = header.get("alg")
    settings = get_settings()

    if alg == "HS256":
        if not settings.supabase_jwt_secret:
            return None
        key: object = settings.supabase_jwt_secret
    elif alg in _ASYMMETRIC_ALGS:
        try:
            key = _get_jwks_client(settings.supabase_url).get_signing_key_from_jwt(token).key
        except Exception as exc:  # JWKS unreachable / unknown kid / bad key data
            logger.warning("JWKS lookup failed (%s); falling back to Supabase", type(exc).__name__)
            return None
    else:
        # "none" or an algorithm Supabase never issues.
        raise AuthError()

    try:
        claims = jwt.decode(
            token,
            key,
            algorithms=[alg],
            audience=_AUDIENCE,
            leeway=_LEEWAY_SECONDS,
            options={"require": ["exp", "sub"]},
        )
    except jwt.InvalidTokenError as exc:
        logger.info("Rejected token: %s", type(exc).__name__)
        raise AuthError() from None

    return _normalise_user_id(claims.get("sub")), float(claims["exp"])


def _verify_remotely(token: str) -> tuple[str, float | None]:
    """Verify ``token`` by asking Supabase Auth (``GET /auth/v1/user``)."""
    # Cheap structural pre-check so junk never costs a network round trip.
    try:
        claims = jwt.decode(token, options={"verify_signature": False, "verify_aud": False})
    except jwt.InvalidTokenError:
        raise AuthError() from None
    exp = claims.get("exp")
    if not isinstance(exp, (int, float)) or exp + _LEEWAY_SECONDS < time.time():
        raise AuthError()
    if not claims.get("sub"):
        raise AuthError()

    client = get_supabase_client()
    if client is None:
        logger.error("Supabase client unavailable — cannot verify token")
        raise AuthError(503, "auth_unavailable")

    try:
        response = client.auth.get_user(token)
    except AuthRetryableError as exc:
        logger.error("Supabase auth unreachable: %s", type(exc).__name__)
        raise AuthError(503, "auth_unavailable") from None
    except Exception as exc:
        logger.info("Supabase rejected token: %s", type(exc).__name__)
        raise AuthError() from None

    user = getattr(response, "user", None)
    if user is None or not getattr(user, "id", None):
        raise AuthError()
    return _normalise_user_id(user.id), float(exp)


def verify_token(token: str) -> str:
    """Return the verified Supabase user id for ``token`` or raise AuthError."""
    key = _token_key(token)
    user_id = _cache_get(key)

    if user_id is None:
        local = _verify_locally(token)
        if local is not None:
            user_id, exp = local
        else:
            user_id, exp = _verify_remotely(token)
        _cache_put(key, user_id, exp)

    if _is_revoked(user_id):
        raise AuthError()
    return user_id


# ---------------------------------------------------------------------------
# FastAPI dependency
# ---------------------------------------------------------------------------

def get_current_user_id(authorization: str | None = Header(default=None)) -> str:
    """FastAPI dependency: verified user id from the bearer token.

    Declared sync so FastAPI runs it in the threadpool — JWKS fetches and the
    Supabase fallback are blocking I/O.
    """
    return verify_token(_extract_bearer(authorization))
