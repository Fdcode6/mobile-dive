#!/bin/sh
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
xcrun swiftc -swift-version 5 -D HELLO_TEST LocalHello.swift main.swift -o "$tmp/test"
"$tmp/test"
