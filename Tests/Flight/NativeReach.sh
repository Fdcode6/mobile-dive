#!/bin/bash
# Run after Tools/prepare.sh. Opens sockets only on this computer's loopback
# address. No phone, pairing or developer service is involved.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/flight-reach.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
engine="${FLIGHT_TEST_ENGINE:-$PWD/build/TestFlight/engine}"
cp -R "$engine" "$temp/engine"
pkg="$temp/engine/RoamRun/RoamRunDevice"
cp iOS/Vendor/Context/DiveFlight.lock "$pkg/Cargo.lock"
cat iOS/Native/Reach.rs Tests/Flight/NativeReach.rs > "$pkg/src/Reach.rs"
cat iOS/Native/Screen.rs Tests/Flight/NativeScreen.rs > "$pkg/src/Screen.rs"
grep -q 'mod flight_reach;' "$pkg/src/lib.rs"
grep -q 'mod flight_screen;' "$pkg/src/lib.rs"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/build/NativeImageChecks}"
cd "$pkg"
cargo test --lib --locked --offline -- flight_reach::reach_tests flight_screen::screen_tests
