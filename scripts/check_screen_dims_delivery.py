#!/usr/bin/env python3
"""
Search .delivery/ for screenPointWidth, screenWidth, main-screen-width, to see actual runtime values recorded.
"""

import os
import re

BASE_DIR = r"D:\wendangcodex\CloudCode-iOS"
delivery_dir = os.path.join(BASE_DIR, ".delivery")

for fname in os.listdir(delivery_dir):
    if fname.endswith((".json", ".log", ".txt", ".out", ".md")):
        p = os.path.join(delivery_dir, fname)
        if os.path.isfile(p) and os.path.getsize(p) < 1_000_000:
            try:
                with open(p, "r", encoding="utf-8", errors="ignore") as f:
                    content = f.read()
                for key in ["screenPointWidth", "screenPointHeight", "main-screen-width", "gui-hid", "point=("]:
                    if key in content:
                        print(f"Match '{key}' in .delivery/{fname}:")
                        for line in content.splitlines():
                            if key in line:
                                print("  " + line.strip()[:140])
                                break
            except Exception:
                pass
