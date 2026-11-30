"""What goes wrong in a voice call and what orb says about it (contracts/failures.json, docs/design/failures.md).

The worker classifies an error into a failure code and sends it to the app on the bench topic with the words to show
and say; the app speaks it and shows it with what the person can do next. A fatal failure ends the call honestly (the
room is deleted), so the app never stays in a call that cannot hear.
"""
from __future__ import annotations

import re

F = lambda severity, title, say, *actions: {"severity": severity, "title": title, "say": say,  # noqa: E731
                                            "actions": list(actions)}

FAILURES = {
    "service_down": F("fatal", "orb's service is off",
                      "I can't reach orb's service on this Mac. Start orb again, then call me.", "try_again"),
    "worker_down": F("fatal", "Voice is offline",
                     "My voice isn't running right now. Restart orb, then try again.", "try_again"),
    "no_agent": F("fatal", "Couldn't join the call", "I couldn't join the call. Let's try again.", "try_again"),
    "agent_left": F("fatal", "orb left the call", "My voice disconnected, so I've ended the call.", "try_again"),
    "key_missing": F("fatal", "No Gemini key",
                     "There's no Gemini key on this Mac. You can add it in settings.", "open_settings"),
    "key_rejected": F("fatal", "Gemini key not working",
                      "Your Gemini key isn't working. You can fix it in settings.", "open_settings"),
    "model_refused": F("fatal", "Voice model not available",
                       "Gemini didn't accept this voice model. Pick another one in settings.", "open_settings"),
    "quota": F("fatal", "Gemini limit reached",
               "Gemini's limit is used up for now. Try again in a few minutes.", "try_again"),
    "model_lost": F("fatal", "Lost connection to Gemini",
                    "I lost my connection to Gemini, so I've ended the call.", "try_again", "use_core"),
    "network_lost": F("fatal", "No internet",
                      "I can't reach the internet. Check your connection, then try again.", "try_again"),
    "context_full": F("fatal", "Conversation too long",
                      "This conversation got too long for me. A new call will fix it.", "try_again"),
    "brain_failed": F("fatal", "orb's brain isn't answering",
                      "My brain isn't answering, so I've ended the call. Try again, or pick another brain.",
                      "try_again", "open_settings"),
    "ears_failed": F("fatal", "Can't hear you", "I can't hear you right now, so I've ended the call.", "try_again"),
    "mouth_failed": F("fatal", "Can't speak", "I can't speak right now, so I've ended the call.", "try_again"),
    "voice_failed": F("fatal", "Something went wrong",
                      "Something went wrong in my voice, so I've ended the call.", "try_again"),
    "no_reply": F("degraded", "No answer came back", "I didn't get an answer back. Could you say that again?"),
    "words_lost": F("degraded", "Please say that again", "Sorry, I lost what you said. Could you say it again?"),
}
STATUSES = {"model_reconnecting": "Reconnecting…", "model_recovered": "Back"}

_BY_PART = {"stt_error": "ears_failed", "tts_error": "mouth_failed", "llm_error": "brain_failed",
            "realtime_model_error": "model_lost"}


def _text(error: object) -> str:
    """The error and its causes, lower case: a LiveKit error wraps the plugin's exception, which wraps Google's. The
    wrapper itself is left out: its text holds a timestamp, whose digits read as close codes ("1007")."""
    parts, seen = [], set()
    e = getattr(error, "error", None) if getattr(error, "type", None) in _BY_PART else error
    while e is not None and id(e) not in seen:
        seen.add(id(e))
        parts.append(f"{type(e).__name__} {e}")
        e = getattr(e, "error", None) or getattr(e, "__cause__", None) or getattr(e, "__context__", None)
    return " ".join(parts).lower()


def classify(error: object) -> str:
    """The failure code of an error: what the person can act on first (a key, a quota, the internet), then the part of
    orb that failed. The Gemini rules (key, quota, close codes, model) are for Gemini's parts only: the brain may be the
    agent service or Claude, whose 404 or 429 is the brain failing, not a Gemini setting."""
    text, part = _text(error), getattr(error, "type", None)
    gemini = part != "llm_error"  # Gemini Live, its ears and mouth, or a plain exception from making the session
    if "api key is required" in text:
        return "key_missing"
    if any(s in text for s in ("connecterror", "gaierror", "connection refused", "network", "name or service not known",
                               "nodename nor servname", "cannot connect to host")):
        return "network_lost"
    if gemini:
        if any(s in text for s in ("api key not valid", "api_key_invalid", "permission_denied", "unauthenticated",
                                   " 401", " 403", "invalid api key")):
            return "key_rejected"
        if any(s in text for s in ("resource_exhausted", "quota", " 429", "rate limit")):
            return "quota"
        if re.search(r"\b1007\b", text) or "context exhausted" in text:
            return "context_full"
        if "already connected" in text:
            return "model_lost"
        if any(s in text for s in ("not found", "not supported", "policy violation")) or re.search(r"\b1008\b", text):
            return "model_refused"
    return _BY_PART.get(part, "voice_failed")


def send(bench, code: str, detail: str = "") -> None:
    bench.send("failure", code=code, **FAILURES[code], detail=detail[:300])


def status(bench, code: str) -> None:
    bench.send("status", code=code, title=STATUSES[code])
