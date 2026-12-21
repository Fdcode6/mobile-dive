#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-vision.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -parse-as-library -swift-version 5 -O iOS/App/{LaunchName,Channel}.swift iOS/App/VisualGuard.swift Tests/Flight/VisionChecks.swift -o "$work/vision"
"$work/vision"
