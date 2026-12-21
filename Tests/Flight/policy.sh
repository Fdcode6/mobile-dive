#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-policy.XXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -parse-as-library iOS/App/{LaunchName,Channel}.swift iOS/App/FlightPolicy.swift Tests/Flight/Policy.swift -o "$work/check"
"$work/check"
