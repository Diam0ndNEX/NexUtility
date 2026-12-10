#!/bin/bash
# Builds the unsigned device app and packages two IPAs:
#   NexUtility.ipa        main app (only entitlements Marvi's profile is known to grant)
#   NexUtility-Check.ipa  same app as "NexUtility Check" (com.nexutility.check) asking for every capability
#                         the spec may need, to see what survives Flarestore signing (Settings › Capability Check).
source "$(dirname "$0")/common.sh"

step "xcodebuild (device, Release)"
set -o pipefail
xcodebuild -project NexUtility.xcodeproj -scheme NexUtility -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath build/dd \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  MARKETING_VERSION="$NEX_VERSION" CURRENT_PROJECT_VERSION="$NEX_BUILD" \
  COMPILER_INDEX_STORE_ENABLE=NO SWIFT_COMPILATION_MODE=wholemodule \
  -showBuildTimingSummary build 2>&1 | tee build/xcodebuild.log | grep -E "error:|warning: unre|BUILD (SUCCEEDED|FAILED)|Build Timing|^[A-Za-z]+ \| [0-9.]+ seconds" || true
if ! grep -q "BUILD SUCCEEDED" build/xcodebuild.log; then
  grep -E "error:" build/xcodebuild.log | head -40
  echo "::error::device build failed"
  exit 1
fi

APP=build/dd/Build/Products/Release-iphoneos/NexUtility.app
step "package NexUtility.ipa"
package() { # <app dir> <ipa name>
  rm -rf build/pkg && mkdir -p build/pkg/Payload
  cp -R "$1" build/pkg/Payload/
  (cd build/pkg && zip -qry -9 "../../$2" Payload)
  echo "$2: $(du -h "$2" | cut -f1)"
}
sign_ents() { # <app dir> <app ents> <ext ents>
  local app="$1"
  for ext in "$app"/PlugIns/*.appex; do
    ldid -S"$3" "$ext/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$ext/Info.plist")"
  done
  ldid -S"$2" "$app/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Info.plist")"
}
sign_ents "$APP" tools/ci/entitlements/app.plist tools/ci/entitlements/extension.plist
echo "Entitlements:"; ldid -e "$APP/NexUtility"
package "$APP" NexUtility.ipa

step "package NexUtility-Check.ipa"
CHECK=build/check/NexUtility.app
rm -rf build/check && mkdir -p build/check && cp -R "$APP" "$CHECK"
pb() { /usr/libexec/PlistBuddy -c "$1" "$2"; }
pb "Set :CFBundleIdentifier com.nexutility.check" "$CHECK/Info.plist"
pb "Set :CFBundleDisplayName NexUtility Check" "$CHECK/Info.plist"
pb "Set :NexAppGroup group.com.nexutility.check" "$CHECK/Info.plist"
pb "Set :CFBundleURLTypes:0:CFBundleURLSchemes:0 nexutilitycheck" "$CHECK/Info.plist"
pb "Set :BGTaskSchedulerPermittedIdentifiers:0 com.nexutility.check.job.*" "$CHECK/Info.plist"
for ext in "$CHECK"/PlugIns/*.appex; do
  old=$(pb "Print :CFBundleIdentifier" "$ext/Info.plist")
  pb "Set :CFBundleIdentifier ${old/com.nexutility.app/com.nexutility.check}" "$ext/Info.plist"
  pb "Set :NexAppGroup group.com.nexutility.check" "$ext/Info.plist"
done
sign_ents "$CHECK" tools/ci/entitlements/check-app.plist tools/ci/entitlements/check-extension.plist
echo "Check entitlements:"; ldid -e "$CHECK/NexUtility"
package "$CHECK" NexUtility-Check.ipa
echo "::endgroup::"
