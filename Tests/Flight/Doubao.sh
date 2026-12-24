#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/doubao-checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library -lz \
  iOS/App/{LaunchName,Channel,FlightPolicy,PhoneMove,RouterSetup,RouterModels,DoubaoProtocol,ModelStream,UsageBilling,ChatHistory,ScreenPatch,OperationGuard,UserMemory,WakeWordEngine,AppNameMatcher,InstalledAppCatalog,ExecutionLogStore}.swift \
  Tests/Flight/DoubaoChecks.swift -o "$work/doubao"
"$work/doubao"
