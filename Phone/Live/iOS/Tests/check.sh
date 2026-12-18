#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
dir="$(mktemp -d)"
trap 'rm -f "$dir/media"; rmdir "$dir"' EXIT
xcrun swiftc App/Video.swift App/Audio.swift App/VoiceLight.swift ../../Vendor/RoamRun/DeviceControl/Frame.swift \
  Tests/main.swift -o "$dir/media"
"$dir/media"
