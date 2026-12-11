#!/bin/bash
# One simulator build, every package's unit tests on the iPhone simulator, then (main only) the UI tour on an
# iPhone and an iPad simulator side by side. The simulators boot
# afterwards (a first boot on a fresh runner takes minutes). The tour needs no XCUITest: the app walks every screen
# itself (App/Sources/Shell/TourCamera.swift), renders it into build/shots and exits.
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

QUICK="${NEXUTILITY_QUICK:-0}"
SIMS=("$IPHONE"); [ "$QUICK" = "1" ] || SIMS+=("$IPAD")

SHOTS="$ROOT/build/shots"
rm -rf "$SHOTS"; mkdir -p "$SHOTS"
step "xcodebuild build-for-testing (simulator)"
set -o pipefail
STATUS=0
COMMON=(-project NexUtility.xcodeproj -scheme NexUtility -configuration Debug
  -derivedDataPath build/dd-sim CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES DEBUG_INFORMATION_FORMAT=dwarf
  MARKETING_VERSION="$NEX_VERSION" CURRENT_PROJECT_VERSION="$NEX_BUILD")
T0=$(date +%s)
xcodebuild "${COMMON[@]}" -destination 'generic/platform=iOS Simulator' -showBuildTimingSummary build-for-testing 2>&1 | tee build/build-for-testing.log \
  | grep -E "error:|\*\* TEST BUILD|Build Timing Summary|^[A-Za-z]+[A-Za-z ]* \| [0-9.]+ seconds" || true
echo "build-for-testing: $(( $(date +%s) - T0 )) s"
grep -A25 "Build Timing Summary" build/build-for-testing.log | grep -E "seconds" | sort -t'|' -k2 -rn | head -8 || true
if ! grep -q "TEST BUILD SUCCEEDED" build/build-for-testing.log; then
  grep -E "error:" build/build-for-testing.log | head -40
  cp build/build-for-testing.log build/test.log
  echo "::error::test build failed"; exit 1
fi

step "boot simulators"
# Booting while compiling starved the build (27 s with a warm cache became 11-15 min), so boot afterwards.
T_BOOT=$(date +%s)
for id in "${SIMS[@]}"; do xcrun simctl boot "$id" >/dev/null 2>&1 || true; done
for id in "${SIMS[@]}"; do xcrun simctl bootstatus "$id" -b >/dev/null 2>&1 || true; done
echo "boot: $(( $(date +%s) - T_BOOT )) s"

step "unit tests (iPhone)"
T1=$(date +%s)
xcodebuild "${COMMON[@]}" -destination "id=$IPHONE" -only-testing:NexUtilityTests -resultBundlePath build/tests.xcresult \
  -parallel-testing-enabled NO test-without-building 2>&1 | tee build/test.log \
  | grep -E "error:|✘|✔ Test run|Test Suite .* (passed|failed)|Executed [0-9]+ test|\*\* TEST|Test case .* failed|recorded an issue" || true
echo "unit tests: $(( $(date +%s) - T1 )) s"
if ! grep -qE "\*\* TEST (EXECUTE )?SUCCEEDED \*\*" build/test.log; then
  STATUS=1
  grep -E "error:|recorded an issue|failed" build/test.log | head -60
  xcrun xcresulttool get test-results tests --path build/tests.xcresult --format json 2>/dev/null | python3 -c '
import json, sys
def walk(n):
    if n.get("result") == "Failed" and n.get("nodeType") in ("Test Case", "Failure Message"):
        print("FAIL", n.get("nodeType"), n.get("name"))
    for c in n.get("children", []): walk(c)
try:
    for n in json.load(sys.stdin).get("testNodes", []): walk(n)
except Exception as e: print("xcresult:", e)' | head -60
  echo "::error::unit tests failed"
fi

if [ "$QUICK" != "1" ]; then
  step "UI tour (iPhone + iPad, dark, then light home + hash)"
  T2=$(date +%s)
  APP=$(ls -d build/dd-sim/Build/Products/Debug-iphonesimulator/NexUtility.app)
  BID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
  tour() { # <udid> <device word> <prefix> <appearance> [only]
    local id=$1 dev=$2 prefix=$3 look=$4 only=${5:-} args
    args=(-NexDemoData YES -NexTour YES -appearance "$look" -NexShotsDir "$SHOTS" -NexShotPrefix "$prefix")
    [ -n "$only" ] && args+=(-NexTourOnly "$only")
    xcrun simctl terminate "$id" "$BID" >/dev/null 2>&1 || true
    local t=$(date +%s)
    xcrun simctl launch --terminate-running-process "$id" "$BID" "${args[@]}" >/dev/null || { echo "launch failed on $dev"; return 1; }
    echo "$dev ${prefix:-dark-}launch: $(( $(date +%s) - t )) s"
    t=$(date +%s)
    for _ in $(seq 1 300); do
      [ -f "$SHOTS/$dev-${prefix}done" ] && { echo "$dev ${prefix:-dark-}tour: $(( $(date +%s) - t )) s, $(cat "$SHOTS/$dev-${prefix}done" | tr -d '\n') shots"; return 0; }
      sleep 2
    done
    echo "::warning::$dev ${prefix}tour did not finish in 10 min"; return 1
  }
  run_device() { # <udid> <device word>
    local t=$(date +%s)
    xcrun simctl install "$1" "$APP" || return 1
    echo "$2 install: $(( $(date +%s) - t )) s"
    tour "$1" "$2" "" dark && tour "$1" "$2" "light-" light "tab-home,tool-documents.hash"
  }
  run_device "$IPHONE" iphone & P1=$!
  run_device "$IPAD" ipad & P2=$!
  wait $P1 || STATUS=1
  wait $P2 || STATUS=1
  echo "tour: $(( $(date +%s) - T2 )) s"
  rm -f "$SHOTS"/*done
  echo "Screenshots: $(ls "$SHOTS" | wc -l)"
  [ "$(ls "$SHOTS" | wc -l)" -gt 20 ] || { echo "::error::UI tour took too few screenshots"; STATUS=1; }
  # Artifacts can't be downloaded from Claude's sandbox, so the screenshots also go into the log as small
  # JPEGs (read them with tools/ci/read_shots.py <log> <dir>).
  mkdir -p build/shots-small
  for f in "$SHOTS"/*.png; do
    [ -f "$f" ] || continue
    n="$(basename "$f" .png)"
    sips -s format jpeg -s formatOptions 60 -Z 1100 "$f" --out "build/shots-small/$n.jpg" >/dev/null 2>&1 || continue
    echo "NEXSHOT $n"; base64 -i "build/shots-small/$n.jpg" | tr -d '\n'; echo; echo "NEXSHOT END"
  done
fi
echo "::endgroup::"
[ $STATUS -eq 0 ] || echo "::error::tests failed"
exit $STATUS
