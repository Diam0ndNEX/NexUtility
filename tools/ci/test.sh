#!/bin/bash
# One simulator build, then all unit tests + the UI tour on an iPhone and an iPad simulator at the same
# time (test-without-building with two destinations). Fails when any test fails on either device.
source "$(dirname "$0")/common.sh"

step "pick simulator"
xcrun simctl list devices available | grep -E "iPhone|iPad" | sed 's/ (.*//' | sort -u | tr '\n' ',' ; echo
pick() { # <preferred name regex> <family regex>
  xcrun simctl list devices available -j | python3 -c '
import json, re, sys
want, family = sys.argv[1], sys.argv[2]
devs = [d for rt, ds in json.load(sys.stdin)["devices"].items() if "iOS" in rt for d in ds]
best = [d for d in devs if re.search(want, d["name"])] or [d for d in devs if re.search(family, d["name"])]
print(best[-1]["udid"] if best else "")' "$1" "$2"
}
IPHONE=$(pick 'iPhone 1[789] Pro Max' '^iPhone 1[789]')
IPAD=$(pick 'iPad Pro 13-inch \(M5\)|iPad Pro 13' '^iPad')
[ -n "$IPHONE" ] && [ -n "$IPAD" ] || { echo "::error::no simulator"; xcrun simctl list devices available; exit 1; }
xcrun simctl list devices | grep -E "$IPHONE|$IPAD"

SHOTS="$ROOT/build/shots"
mkdir -p "$SHOTS"
step "xcodebuild build-for-testing (simulator)"
set -o pipefail
export TEST_RUNNER_NEXUTILITY_SHOTS="$SHOTS"
STATUS=0
COMMON=(-project NexUtility.xcodeproj -scheme NexUtility -configuration Debug
  -derivedDataPath build/dd-sim CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES DEBUG_INFORMATION_FORMAT=dwarf
  MARKETING_VERSION="$NEX_VERSION" CURRENT_PROJECT_VERSION="$NEX_BUILD")
T0=$(date +%s)
xcodebuild "${COMMON[@]}" -destination 'generic/platform=iOS Simulator' -showBuildTimingSummary build-for-testing 2>&1 | tee build/build-for-testing.log \
  | grep -E "error:|\*\* TEST BUILD|Build Timing Summary|^[A-Za-z]+[A-Za-z ]* \| [0-9.]+ seconds" || true
T1=$(date +%s)
echo "build-for-testing: $((T1 - T0)) s"
if ! grep -q "TEST BUILD SUCCEEDED" build/build-for-testing.log; then
  grep -E "error:" build/build-for-testing.log | head -40
  cp build/build-for-testing.log build/test.log
  echo "::error::test build failed"; exit 1
fi
grep -A25 "Build Timing Summary" build/build-for-testing.log | grep -E "seconds" | sort -t'|' -k2 -rn | head -12 || true
step "boot simulators"
T2=$(date +%s)
for id in "$IPHONE" "$IPAD"; do xcrun simctl boot "$id" 2>/dev/null || true; done
for id in "$IPHONE" "$IPAD"; do xcrun simctl bootstatus "$id" -b >/dev/null 2>&1 || true; done
echo "boot: $(( $(date +%s) - T2 )) s"
step "xcodebuild test-without-building (iPhone + iPad)"
DEST=(-destination "id=$IPHONE" -destination "id=$IPAD")
ONLY=()
if [ "${NEXUTILITY_QUICK:-0}" = "1" ]; then
  # Pull requests: unit tests on the iPhone only; main gets the full run with the UI tour on both devices.
  DEST=(-destination "id=$IPHONE"); ONLY=(-only-testing:NexUtilityTests)
fi
xcodebuild "${COMMON[@]}" "${DEST[@]}" ${ONLY[@]+"${ONLY[@]}"} -resultBundlePath build/tests.xcresult \
  -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 test-without-building 2>&1 | tee build/test.log \
  | grep -E "error:|✘|✔ Test run|Test Suite .* (passed|failed)|Executed [0-9]+ test|\*\* TEST|Test case .* failed|recorded an issue" || true
echo "tests: $(( $(date +%s) - T2 )) s"
grep -qE "\*\* TEST (EXECUTE )?SUCCEEDED \*\*" build/test.log || STATUS=1
echo "Screenshots: $(ls "$SHOTS" | wc -l)"
# Artifacts can't be downloaded from Claude's sandbox, so the screenshots also go into the log as small
# JPEGs (read them with tools/ci/read_shots.py <log> <dir>).
mkdir -p build/shots-small
for f in "$SHOTS"/*.png; do
  [ -f "$f" ] || continue
  n="$(basename "$f" .png)"
  sips -s format jpeg -s formatOptions 60 -Z 1100 "$f" --out "build/shots-small/$n.jpg" >/dev/null 2>&1 || continue
  echo "NEXSHOT $n"; base64 -i "build/shots-small/$n.jpg" | tr -d '\n'; echo; echo "NEXSHOT END"
done
if [ $STATUS -ne 0 ]; then
  grep -E "error:|recorded an issue|failed" build/test.log | head -60
  echo "::error::tests failed"
fi
echo "::endgroup::"
exit $STATUS
