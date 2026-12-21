#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/solo-route.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -swift-version 5 iOS/Route/RecoveryRoute.swift Tests/Route/main.swift -o "$work/route-check"
"$work/route-check"
swiftc -swift-version 5 -D DIVE_FLIGHT iOS/Route/RecoveryRoute.swift Tests/Route/main.swift -o "$work/flight-route-check"
"$work/flight-route-check"
