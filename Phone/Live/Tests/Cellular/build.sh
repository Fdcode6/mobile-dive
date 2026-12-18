#!/bin/sh
# Build a private copy from staged sources. No production sources or release settings change.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
mkdir -p "$root/build"
lab=$(mktemp -d "$root/build/cellular-lab.XXXXXXXX")
echo "$lab"
mkdir -p "$lab/iOS"
cd "$lab"
cp -R "$here/../../Shared" Shared
cp -R "$here/../../iOS/App" iOS/App
cp "$here/../../iOS/project.yml" iOS/
cp "$here/LocalHello.swift" "$here/Panel.swift" iOS/App
cd iOS
python3 - <<'PY'
from pathlib import Path
p = Path('App/Setup.swift')
s = p.read_text()
anchor = '                Section("Privacy and control")'
assert s.count(anchor) == 1
p.write_text(s.replace(anchor, '''                Section {
                    NavigationLink("Control diagnostics") { CellularPanel() }
                }.listRowBackground(DiveInk.panel)
''' + anchor))
PY
xcodegen generate
set -- CODE_SIGNING_ALLOWED=NO
if [ -n "${LAB_TEAM:-}" ]; then set -- "DEVELOPMENT_TEAM=$LAB_TEAM" CODE_SIGN_STYLE=Automatic; fi
xcodebuild -quiet -project SkydiveLive.xcodeproj -scheme SkydiveLive -configuration Debug -derivedDataPath "$lab/Derived" -destination 'generic/platform=iOS' "$@" build
echo "$lab/Derived/Build/Products/Debug-iphoneos/SkydiveLive.app"
