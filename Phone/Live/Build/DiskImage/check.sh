#!/bin/sh
# Compare the actual Finder install payload with the matching signed Sparkle release.
set -eu
test "$#" -eq 2 || exit 64
dmg="$1"
zip="$2"
tmp=$(mktemp -d)
mp=$(mktemp -d)
mounted=0
cleanup() {
  if [ "$mounted" = 1 ]; then diskutil eject "$mp" || return; fi
  rmdir "$mp" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT
hdiutil verify "$dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$mp" "$dmg"
mounted=1
test "$(readlink "$mp/Applications")" = /Applications
test -f "$mp/.DS_Store"
test -f "$mp/.background.tiff"
test ! -L "$mp/Mobile Dive.app"
ditto -x -k "$zip" "$tmp/zip"
ditto "$mp/Mobile Dive.app" "$tmp/copied/Mobile Dive.app"
app="$tmp/copied/Mobile Dive.app"
python3 - "$tmp/zip/Mobile Dive.app" "$app" <<'PYTHON'
from pathlib import Path
import os, sys, hashlib
def contents(root):
    return {p.relative_to(root): ('link', os.readlink(p)) if p.is_symlink()
            else ('file', hashlib.sha256(p.read_bytes()).digest()) if p.is_file()
            else ('dir', None) for p in root.rglob('*')}
if contents(Path(sys.argv[1])) != contents(Path(sys.argv[2])):
    raise SystemExit('App payload differs from the Sparkle ZIP')
print('All app files and framework links match the ZIP')
PYTHON
codesign --verify --strict --deep --all-architectures "$app"
xcrun stapler validate "$app"
spctl --assess --type execute -vv "$app"
syspolicy_check distribution "$app"
