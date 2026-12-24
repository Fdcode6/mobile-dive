#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-policy.XXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -parse-as-library iOS/App/{LaunchName,Channel}.swift iOS/App/FlightPolicy.swift Tests/Flight/Policy.swift -o "$work/check"
"$work/check"
swiftc -parse-as-library iOS/App/{LaunchName,Channel,FlightPolicy,PhoneMove,RouterSetup,RouterModels,WakeWordEngine,UserMemory,AppNameMatcher,InstalledAppCatalog}.swift Tests/Flight/Moves.swift -o "$work/moves"
"$work/moves"
# Build 23 crashed on every notification tap. The async form of this callback
# finishes off the main thread, and iOS ends an app that does that.
if grep -A2 'didReceive response' iOS/App/SessionNotices.swift | grep -q async; then
    echo 'Answer notification taps with a completion handler on the main thread' >&2; exit 1
fi
