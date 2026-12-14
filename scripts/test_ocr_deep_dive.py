#!/usr/bin/env python3
"""
Print exact lines of LocalPerception.swift (1-90) and CloudCodeVisionHelper/main.m (200-295).
"""

import os

BASE_DIR = r"D:\wendangcodex\CloudCode-iOS"

def print_lines(rel_path, start, end):
    full_path = os.path.join(BASE_DIR, rel_path)
    print(f"\n==================== {rel_path} (Lines {start}-{end}) ====================")
    with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
        lines = f.readlines()
    for i in range(max(1, start), min(len(lines) + 1, end + 1)):
        print(f"{i:4d}: {lines[i-1].rstrip()}")

if __name__ == "__main__":
    print_lines(r"Sources\CloudCodeCore\LocalPerception.swift", 1, 90)
    print_lines(r"Sources\CloudCodeVisionHelper\main.m", 200, 295)
