#!/bin/sh
# Kills the writer of a blackboard again and again while a reader checks every value.
# Usage: crash.sh PATH_TO_BX
set -eu
bx=$1
bytes=262144
log=$(mktemp)
"$bx" clean
"$bx" set 1 $bytes
"$bx" get 1000 $bytes & reader=$!
trap 'kill $reader 2>/dev/null || true; rm -f "$log"' EXIT
for i in $(seq 40); do
    "$bx" set 1000000 $bytes >> "$log" & writer=$!
    sleep "0.0$((i % 5 + 3))"
    kill -9 $writer
    wait $writer 2>/dev/null || true
done
"$bx" set 1000 $bytes >> "$log"
wait $reader
cut_off=$(wc -l < "$log" | tr -d ' ')
echo "$cut_off of 40 kills came during a write"
# If none did, this has tested nothing.
[ "$cut_off" -gt 0 ]
"$bx" clean
