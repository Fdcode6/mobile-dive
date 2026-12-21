#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/mobile-dive-session.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
# Compile the actual event handler, input delivery and cursor fence with local
# stand-ins for WebRTC and the phone. No screen sharing, login or network.
{
 sed '$d' Tests/Flight/SessionChecks.swift
 sed -n '/^    func fence()/,/^    }$/p; /^    private func handle(/,/^    }$/p' iOS/App/PhoneSession.swift
 sed -n '/^    private func deliver(/,/^    }$/p' iOS/App/FlightLive.swift | sed 's/private func deliver/func deliver/'
 echo '}'
} > "$work/Session.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LaunchName,Channel,ScreenFrame,FlightPolicy,ScreenScope,PilotAction}.swift "$work/Session.swift" -o "$work/check"
"$work/check"
