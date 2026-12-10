#!/usr/bin/env python3
"""Convert AOSP PinyinIME's rawdict_utf16_65105_freq.txt (Apache 2.0) into the keyboard's
compact pinyin.tsv: one line per word, "syllables<TAB>word<TAB>frequency", sorted by syllables.

Usage: build_pinyin_dict.py rawdict_utf16_65105_freq.txt Keyboard/Resources/pinyin.tsv

Source: android.googlesource.com/platform/packages/inputmethods/PinyinIME, jni/data/.
Entries flagged 1 (rare characters outside GB2312) are dropped.
"""
import sys

src, dst = sys.argv[1], sys.argv[2]
best = {}
with open(src, encoding="utf-16") as f:
    for line in f:
        parts = line.split()
        if len(parts) < 4 or parts[2] != "0":
            continue
        word, freq, sylls = parts[0], float(parts[1]), " ".join(parts[3:])
        key = (sylls, word)
        best[key] = max(best.get(key, 0.0), freq)

rows = sorted(best.items(), key=lambda kv: kv[0][0])
with open(dst, "w", encoding="utf-8") as out:
    for (sylls, word), freq in rows:
        out.write(f"{sylls}\t{word}\t{max(1, round(freq))}\n")
print(f"{len(rows)} entries -> {dst}")
