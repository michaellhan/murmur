#!/bin/bash
# Copies Murmur's debug logs off the phone into build/logs/: the tap log and typing numbers
# (keyboard, App Group Library) and the dictation timeline, recordings and model load times (app).
U=${1:-00008150-000114993A28401C}
out="$(dirname "$0")/../build/logs"; mkdir -p "$out"
cp() { xcrun devicectl device copy from --device "$U" --domain-type "$1" --domain-identifier "$2" --source "$3" --destination "$out/$4" 2>&1 | grep -iE 'error|fail' ; }
for f in kbstats.json taps.tsv taps.old.tsv; do cp appGroupDataContainer group.com.mhan.murmur "Library/$f" "$f"; done
for f in dictation.jsonl load.txt; do cp appDataContainer com.mhan.murmur "Documents/$f" "$f"; done
cp appDataContainer com.mhan.murmur Documents/utterances utterances
ls -la "$out"
