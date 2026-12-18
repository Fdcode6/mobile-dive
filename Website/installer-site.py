"""Build a static Mac installer site without any Git, credentials or waitlist backend."""
import json, shutil, sys
from pathlib import Path

base = Path(__file__).resolve().parent
out = Path(sys.argv[1]).resolve()
out.mkdir(parents=True, exist_ok=True)
if any(out.iterdir()):
    raise SystemExit('Choose a new empty staging folder')
public = base / 'public'
web = 'https://mobile-dive.web.app'
download = 'https://mobile-dive-downloads.vercel.app'
page = (public / 'download.html').read_text().replace('href="/"', f'href="{web}/"').replace('href="/privacy"', f'href="{web}/privacy"')
page = page.replace(download + '/updates/', '/updates/')
(out/'index.html').write_text(page)
for name in ['download.js','download.css','font.css','figtree.woff2','anybody.woff2','OFL.txt',
             'favicon.svg','icon.png','apple-touch-icon.png','mark.svg','orbit.svg',
             'mac-blue.webp','viewer-blue.webp','ready-blue.webp','session-blue.webp']:
    shutil.copyfile(public/name, out/name)
(out/'updates').mkdir()
for line in (base/'SHA256SUMS').read_text().splitlines():
    _, name = line.split()
    if name.endswith('.dmg'):
        shutil.copyfile(base/'installers'/name, out/'updates'/name)
headers = json.loads((base/'firebase.json').read_text())['hosting']['headers'][0]['headers']
(out/'vercel.json').write_text(json.dumps({'headers':[
    {'source':'/(.*)', 'headers': [h for h in headers if h['key'] != 'Cache-Control']},
    {'source':'/updates/:name*.dmg','headers':[
       {'key':'Content-Type','value':'application/x-apple-diskimage'},
       {'key':'Content-Disposition','value':'attachment'},
       {'key':'Cache-Control','value':'public, max-age=31536000, immutable'}]}
]}, indent=2))
