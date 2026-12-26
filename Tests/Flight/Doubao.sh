#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/doubao-checks.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -parse-as-library -lz \
  iOS/Shared/CallControl.swift \
  iOS/App/{LaunchName,Channel,FlightPolicy,PhoneMove,RouterSetup,RouterModels,DoubaoProtocol,ModelStream,UsageBilling,ChatHistory,ScreenPatch,ScreenOCR,PhotoLibraryContext,OperationGuard,UserMemory,WakeWordEngine,AppNameMatcher,InstalledAppCatalog,ExecutionLogStore}.swift \
  iOS/App/TaskNotebook.swift Tests/Flight/DoubaoChecks.swift -o "$work/doubao"
"$work/doubao"
