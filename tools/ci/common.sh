#!/bin/bash
# Shared CI setup: newest stable Xcode, XcodeGen + ldid (cached in build/tools-bin), version numbers.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
step() { echo "::endgroup::"; echo "::group::$*"; }
echo "::group::setup"

NEWEST=$(ls -d /Applications/Xcode_*.app 2>/dev/null | grep -vi beta | sort -V | tail -1 || true)
if [ -n "${NEXUTILITY_XCODE:-}" ] && [ -d "$NEXUTILITY_XCODE" ]; then NEWEST="$NEXUTILITY_XCODE"; fi
if [ -n "$NEWEST" ]; then sudo xcode-select -s "$NEWEST"; fi
xcodebuild -version
xcrun --sdk iphoneos --show-sdk-version

BIN="$ROOT/build/tools-bin"
mkdir -p "$BIN"
if [ ! -x "$BIN/xcodegen/bin/xcodegen" ]; then
  curl -fsSL -o /tmp/xcodegen.zip https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip
  (cd "$BIN" && unzip -qo /tmp/xcodegen.zip)
fi
export PATH="$BIN/xcodegen/bin:$BIN:$PATH"
if [ ! -x "$BIN/ldid" ]; then
  curl -fsSL -o "$BIN/ldid" https://github.com/ProcursusTeam/ldid/releases/latest/download/ldid_macosx_arm64 && chmod +x "$BIN/ldid"
fi

# Version: VERSION holds major.minor, the patch is the CI run number, so every main build is newer.
BASE="$(tr -d ' \n' < VERSION)"
RUN="${GITHUB_RUN_NUMBER:-0}"
export NEX_VERSION="$BASE.$RUN"
export NEX_BUILD="$RUN"
echo "Version $NEX_VERSION ($NEX_BUILD)"
if [ -n "${GITHUB_ENV:-}" ]; then
  echo "NEX_VERSION=$NEX_VERSION" >> "$GITHUB_ENV"
  echo "NEX_BUILD=$NEX_BUILD" >> "$GITHUB_ENV"
fi

xcodegen generate --quiet
# Same content = same timestamp, so a restored DerivedData only recompiles files that really changed.
python3 tools/ci/stable_mtimes.py
