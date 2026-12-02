"""Release staging contract tests; only temporary files, no services."""
import hashlib
import io
import json
import pathlib
import subprocess
import sys
import tarfile
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).with_name('stage-web-release.py')
SHA = 'a' * 40
NAME = 'owner-erp-20261201T120000Z-' + SHA[:12]


class WebReleaseTest(unittest.TestCase):
    def run_staging(self, extra=None):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        js = b'console.log("fixture");'
        files = {
            'main.dart.js': js,
            'index.html': b'<head><base href="/"></head><script src="flutter_bootstrap.js"></script>',
            'flutter_bootstrap.js': b'_flutter.loader.load({serviceWorkerSettings:{serviceWorkerVersion:"1"}});',
            'release.json': json.dumps(dict(sourceCommit=SHA, release=NAME, mainDartJsSha256=hashlib.sha256(js).hexdigest())).encode(),
        }
        archive = self.root/'web.tar.gz'
        with tarfile.open(archive, 'w:gz') as output:
            for name, content in files.items():
                info = tarfile.TarInfo(name)
                info.size = len(content)
                output.addfile(info, io.BytesIO(content))
            if extra is not None:
                output.addfile(extra)
        return subprocess.run([sys.executable, str(SCRIPT), str(archive), str(self.root/'stage'), NAME, SHA], capture_output=True, text=True)

    def test_immutable_paths_and_manifest(self):
        result = self.run_staging()
        self.assertEqual(result.returncode, 0, result.stderr)
        base = '/_releases/' + NAME + '/'
        self.assertIn(base+'flutter_bootstrap.js', (self.root/'stage/index.html').read_text())
        bootstrap = (self.root/'stage/flutter_bootstrap.js').read_text()
        self.assertIn('"assetBase": "'+base+'"', bootstrap)
        self.assertNotIn('serviceWorkerSettings', bootstrap)
        self.assertEqual(json.loads((self.root/'stage/release.json').read_text())['sourceCommit'], SHA)

    def test_parent_path_is_rejected(self):
        result = self.run_staging(tarfile.TarInfo('../escape'))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse((self.root/'escape').exists())

    def test_symlink_is_rejected(self):
        link = tarfile.TarInfo('link')
        link.type = tarfile.SYMTYPE
        link.linkname = '/etc/passwd'
        self.assertNotEqual(self.run_staging(link).returncode, 0)


if __name__ == '__main__':
    unittest.main()
