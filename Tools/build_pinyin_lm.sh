#!/bin/bash
# Rebuilds Keyboard/Resources/pinyin-lm.bin, the pinyin keyboard's word-pair model, from the
# OPUS OpenSubtitles 2018 Simplified Chinese corpus (173 MB download, ~25 s to count).
# Rebuild after changing pinyin.tsv: the model's word ids follow the dictionary.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/corpus build/lm
corpus=build/corpus/zh_cn.txt.gz
[ -f "$corpus" ] || curl -sSL -o "$corpus" https://object.pouta.csc.fi/OPUS-OpenSubtitles/v2018/mono/zh_cn.txt.gz
swiftc -O Tools/BuildLM/main.swift -o build/lm/buildlm
gzcat "$corpus" | heavy build/lm/buildlm count Keyboard/Resources/pinyin.tsv build/lm/counts.bin
UNI_LAMBDA=0.9 MIN_COUNT=3 build/lm/buildlm model Keyboard/Resources/pinyin.tsv build/lm/counts.bin Keyboard/Resources/pinyin-lm.bin
