"""Offline fixtures for the two LAN channels. No servers or TV connections."""
import hashlib
import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
from zipfile import ZipFile

if __package__:
    from . import bundle_living, serve
else:
    import bundle_living
    import serve


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.helper = root / "helper.apk"
        self.player = root / "player.apk"
        self.snapshot = root / "lan-release.zip"
        self.backup = self.snapshot.with_suffix(".previous.zip")
        self.files = {serve.ASSISTANT: self.helper, serve.GHOSTEN: self.player}
        self.signers = serve.SIGNERS.copy()
        self.reports = {
            serve.ASSISTANT: (
                "package: name='local.hometv' versionCode='20409' versionName='1.0.0'\n"
                "application-label:'更新助手'\n"
                "leanback-launchable-activity: name='local.hometv.MainActivity'\n"
                "uses-permission: name='android.permission.REQUEST_INSTALL_PACKAGES'\n"
                "uses-permission: name='android.permission.UPDATE_PACKAGES_WITHOUT_USER_ACTION'\n"
            ),
            serve.GHOSTEN: (
                "package: name='com.ghosten.player' versionCode='20407' versionName='2.4.7'\n"
                "application-label:'Ghosten Player'\n"
                "leanback-launchable-activity: name='com.ghosten.player.MainActivity'\n"
                "native-code: 'armeabi-v7a'\n"
            ),
        }
        self.make_apk(serve.ASSISTANT)
        self.make_apk(serve.GHOSTEN, "armeabi-v7a")
        self.enterContext(patch.multiple(serve, APK=self.helper, PUBLISHED=self.snapshot, output=self.tool))
        self.enterContext(patch("builtins.print"))

    def make_apk(self, package, abi=None):
        with ZipFile(self.files[package], "w") as out:
            out.writestr("package", package)
            if abi:
                for name in ("libapi.so", "libapp.so", "libflutter.so"):
                    out.writestr(f"lib/{abi}/{name}", b"fixture")

    def tool(self, *args):
        with ZipFile(args[-1]) as apk:
            package = apk.read("package").decode()
        if "--print-certs" in args:
            return "Signer #1 certificate SHA-256 digest: " + self.signers[package]
        return self.reports[package]

    def test_verify_only_never_publishes(self):
        serve.publish(self.player, verify_only=True)
        self.assertFalse(self.snapshot.exists())

    def living_fixture(self):
        living = self.helper.parent / "tv.apk"
        self.files[serve.LIVING] = living
        self.reports[serve.LIVING] = (
            "package: name='local.ghosten.living' versionCode='1' versionName='0.1.0'\n"
            "application-label:'Ghosten 预览版'\n"
            "leanback-launchable-activity: name='com.ghosten.player.LivingActivity'\n"
        )
        self.make_apk(serve.LIVING, "armeabi-v7a")
        self.enterContext(patch.object(bundle_living, "ASSETS", living.parent / "assets"))
        return living

    def test_embedded_tv_stays_off_the_wire_as_a_separate_channel(self):
        source = self.living_fixture()
        bundle_living.prepare(source)
        with ZipFile(self.helper, "a") as helper:
            for path in bundle_living.ASSETS.iterdir():
                helper.write(path, "assets/" + path.name)
        bundle_living.check(source)
        serve.publish(self.player)
        self.assertEqual(serve.ROUTES, {"/latest.json", "/HomeTV.apk", "/player.json", "/player.apk"})
        with ZipFile(self.snapshot) as snapshot:
            self.assertEqual(len(snapshot.namelist()), 4)
            with ZipFile(io.BytesIO(snapshot.read("HomeTV.apk"))) as helper:
                self.assertEqual(helper.read("assets/living.apk"), source.read_bytes())
        bundle_living.prepare(None)
        self.assertFalse(list(bundle_living.ASSETS.iterdir()))
        with self.assertRaisesRegex(ValueError, "Unexpected living APK"):
            bundle_living.check(None)
        self.make_apk(serve.ASSISTANT)
        bundle_living.check(None)

    def test_tv_abi_identity_activity_and_version_are_pinned(self):
        source = self.living_fixture()
        with patch.dict(self.signers, {serve.LIVING: self.signers[serve.GHOSTEN]}):
            with self.assertRaisesRegex(ValueError, "signer"):
                bundle_living.prepare(source)
        for old, new in (("local.ghosten.living", "local.hometv"), ("LivingActivity", "MainActivity"),
                         ("versionCode='1'", "versionCode='0'"), ("0.1.0", "demo")):
            with patch.dict(self.reports, {serve.LIVING: self.reports[serve.LIVING].replace(old, new)}):
                with self.assertRaises(ValueError):
                    bundle_living.prepare(source)
        for abi in (None, "arm64-v8a"):
            self.make_apk(serve.LIVING, abi)
            with self.assertRaises(ValueError):
                bundle_living.prepare(source)

    def test_bad_nested_metadata_never_reaches_publication(self):
        source = self.living_fixture()
        info, data = serve.verify(source, serve.LIVING)
        for update in [None, {"versionCode": 2}, {"versionName": "0.2.0"}, {"package": serve.ASSISTANT},
                       {"size": len(data) - 1}, {"sha256": "0" * 64}]:
            self.make_apk(serve.ASSISTANT)
            with ZipFile(self.helper, "a") as helper:
                helper.writestr("assets/living.apk", data)
                if update:
                    helper.writestr("assets/living.json", json.dumps(info | update))
            with self.assertRaises(ValueError):
                serve.publish(self.player)
            self.assertFalse(self.snapshot.exists())

    def test_snapshot_routes_are_compatible_and_independent(self):
        serve.publish(self.player)
        with ZipFile(self.snapshot) as archive:
            self.assertEqual(set(archive.namelist()), {"latest.json", "HomeTV.apk", "player.json", "player.apk"})
            for package, (manifest, payload) in serve.CHANNELS.items():
                source = self.files[package].read_bytes()
                self.files[package].write_bytes(b"new files")
                info = json.loads(archive.read(manifest))
                self.assertEqual(set(info), {"package", "versionCode", "versionName", "size", "sha256"})
                self.assertEqual(info["package"], package)
                self.assertEqual(info["versionCode"], 20409 if package == serve.ASSISTANT else 20407)
                self.assertEqual(info["size"], len(source))
                self.assertEqual(info["sha256"], hashlib.sha256(source).hexdigest())
                self.assertEqual(archive.read(payload), source)

    def test_wrong_key_preserves_both_channels(self):
        serve.publish(self.player)
        old = self.snapshot.read_bytes()
        for package in self.files:
            with patch.dict(self.signers, {package: "0" * 64}):
                with self.assertRaisesRegex(ValueError, "signer"):
                    serve.publish(self.player)
            self.assertEqual(self.snapshot.read_bytes(), old)

    def test_wrong_package_debug_no_tv_missing_permissions_and_name_rejected(self):
        for package, report in self.reports.copy().items():
            bad = [report.replace(package, "other.package"), report + "application-debuggable\n",
                   report.replace("leanback-launchable", "launchable"), report.replace("2040", "1030")]
            if package == serve.ASSISTANT:
                bad.extend([report.replace("更新助手", "HomeTV"), report.replace("UPDATE_PACKAGES", "OTHER")])
            for text in bad:
                with self.subTest(report=text), patch.dict(self.reports, {package: text}):
                    with self.assertRaises(ValueError):
                        serve.publish(self.player)
                    self.assertFalse(self.snapshot.exists())

    def test_arm64_only_and_missing_player_libraries_rejected(self):
        for abi in ("arm64-v8a", None):
            self.make_apk(serve.GHOSTEN, abi)
            with self.assertRaises(ValueError):
                serve.publish(self.player)
        self.make_apk(serve.GHOSTEN, "armeabi-v7a")
        self.make_apk(serve.ASSISTANT, "arm64-v8a")
        with self.assertRaises(ValueError):
            serve.publish(self.player)

    def test_either_version_rollback_leaves_current_and_previous_intact(self):
        serve.publish(self.player)
        first = self.snapshot.read_bytes()
        self.reports[serve.ASSISTANT] = self.reports[serve.ASSISTANT].replace("20409", "20410")
        self.reports[serve.GHOSTEN] = self.reports[serve.GHOSTEN].replace("20407", "20408")
        serve.publish(self.player)
        latest = self.snapshot.read_bytes()
        serve.publish(self.player)  # Restarting the server must preserve the previous distinct release.
        self.assertEqual(self.backup.read_bytes(), first)
        for package, high, low in ((serve.ASSISTANT, "20410", "20409"), (serve.GHOSTEN, "20408", "20407")):
            with patch.dict(self.reports, {package: self.reports[package].replace(high, low)}):
                with self.assertRaisesRegex(ValueError, "rollback"):
                    serve.publish(self.player)
            self.assertEqual(self.snapshot.read_bytes(), latest)
            self.assertEqual(self.backup.read_bytes(), first)

    def test_interrupted_write_does_not_replace_live_release(self):
        serve.publish(self.player)
        initial = self.snapshot.read_bytes()
        self.reports[serve.ASSISTANT] = self.reports[serve.ASSISTANT].replace("20409", "20410")
        with patch.object(ZipFile, "writestr", side_effect=OSError("storage unavailable")):
            with self.assertRaises(OSError):
                serve.publish(self.player)
        self.assertEqual(self.snapshot.read_bytes(), initial)

    def test_publishing_is_exclusive_and_recovers_after_contention(self):
        with serve.publisher_lock():
            with self.assertRaises(OSError):
                serve.publish(self.player)
        self.assertFalse(self.snapshot.exists())
        serve.publish(self.player)
        self.assertTrue(self.snapshot.exists())

    def test_only_home_subnet_and_four_routes(self):
        request = Mock()
        self.assertTrue(serve.Server.verify_request(None, request, ("192.168.0.114", 10000)))
        self.assertFalse(serve.Server.verify_request(None, request, ("192.168.1.114", 10000)))
        serve.publish(self.player)
        for path in ("/player.json", "/player.apk", "/latest.json", "/HomeTV.apk", "/../player.apk", "/"):
            handler = Mock(path=path, wfile=io.BytesIO())
            serve.Handler.do_GET(handler)
            if path in ("/../player.apk", "/"):
                handler.send_error.assert_called_once_with(404)
            else:
                handler.send_response.assert_called_once_with(200)
                with ZipFile(self.snapshot) as archive:
                    self.assertEqual(handler.wfile.getvalue(), archive.read(path[1:]))
