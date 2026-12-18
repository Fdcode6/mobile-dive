#!/bin/sh
# Exercise the bundle in a private process. Never install it, change the
# system microphone, record, or route audio to an actual audio device.
set -eu
cd "$(dirname "$0")/.."
tmp=$(/usr/bin/mktemp -d)
trap '/bin/rm -r "$tmp"' EXIT
out="$tmp/Voice Tests' Output"
fixture="$out/Fixture.app"
mkdir -p "$fixture/Contents/PlugIns"
cp ../Build/Info.plist "$fixture/Contents/Info.plist"
sh Driver/build.sh "$fixture/Contents/PlugIns"
bundle="$fixture/Contents/PlugIns/SkydiveMicrophone.driver"
xcrun clang -Wall -Werror -std=c11 -framework CoreFoundation -framework CoreAudio Tests/DriverTest.c -o "$tmp/hal"
"$tmp/hal" "$bundle"
xcrun swiftc -D LIVE_ADHOC -swift-version 5 -target "$(uname -m)-apple-macosx26.0" AudioBridge.swift MicrophoneInstaller.swift Tests/BridgeTest.swift -o "$tmp/audio"
"$tmp/audio" "$bundle" "$fixture"
/bin/sh -n "$fixture/Contents/PlugIns/installer.sh"
