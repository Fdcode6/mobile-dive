#!/bin/bash
# An isolated iOS simulator test. Run from any directory. No developer credentials.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="${1:-$here/../../../..}"
root="$(cd "$root" && pwd)"
test -f "$root/Phone/Live/iOS/App/Call.swift"
for command in xcrun xcodebuild xcodegen python3; do command -v "$command" >/dev/null; done
work="$(mktemp -d /tmp/mobile-dive-answers.XXXXXXXX)"
echo "QA outputs in $work"
cd "$work"
python3 "$here/prepare.py" "$root"
xcodegen generate
# Only ever boot, target or remove the simulator that this invocation created.
device="$(xcrun simctl create 'Mobile Dive Answer Lab' com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-2)"
[[ "$device" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]
cleanup() {
  xcrun simctl shutdown "$device" || :
  xcrun simctl delete "$device" || :
}
trap cleanup EXIT
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b > boot.log
xcrun simctl status_bar "$device" override --time 9:41 --cellularBars 4 --wifiBars 3 --batteryState discharging --batteryLevel 100
xcrun simctl ui "$device" appearance dark
result=0
xcodebuild -project AnswerLab.xcodeproj -scheme AnswerLab -configuration Debug \
 -destination "platform=iOS Simulator,id=$device" -derivedDataPath "$work/Derived" \
 -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
 -resultBundlePath "$work/QA.xcresult" test > QA.log 2>&1 || result=$?
tail -16 QA.log
if [[ -d QA.xcresult ]]; then
  xcrun xcresulttool export attachments --path QA.xcresult --output-path raw --filter '*.png'
fi
container="$(xcrun simctl get_app_container "$device" "$(cat bundle)" data)"
cp "$container/Documents/"{events.log,live-status.json} .
python3 "$here/verify.py"
exit "$result"
