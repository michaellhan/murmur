#!/usr/bin/env python3
"""Convert Unicode's emoji-test.txt into the keyboard's emoji.tsv: "category<TAB>emoji", in
Unicode's order. Keeps fully-qualified emoji up to MAX_VERSION, drops skin-tone variants and
components, and merges Smileys & Emotion with People & Body as Apple's keyboard does.

Usage: build_emoji_list.py emoji-test.txt Keyboard/Resources/emoji.tsv
Source: https://unicode.org/Public/emoji/latest/emoji-test.txt (Unicode License v3).
"""
import re
import sys

MAX_VERSION = 17.0
MERGE = {"Smileys & Emotion": "Smileys & People", "People & Body": "Smileys & People"}
SKIP = {"Component"}
TONES = {chr(c) for c in range(0x1F3FB, 0x1F400)}

src, dst = sys.argv[1], sys.argv[2]
group = None
rows = []
for line in open(src, encoding="utf-8"):
    if line.startswith("# group:"):
        group = line.split(":", 1)[1].strip()
        continue
    if not line.strip() or line.startswith("#") or group in SKIP:
        continue
    m = re.match(r"^[0-9A-F ]+;\s*fully-qualified\s*#\s*(\S+)\s+E(\d+\.\d+)", line)
    if not m:
        continue
    emoji, version = m.group(1), float(m.group(2))
    if version > MAX_VERSION or any(ch in TONES for ch in emoji):
        continue
    rows.append((MERGE.get(group, group), emoji))

with open(dst, "w", encoding="utf-8") as out:
    for cat, emoji in rows:
        out.write(f"{cat}\t{emoji}\n")
print(f"{len(rows)} emoji -> {dst}")
