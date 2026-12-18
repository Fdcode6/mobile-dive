#!/bin/sh
# Usage: sh make.sh <notarized app zip> <new.dmg>
set -eu
here=$(CDPATH='' cd "$(dirname "$0")" && pwd)
test "$#" -eq 2 && test ! -e "$2" || exit 64
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -x -k "$1" "$work/payload"
app="$work/payload/Mobile Dive.app"
test -d "$app" && test ! -L "$app"
codesign --verify --deep --strict --all-architectures "$app"
spctl --assess --type execute -v "$app"
xcrun stapler validate "$app"
xcrun swift "$here/Background.swift" "$here/../../Design/Orb.png" "$work"
dmgbuild -s "$here/layout.py" -D "app=$app" -D "background=$work/Dive.png" 'Mobile Dive' "$2"
if [ -n "${DEVELOPER_ID_APPLICATION:-}" ]; then
  codesign --sign "$DEVELOPER_ID_APPLICATION" --timestamp --identifier io.github.pallavag.skydive.live.mac.dmg "$2"
  codesign --verify --strict "$2"
fi
hdiutil verify "$2"
