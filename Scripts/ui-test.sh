#!/bin/bash
# Runs one UI test under maclounge-job on a simulator the job owns: one it made before and can use again (erased
# first), or a new one carrying the run's tag. The result bundle goes to OUT; a screen recording only with --record
# (first-screen and failure reproductions that need one), so passing runs do not each leave a video. Nothing already
# at OUT is ever written over: an existing output stops the run before any device is chosen.
#
#   maclounge-job run --project maclounge --tool ui-test --os iOS-18-5 --model iPhone-16 --need 15GB -- \
#     Scripts/ui-test.sh --runtime com.apple.CoreSimulator.SimRuntime.iOS-18-5 \
#                        --type com.apple.CoreSimulator.SimDeviceType.iPhone-16 \
#                        --test MacLoungePhoneUITests/DashboardTests/testX --out .local32/ui/name [--record]
#
# Exit: the test's own status; 64 for missing options, 73 when an output already exists, 70 when the test passed
# but the requested recording did not come out, 130 when interrupted.
set -uo pipefail
record=0 runtime= type= test= out=
while [ $# -gt 0 ]; do
  case "$1" in
    --runtime|--type|--test|--out)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "ui-test: $1 needs a value" >&2; exit 64; }
      case "$1" in --runtime) runtime=$2 ;; --type) type=$2 ;; --test) test=$2 ;; --out) out=$2 ;; esac
      shift 2 ;;
    --record) record=1; shift ;;
    *) echo "ui-test: unknown option $1" >&2; exit 64 ;;
  esac
done
for name in runtime type test out; do
  [ -n "${!name}" ] || { echo "ui-test: --$name is required" >&2; exit 64; }
done
: "${MACLOUNGE_SIMULATOR_TAG:?run this under maclounge-job run}"
for existing in "$out.xcresult" "$out.log" "$out.mov" "$out.recpid"; do
  if [ -e "$existing" ] || [ -L "$existing" ]; then
    echo "ui-test: $existing already exists; choose another --out (nothing was run)" >&2
    exit 73
  fi
done
mkdir -p "$(dirname "$out")" || exit 73

job=${MACLOUNGE_JOB:-maclounge-job}
default_set="$HOME/Library/Developer/CoreSimulator/Devices"
setargs=()
[ "${MACLOUNGE_SIMULATOR_SET%/}" = "$default_set" ] || setargs=(--set "$MACLOUNGE_SIMULATOR_SET")
simctl() { xcrun simctl "${setargs[@]}" "$@"; }

udid=$("$job" device --runtime "$runtime" --type "$type" --name "MacLounge UI") || exit $?

# Choosing a device takes time; something may have written an output since the check above. Each output is opened
# without clobbering, so one that appeared meanwhile stops the run and is left as it is.
set -o noclobber
if ! { exec 3> "$out.log"; } 2>/dev/null; then
  echo "ui-test: $out.log appeared while the device was chosen; it was left as it is (nothing was run)" >&2
  exit 73
fi
own_recpid=0 recpid_id=
# Which file a path is now (device and inode), so a file this run made is told apart from one put in its place.
file_id() { stat -f '%d:%i' "$1" 2>/dev/null; }
log_id=$(file_id "$out.log")
# The empty log this run just made goes again if it stops before running anything; one put in its place stays.
drop_log() {
  exec 3>&-
  [ -n "$log_id" ] && [ "$(file_id "$out.log")" = "$log_id" ] && [ ! -s "$out.log" ] && rm -f "$out.log"
}
# Any other output appearing meanwhile, recording or not, would be read with this run's result as one run.
for late in "$out.xcresult" "$out.mov" "$out.recpid"; do
  if [ -e "$late" ] || [ -L "$late" ]; then
    echo "ui-test: $late appeared while the device was chosen; it was left as it is (nothing was run)" >&2
    drop_log; exit 73
  fi
done
recorder= test_pid=
# The recorder stops on SIGINT; if it has not finished in 20 seconds it is ended and the recording counts as failed.
# Removes the recorder file only if this run made it.
forget_recpid() {
  [ "$own_recpid" = 1 ] && [ "$(file_id "$out.recpid")" = "$recpid_id" ] && rm -f "$out.recpid"
  own_recpid=0
}
stop_recording() {
  [ -n "$recorder" ] || return 0
  kill -INT "$recorder" 2>/dev/null
  local waited=0
  while kill -0 "$recorder" 2>/dev/null && [ $waited -lt 100 ]; do sleep 0.2; waited=$((waited + 1)); done
  local code
  if kill -0 "$recorder" 2>/dev/null; then
    kill -TERM "$recorder" 2>/dev/null; wait "$recorder" 2>/dev/null; code=124
  else
    wait "$recorder"; code=$?
  fi
  recorder=
  forget_recpid
  return $code
}
interrupted() {
  echo "ui-test: interrupted; what was written so far stays at $out.*" >&2
  [ -n "$test_pid" ] && kill -TERM "$test_pid" 2>/dev/null
  stop_recording
  simctl shutdown "$udid" 2>/dev/null
  exit 130
}
trap interrupted INT TERM HUP

if [ "$record" = 1 ]; then
  if ! { : > "$out.recpid"; } 2>/dev/null; then
    echo "ui-test: $out.recpid appeared while the device was chosen; another recording may be using it (nothing was run)" >&2
    drop_log; exit 73
  fi
  own_recpid=1 recpid_id=$(file_id "$out.recpid")
  simctl boot "$udid" 2>/dev/null
  # A background command in a script ignores SIGINT unless job control is on; the recorder must be its own
  # process, reachable by SIGINT, so the recording can be closed.
  set -m
  xcrun simctl "${setargs[@]}" io "$udid" recordVideo "$out.mov" & recorder=$!
  set +m
  # Written only into the file this run made; one put in its place is left as it is.
  if [ "$(file_id "$out.recpid")" = "$recpid_id" ]; then echo "$recorder" >| "$out.recpid"
  else own_recpid=0; echo "ui-test: $out.recpid was replaced by another run; it was left as it is" >&2; fi
  sleep 2
  if ! kill -0 "$recorder" 2>/dev/null; then
    wait "$recorder"
    echo "ui-test: the recording did not start; the test was not run" >&2
    recorder=; forget_recpid; drop_log
    simctl shutdown "$udid" 2>/dev/null
    exit 70
  fi
fi

xcodebuild -project MacLounge.xcodeproj -scheme MacLoungePhone -destination "id=$udid" \
  -resultBundlePath "$out.xcresult" -only-testing:"$test" test >&3 2>&3 & test_pid=$!
wait "$test_pid"; status=$?
test_pid=

recording=0
if [ "$record" = 1 ]; then
  stop_recording; recording=$?
  if [ "$recording" -ne 0 ] || [ ! -s "$out.mov" ]; then
    echo "ui-test: the recording at $out.mov failed or is empty (recorder exit $recording)" >&2
    recording=1
  fi
fi
simctl shutdown "$udid" 2>/dev/null
trap - INT TERM HUP
[ "$status" -ne 0 ] && exit "$status"
[ "$recording" -ne 0 ] && exit 70
exit 0
