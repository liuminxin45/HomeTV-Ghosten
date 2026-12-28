"""Synthetic Android and queue fault injection, deliberately no real ADB."""

from dataclasses import replace
import io
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from . import tv_guard as guard, tv_lab as lab, tv_lab_device as device, tv_preview

FIXTURE = """test-device
34
false
false
cpu  0 0 0 50 0 0 0 0
MemAvailable: 810000 kB
  mWakefulness=Awake
  lastUserActivityTime=13456 (260000 ms ago)
  mCurrentFocus=Window{abc local.ghosten.living/com.ghosten.player.LivingActivity
Audio Focus stack entries (last is top of stack):
PlaybackActivityMonitor dump time:
  players:
RecordActivityMonitor dump time:
riid 10; active? true
OEM_HOTWORD
  Sessions Stack - have 2 sessions:
      state=PlaybackState {state=ERROR(7)
[V] volume is 0 in range [0..100]
cpu  30 0 0 120 0 0 0 0"""


class LabTests(unittest.TestCase):
    def setUp(self):
        self.tv = guard.parse(FIXTURE)
        self.db = sqlite3.connect(":memory:")
        lab.init(self.db)
        self.addCleanup(self.db.close)
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.store = patch.object(lab, "STORE", self.root)
        self.store.start()
        self.addCleanup(self.store.stop)
        self.subprocess = patch(
            "subprocess.check_output", side_effect=AssertionError("unexpected device access")
        )
        self.subprocess.start()
        self.addCleanup(self.subprocess.stop)

    def test_tcl_cannot_launch_secondary_activities_but_owned_rendering_can_be_evaluated(self):
        self.tv.require(foreground=True)
        self.assertFalse(self.tv.secondary)
        self.assertFalse(self.tv.separate_focus)
        self.assertNotIn("identity", self.tv.public())
        self.assertNotIn("activity", self.tv.public())

    def test_offline_release_only_reuses_last_confirmed_identity(self):
        with patch.object(lab, "checksum", side_effect=lambda f: ("c" if f == lab.LIVING else "d") * 64):
            with self.assertRaisesRegex(guard.Blocked, "no-verified"):
                lab.stage_update(self.db, 1)
            lab.enqueue(self.db, self.tv, "update", "a"*64, "b"*64)
            with self.assertRaisesRegex(guard.Blocked, "no-verified"):
                lab.stage_update(self.db, 1)
            with self.db:
                self.db.execute("UPDATE jobs SET status='done',reason='verified'")
            with self.assertRaisesRegex(guard.Blocked, "no-verified"):
                lab.stage_update(self.db, 3)
            self.assertEqual(lab.stage_update(self.db, 1), 2)
            with self.assertRaisesRegex(guard.Blocked, "queue-busy"):
                lab.stage_update(self.db, 1)
            row = self.db.execute("SELECT * FROM jobs WHERE id=2").fetchone()
            self.assertEqual((row['identity'],row['digest'],row['helper'],row['status']),
                             (self.tv.identity,'c'*64,'d'*64,'waiting'))
            with patch.object(guard,'inspect',return_value=replace(self.tv,identity='e'*64)), \
                    patch.object(lab,'update',side_effect=AssertionError("wrong device")):
                lab.tick(self.db,'offline')
            self.assertEqual(lab.report(self.db)[0]['reason'],'different-device')
            with self.assertRaisesRegex(guard.Blocked, "already-bound"):
                lab.stage_update(self.db, 1)

    def test_offline_release_refuses_partial_pair_and_stale_receipt(self):
        lab.enqueue(self.db, self.tv, "update", "a"*64, "b"*64)
        lab.enqueue(self.db, self.tv, "update", "c"*64, "d"*64)
        with self.db:
            self.db.execute("UPDATE jobs SET status='done',reason='verified',updated=id")
        with patch.object(lab,'checksum',return_value='c'*64):
            with self.assertRaisesRegex(guard.Blocked, "no-verified"):
                lab.stage_update(self.db, 1)
            with self.assertRaisesRegex(guard.Blocked, "not-new-pair"):
                lab.stage_update(self.db, 2)
        self.assertEqual(len(lab.report(self.db)),2)

    def test_direct_receipt_is_passive_and_needs_both_installed_digests(self):
        tv = replace(self.tv, zero=False, quiet=False, living=False)
        lab.enqueue(self.db, tv, "update", "a"*64, "b"*64)
        with (
            patch.object(guard, "inspect", return_value=tv) as inspect,
            patch.object(lab, "checksum", side_effect=lambda p: ("a" if p == lab.LIVING else "b")*64),
            patch.object(device, "installed_living", return_value=False) as living,
            patch.object(device, "package_hash", return_value="c"*64) as helper,
            patch.object(lab, "update", side_effect=AssertionError("never install on a read")),
        ):
            with self.assertRaisesRegex(guard.Blocked, "pending-install"):
                lab.verify_update(self.db, "tv", 1)
            self.assertFalse(helper.called)
            living.return_value = True
            with self.assertRaisesRegex(guard.Blocked, "pending-install"):
                lab.verify_update(self.db, "tv", 1)
            helper.return_value = "b"*64
            inspect.side_effect = [tv, replace(tv, identity="other")]
            with self.assertRaisesRegex(guard.Blocked, "different-device"):
                lab.verify_update(self.db, "tv", 1)
            self.assertEqual(lab.report(self.db)[0]["status"], "waiting")
            inspect.side_effect = None
            lab.verify_update(self.db, "tv", 1)
            self.assertEqual(lab.report(self.db)[0]["reason"], "verified")
            with self.assertRaisesRegex(guard.Blocked, "not-waiting"):
                lab.verify_update(self.db, "tv", 1)
            with self.assertRaisesRegex(guard.Blocked, "volume-not-zero"):
                tv.require()

    def test_missing_fields_never_mean_idle(self):
        for text in [
            "MemAvailable:",
            "volume is 0",
            "mCurrentFocus",
            "lastUserActivityTime",
            "Sessions Stack",
            "players:",
            "Audio Focus stack",
            "RecordActivityMonitor dump",
        ]:
            with self.subTest(text=text), self.assertRaises(guard.Blocked):
                guard.parse(FIXTURE.replace(text, "unknown"))
        with self.assertRaises(guard.Blocked):
            guard.parse(FIXTURE + "\nmCurrentFocus=other")

    def test_media_focus_hotword_recording_and_volume(self):
        for before, after in [
            ("ERROR", "PLAYING"),
            ("ERROR", "BUFFERING"),
            ("ERROR", "PAUSED"),
            ("OEM_HOTWORD", ""),
            ("OEM_HOTWORD", "OEM_HOTWORD\nriid 20; active? true"),
            ("players:", "players:\nFOCUS_HELD"),
            ("players:", "players:\nPLAYING"),
            ("volume is 0", "volume is 10"),
        ]:
            with self.subTest(after=after), self.assertRaises(guard.Blocked):
                guard.parse(FIXTURE.replace(before, after)).require()

    def test_busy_refuses_without_a_single_broadcast(self):
        for override in (
            dict(zero=False),
            dict(quiet=False),
            dict(awake="Dozing"),
            dict(free_kb=1024),
            dict(cpu=93),
            dict(living=False),
            dict(idle_ms=119999),
        ):
            with (
                patch.object(guard, "inspect", return_value=replace(self.tv, **override)),
                patch.object(guard, "adb") as send,
                self.assertRaises(guard.Blocked),
            ):
                with guard.hardware("offline", reserved=True):
                    self.fail("unexpected lease")
            send.assert_not_called()

    def test_requires_explicit_window_and_correct_device(self):
        with self.assertRaises(guard.Blocked):
            with guard.hardware("offline"):
                self.fail()
        with self.assertRaises(guard.Blocked):
            guard.lease("offline")
        with (
            patch.object(guard, "inspect", return_value=self.tv),
            patch.object(guard, "adb", return_value=""),
        ):
            with self.assertRaisesRegex(guard.Blocked, "lease-rejected"):
                with guard.hardware("old-release", reserved=True):
                    self.fail()

    def test_revoke_on_ownership_change_even_if_tv_has_gone_quiet_again(self):
        with (
            patch.object(guard, "inspect", side_effect=[self.tv, replace(self.tv, activity=555)]),
            patch.object(guard, "adb", return_value="Broadcast completed: result=320") as send,
        ):
            with self.assertRaisesRegex(guard.Blocked, "takeover"):
                with guard.hardware("fixture", reserved=True) as session:
                    self.assertIs(guard.lease("fixture"), session)
                    with self.assertRaises(guard.Blocked):
                        guard.lease("wrong")
            self.assertIn("op end", send.call_args.args[-1])
            self.assertEqual(send.call_count, 2)
            with self.assertRaises(guard.Blocked):
                guard.lease("fixture")

    def test_step_is_owned_and_rejects_non_navigation(self):
        session = guard.Hardware("fixture")
        for code in (
            "0",
            "3",
            "24",
            "25",
            "82",
            "4,4",
            "4,22",
            "23,22",
            "26",
            "22;exit",
            "21,23",
            ",".join(["21"] * 17),
        ):
            with self.assertRaises(ValueError):
                session.step(code)
        for code in ("4", "23", "22,21"):
            command = session.step(code)
            self.assertIn("-p local.ghosten.living", command)
            self.assertIn("result=320", command)
            self.assertIn(session.token, command)

    def test_automation_never_claims_attended_tasks(self):
        for job in lab.ATTENDED:
            lab.enqueue(self.db, self.tv, job, "1" * 64)
        self.assertIsNone(lab.claim(self.db, None))
        self.assertIsNotNone(lab.claim(self.db, 1))
        self.assertIsNone(lab.claim(self.db, 2))

    def test_music_is_manual_one_shot_and_dispatch_does_not_prove_login(self):
        self.check_music_manual("music-qr", "SHOW_MUSIC_QR")

    def test_phone_is_manual_one_shot_and_dispatch_does_not_prove_login(self):
        self.check_music_manual("music-phone", "SHOW_MUSIC_PHONE")

    def check_music_manual(self, kind, action):
        lab.enqueue(self.db, self.tv, kind, "1" * 64)
        command = f"am broadcast -a local.ghosten.living.{action} -p local.ghosten.living"
        def broadcast(device_id, shell, action):
            self.assertEqual((device_id, shell), ("fixture", "shell"))
            if action == command:
                return "Broadcast completed: result=0"
            self.assertIn(".PROFILE -p local.ghosten.living", action)
            return "Broadcast completed: result=320"
        with (
            patch.object(guard, "inspect", return_value=self.tv),
            patch.object(device, "installed_living", return_value=True),
            patch.object(lab.time, "sleep"),
            patch.object(guard, "adb", side_effect=broadcast) as send,
        ):
            lab.tick(self.db, "fixture")
            send.assert_not_called()
            lab.tick(self.db, "fixture", 1)
            lab.tick(self.db, "fixture", 1)
            self.assertEqual([x.args[-1] for x in send.call_args_list].count(command), 1)
        row = lab.report(self.db)[0]
        self.assertEqual((row["status"], row["reason"]), ("done", "requested"))
        self.assertEqual((self.root / row["output"] / "result.json").read_text(), '{\n  "requested": true\n}')

    def test_music_exit_load_guard_retains_receipt_and_never_replays(self):
        lab.enqueue(self.db, self.tv, "music-qr", "1" * 64)

        def broadcast(device_id, shell, action):
            return "Broadcast completed: result=" + ("0" if ".SHOW_MUSIC_QR" in action else "320")

        with (
            patch.object(guard, "inspect", side_effect=[self.tv] * 4 + [replace(self.tv, cpu=92)]),
            patch.object(device, "installed_living", return_value=True),
            patch.object(lab.time, "sleep"),
            patch.object(guard, "adb", side_effect=broadcast) as send,
        ):
            lab.tick(self.db, "fixture", 1)
            lab.tick(self.db, "fixture", 1)
            self.assertEqual(sum(".SHOW_MUSIC_QR" in x.args[-1] for x in send.call_args_list), 1)
        row = lab.report(self.db)[0]
        self.assertEqual((row["status"], row["reason"]), ("failed", "requested-then-device-load"))
        self.assertEqual((self.root / row["output"] / "result.json").read_text(), '{\n  "requested": true\n}')

    def test_music_stops_on_takeover_volume_or_lost_receipt_without_replay(self):
        for change in (dict(quiet=False), dict(zero=False), dict(activity=88), {}):
            lab.enqueue(self.db, self.tv, "music-qr", "1" * 64)
            def broadcast(device_id, shell, action):
                if ".SHOW_MUSIC_QR" in action:
                    raise guard.Blocked("transport")
                return "Broadcast completed: result=320"
            with (
                patch.object(guard, "inspect", side_effect=[self.tv] * 3 + [replace(self.tv, **change)]),
                patch.object(device, "installed_living", return_value=True),
                patch.object(lab.time, "sleep"),
                patch.object(guard, "adb", side_effect=broadcast) as send,
            ):
                lab.tick(self.db, "fixture", 1)
                self.assertEqual(lab.report(self.db)[0]["status"], "failed")
                self.assertIsNone(lab.claim(self.db, 1))
                self.assertEqual(sum(".SHOW_MUSIC_QR" in x.args[-1] for x in send.call_args_list), int(not change))

    def test_crashed_hardware_job_is_not_replayed(self):
        lab.enqueue(self.db, self.tv, "featured", "1" * 64)
        lab.claim(self.db, 1)
        with self.db:
            self.db.execute("UPDATE jobs SET updated=0")
        self.assertIsNone(lab.claim(self.db, 1))
        self.assertEqual(lab.report(self.db)[0]["reason"], "interrupted")

    def test_queued_jobs_deduplicate_and_yield_to_users(self):
        for _ in range(2):
            lab.enqueue(self.db, self.tv, "bundled", "1" * 64)
        with patch.object(guard, "inspect", return_value=replace(self.tv, living=False)):
            lab.tick(self.db, "fixture")
        rows = lab.report(self.db)
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0]["status"], rows[0]["reason"]), ("waiting", "other-app"))
        with patch.object(guard, "inspect", return_value=replace(self.tv, identity="other")):
            lab.tick(self.db, "fixture")
        self.assertEqual(lab.report(self.db)[0]["reason"], "different-device")

    def test_no_update_until_real_standby(self):
        lab.enqueue(self.db, self.tv, "update", "1" * 64)
        with (
            patch.object(guard, "inspect", return_value=self.tv),
            patch.object(device, "installed_living", return_value=False),
        ):
            lab.tick(self.db, "fixture")
        self.assertEqual(lab.report(self.db)[0]["reason"], "waiting-for-standby")

    def test_standby_update_only_uses_the_existing_job_and_rechecks(self):
        lab.enqueue(self.db, self.tv, "update", "1" * 64, "2" * 64)
        sleeping = replace(self.tv, awake="Asleep", living=False)
        with (
            patch.object(guard, "inspect", return_value=sleeping),
            patch.object(device, "installed_living", return_value=False),
            patch.object(lab, "checksum", side_effect=["2" * 64, "1" * 64]),
            patch.object(guard, "adb") as command,
        ):
            lab.tick(self.db, "fixture")
            command.assert_called_once_with(
                "fixture", "shell", "cmd jobscheduler run -u 0 local.hometv 18765"
            )
        self.assertEqual(lab.report(self.db)[0]["reason"], "pending-install")
        with (
            patch.object(guard, "inspect", return_value=self.tv),
            patch.object(device, "installed_living", return_value=True),
            patch.object(device, "package_hash", return_value="2" * 64),
        ):
            lab.tick(self.db, "fixture")
        self.assertEqual(lab.report(self.db)[0]["status"], "done")

    def test_same_identity_standby_can_be_revoked_before_update(self):
        lab.enqueue(self.db, self.tv, "update", "1" * 64, "2" * 64)
        sleeping = replace(self.tv, awake="Asleep", living=False)
        with (
            patch.object(guard, "inspect", side_effect=[sleeping, self.tv]),
            patch.object(device, "installed_living", return_value=False),
            patch.object(lab, "checksum", side_effect=["2" * 64, "1" * 64]),
        ):
            lab.tick(self.db, "fixture")
        self.assertEqual(lab.report(self.db)[0]["reason"], "takeover")

    def test_offscreen_roundtrip_never_requests_an_activity(self):
        from PIL import Image

        def png(color):
            buf = io.BytesIO()
            Image.new("RGB", (960, 540), color).save(buf, "PNG")
            return buf.getvalue()

        lab.enqueue(self.db, self.tv, "bundled", "1" * 64)
        with (
            patch.object(guard, "inspect", return_value=self.tv),
            patch.object(device, "installed_living", return_value=True),
            patch("time.sleep"),
            patch.object(
                device,
                "adb",
                side_effect=[
                    b"probe 0 1",
                    b"ready",
                    png("blue"),
                    b"ok",
                    png("white"),
                    b"ok",
                    png("blue"),
                    b"stopped",
                ],
            ) as send,
        ):
            lab.tick(self.db, "fixture")
        self.assertEqual(lab.report(self.db)[0]["status"], "done")
        self.assertTrue(all(c.args[1:4] == ("exec-out", "content", "read") for c in send.call_args_list))
        lab.tick(self.db, "fixture")
        self.assertEqual(len(list(self.root.rglob("*.png"))), 3)

    def test_unexpected_probe_has_no_fallback(self):
        with (
            patch.object(device, "installed_living", return_value=True),
            patch.object(device, "checked", return_value=self.tv),
            patch.object(device, "adb", return_value=b"probe 1 1") as send,
            self.assertRaises(guard.Blocked),
        ):
            device.exercise("fixture", self.tv, "1" * 64, self.root, bundled=True)
        self.assertEqual(send.call_count, 1)

    def test_no_main_screen_if_install_denied(self):
        from subprocess import CompletedProcess

        with (
            patch.object(device, "verify", return_value="a" * 64),
            patch.object(device, "installed", return_value=False),
            patch.object(device, "checked", return_value=self.tv),
            patch.object(device, "adb", side_effect=["granted=true", "", "a" * 64 + "  staged", ""]) as send,
            patch(
                "subprocess.run",
                return_value=CompletedProcess([], 1, b"INSTALL_FAILED_VERIFICATION_FAILURE", b""),
            ) as request,
            self.assertRaisesRegex(guard.Blocked, "VERIFICATION_FAILURE"),
        ):
            device.install("fixture", self.tv, "a" * 64)
        self.assertEqual(request.call_count, 1)
        self.assertEqual(send.call_args.args[-1], send.call_args_list[1].args[-1])

    def test_unsupported_app_does_not_start_test(self):
        lab.enqueue(self.db, self.tv, "bundled", "1" * 64)
        with (
            patch.object(guard, "inspect", return_value=self.tv),
            patch.object(device, "installed_living", return_value=False),
        ):
            lab.tick(self.db, "fixture")
        self.assertEqual(lab.report(self.db)[0]["reason"], "needs-living-update")

    def test_takeover_tears_down_lab_without_key_or_screen_access(self):
        with (
            patch.object(device, "installed_living", return_value=True),
            patch.object(device, "checked", side_effect=[self.tv, self.tv, guard.Blocked("takeover")]),
            patch.object(device, "adb", side_effect=[b"probe 0 1", b"ready", b"stopped"]) as send,
            patch("time.sleep"),
            self.assertRaisesRegex(guard.Blocked, "takeover"),
        ):
            device.exercise("fixture", self.tv, "1" * 64, self.root, bundled=True)
        self.assertTrue(send.call_args.args[-1].endswith("/stop"))
        self.assertTrue(all("local.ghosten.living.lab/v1/" in c.args[-1] for c in send.call_args_list))

    def test_changed_frame_is_flagged_without_replacing_baseline(self):
        from PIL import Image, ImageDraw

        ref, cur = self.root / "before", self.root / "after"
        ref.mkdir()
        cur.mkdir()
        image = Image.new("RGB", (1920, 1080))
        ImageDraw.Draw(image).rectangle((10, 20, 110, 120), fill="white")
        image.save(ref / "home.png")
        image.save(cur / "home.png")
        self.assertEqual(tv_preview.compare(cur, ref, ["home"])["home"]["different"], 0)
        ImageDraw.Draw(image).rectangle((210, 20, 310, 120), fill="white")
        image.save(cur / "home.png")
        self.assertEqual(tv_preview.compare(cur, ref, ["home"])["home"]["status"], "changed")
        self.assertTrue((cur / "home.diff.png").exists())
        with Image.open(ref / "home.png") as original:
            self.assertEqual(original.getpixel((250, 80)), (0, 0, 0))

    def test_no_direct_input_or_activation_in_tools(self):
        for script in [
            "tv_frames",
            "tv_playback",
            "tv_compare",
            "tv_regression",
            "tv_guard",
            "tv_preview",
            "tv_lab",
            "tv_lab_device",
        ]:
            text = (Path(__file__).parent / (script + ".py")).read_text("utf8")
            for unsafe in (
                "input keyevent",
                "input -d",
                "screencap",
                "am start",
                "--set ",
                "force-stop",
                "KEYCODE_HOME",
            ):
                self.assertNotIn(unsafe, text, script)


if __name__ == "__main__":
    unittest.main()
