#!/bin/sh
# Restore missing public archives into a fresh checkout and validate before publishing.
set -eu
cd "$(dirname "$0")/.."
mkdir -p Website/installers
while read -r hash name; do
  case "$name" in Mobile-Dive-*-Mac-arm64.zip|Mobile-Dive-*-Mac-arm64.dmg) ;; *) exit 2 ;; esac
  case "$name" in */*) exit 2 ;; esac
  case "$name" in
    *.dmg) dir=Website/installers; origin=https://mobile-dive-downloads.vercel.app ;;
    *.zip) dir=Website/public/updates; origin=https://mobile-dive.web.app ;;
  esac
  if [ ! -f "$dir/$name" ]; then
    tmp=$(mktemp)
    trap 'rm -f "$tmp"' EXIT
    curl -fsSL --retry 3 "$origin/updates/$name" -o "$tmp"
    echo "$hash  $tmp" | shasum -a 256 -c -
    cp "$tmp" "$dir/$name"
    rm "$tmp"
    trap - EXIT
  fi
  echo "$hash  $dir/$name" | shasum -a 256 -c -
done <Website/SHA256SUMS
xcrun swift Phone/Live/Build/CheckUpdate.swift Phone/Live/Build/Info.plist Website/public/updates
python3 - <<'PY'
import hashlib, pathlib, re, xml.etree.ElementTree as ET
site = pathlib.Path('Website')
release = site/'public/updates'
manifest = (site/'SHA256SUMS').read_text().splitlines()
files = sorted(release.iterdir()) + sorted((site/"installers").glob("*.dmg"))
assert all(p.is_file() and not p.is_symlink() for p in files)
assert {p.name for p in files} == {'appcast.xml'} | {s.split()[1] for s in manifest}
item = ET.parse(release/'appcast.xml').find('channel/item/enclosure')
link = item.attrib['url'].removeprefix('https://mobile-dive.web.app')
assert link.endswith('.zip')
link = link[:-4] + '.dmg'
dmg = site/'installers'/pathlib.Path(link).name
assert dmg.is_file()
link = 'https://mobile-dive-downloads.vercel.app' + link
html = (site/'public/download.html').read_text()
for name in ('get', 'mac-link'):
    assert re.search(f'id="{name}"[^>]*href="{re.escape(link)}"', html)
assert re.search('id="iphone-link" href="https://testflight.apple.com/join/[A-Za-z0-9]+"',html)
assert html.count('https://testflight.apple.com/join/') == 2
import subprocess
subprocess.run(['xcrun', 'stapler', 'validate', dmg],check=True)
subprocess.run(['sh', 'Phone/Live/Build/DiskImage/check.sh', dmg, release/dmg.with_suffix('.zip').name],check=True)
print('Download links and release inventory verified')
PY
