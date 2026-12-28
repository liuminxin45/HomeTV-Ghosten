import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

import serve


class PublisherTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        paths = patch.multiple(serve, APK=root / 'input.apk', PUBLISHED=root / 'published.zip')
        paths.start()
        self.addCleanup(paths.stop)
        self.binary = self.make_apk()
        self.certificate = 'Signer #1 certificate SHA-256 digest: ' + serve.SIGNER
        self.report = ("package: name='local.hometv' versionCode='11' versionName='0.4.0'\n"
                       "application-label:'Ghosten Player'\n"
                       "leanback-launchable-activity: name='com.ghosten.player.MainActivity'\n"
                       "uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'\n"
                       "uses-permission: name='android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION'\n")
        cli = patch.object(serve.subprocess, 'check_output', side_effect=self.tool)
        cli.start()
        self.addCleanup(cli.stop)

    def make_apk(self, abi='armeabi-v7a'):
        with ZipFile(serve.APK, 'w') as out:
            for name in ('libapi.so', 'libapp.so', 'libflutter.so'):
                out.writestr(f'lib/{abi}/{name}', b'fixture')
        return serve.APK.read_bytes()

    def tool(self, args):
        return (self.certificate if '--print-certs' in args else self.report).encode()

    def test_published_bytes_and_metadata_are_a_single_snapshot(self):
        serve.publish()
        serve.APK.write_bytes(b'different build')
        with ZipFile(serve.PUBLISHED) as snapshot:
            info = json.loads(snapshot.read('latest.json'))
            self.assertEqual(snapshot.read('HomeTV.apk'), self.binary)
            self.assertEqual(info['size'], len(self.binary))
            self.assertEqual(info['sha256'], hashlib.sha256(self.binary).hexdigest())
            self.assertEqual(info['versionCode'], 11)

    def test_wrong_key_preserves_previous_release(self):
        serve.publish()
        old = serve.PUBLISHED.read_bytes()
        self.certificate = 'Signer #1 certificate SHA-256 digest: ' + '0' * 64
        with self.assertRaises(ValueError):
            serve.publish()
        self.assertEqual(old, serve.PUBLISHED.read_bytes())

    def test_foreign_packages_debug_and_missing_permissions_are_rejected(self):
        original = self.report
        for bad in (original.replace('local.hometv', 'com.ghosten.player'),
                    original.replace('Ghosten Player','HomeTV'), original + 'application-debuggable',
                    original.replace('UPDATE_PACKAGES', 'OTHER'),
                    original.replace('leanback-launchable-activity', 'launchable-activity')):
            self.report = bad
            with self.assertRaises(ValueError):
                serve.publish()
        self.assertFalse(serve.PUBLISHED.exists())

    def test_arm64_only_is_rejected(self):
        self.make_apk('arm64-v8a')
        with self.assertRaises(KeyError):
            serve.publish()

    def test_expected_version_is_enforced(self):
        with self.assertRaises(ValueError):
            serve.verified(['0.4.1', '12'])
