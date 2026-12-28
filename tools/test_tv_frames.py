"""Offline regression tests for the release-TV sampling contract."""

import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import tv_frames as frames
else:
    import tv_frames as frames


class FrameSamples(unittest.TestCase):
    def setUp(self):
        from contextlib import nullcontext
        if __package__:
            from .tv_guard import Hardware
        else:
            from tv_guard import Hardware
        scoped = patch.object(frames, "lease", side_effect=Hardware)
        scoped.start()
        self.addCleanup(scoped.stop)
        owned = patch.object(frames, "hardware", return_value=nullcontext())
        owned.start()
        self.addCleanup(owned.stop)

    def test_visible_flutter_layer_precedes_unused_video_layers(self):
        name = "local.ghosten.living/com.ghosten.player.LivingActivity"
        base = f"SurfaceView[{name}](BLAST)#"
        listed = "\n".join([base+"4", base+"5", base+"6", name+"#3"])
        def response(device, command):
            if "--list" in command:
                return listed
            stamp = {4: 99, 5: 1, 6: 2**63-1, 3: 100}[int(command[-2])]
            return f"16666666\n0 {stamp} 0\n"
        with patch.object(frames, "shell", response):
            self.assertEqual(frames.layer_for("fixture"), base+"4")
        with patch.object(frames, "shell", side_effect=[base+"4", "16666666\n0 0 0"]):
            with self.assertRaisesRegex(RuntimeError, "No presented"):
                frames.layer_for("fixture")

    def test_per_key_rows_preserve_gaps_late_frames_and_burst_ownership(self):
        if __package__:
            from .tv_report import key_table
        else:
            from tv_report import key_table
        samples = {"present_ns":[[], [0,16666667,66666667]], "keys":"21 22",
                   "before_input_frames":[0,1],"first_present_delay_ms":[None,4]}
        table = key_table({"home":samples})
        self.assertIn("缺间隔", table)
        self.assertIn("输入前 1 帧", table)
        self.assertIn("#2 50.000", table)
        self.assertIn("P95 超标", table)
        self.assertIn("左右", key_table([{"mask":31, "home":dict(samples, burst_delay_ms=40)}]))

    def test_empty_burst_baseline(self):
        with patch.object(frames, "shell", return_value="16666666\nNEXT\n16666666\n"):
            with self.assertRaisesRegex(RuntimeError, "No presentation baseline"):
                frames.burst("fixture", "tv", "22")

    def test_real_intervals_and_display_limit(self):
        period = 16666667
        self.assertIsNone(frames.summarize([[0]], period)["raw_fps"])
        measured = frames.summarize([[0, 16666666, 50000000]], period)
        self.assertEqual(measured["raw_fps"], 40)
        self.assertEqual(measured["over_16_67_ms"], 1)
        self.assertEqual(frames.summarize([[0, 8333333]], period)["raw_fps"], 60)

    def test_sparse_late_frame_stays_in_measurement(self):
        seed = "16666667\n0 100000000 0\n"
        slow = "0 200000000 0\n0 216666667 0\n0 516666667 0\n"
        fast = "0 700000000 0\n0 716666667 0\n"
        response = "NEXT".join([seed, seed + slow, seed + slow + fast])
        with patch.object(frames, "shell", return_value=response):
            data = frames.measure("fixture", "tv", "22 21")
        self.assertEqual(data["per_key_fps"], [6.32, 60.0])
        self.assertEqual(data["summary"]["max_ms"], 300.0)
        self.assertEqual(data["summary"]["intervals"], 3)
        self.assertEqual(data["first_present_delay_ms"], [None, None])
        self.assertEqual(data["before_input_frames"], [None, None])
        with patch.object(frames, "shell", return_value=response+"qaTime=710"):
            marked = frames.measure("fixture", "tv", "22 21")
        self.assertEqual(marked["before_input_frames"], [None, 1])
        self.assertEqual(marked["present_ns"], data["present_ns"])
        self.assertEqual(marked["summary"], data["summary"])

    def test_release_sequences(self):
        def capture(device, layer, keys):
            return dict(keys=keys, period=16666667, summary={},
                        present_ns=[[0, 16_666_667] for _ in keys.split()])

        with tempfile.TemporaryDirectory() as root:
            for mode in ("--featured", "--shelf"):
                target = Path(root) / (mode + ".json")
                with (patch.object(frames, "shell", return_value=""),
                      patch.object(frames, "layer_for", return_value="fixture"),
                      patch.object(frames, "measure", capture),
                      patch.object(frames, "burst", capture),
                      patch.object(sys, "argv", ["tv_frames", "fixture", str(target), mode]),
                      contextlib.redirect_stdout(io.StringIO())):
                    frames.main()
                result = json.loads(target.read_text("utf8"))
                if mode == "--featured":
                    self.assertEqual(result["burst_home"]["keys"], "22 22 21 21")
                    self.assertEqual(result["home"]["keys"], "20 22 22 21 21 20 19 19")
                    self.assertEqual(result["home"]["keys"], result["repeat"]["keys"])
                    self.assertEqual(result["navigation"]["keys"], "19 20 20 20 20 20 19 19 19 19")
                else:
                    self.assertEqual(result["first"]["keys"], "22 22 21 22 21 21 20 19")
                    self.assertEqual(result["burst"]["keys"], "22 22 22 21 21 21")
                    for direction in ("enter", "back"):
                        self.assertEqual(result["details_warm"]["by_direction"][direction]["raw_fps"], 60)


if __name__ == "__main__":
    unittest.main()
