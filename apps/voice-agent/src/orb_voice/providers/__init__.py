"""The vendor adapters of the voice core. `brain_for` maps the session's brain setting to one."""
from __future__ import annotations

CLAUDE_CLI = "claude"  # the person's own Claude login on this Mac (Agent SDK); for development


def brain_for(name: str, system: str, *, client=None):
    if name.startswith("gemini-"):
        from orb_voice.providers.gemini_brain import GeminiBrain
        return GeminiBrain(system, model=name, client=client)
    if name == CLAUDE_CLI:
        from orb_voice.providers.claude_brain import ClaudeBrain
        return ClaudeBrain(system, model="haiku")
    raise ValueError(f"no brain called {name!r}")
