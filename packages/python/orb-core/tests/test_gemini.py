"""The rules added to orb's prompt for a Gemini Live call (orb_core.gemini)."""
from orb_core import gemini


def test_gemini_knows_it_is_orb():
    """2026-11-29: asked its name, Gemini said "Mera koi naam nahi hai" (I have no name): the prompt never named orb."""
    assert "Your name is orb" in gemini.VOICE_RULES


def test_gemini_says_a_few_words_before_a_search():
    """A search kept the person in silence for 5 to 12 s (2026-11-29)."""
    assert "Before you search" in gemini.SEARCH_RULES
