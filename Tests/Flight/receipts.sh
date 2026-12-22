#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/flight-ack.XXXXXXXX")
trap 'rm -r "$work"' EXIT
swiftc -parse-as-library iOS/App/TapReceipt.swift Tests/Flight/Receipts.swift -o "$work/test-receipts"
"$work/test-receipts"
# Exercise the production call site as well. Substitute only the C functions.
echo 'import Foundation' > "$work/Bridge.swift"
sed -n '/^final class TestRun:/,/^}$/p' iOS/App/FlightModel.swift >> "$work/Bridge.swift"
cat Tests/Flight/NativeBoundary.swift >> "$work/Bridge.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/TapReceipt.swift iOS/App/FlightOpening.swift "$work/Bridge.swift" -o "$work/test-boundary"
"$work/test-boundary"
# Failure catalogue, port choice and the real connection plan.
sed 's/DeveloperMode.enabled()/Optional(true)/' iOS/App/FlightConnector.swift > "$work/Connector.swift"
swiftc -swift-version 5 -parse-as-library iOS/App/{FlightOpening,FlightFault,FlightPort}.swift "$work/Connector.swift" Tests/Flight/Faults.swift -o "$work/test-faults"
"$work/test-faults"
