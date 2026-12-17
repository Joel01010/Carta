"""Simple in-memory response cache with TTL for the Carta backend.

The key covers the user, the message AND the plan the message refers to
(``context``, e.g. the previous itinerary), so "make it cheaper" about two
different plans never returns the other plan's answer. Callers must skip the
cache for Regenerate (same text, wants a different plan) and must only store
successful responses — caching an error would replay it on every retry.
"""

from __future__ import annotations

import hashlib
import json
import time
from typing import Any

from app.utils.logger import get_logger

logger = get_logger(__name__)

# Cache TTL in seconds (5 minutes)
CACHE_TTL = 300
MAX_ENTRIES = 500

# In-memory cache: key → (timestamp, value)
_cache: dict[str, tuple[float, Any]] = {}


def _context_fingerprint(context: Any) -> str:
    if context is None:
        return ""
    try:
        return json.dumps(context, sort_keys=True, default=str, ensure_ascii=False)
    except (TypeError, ValueError):
        return str(context)


def _make_key(user_id: str, message: str, context: Any = None) -> str:
    """Create a cache key from user_id, message and optional context."""
    raw = f"{user_id}:{message.strip().lower()}:{_context_fingerprint(context)}"
    return hashlib.sha256(raw.encode()).hexdigest()


def get_cached_response(user_id: str, message: str, context: Any = None) -> Any | None:
    """Return cached response if available and not expired, else None."""
    key = _make_key(user_id, message, context)
    entry = _cache.get(key)
    if entry is None:
        return None

    ts, value = entry
    if time.time() - ts > CACHE_TTL:
        del _cache[key]
        return None

    logger.info("Cache HIT for user=%s", user_id[:8])
    return value


def set_cached_response(user_id: str, message: str, value: Any, context: Any = None) -> None:
    """Store a response in the cache."""
    key = _make_key(user_id, message, context)
    _cache[key] = (time.time(), value)

    # Keep the cache bounded: drop expired entries, then the oldest.
    if len(_cache) > MAX_ENTRIES:
        now = time.time()
        for k in [k for k, (ts, _) in _cache.items() if now - ts > CACHE_TTL]:
            del _cache[k]
        if len(_cache) > MAX_ENTRIES:
            for k, _ in sorted(_cache.items(), key=lambda kv: kv[1][0])[: len(_cache) - MAX_ENTRIES]:
                del _cache[k]
