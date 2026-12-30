#!/bin/sh
# Checks that a sleeping client learns when its requests are dropped, and when its server closes
# or is killed. The client waits without a timeout, so it hangs if it isn't told.
# Usage: lost.sh PATH_TO_BX
set -eu
bx=$1
out=$(mktemp)
server=
client=
trap 'kill $server $client 2>/dev/null || true; rm -f "$out"' EXIT
"$bx" clean

# Waits up to 10 seconds for the client, and checks what it said.
finish() {
    for _ in $(seq 100); do kill -0 "$client" 2>/dev/null || break; sleep 0.1; done
    if kill -0 "$client" 2>/dev/null; then echo "the client still waits"; exit 1; fi
    wait "$client"
    cat "$out"
    grep -q "$1" "$out"
}

"$bx" refuse 100 & server=$!
"$bx" lose 100 > "$out" & client=$!
finish "100 dropped, 0 gone"
# Without being woken, the client would find out only at its next check, after 100 ms.
[ "$(sed 's/.* \([0-9]*\) us each/\1/' "$out")" -lt 50000 ]
wait $server

"$bx" quit & server=$!
"$bx" lose 1 > "$out" & client=$!
finish "0 dropped, 1 gone"
wait $server

for _ in 1 2 3; do
    "$bx" hang > "$out.server" & server=$!
    "$bx" lose 1 > "$out" & client=$!
    until grep -q "got a request" "$out.server"; do sleep 0.05; done
    kill -9 $server
    finish "0 dropped, 1 gone"
    wait $server 2>/dev/null || true
done
rm -f "$out.server"
"$bx" clean
