#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
xcrun swiftc -swift-version 5 -D LIVE_LINK_TEST LiveLink.swift Tests/main.swift -o "$tmp/tests"
"$tmp/tests"
