#!/usr/bin/env python3
"""Prepare an immutable Nginx Flutter release; no service changes."""
import hashlib
import json
import pathlib
import re
import sys
import tarfile

archive, destination, name, sha = sys.argv[1:]
assert re.fullmatch(r'(owner|admin)-erp-\d{8}T\d{6}Z-[a-f0-9]{12}', name)
root = pathlib.Path(destination)
assert not root.exists(), 'Staging directory already exists'
root.mkdir(mode=0o700)
with tarfile.open(archive, 'r:gz') as bundle:
    for member in bundle.getmembers():
        target = (root / member.name).resolve()
        assert target.is_relative_to(root.resolve()), 'Unsafe archive path'
        assert member.isfile() or member.isdir(), 'Links/devices are forbidden'
    bundle.extractall(root)
metadata = json.loads((root / 'release.json').read_text())
assert metadata['sourceCommit'] == sha
assert metadata['release'] == name
assert metadata['mainDartJsSha256'] == hashlib.sha256((root / 'main.dart.js').read_bytes()).hexdigest()
base = '/_releases/' + name + '/'
bootstrap = root / 'flutter_bootstrap.js'
text = bootstrap.read_text()
assert text.count('_flutter.loader.load({') == 1, 'Unsupported Flutter bootstrap'
text = re.sub(r'serviceWorkerSettings:\s*\{[^}]*\}\s*,?', '', text)
config = dict(entrypointBaseUrl=base, assetBase=base, canvasKitBaseUrl=base+'canvaskit/')
text = text.replace('_flutter.loader.load({', '_flutter.loader.load({config:'+json.dumps(config)+',', 1)
bootstrap.write_text(text)
index = root / 'index.html'
html = index.read_text()
assert '<base href="/">' in html
assert 'src="flutter_bootstrap.js"' in html
html = html.replace('src="flutter_bootstrap.js"', 'src="'+base+'flutter_bootstrap.js"')
html = html.replace('href="favicon.png"', 'href="'+base+'favicon.png"')
html = html.replace('</head>', '<script>if("serviceWorker" in navigator){navigator.serviceWorker.getRegistrations().then(rs=>rs.forEach(r=>r.unregister()));}</script></head>')
index.write_text(html)
