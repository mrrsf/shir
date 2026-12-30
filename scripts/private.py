#!/usr/bin/env python3
"""Puts Shir's own servers and keys into a copy of the source, just before it's built and signed.

The public code only has stand-ins (something.shir.invalid, shir-project, shir-web-key, shir-team-id), so a copy built
from it has no accounts, syncing, server features or updates. The real ones are in the repository secret SHIR_PRIVATE,
or in ~/shir-private/private.json. Never commit a tree this has run on.
  private.py [FOLDER]"""
import json, os, re, subprocess, sys
root = sys.argv[1] if len(sys.argv) > 1 else '.'
text = os.environ.get('SHIR_PRIVATE') or (open(os.path.expanduser('~/shir-private/private.json')).read() if os.path.exists(os.path.expanduser('~/shir-private/private.json')) else '')
if not text: sys.exit("Shir's servers aren't here: this would be a build without them.")
real = json.loads(text); left = re.compile(rb'[a-z]+\.shir\.invalid|shir-web-key|shir-team-id|shir-project')
if os.environ.get('GITHUB_ACTIONS'):
    for v in real.values(): print('::add-mask::' + v)
n = 0
for d, dirs, files in os.walk(root):
    dirs[:] = [x for x in dirs if x not in ('.git', '.build', 'node_modules', '__pycache__')]
    for f in files:
        p = os.path.join(d, f)
        if f == 'private.py' or os.path.islink(p) or not f.endswith(('.swift', '.kt', '.kts', '.yml', '.sh', '.json', '.firebaserc', '.js', '.md')): continue
        b = open(p, 'rb').read(); c = b
        for k, v in real.items(): c = c.replace(k.encode(), v.encode())
        m = left.search(c)
        if m: sys.exit(f'{p}: nothing known for {m.group().decode()}')
        if c != b: open(p, 'wb').write(c); n += 1
if not n: sys.exit('Nothing to put in: is this the right folder?')
print(f"Shir's own servers are in ({n} files)")
