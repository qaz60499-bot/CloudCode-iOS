#!/usr/bin/env python3
"""
Verify the CloudCode local OCR coordinate contract.

Production screenshots are normalized to display-upright, point-sized JPEGs before
Vision runs. Vision therefore uses an upright image and returns normalized
lower-left rectangles. The only projection required here is lower-left Vision
coordinates -> upper-left screen-point coordinates.

This script intentionally does NOT model device/interface orientation. Applying a
second portrait/landscape rotation after screenshot normalization would rotate an
already-upright frame again.
"""

import math


def top_left_screen_rect(x, y, width, height, screen_width, screen_height):
    values = (x, y, width, height, screen_width, screen_height)
    if not all(math.isfinite(v) for v in values):
        return None
    if width <= 0 or height <= 0 or screen_width <= 0 or screen_height <= 0:
        return None

    min_x = max(0.0, min(1.0, x))
    min_y = max(0.0, min(1.0, y))
    max_x = max(0.0, min(1.0, x + width))
    max_y = max(0.0, min(1.0, y + height))
    if max_x <= min_x or max_y <= min_y:
        return None

    rx = min_x * screen_width
    ry = (1.0 - max_y) * screen_height
    rw = (max_x - min_x) * screen_width
    rh = (max_y - min_y) * screen_height
    return {
        "x": rx,
        "y": ry,
        "width": rw,
        "height": rh,
        "cx": rx + rw / 2.0,
        "cy": ry + rh / 2.0,
    }


def close(actual, expected):
    assert abs(actual - expected) < 1e-4, (actual, expected)


def run_tests():
    print("Running upright OCR coordinate-contract verification...")

    # Existing baseline.
    rect = top_left_screen_rect(0.25, 0.10, 0.50, 0.20, 400, 800)
    assert rect is not None
    close(rect["x"], 100)
    close(rect["y"], 560)
    close(rect["width"], 200)
    close(rect["height"], 160)
    print("[PASS] baseline Vision lower-left -> screen upper-left projection")

    # Asymmetric/non-centered target catches X mirroring and duplicate Y flips.
    rect = top_left_screen_rect(0.10, 0.20, 0.20, 0.10, 400, 800)
    assert rect is not None
    close(rect["x"], 40)
    close(rect["y"], 560)
    close(rect["width"], 80)
    close(rect["height"], 80)
    close(rect["cx"], 80)
    close(rect["cy"], 600)
    print("[PASS] asymmetric target is neither mirrored nor double-flipped")

    # Real iPhone14,2 point-space dimensions used by Build163 verification.
    top_left = top_left_screen_rect(0.0, 0.9, 0.1, 0.1, 390, 844)
    assert top_left is not None
    close(top_left["x"], 0)
    close(top_left["y"], 0)

    bottom_right = top_left_screen_rect(0.9, 0.0, 0.1, 0.1, 390, 844)
    assert bottom_right is not None
    close(bottom_right["x"] + bottom_right["width"], 390)
    close(bottom_right["y"] + bottom_right["height"], 844)
    print("[PASS] 390x844 point-space corners remain bounded")

    # Overshoots are clipped to the unit image instead of producing off-screen taps.
    clipped = top_left_screen_rect(-0.05, 0.95, 0.20, 0.20, 390, 844)
    assert clipped is not None
    assert clipped["x"] >= 0
    assert clipped["y"] >= 0
    assert clipped["x"] + clipped["width"] <= 390 + 1e-4
    assert clipped["y"] + clipped["height"] <= 844 + 1e-4
    print("[PASS] detector overshoot is clipped to point-space bounds")

    print("ALL UPRIGHT OCR COORDINATE CONTRACT CHECKS PASSED")


if __name__ == "__main__":
    run_tests()
