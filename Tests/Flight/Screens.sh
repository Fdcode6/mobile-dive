#!/bin/bash
# Two screens, folds and turns, on pictures drawn here. No phone or network.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-screens.XXXXXXXX")
trap 'rm -r "$work"' EXIT
{
 echo 'import ImageIO'
 sed '$d' Tests/Flight/Screens.swift
 sed -n '/^    private struct Shape {/,/^    }$/p; /^    private func screen(/,/^    }$/p' iOS/App/Capture.swift | sed 's/^    private /    /'
 echo '}'
} > "$work/Screens.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{LaunchName,Channel,ScreenFrame,ScreenPose,SkydiveRenderer,PilotAction}.swift "$work/Screens.swift" -o "$work/check"
"$work/check"
