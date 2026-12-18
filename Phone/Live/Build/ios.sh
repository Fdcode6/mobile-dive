#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
build="$PWD/build/ios"
cd Phone/Live/iOS
xcodegen generate
if [ -n "${LIVE_TEAM:-}" ]; then
 set -- "DEVELOPMENT_TEAM=$LIVE_TEAM" CODE_SIGN_STYLE=Automatic
else
 set -- CODE_SIGNING_ALLOWED=NO
fi
xcodebuild -quiet -project SkydiveLive.xcodeproj -scheme SkydiveLive -configuration Release -derivedDataPath "$build" -destination 'generic/platform=iOS' "$@" build
app="$build/Build/Products/Release-iphoneos/SkydiveLive.app"
if [ -n "${LIVE_TARGET:-}" ] && [ -n "${LIVE_TEAM:-}" ]; then
 codesign --verify --deep --strict "$app"
 xcrun devicectl device install app --device "$LIVE_TARGET" "$app"
fi
