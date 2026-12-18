#!/bin/sh
# Optional integration check on a real local network. Uses an ephemeral port
# and a fresh random media key. No devices, saved secrets, screen or microphone.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
cp Tests/Bonjour.swift "$tmp/main.swift"
xcrun swiftc -swift-version 5 -D LIVE_BONJOUR_TEST LiveLink.swift "$tmp/main.swift" -o "$tmp/bonjour"
"$tmp/bonjour"
