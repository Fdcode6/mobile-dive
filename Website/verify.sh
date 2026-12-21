#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'PY'
import json,pathlib,re
from html.parser import HTMLParser
root=pathlib.Path('public')
class Check(HTMLParser):
 def handle_starttag(self,tag,attrs):
  for k,v in attrs:
   if k in ('src','href') and v.startswith('/') and v!='/':
    p=root/v[1:]
    assert p.is_file() or p.with_suffix('.html').is_file(),v
for f in ('privacy','index'):
 text=(root/(f+'.html')).read_text()
 Check().feed(text)
 assert not re.search(r'Mac app|\.dmg|\.zip|Dive Flight|Tailscale',text,re.I)
assert 'https://testflight.apple.com/join/v1aUvTQM' in (root/'index.html').read_text()
assert all((root/(name+'.webp')).stat().st_size>4096 for name in ('ready','listening','reply'))
assert json.load(open('firebase.json'))['hosting']['public']=='public'
PY
# Preserve the signed feed for people still on the old release.
cd public/updates
read -r sha file < ../../legacy.sha256
test "$file" = Mobile-Dive-1.0-11-Mac-arm64.zip
if [[ ! -s "$file" ]]; then
  tmp=$(mktemp)
  trap 'rm -f "$tmp"' EXIT
  curl -fLsS "https://mobile-dive.web.app/updates/$file" -o "$tmp"
  echo "$sha  $tmp" | shasum -a 256 -c -
  mv "$tmp" "$file"
fi
shasum -a 256 -c ../../legacy.sha256
