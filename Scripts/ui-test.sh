#!/bin/bash
# Runs one UI test under maclounge-job on a simulator the job owns: one it made before and can use again (erased
# first), or a new one carrying the run's tag. The result bundle goes to OUT; a screen recording only with --record
# (first-screen and failure reproductions that need one), so passing runs do not each leave a video.
#
#   maclounge-job run --project maclounge --tool ui-test --os iOS-18-5 --model iPhone-16 --need 15GB -- \
#     Scripts/ui-test.sh --runtime com.apple.CoreSimulator.SimRuntime.iOS-18-5 \
#                        --type com.apple.CoreSimulator.SimDeviceType.iPhone-16 \
#                        --test MacLoungePhoneUITests/DashboardTests/testX --out .local32/ui/name [--record]
set -euo pipefail
record=0
while [ $# -gt 0 ]; do
  case "$1" in
    --runtime) runtime=$2; shift 2 ;;
    --type) type=$2; shift 2 ;;
    --test) test=$2; shift 2 ;;
    --out) out=$2; shift 2 ;;
    --record) record=1; shift ;;
    *) echo "unknown option $1" >&2; exit 64 ;;
  esac
done
: "${MACLOUNGE_SIMULATOR_TAG:?run this under maclounge-job run}"
job=${MACLOUNGE_JOB:-maclounge-job}
default_set="$HOME/Library/Developer/CoreSimulator/Devices"
simctl() {
  if [ "${MACLOUNGE_SIMULATOR_SET%/}" = "$default_set" ]; then xcrun simctl "$@"
  else xcrun simctl --set "$MACLOUNGE_SIMULATOR_SET" "$@"; fi
}
udid=$("$job" device --runtime "$runtime" --type "$type" --name "MacLounge UI")
recorder=
if [ "$record" = 1 ]; then
  simctl boot "$udid" 2>/dev/null || true
  simctl io "$udid" recordVideo --force "$out.mov" & recorder=$!
  echo "$recorder" > "$out.recpid"
fi
status=0
xcodebuild -project MacLounge.xcodeproj -scheme MacLoungePhone -destination "id=$udid" \
  -resultBundlePath "$out.xcresult" -only-testing:"$test" test > "$out.log" 2>&1 || status=$?
if [ -n "$recorder" ]; then kill -INT "$recorder" 2>/dev/null || true; wait "$recorder" 2>/dev/null || true; rm -f "$out.recpid"; fi
simctl shutdown "$udid" 2>/dev/null || true
exit $status
