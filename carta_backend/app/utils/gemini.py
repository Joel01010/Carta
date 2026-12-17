"""Gemini LLM helpers — model fallback chain, retry logic and JSON parsing.

Structured calls ask Gemini for JSON (``response_mime_type=application/json``)
and validate the text ourselves instead of relying on tool-calling, which can
silently return ``None``. The parser tolerates code fences, leading prose and
trailing text. Invalid output on one model falls through to the next model.

``_call_model`` is the single network seam: tests monkeypatch it.
"""

from __future__ import annotations

import asyncio
import json
import re
from typing import Any

from langchain_google_genai import ChatGoogleGenerativeAI
from pydantic import BaseModel, ValidationError

from app.config import get_settings
from app.utils.logger import get_logger

logger = get_logger(__name__)

# Retry configuration
MAX_RETRIES = 3
BASE_BACKOFF_SECONDS = 1.0
# Per-call timeout. The Flutter client gives the whole pipeline 60s.
REQUEST_TIMEOUT_SECONDS = 25.0


class LLMOutputError(ValueError):
    """The model answered, but not with usable JSON for the requested schema."""


def get_model_chain() -> list[str]:
    """Return the ordered model fallback chain (duplicates / blanks removed)."""
    settings = get_settings()
    chain: list[str] = []
    for name in (
        settings.gemini_primary_model,
        settings.gemini_fallback_model,
        settings.gemini_last_resort_model,
    ):
        if name and name not in chain:
            chain.append(name)
    return chain


def create_llm(model: str, temperature: float = 0.0, json_mode: bool = False) -> ChatGoogleGenerativeAI:
    """Create a Gemini LLM instance with the given model name.

    ``max_retries=0``: retries/backoff are handled in ``invoke_with_fallback``
    (the client's own default of 6 retries would stall a 429 for ~a minute
    before we ever reach the fallback model).
    """
    settings = get_settings()
    kwargs: dict[str, Any] = {
        "model": model,
        "google_api_key": settings.google_api_key,
        "temperature": temperature,
        "max_retries": 0,
        "timeout": REQUEST_TIMEOUT_SECONDS,
    }
    if json_mode:
        kwargs["response_mime_type"] = "application/json"
    return ChatGoogleGenerativeAI(**kwargs)


def message_text(result: Any) -> str:
    """Return the plain text of an LLM result (str, AIMessage, content blocks)."""
    if result is None:
        return ""
    if isinstance(result, str):
        return result
    content = getattr(result, "content", result)
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for block in content:
            if isinstance(block, str):
                parts.append(block)
            elif isinstance(block, dict) and block.get("type", "text") == "text":
                parts.append(str(block.get("text", "")))
        return "".join(parts)
    return str(content)


async def _call_model(
    model_name: str,
    messages: list[dict[str, str]],
    temperature: float,
    json_mode: bool,
) -> str:
    """Make one Gemini call and return its text. Network seam for tests."""
    llm = create_llm(model_name, temperature, json_mode=json_mode)
    result = await llm.ainvoke(messages)
    return message_text(result)


_FENCE_RE = re.compile(r"```(?:json|JSON)?\s*(.*?)```", re.DOTALL)


def extract_json(text: str) -> Any:
    """Parse the first JSON object/array in ``text``.

    Handles ```json fences, prose before/after the JSON, and trailing commas.
    Raises LLMOutputError if nothing parseable is found.
    """
    if not text or not text.strip():
        raise LLMOutputError("empty model output")

    candidates: list[str] = [text.strip()]
    candidates += [m.strip() for m in _FENCE_RE.findall(text)]

    decoder = json.JSONDecoder()
    for cand in candidates:
        try:
            return json.loads(cand)
        except json.JSONDecodeError:
            pass
        # Scan for the first decodable object/array (ignores trailing text).
        for idx, ch in enumerate(cand):
            if ch not in "{[":
                continue
            try:
                obj, _ = decoder.raw_decode(cand[idx:])
                return obj
            except json.JSONDecodeError:
                # Retry once without trailing commas.
                fixed = re.sub(r",\s*([}\]])", r"\1", cand[idx:])
                try:
                    obj, _ = decoder.raw_decode(fixed)
                    return obj
                except json.JSONDecodeError:
                    continue
    raise LLMOutputError(f"no JSON found in model output: {text[:120]!r}")


def parse_structured(text: str, schema: type[BaseModel]) -> BaseModel:
    """Parse model text into ``schema``; raises LLMOutputError if unusable."""
    data = extract_json(text)
    if isinstance(data, list) and len(data) == 1 and isinstance(data[0], dict):
        data = data[0]
    if not isinstance(data, dict):
        raise LLMOutputError(f"expected a JSON object, got {type(data).__name__}")
    try:
        return schema.model_validate(data)
    except ValidationError as exc:
        raise LLMOutputError(f"JSON did not match {schema.__name__}: {exc}") from exc


def _with_schema_instruction(messages: list[dict[str, str]], schema: type[BaseModel]) -> list[dict[str, str]]:
    """Append a 'reply with JSON matching this schema' instruction."""
    instruction = (
        "\n\nRespond with ONLY a single JSON object (no markdown, no commentary) "
        "that conforms to this JSON Schema:\n"
        + json.dumps(schema.model_json_schema(), separators=(",", ":"))
    )
    out = [dict(m) for m in messages]
    for m in out:
        if m.get("role") == "system":
            m["content"] = m["content"] + instruction
            return out
    return [{"role": "system", "content": instruction.strip()}] + out


def _is_rate_limit(exc: Exception) -> bool:
    s = str(exc).lower()
    return "429" in s or "resource_exhausted" in s or "quota" in s or "rate limit" in s


async def invoke_with_fallback(
    messages: list[dict[str, str]],
    temperature: float = 0.0,
    structured_output: Any = None,
) -> Any:
    """Invoke Gemini with model fallback chain and exponential backoff on 429s.

    Tries each model in the chain. For each model, retries up to MAX_RETRIES
    times with exponential backoff on rate limit (429) errors. Any other error
    — including unparseable/invalid JSON for a structured call — moves on to
    the next model.

    Args:
        messages: Chat messages to send.
        temperature: LLM temperature.
        structured_output: Optional Pydantic model; the result is validated
            into an instance of it.

    Returns:
        A ``structured_output`` instance, or the reply text (str).

    Raises:
        Exception: If all models and retries are exhausted.
    """
    models = get_model_chain()
    last_error: Exception | None = None
    if structured_output is not None:
        messages = _with_schema_instruction(messages, structured_output)

    for model_name in models:
        for attempt in range(MAX_RETRIES):
            try:
                text = await _call_model(
                    model_name, messages, temperature, structured_output is not None
                )
                result: Any
                if structured_output is not None:
                    result = parse_structured(text, structured_output)
                else:
                    if not text.strip():
                        raise LLMOutputError("empty model output")
                    result = text
                if attempt > 0 or model_name != models[0]:
                    logger.info(
                        "LLM call succeeded on model=%s attempt=%d", model_name, attempt + 1
                    )
                return result

            except Exception as exc:
                last_error = exc
                if _is_rate_limit(exc) and attempt < MAX_RETRIES - 1:
                    backoff = BASE_BACKOFF_SECONDS * (2 ** attempt)
                    logger.warning(
                        "Rate limited on %s (attempt %d/%d), backing off %.1fs",
                        model_name, attempt + 1, MAX_RETRIES, backoff,
                    )
                    await asyncio.sleep(backoff)
                    continue
                logger.warning(
                    "LLM error on %s (attempt %d/%d), trying next model: %s",
                    model_name, attempt + 1, MAX_RETRIES, str(exc)[:200],
                )
                break  # 404 / bad output / other error / retries used up → next model

    raise last_error or RuntimeError("All Gemini models exhausted.")
