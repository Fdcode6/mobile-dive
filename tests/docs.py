"""Check repository-relative links and images offline, including filename case."""
import posixpath
import re
import subprocess
from pathlib import Path, PurePosixPath
from urllib.parse import unquote, urlsplit

files = set(subprocess.check_output(['git', 'ls-files', '-z']).decode().strip('\0').split('\0'))
targets = files | {str(p) for f in files for p in PurePosixPath(f).parents}
errors = []
for name in sorted(files):
    if not name.endswith('.md'):
        continue
    content = Path(name).read_text(encoding='utf-8')
    for raw in re.findall(r'(?:\]\(|(?:src|href)=")([^"\s)]+)', content):
        url = urlsplit(raw)
        if url.scheme or url.netloc or not url.path:
            continue
        resolved = posixpath.normpath(posixpath.join(posixpath.dirname(name), unquote(url.path)))
        if resolved not in targets:
            errors.append(f'{name} → {raw}')
if errors:
    raise SystemExit('Missing documentation targets\n' + '\n'.join(errors))
print('All local documentation targets found')
