#!/bin/sh
set -eu
cd "$(dirname "$0")/../../.."
base="${LIVE_BUILD_DIR:-build/live}"
mkdir -p "$base"
stage=$(mktemp -d "$base/.staging.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
# Keep staging private but give the distributable files their standard
# permissions even when a CI runner starts with a restrictive umask.
umask 022
app="$stage/Mobile Dive.app"
set --
if [ "${LIVE_SIGN:--}" = "-" ]; then set -- -D LIVE_ADHOC; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
mkdir -p "$app/Contents/Resources/en.lproj"
cp Phone/Live/Design/Orb.png "$app/Contents/Resources/"
cp Phone/Live/Build/InfoPlist.strings "$app/Contents/Resources/en.lproj/"
cp Phone/Live/Build/Info.plist "$app/Contents/Info.plist"
if [ -n "${LIVE_TARGET:-}" ]; then
  digest=$(printf '%s' "$LIVE_TARGET" | shasum -a 256 | cut -d' ' -f1)
  plutil -insert LiveDevelopmentTarget -string "$digest" "$app/Contents/Info.plist"
fi
sdk=$(sh Phone/Live/Build/sparkle.sh)
framework="$app/Contents/Frameworks/Sparkle.framework"
ditto "$sdk/Sparkle.framework" "$framework"
cp Phone/Live/Build/Sparkle-LICENSE.txt "$app/Contents/Resources/"
v="$framework/Versions/B"
for binary in "$v"/XPCServices/*.xpc "$v/Autoupdate" "$v/Updater.app" "$framework"; do
  codesign --force --sign "${LIVE_SIGN:--}" --preserve-metadata=entitlements --options runtime "$binary"
done
xcrun swiftc "$@" -D LIVE_UPDATES -F "$sdk" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks -j 6 -swift-version 5 -O -target "$(uname -m)-apple-macosx26.0" -D PHONE -D LIVE \
 -I Phone/Vendor/RoamRun/RoamRunDevice/include -L build/rust/release -lroamrun_device \
 -framework AudioToolbox -framework VideoToolbox -framework SystemConfiguration -framework Security \
 Sources/*.swift Phone/Sources/*.swift Phone/Vendor/RoamRun/DeviceControl/*.swift \
 Phone/Live/Mac/*.swift Phone/Live/iOS/App/Canopy.swift Phone/Live/Shared/*.swift Phone/Live/Audio/*.swift -o "$app/Contents/MacOS/skydive-mac-cli"
icon=Phone/Live/iOS/App/Assets.xcassets/AppIcon.appiconset/Icon.png
xcrun swift Phone/Live/Build/AppIcon.swift "$icon" "$stage/MacIcon.png"
icon="$stage/MacIcon.png"
for n in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=""
    if [ "$scale" = 2 ]; then suffix="@2x"; fi
    sips -Z "$((n*scale))" "$icon" --out "$stage/AppIcon.iconset/icon_${n}x${n}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
DRIVER_SIGN_IDENTITY="${LIVE_SIGN:--}" sh Phone/Live/Audio/Driver/build.sh "$app/Contents/PlugIns"
cp LICENSE Phone/Vendor/RoamRun/THIRD-PARTY-LICENSES.txt "$app/Contents/Resources/"
cp Phone/Vendor/RoamRun/LICENSE "$app/Contents/Resources/RoamRun.txt"
cp Phone/Vendor/iphone-control/LICENSE "$app/Contents/Resources/iphone-control.txt"
codesign --force --sign "${LIVE_SIGN:--}" --options runtime "$app"
codesign --verify --strict --deep "$app"
# Replace only this target's previous build, never merge resources.
out="$base/Mobile Dive.app"
if [ -e "$out" ]; then
  test ! -L "$out"
  test "$(plutil -extract CFBundleIdentifier raw "$out/Contents/Info.plist")" = io.github.pallavag.skydive.live.mac
  mv "$out" "$stage/previous"
fi
if ! mv "$app" "$out"; then
  if [ -d "$stage/previous" ]; then mv "$stage/previous" "$out"; fi
  exit 1
fi
mv "$stage/MacIcon.png" "$base/MacIcon.png"
