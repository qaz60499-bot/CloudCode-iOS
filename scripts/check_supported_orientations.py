#!/usr/bin/env python3
"""
Check supported interface orientations in project.yml and Info.plist.
"""

import os
import re

BASE_DIR = r"D:\wendangcodex\CloudCode-iOS"

for root, dirs, files in os.walk(BASE_DIR):
    for f in files:
        if f.endswith(("Info.plist", "project.yml")):
            p = os.path.join(root, f)
            with open(p, "r", encoding="utf-8", errors="ignore") as file:
                content = file.read()
            if "UISupportedInterfaceOrientations" in content or "Orientation" in content:
                rel = os.path.relpath(p, BASE_DIR)
                print(f"=== {rel} ===")
                for line in content.splitlines():
                    if any(k in line for k in ["Orientation", "portrait", "landscape", "UISupported"]):
                        print("  " + line.strip())
