#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
# Full, interaction-driven suite: bash Tests/Flight/run.sh
# Fast stills: bash Tests/Flight/run.sh --preview guest ready paired listening reply
mode=tests
if [[ "${1:-}" == "--preview" ]]; then
    mode=preview
    shift
    if [[ $# == 0 ]]; then
        set -- guest paired prepare preparing finished connect ready warming listening reply
    fi
    for state in "$@"; do
        case "$state" in
            guest|paired|prepare|preparing|signing|installing|verifying|finished|connect|ready|warming|sharing|listening|question|asking|reply|interrupted|reconnect|fault-[1-7][0-9]|tap-fault|report) ;;
            *) echo "Unknown preview state: $state" >&2; exit 2 ;;
        esac
    done
    mkdir -p build/TestFlight/bright/qa
    d=$(mktemp -d "$PWD/build/TestFlight/bright/qa/stills.XXXXXXXX")
elif [[ $# == 0 ]]; then
    mkdir -p build/TestFlight
    d=$(mktemp -d "$PWD/build/TestFlight/ui.XXXXXXXX")
else
    echo 'Usage: bash Tests/Flight/run.sh [--preview [state ...]]' >&2
    exit 2
fi
echo "Flight UI logs and screenshots in $d"
# Only stage the actual views and local test model. Never pull in the live
# account client, WebRTC, developer services or the native input library.
mkdir "$d/App" "$d/Checks"
cp Tests/Flight/Check.swift "$d/Checks/"
cp iOS/App/{TaskNotebook,TaskNotebookViews}.swift "$d/App/"
cp iOS/App/{App,AppLang,Brain,ModelStream,UsageBilling,UsageBillingViews,ChatHistory,RouterSetup,RouterModels,YourAIPage,DoubaoPage,TapReceipt,LiveView,Page,SettingsPage,HelpPage,BetterVoice,StartAction,FlightGuide,FlightOpening,FlightFault,FaultView,FlightStyle,FlightSupport,OwnerAsk,ScreenPose,StartGate}.swift Tests/Flight/LiveDouble.swift "$d/App/"
cp -R iOS/App/zh-Hans.lproj "$d/App/"
cp iOS/App/{Voice*.swift,*.metal} "$d/App/"
sed -n '/^enum SoloPhase /p' iOS/App/Consent.swift > "$d/App/Phase.swift"
grep -q 'enum SoloPhase' "$d/App/Phase.swift"
cp -R iOS/App/Assets.xcassets "$d/App/"
python3 - "$d" <<'PY'
import sys,pathlib
p=pathlib.Path(sys.argv[1])
s=pathlib.Path('iOS/App/FlightModel.swift').read_text()
a=s.rindex('\n',0,s.index('enum PairStore'))+1
b=s.index('@MainActor final class FlightModel')
(p/'App/Model.swift').write_text(s[:a]+pathlib.Path('Tests/Flight/Services.swift').read_text()+'\n'+s[b:])
PY
cd "$d"
cat >project.yml <<'YAML'
name: FlightTests
options:
  deploymentTarget:
    iOS: '27.0'
settings:
  base:
    SUPPORTED_PLATFORMS: iphonesimulator
    TARGETED_DEVICE_FAMILY: '1'
    GENERATE_INFOPLIST_FILE: YES
    SWIFT_VERSION: '5.0'
    SWIFT_STRICT_CONCURRENCY: minimal
targets:
  Flight:
    type: application
    platform: iOS
    sources: [App]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: local.divelab.uitest.flight
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
        INFOPLIST_KEY_UILaunchScreen_Generation: YES
        INFOPLIST_KEY_UIApplicationSceneManifest_Generation: YES
  Checks:
    type: bundle.ui-testing
    platform: iOS
    sources: [Checks]
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: local.divelab.uitest.touch
        TEST_TARGET_NAME: Flight
    dependencies:
      - target: Flight
schemes:
  FlightTests:
    build:
      targets:
        Flight: all
    test:
      targets: [Checks]
YAML
xcodegen generate >/dev/null
# FLIGHT_SIM_ID is opt-in for --preview only. Never address a "booted"
# alias, an attached iPhone, or the release app.
if [[ "$mode" == preview && -n "${FLIGHT_SIM_ID:-}" ]]; then
    sim="$FLIGHT_SIM_ID"
    xcrun simctl list devices --json | python3 -c '
import json,re,sys
uid=sys.argv[1]
if not re.fullmatch(r"[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}",uid):
    sys.exit("Supply an explicit iPhone simulator UUID in FLIGHT_SIM_ID")
for runtime,devices in json.load(sys.stdin)["devices"].items():
    if not runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-27-"):
        continue
    for device in devices:
        if (device.get("udid","").upper()==uid.upper() and device.get("isAvailable")
            and device.get("state")=="Booted" and ".iPhone-" in device.get("deviceTypeIdentifier","")):
            sys.exit(0)
sys.exit("FLIGHT_SIM_ID must identify a booted iOS 27 iPhone simulator")' "$sim"
    echo "Reusing supplied simulator $sim"
else
    sim=$(xcrun simctl create 'Flight isolated touch check' "${FLIGHT_SIM_DEVICE:-com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro}" com.apple.CoreSimulator.SimRuntime.iOS-27-2)
    cleanupFlightSim(){
        xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true
        xcrun simctl delete "$sim" || true
    }
    trap cleanupFlightSim EXIT
    xcrun simctl boot "$sim"
    xcrun simctl bootstatus "$sim" >boot.log
    xcrun simctl status_bar "$sim" override --time '9:41' --dataNetwork wifi --wifiBars 3 \
        --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 >status.log 2>&1 || true
    if [[ -n "${FLIGHT_SIM_TEXT:-}" ]]; then
        xcrun simctl ui "$sim" content_size "$FLIGHT_SIM_TEXT"
    fi
fi
if [[ "$mode" == preview ]]; then
    # This branch installs a test-only app on the validated simulator above.
    # The interaction suite below handles sheets and target taps.
    mkdir screenshots
    xcodebuild -scheme FlightTests -project FlightTests.xcodeproj -configuration Debug \
        -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$d/Derived" \
        CODE_SIGNING_ALLOWED=NO build >build.log 2>&1 || {
            grep -E 'error:|BUILD FAILED' build.log | tail -12 | cut -c1-210 || true
            exit 1
        }
    xcrun simctl install "$sim" "$d/Derived/Build/Products/Debug-iphonesimulator/Flight.app"
    for state in "$@"; do
        echo "Capturing $state"
        args=(--test-preview "$state")
        case "$state" in
            guest) ;;
            connect) args+=(--test-paired) ;;
            tap-fault) args=(--test-paired --test-tap-fault --test-open-tap) ;;
            report) args=(--test-paired --test-signed-in --test-preview fault-31 --test-open-report) ;;
            *) args+=(--test-paired --test-signed-in) ;;
        esac
        xcrun simctl launch --terminate-running-process "$sim" local.divelab.uitest.flight "${args[@]}" >>launch.log
        sleep "${FLIGHT_PREVIEW_PAUSE:-2}"
        xcrun simctl io "$sim" screenshot "$d/screenshots/$state.png" > /dev/null
        test -s "$d/screenshots/$state.png"
    done
    echo "Preview stills in $d/screenshots"
    exit 0
fi
result_code=0
xcodebuild -scheme FlightTests -project FlightTests.xcodeproj -configuration Debug -destination "platform=iOS Simulator,id=$sim" -derivedDataPath "$d/Derived" -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO test >test.log 2>&1 || {
    result_code=1
    grep -E 'error:|TEST FAILED|Failing tests|failed:|^Test Case' test.log |tail -9|cut -c1-188 || true
    xcrun simctl io "$sim" screenshot "$d/fail.png" >/dev/null 2>&1 || true
}
result=$(ls -td "$d"/Derived/Logs/Test/*.xcresult | head -1)
xcrun xcresulttool export attachments --path "$result" --output-path "$d/att" >"$d/export.log"
python3 - <<'PY'
from pathlib import Path
import json,shutil,re
p=Path('att')
out=Path('screenshots')
out.mkdir()
for test in json.loads((p/'manifest.json').read_text()):
    for item in test['attachments']:
        name=item.get('suggestedHumanReadableName','')
        match=re.search('flight-([a-z-]+)',name)
        if match and item['exportedFileName'].endswith('.png'):
            shutil.copyfile(p/item['exportedFileName'],out/(match.group(1)+'.png'))
print('Screenshots', sorted(f.name for f in out.glob('*.png')))
PY
if [[ "$result_code" != 0 ]]; then exit "$result_code"; fi
for state in guest help connect openrouter asking question settings tap target fault report reconnect ready sharing; do
    test -s "screenshots/$state.png" || { echo "Missing screenshot: $state" >&2; exit 1; }
done
grep -E '^Test Case .* passed|TEST SUCCEEDED|Executed [[:digit:]]+ test|Invalid frame dimension' test.log >results.txt
cat results.txt
