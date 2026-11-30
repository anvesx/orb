"""Whether the person's screen changed between two frames, so an unchanged screen is not sent to the model again.

Each frame becomes the mean grey level of 64 x 36 blocks; the screen changed when any block moved by THRESHOLD or
more. Means of blocks, not single pixels: the old check compared 32 x 18 pixels, and a new line of text in a terminal
mostly fell between them. The video codec's noise averages out inside a block.
"""
from __future__ import annotations

import numpy as np

GRID = (36, 64)  # rows, columns
THRESHOLD = 3.0  # of 255, in one block


def blocks(rgba: np.ndarray) -> np.ndarray:
    """The mean grey level of each block of an H x W x 4 frame, edges included: a terminal's newest line is at its
    bottom, so nothing is cropped to make the blocks even."""
    rows, cols = GRID
    grey = rgba[..., :3].mean(axis=2)
    ys = np.linspace(0, grey.shape[0], rows + 1).astype(int)
    xs = np.linspace(0, grey.shape[1], cols + 1).astype(int)
    sums = np.add.reduceat(np.add.reduceat(grey, ys[:-1], axis=0), xs[:-1], axis=1)
    return sums / np.outer(np.diff(ys), np.diff(xs))


def changed(before: np.ndarray | None, after: np.ndarray) -> bool:
    return before is None or float(np.abs(after - before).max()) >= THRESHOLD
