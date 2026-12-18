#!/bin/bash
set -eu
# Each run gets a fresh host: the shared specs first, then every *.solo.spec.ts on a host of its own.
run() {
 export LOUNGE_HOME="$(mktemp -d)"
 python ../tests/canvas_host.py > "$LOUNGE_HOME/server.log" 2>&1 &
 pid=$!
 echo "$LOUNGE_HOME/server.log"
 for i in {1..360};do
  kill -0 "$pid" || { tail -20 "$LOUNGE_HOME/server.log";exit 1; }
  if test -s "$LOUNGE_HOME/token" && curl --max-time 2 -sf http://127.0.0.1:7788/canvas/ >/dev/null && kill -0 "$pid";then
   status=0
   LOUNGE_TEST_TOKEN=$(cat "$LOUNGE_HOME/token") "$@" || status=$?
   kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true
   return $status
  fi
  sleep .5
 done
 kill "$pid" 2>/dev/null || true
 return 1
}
failed=0
run npm test || failed=1
for solo in tests/*.solo.spec.ts;do
 test -e "$solo" || continue
 LOUNGE_SOLO=1 run npx playwright test "$solo" || failed=1
done
exit $failed
