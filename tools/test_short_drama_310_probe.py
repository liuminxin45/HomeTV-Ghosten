"""Offline checks for the opt-in 3.10.0 source qualification. No remote calls."""

import unittest
from unittest.mock import patch

from tools import short_drama_310_probe as probe


class QualificationTests(unittest.TestCase):
    def setUp(self):
        self.video = []
        self.probes = []
        for index in range(len(probe.TITLES)):
            for p in probe.positions(index):
                self.video.append(
                    [
                        "decode",
                        index + 1,
                        p,
                        1,
                        1,
                        0,
                        "ok",
                        100,
                        125,
                        400,
                        600,
                        800,
                        50,
                        2000,
                        100,
                    ]
                )
                self.probes.append(
                    ["segment", index + 1, p, 1, 1, 1, "prefix", 1, 920, 50, 920, 2070]
                )
        self.probes.append(["done", 3])

    def test_distinct_samples_only(self):
        self.assertEqual(len(self.video), 50)
        self.assertTrue(probe.summarize(self.probes, self.video)["complete"])
        self.video[0] = self.video[1]
        self.assertFalse(probe.summarize(self.probes, self.video)["complete"])

    def test_no_false_pass(self):
        self.assertFalse(probe.summarize(self.probes[:-1], self.video)["complete"])
        self.assertFalse(probe.summarize(self.probes[1:], self.video)["complete"])
        self.assertFalse(probe.summarize(self.probes, [])["complete"])
        self.video[-1][13] = 100
        self.assertFalse(probe.summarize(self.probes, self.video)["complete"])

    def test_recovery_separate(self):
        self.video[0][3] = 2
        self.probes[0][5] = 2
        report = probe.summarize(self.probes, self.video)
        self.assertTrue(report["complete"])
        for key in ["prefix", "decode"]:
            self.assertEqual(report[key + "_first"], 49)
            self.assertEqual(report[key + "_final"], 50)

    def test_skip_all_keys(self):
        listing = b'#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key"\n#EXTINF:6,\n000.ts\n#EXT-X-ENDLIST\n'
        with patch.object(
            probe,
            "openreq",
            return_value=(listing, "https://media.example.invalid/manifest", 200, ""),
        ) as get:
            self.assertEqual(
                probe.inspectstream("https://media.example.invalid/manifest")[0],
                "hls_tagged",
            )
            get.assert_called_once()

    def test_private_address(self):
        invalid = (
            "http://example.invalid/",
            "https://127.0.0.1/a",
            "https://192.168.0.2/",
            "https://[::1]/",
            "https://account@host.invalid/foo",
        )
        with patch.object(probe.socket, "create_connection") as connect:
            for uri in invalid:
                with self.assertRaises(probe.Blocked):
                    probe.openreq(uri)
            connect.assert_not_called()

    def test_titles_and_editions(self):
        f = "https://media.example.invalid/"
        row = {
            "vod_name": probe.TITLES[0],
            "vod_play_url": "第1集$"
            + f
            + "x.m3u8#第01集$"
            + f
            + "y.m3u8#预告$"
            + f
            + "movie.m3u8#第24集完结$"
            + f
            + "last.m3u8",
        }
        with patch.object(probe, "meta", return_value={"list": [row]}) as api:
            self.assertEqual(
                probe.dataset(0),
                {1: [f + "x.m3u8", f + "y.m3u8"], 24: [f + "last.m3u8"]},
            )
            api.return_value = {"list": [row, row]}
            self.assertEqual(probe.dataset(0), {})
            api.return_value = {"list": [{**row, "vod_name": probe.TITLES[0] + "解说"}]}
            self.assertEqual(probe.dataset(0), {})


if __name__ == "__main__":
    unittest.main()
