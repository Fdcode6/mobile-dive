#!/bin/sh
# Restore missing public archives into a fresh checkout and validate before publishing.
set -eu
cd "$(dirname "$0")/.."
dir=Website/public/updates
while read -r hash name; do
  case "$name" in Mobile-Dive-*-Mac-arm64.zip) ;; *) exit 2 ;; esac
  case "$name" in */*) exit 2 ;; esac
  if [ ! -f "$dir/$name" ]; then
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    curl -fsSL --retry 3 "https://mobile-dive.web.app/updates/$name" -o "$tmp"
    echo "$hash  $tmp" | shasum -a 256 -c -
    cp "$tmp" "$dir/$name"
    rm "$tmp"
    trap - EXIT
  fi
  echo "$hash  $dir/$name" | shasum -a 256 -c -
done <Website/SHA256SUMS
xcrun swift Phone/Live/Build/CheckUpdate.swift Phone/Live/Build/Info.plist "$dir"
python3 - <<'PY'
import hashlib, pathlib, re, xml.etree.ElementTree as ET
site = pathlib.Path('Website')
release = site/'public/updates'
manifest = (site/'SHA256SUMS').read_text().splitlines()
files = sorted(release.iterdir())
assert all(p.is_file() and not p.is_symlink() for p in files)
assert {p.name for p in files} == {'appcast.xml'} | {s.split()[1] for s in manifest}
item = ET.parse(release/'appcast.xml').find('channel/item/enclosure')
link = item.attrib['url'].removeprefix('https://mobile-dive.web.app')
html = (site/'public/download.html').read_text()
for name in ('get', 'mac-link'):
    assert re.search(f'id="{name}"[^>]*href="{re.escape(link)}"', html)
assert re.search('id="iphone-link" href="https://testflight.apple.com/join/[A-Za-z0-9]+"',html)
assert html.count('https://testflight.apple.com/join/') == 2
print('Download links and release inventory verified')
PY
