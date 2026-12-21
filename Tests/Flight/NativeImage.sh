#!/bin/bash
# Run after Tools/prepare.sh. Copy the runtime before appending test-only code.
# Optionally supply FLIGHT_TEST_ASSETS=/absolute/path/to/the/pinned/download.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
temp="$(mktemp -d "${TMPDIR:-/tmp}/flight-native.XXXXXXXX")"
trap 'rm -rf "$temp"' EXIT
engine="${FLIGHT_TEST_ENGINE:-$PWD/build/TestFlight/engine}"
cp -R "$engine" "$temp/engine"
pkg="$temp/engine/RoamRun/RoamRunDevice"
cp iOS/Vendor/Context/DiveFlight.lock "$pkg/Cargo.lock"
cat iOS/Native/Image.rs Tests/Flight/NativeImage.rs > "$pkg/src/Image.rs"
grep -q 'mod flight_image;' "$pkg/src/lib.rs"
export FLIGHT_SCRATCH="$temp/assets"
mkdir "$FLIGHT_SCRATCH"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/build/NativeImageChecks}"
cd "$pkg"
cargo test --lib --locked --offline flight_image::image_tests
if [[ -n "${FLIGHT_TEST_ASSETS:-}" ]]; then
    cargo test --lib --locked --offline flight_image::image_tests::validated_download_synthetic_identity -- --ignored
fi
