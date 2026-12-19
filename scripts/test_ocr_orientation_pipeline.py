#!/usr/bin/env python3
"""
Inspect LocalPerceptionGeometry, recognizeWithHelper, and CloudCodeVisionHelper/main.m OCR logic.
"""

import os
import re

BASE_DIR = r"D:\wendangcodex\CloudCode-iOS"
SOURCES_DIR = os.path.join(BASE_DIR, "Sources")

def print_file_matching(rel_path, pattern, lines_around=20):
    full_path = os.path.join(BASE_DIR, rel_path)
    if not os.path.exists(full_path):
        print(f"File not found: {rel_path}")
        return
    print(f"\n==================== {rel_path} : '{pattern}' ====================")
    with open(full_path, "r", encoding="utf-8", errors="ignore") as f:
        lines = f.readlines()
    for idx, line in enumerate(lines):
        if re.search(pattern, line):
            start = max(0, idx - 5)
            end = min(len(lines), idx + lines_around)
            print(f"--- Matched at line {idx+1} ---")
            for i in range(start, end):
                print(f"{i+1:4d}: {lines[i].rstrip()}")
            print("...")

def find_file(name):
    for root, dirs, files in os.walk(SOURCES_DIR):
        if name in files:
            return os.path.relpath(os.path.join(root, name), BASE_DIR)
    return None

def main():
    # Find LocalPerceptionGeometry
    geo_file = find_file("LocalPerception.swift") or find_file("LocalPerceptionGeometry.swift")
    print(f"Geometry file found: {geo_file}")
    if geo_file:
        print_file_matching(geo_file, "topLeftScreenRect", 30)
        print_file_matching(geo_file, "struct LocalPerceptionGeometry", 30)

    # CloudCodeVisionHelper/main.m
    print_file_matching(r"Sources\CloudCodeVisionHelper\main.m", "VNRecognizeTextRequest", 35)
    print_file_matching(r"Sources\CloudCodeVisionHelper\main.m", "boundingBox", 35)
    print_file_matching(r"Sources\CloudCodeVisionHelper\main.m", "VNImageRequestHandler", 35)

    # recognizeWithHelper in LocalVisionTextObservation.swift
    print_file_matching(r"Sources\CloudCodeApp\LocalVisionTextObservation.swift", "func recognizeWithHelper", 50)

if __name__ == "__main__":
    main()
