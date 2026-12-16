"""Simple in-memory sliding-window rate limiters.

- Per verified user: 10 chat requests / minute (keyed on the token's user id,
  never on a client-supplied id).
- Per client IP: 30 chat requests / minute.
- Per verified user: 10 AI-content reports / minute.

NOTE: counters live in process memory. That is fine for a single Railway
instance, but with multiple instances / workers each process keeps its own
counters — move this to a shared store (e.g. Redis) to enforce global limits.
"""

from __future__ import annotations

import threading
import time
from collections import deque

from starlette.requests import Request

# Configuration
MAX_REQUESTS_PER_MINUTE = 10  # per user, /api/chat
MAX_REQUESTS_PER_IP_PER_MINUTE = 30  # per client IP, /api/chat
MAX_REPORTS_PER_MINUTE = 10  # per user, /api/report
WINDOW_SECONDS = 60

# Sweep keys with no recent hits once the table grows past this size.
_MAX_KEYS_BEFORE_SWEEP = 10_000


class SlidingWindowLimiter:
    """Allow at most ``max_requests`` hits per key in any ``window_seconds`` window."""

    def __init__(self, max_requests: int, window_seconds: int = WINDOW_SECONDS) -> None:
        self.max_requests = max_requests
        self.window_seconds = window_seconds
        self._hits: dict[str, deque[float]] = {}
        self._lock = threading.Lock()

    def hit(self, key: str) -> bool:
        """Record a request for ``key``. Return True if it is over the limit
        (rejected requests are not counted)."""
        now = time.time()
        cutoff = now - self.window_seconds
        with self._lock:
            hits = self._hits.get(key)
            if hits is None:
                if len(self._hits) >= _MAX_KEYS_BEFORE_SWEEP:
                    self._sweep(cutoff)
                hits = self._hits[key] = deque()
            while hits and hits[0] <= cutoff:
                hits.popleft()
            if len(hits) >= self.max_requests:
                return True
            hits.append(now)
            return False

    def _sweep(self, cutoff: float) -> None:
        for k in [k for k, h in self._hits.items() if not h or h[-1] <= cutoff]:
            del self._hits[k]

    def reset(self) -> None:
        with self._lock:
            self._hits.clear()


_user_limiter = SlidingWindowLimiter(MAX_REQUESTS_PER_MINUTE)
_ip_limiter = SlidingWindowLimiter(MAX_REQUESTS_PER_IP_PER_MINUTE)
_report_limiter = SlidingWindowLimiter(MAX_REPORTS_PER_MINUTE)


def is_rate_limited(user_id: str) -> bool:
    """Return True if the (verified) user has exceeded the chat rate limit."""
    return _user_limiter.hit(user_id)


def is_ip_rate_limited(ip: str) -> bool:
    """Return True if the client IP has exceeded the chat rate limit."""
    return _ip_limiter.hit(ip)


def is_report_rate_limited(user_id: str) -> bool:
    """Return True if the user has exceeded the report rate limit."""
    return _report_limiter.hit(user_id)


def reset_rate_limits() -> None:
    """Clear all counters (used by tests)."""
    for limiter in (_user_limiter, _ip_limiter, _report_limiter):
        limiter.reset()


def get_client_ip(request: Request) -> str:
    """Best-effort client IP.

    Railway terminates TLS at its edge proxy, which APPENDS the address it saw
    to ``X-Forwarded-For``. Earlier entries are whatever the client sent and
    can be forged to dodge the limit, so use the LAST entry (the one added by
    the trusted proxy). This assumes exactly one proxy in front of the app.
    """
    forwarded = request.headers.get("x-forwarded-for")
    if forwarded:
        last = forwarded.split(",")[-1].strip()
        if last:
            return last
    real_ip = request.headers.get("x-real-ip", "").strip()
    if real_ip:
        return real_ip
    return request.client.host if request.client else "unknown"
