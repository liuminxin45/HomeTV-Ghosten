import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import trial_log, trial_report as report, trial_schema, tv_frames
else:
    import trial_log
    import trial_report as report
    import trial_schema
    import tv_frames


def event(**args):
    item = dict(
        v=1,
        ts=1797907200000,
        source="tv",
        build=57,
        run="acde010203040506",
        seq=1,
        module="ui",
        event="interaction",
        status="ok",
        ms=250,
    )
    return {**item, **args}


class TrialReport(unittest.TestCase):
    def test_music_auth_stages_do_not_alias_ui_pages(self):
        for stage, name in enumerate(("qr_request", "qr_poll", "identity", "commit", "website", "web_wait", "web_qr", "web_grant",
                                      "web_clear", "web_connect", "web_render", "web_prepare", "web_original",
                                      "web_document", "web_assets", "web_scripts", "web_login_frame", "web_renderer", "web_open_panel",
                                      "phone_open", "phone_button", "phone_loading", "phone_wait", "phone_renderer", "phone_page",
                                      "pad_offer", "pad_confirmed", "official_launch"), 1):
            self.assertEqual(report.scene(event(module="music", event="auth", metrics=dict(scene=stage))), name)
        self.assertIsNone(report.scene(event(module="music", event="auth", metrics=dict(scene=0))))
        self.assertEqual(report.scene(event(metrics=dict(scene=2))), "live")

    def test_flow_weights_seconds_and_excludes_diagnostics(self):
        rows = [dict(source="tv",build=65,module="player",event="flow",ts=1,status="ok",
                     metrics=dict(code=5,observed_ms=n,stall_ms=wait,diagnostic=qa))
                for n,wait,qa in ((2000,1000,0),(18000,0,0),(5000,5000,1),(0,0,0))]
        totals = report.aggregate(rows)[0]["flow"][5]
        self.assertEqual(totals,dict(observed_ms=20000,stall_ms=1000,stall_percent=5))

    def test_startup_needs_native_advance_and_keeps_all_attempts(self):
        def path(status="ok", **metrics):
            return event(module="player", event="startup_path", status=status, metrics=dict(code=5, **metrics))
        rows = [path(rendered=1,first_ms=125,probe_ms=33), path(rendered=1,first_ms=182),
                path("cancel"), path("error"), path(rendered=0,first_ms=2),
                path(rendered=1,first_ms=4,diagnostic=1), path(automatic=1,rendered=1,first_ms=9)]
        group = report.aggregate(rows)[0]
        values = group["paths"]["home/open/5"]
        self.assertEqual((values["n"], values["verified"], values["cancelled"], values["failed"]), (5,2,1,1))
        self.assertEqual(values["first_ms"], dict(n=2,p50=125,p95=182))
        self.assertEqual(values["probe_ms"]["n"], 1)
        self.assertEqual(group["paths"]["home/switch/5"]["first_ms"]["p95"],9)
        self.assertEqual(group["paths"]["diagnostic/open/5"]["first_ms"]["p95"],4)

    def test_schemas_are_current(self):
        for path, data in trial_schema.generate():
            self.assertEqual(path.read_text("utf8"), data)
        self.assertEqual(set(report.TV["statuses"]), trial_log.STATUSES)

    def test_bad_data_is_not_echoed(self):
        rows = [
            event(),
            event(),
            event(extra="secret"),
            event(trace="file:///no"),
            event(ms=False),
            event(metrics={"id": 666}),
            event(metrics={"count": float("nan")}),
            event(seq=0),
            event(module="abc"),
            event(status="https://"),
        ]
        values, bad = report.parse(
            [b"\n".join(json.dumps(r).encode() for r in rows) + b'\n{"password":'],
            {"tv"},
        )
        self.assertEqual(values, [event()])
        self.assertEqual(bad, 9)
        self.assertFalse(report.validate(event(), {"nas"}))

    def test_harmonic_fps_no_idle_or_partial_frames(self):
        rows = [
            event(seq=i, metrics={"fps": fps, "intervals": n, "scene": 1, "partial": p})
            for i, (fps, n, p) in enumerate(
                ((30, 3, 0), (60, 3, 0), (15, 50, 1), (0, 0, 0)), 1
            )
        ]
        g = report.aggregate(rows)[0]
        self.assertEqual((g["fps"], g["excluded"], g["scene"]), (40, 2, "library"))
        self.assertEqual(report.aggregate([event(ms=4), event(ms=39)])[0]["p95_ms"], 39)
        self.assertIsNone(report.aggregate([event(status="cancel")])[0]["p95_ms"])

    def test_actual_present_and_ui_cannot_mix(self):
        with tempfile.TemporaryDirectory() as d:
            rec = trial_log.Recorder("pc", Path(d))
            try:
                with patch.object(trial_log, "_active", rec):
                    tv_frames.log_summary(
                        "details_first",
                        dict(
                            summary={},
                            period=16666667,
                            by_direction={
                                "enter": tv_frames.summarize(
                                    [[0, 16666667, 33333334]], 16666667
                                ),
                                "back": tv_frames.summarize([[]], 16666667),
                            },
                        ),
                    )
            finally:
                rec.close()
            data, bad = report.parse(report.files(Path(d)), {"pc"})
            self.assertEqual(bad, 0)
            self.assertEqual(len(data), 2)
            self.assertEqual([row["status"] for row in data], ["ok", "skip"])
            self.assertEqual(len(report.aggregate([event()] + data)), 3)
            self.assertNotIn("present_ns", json.dumps(data))
            self.assertEqual(data[0]["metrics"]["fps"], 60)

    def test_missing_source_is_not_healthy(self):
        def bad():
            raise FileNotFoundError()

        self.assertEqual(report.collect("pc", "pc", bad)[2]["state"], "unavailable")
        self.assertEqual(report.collect("pc", "pc", lambda: [])[2]["state"], "empty")
