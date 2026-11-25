"""What a model can do for orb, whoever makes it: images and text in, JSON that fits a schema out."""
from __future__ import annotations

from dataclasses import dataclass
from typing import Any, Protocol


@dataclass(frozen=True)
class Text:
    text: str


@dataclass(frozen=True)
class Jpeg:
    data: bytes


class ProviderError(Exception):
    """The model could not answer."""


class BadAnswer(ProviderError):
    """The model answered, but not with JSON."""


class JsonModel(Protocol):
    name: str  # "provider:model", for logs

    async def ask(self, parts: list[Text | Jpeg], schema: dict, *, max_tokens: int, temperature: float) -> Any: ...
