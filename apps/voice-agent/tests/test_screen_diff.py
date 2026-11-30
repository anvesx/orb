"""Whether the screen changed between two frames (orb_voice/screen_diff.py): an unchanged screen is not sent to the
model again, and a few new words on it always count as a change."""
import numpy as np

from orb_voice import screen_diff


def screen(h=576, w=1024, grey=20):
    return np.full((h, w, 4), grey, dtype=np.uint8)


def test_the_first_frame_and_a_new_page_are_changes_the_same_screen_is_not():
    a = screen()
    first = screen_diff.blocks(a)
    assert screen_diff.changed(None, first)
    assert not screen_diff.changed(first, screen_diff.blocks(a.copy()))
    assert screen_diff.changed(first, screen_diff.blocks(screen(grey=240)))


def test_one_new_line_of_text_is_a_change():
    """The old check compared 32 x 18 single pixels; a new terminal line mostly fell between them (2026-11-30)."""
    before = screen()
    after = before.copy()
    after[500:510, 40:200, :3] = 230  # one short line of light text near the bottom
    assert screen_diff.changed(screen_diff.blocks(before), screen_diff.blocks(after))


def test_codec_noise_is_not_a_change():
    rng = np.random.default_rng(1)
    before = screen()
    noisy = (before.astype(int) + rng.integers(-2, 3, before.shape)).clip(0, 255).astype(np.uint8)
    assert not screen_diff.changed(screen_diff.blocks(before), screen_diff.blocks(noisy))


def test_any_frame_size_works_and_its_last_rows_count():
    odd = screen(h=957, w=1471)
    assert screen_diff.blocks(odd).shape == screen_diff.GRID
    after = odd.copy()
    after[950:957, 10:300, :3] = 230  # the very bottom line
    assert screen_diff.changed(screen_diff.blocks(odd), screen_diff.blocks(after))
