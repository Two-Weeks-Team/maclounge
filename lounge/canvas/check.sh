#!/bin/bash
set -eu
export LOUNGE_HOME="$(mktemp -d)"
python ../tests/canvas_host.py > "$LOUNGE_HOME/server.log" 2>&1 &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" || true' EXIT
echo "$LOUNGE_HOME/server.log"
for i in {1..120};do
 kill -0 "$pid" || { tail -20 "$LOUNGE_HOME/server.log";exit 1; }
 if test -s "$LOUNGE_HOME/token" && curl -sf http://127.0.0.1:7788/canvas/ >/dev/null;then
   LOUNGE_TEST_TOKEN=$(cat "$LOUNGE_HOME/token") npm test
   exit
 fi
 sleep .5
done
exit 1
