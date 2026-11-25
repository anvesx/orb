"""Which model serves each capability. `auto` takes the first provider whose key is set."""
from __future__ import annotations

import os

from . import anthropic, google
from .base import JsonModel

CAPABILITIES = ("locate", "sketch")
PROVIDER_VAR = {"locate": "ORB_LOCATE_PROVIDER", "sketch": "ORB_SKETCH_PROVIDER"}
MODEL_VAR = {"locate": "ORB_GROUND_MODEL", "sketch": "ORB_SKETCH_MODEL"}
PROVIDERS = {google.PROVIDER: google, anthropic.PROVIDER: anthropic}  # in the order that `auto` tries them
KEYS = tuple(a.KEY for a in PROVIDERS.values())


def pick(capability: str, env=os.environ) -> JsonModel | None:
    """The model for a capability, or None when no key is set for the provider asked for."""
    choice = env.get(PROVIDER_VAR[capability], "").strip().lower() or "auto"
    if choice != "auto" and choice not in PROVIDERS:
        raise ValueError(f"{PROVIDER_VAR[capability]} must be auto or one of {', '.join(PROVIDERS)}, not {choice!r}.")
    for name, adapter in PROVIDERS.items():
        if choice in ("auto", name) and adapter.available(env):
            return adapter.make(env.get(MODEL_VAR[capability], "").strip() or None)
    return None

