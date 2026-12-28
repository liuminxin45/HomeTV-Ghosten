"""Offline tests. python -B -m unittest discover -s tools/living_live -p 'test_*.py'"""

import json
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))
from health317 import FetchGuard, ManifestError, Progress, enough_video, window
from isolated_probe import direct_rescue
from profile317 import prepare
from qualify import DOMESTIC, approved, measured, piece, regional_candidates, select
from real_failover import BACKUP, HOST, SECOND, relink
from run_qualification import select_pair, write_probe

NAME = "CGTN.cn"
URL = "https://" + HOST + "/news/index.m3u8"
LIVE = "#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:100\n#EXTINF:4,\n1.ts\n#EXTINF:4,\n2.ts\n"


class GuardTests(unittest.TestCase):
    def test_not_a_live_playlist(self):
        for raw in [
            "<html>ok</html>",
            LIVE + "#EXT-X-ENDLIST\n",
            LIVE.replace("#EXTINF:4,\n", ""),
            LIVE.replace("DURATION:4", "DURATION:0"),
        ]:
            with self.subTest(raw=raw), self.assertRaises(ManifestError):
                window(raw)

    def test_frozen_and_late(self):
        check = Progress()
        self.assertTrue(check.check(LIVE, 12))
        self.assertFalse(check.check(LIVE, 17.9))
        with self.assertRaisesRegex(ManifestError, "frozen"):
            check.check(LIVE.replace("2.ts", "2.ts?rotated=1"), 18)
        self.assertTrue(check.check(LIVE.replace(":100", ":101"), 19))
        with self.assertRaisesRegex(ManifestError, "regressed"):
            check.check(LIVE, 20)

    def test_deadline(self):
        g = FetchGuard(deadline=0.02, cooldown=1)
        wait = threading.Event()
        try:
            with self.assertRaisesRegex(ManifestError, "timeout"):
                g.read(lambda: wait.wait(1))
            wait.set()
            with self.assertRaisesRegex(ManifestError, "busy"):
                g.read(lambda: self.fail("must not start a second read"))
        finally:
            wait.set()
            g.close()

    def test_no_foreign_origin(self):
        for url in (
            "http://" + HOST + "/news",
            "https://" + HOST + "@127.0.0.1/a",
            "https://" + HOST + ".example.org/b",
            URL + "?signed=1",
            URL + "#bad",
        ):
            self.assertFalse(approved(NAME, url))
        with self.assertRaises(ValueError):
            piece(NAME, URL, LIVE.replace("1.ts", "http://127.0.0.1/a"))
        with self.assertRaises(ValueError):
            relink(URL, LIVE.replace("1.ts", "//example.org/media.ts"))
        self.assertTrue(approved(NAME, URL + "?live=1", segment=True))

    def test_no_key_access(self):
        for directive in ('#EXT-X-KEY:METHOD=AES-128,URI="x"', '#EXT-X-MAP:URI="y"'):
            with self.assertRaises(ValueError):
                piece(NAME, URL, LIVE + directive)
            with self.assertRaises(ValueError):
                relink(URL, LIVE + directive)

    def test_master(self):
        master = "#EXTM3U\n" + "".join(
            "#EXT-X-STREAM-INF:RESOLUTION=1920x%d\n%d.m3u8\n" % (n, n)
            for n in (2160, 720, 1080)
        )
        self.assertEqual(select(NAME, URL, master), URL.replace("index", "1080"))
        self.assertEqual(
            select(
                NAME, URL, master.replace("1080.m3u8", "https://bad.invalid/a.m3u8")
            ),
            URL.replace("index", "720"),
        )

    def test_upstream_listing_is_not_proof(self):
        row = dict(
            name=NAME,
            url=URL,
            status="valid",
            valid=True,
            resolution="1920x1080",
            speed_mib_s=2,
            delay_ms=20,
        )
        candidates = {NAME: URL}
        self.assertFalse(measured([], URL, candidates))
        self.assertFalse(measured([row], "", candidates))
        for bad in (
            dict(valid=False),
            dict(status="filtered"),
            dict(resolution="640x360"),
            dict(speed_mib_s=0),
            dict(speed_mib_s=float("nan")),
            dict(url=URL + "?replaced"),
        ):
            self.assertFalse(measured([{**row, **bad}], URL, candidates))
        out = measured([row], URL, candidates)
        self.assertIn(NAME, out)
        self.assertNotIn("https", json.dumps(out))

    def test_direct_rescue(self):
        self.assertFalse(direct_rescue({}, None, 30, True))
        self.assertFalse(direct_rescue({}, 10, 12.99, True))
        self.assertTrue(direct_rescue({}, 10, 13, True))
        self.assertFalse(direct_rescue({"direct_rescue": True}, 10, 15, True))
        self.assertFalse(direct_rescue({}, 10, 15, False))

    def test_full_decode(self):
        self.assertTrue(
            enough_video(
                b"frame=16\r\nprogress=continue\r\nframe=100\r\nprogress=end\r\n"
            )
        )
        self.assertTrue(enough_video(b"frame=60\nprogress=end\n"))
        self.assertFalse(enough_video(b"frame=60\nprogress=continue\n"))
        self.assertFalse(enough_video(b"frame=6\nprogress=end\n"))
        self.assertFalse(enough_video(b"drop_frame=60\nprogress=end\n"))

    def test_regional_directory(self):
        url = "https://event.pull.hebtv.com/live/sample.m3u8"
        data = "\n".join(
            [
                "#EXTM3U",
                "#EXTINF:-1,河北卫视",
                "http://event.pull.hebtv.com/live/a.m3u8",
                "#EXTINF:-1,河北卫视",
                "https://event.pull.hebtv.com.invalid/a.m3u8",
                "#EXTINF:-1,东方卫视",
                url,
                "#EXTINF:-1,河北卫视",
                "#EXTVLCOPT:custom",
                url,
                "#EXTINF:-1,河北卫视",
                url + "?expiring",
            ]
        )
        self.assertFalse(regional_candidates(data.encode()))
        good = data + "\n#EXTINF:-1,河北卫视\n" + url
        self.assertEqual(regional_candidates(good.encode()), {"HebeiTV.cn": url})

    def test_pair_selection(self):
        master = b"#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=1920x1080\nhd.m3u8\n#EXT-X-STREAM-INF:RESOLUTION=1280x720\nlow.m3u8\n"
        other = "https://" + BACKUP + "/stream.m3u8"
        regional = ("#EXTM3U\n#EXTINF:-1,CGTN\n" + other).encode()
        rows = [
            {"channel": NAME, "feed": "SD", "url": "https://" + h + "/stream.m3u8"}
            for h in (HOST, SECOND)
        ]
        rows.insert(0, None)
        with patch(
            "run_qualification.fetch",
            side_effect=lambda u, *args: regional if u == DOMESTIC else master,
        ):
            self.assertEqual(
                select_pair(rows, False)["b"], "https://" + HOST + "/low.m3u8"
            )
            self.assertEqual(
                select_pair(rows, True)["b"], "https://" + SECOND + "/low.m3u8"
            )
            self.assertEqual(
                select_pair(rows, False, True)["b"], "https://" + BACKUP + "/low.m3u8"
            )
            rows[-1]["labels"] = ["blocked"]
            with self.assertRaisesRegex(ValueError, "no compatible pair"):
                select_pair(rows, True)

    def test_mismatched_feed_rejected(self):
        with (
            tempfile.TemporaryDirectory() as d,
            patch("run_qualification.fetch") as get,
        ):
            path = Path(d)
            p = path / "sample.m3u"
            p.write_text(
                '#EXTM3U\n#EXTINF:-1 tvg-id="CCTV5.cn" group-title="Lab",CCTV5.cn\n'
                + URL
                + "\n",
                encoding="utf8",
            )
            with self.assertRaisesRegex(ValueError, "unapproved"):
                write_probe(path, "relay", playlist=p)
            get.assert_not_called()

    def test_profile_isolation(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d)
            link = prepare(path, ["http://127.0.0.1:19230/a.m3u"], 19481)
            data = yaml.safe_load((path / "config.yml").read_text())
            self.assertEqual(data["api"]["host"], "127.0.0.1")
            self.assertFalse(data["web_ui"]["enabled"])
            self.assertTrue(data["log"]["sanitize_sensitive_info"])
            self.assertFalse(data["custom_stream_response_enabled"])
            self.assertNotIn("hls_cache", data["reverse_proxy"])
            self.assertEqual(data["failover_groups"]["policy"], "auto")
            self.assertTrue(link.startswith("http://127.0.0.1:19481/get.php?"))
            self.assertNotEqual(
                link, prepare(path, ["http://127.0.0.1:19230/a.m3u"], 19481, lab=True)
            )


if __name__ == "__main__":
    unittest.main()
