"""Offline contract tests for the community short drama index builder."""
import datetime as dt
import unittest

from tools import hongguo_catalog as catalog


class HongguoCatalogTests(unittest.TestCase):
    day = dt.date(2026, 12, 25)

    def source(self, **extra):
        return dict({"type_name": "爽文短剧", "type_id": 46, "vod_id": "681",
                     "vod_name": "山海之约     漫剧", "vod_remarks": "全32集（合全集）"}, **extra)

    def card(self, **extra):
        return dict({"title": "山海之约", "id": "7000000000000000001", "new_at": str(self.day),
                     "cover": "https://p3-novel.byteimg.com/novel-pic/abcdefgh123456", "eps": 32}, **extra)

    def test_labels_and_collections(self):
        row = self.source()
        self.assertEqual(catalog.candidate(row, 0, 46, "爽文短剧"), ("山海之约", 32, "comic", 0, 681))
        self.assertIsNone(catalog.candidate(row, 2, 53, "AI漫剧"))
        for edit in (dict(vod_id="0"), dict(vod_name="剧情速看"), dict(vod_name="山海之约 预告"),
                     dict(vod_remarks="更新至32集"), dict(vod_remarks=""), dict(vod_remarks="全1集（片段）")):
            self.assertIsNone(catalog.candidate(self.source(**edit), 0, 46, "爽文短剧"))

    def test_unrelated_editions_are_not_merged(self):
        ref = catalog.candidate(self.source(), 0, 46, "爽文短剧")
        for edit in (dict(new_at="2026-12-26"), dict(new_at="2024-12-24"), dict(eps=31),
                     dict(id="wrong"), dict(cover="https://invalid.example/abc"),
                     dict(title="山海之约2"), dict(cover=self.card()["cover"] + "?session=private")):
            self.assertEqual(catalog.project([self.card(**edit)], [ref], self.day), [])
        rows = [self.card(), self.card(id="7000000000000000002")]
        self.assertEqual(catalog.project(rows, [ref], self.day), [])
        rows[1]["eps"] = 33
        self.assertEqual(catalog.project(rows, [ref], self.day)[0]["id"], rows[0]["id"])

    def test_two_alternatives_per_title_and_no_private_fields(self):
        refs = [("山海之约", 0, "ai", 1, 112), ("山海之约", 0, "ai", 2, 117)]
        got = catalog.project([self.card(private="drop", url="drop")], refs * 2, self.day)
        self.assertEqual(got, [self.card(kind="ai", refs={"1": 112, "2": 117})])
        self.assertEqual(catalog.project([self.card(title="山海")], [("山海", 0, "ai", 1, 12)], self.day), [])

    def test_only_expected_hosts_and_positive_identifiers(self):
        self.assertIsNone(catalog.candidate(self.source(vod_id="-1"), 0, 46, "爽文短剧"))
        refs = [("山海之约", 0, "ai", 1, 112)]
        for art in ("http://p3-novel.byteimg.com/novel-pic/abcdefgh123456",
                    "https://p3-novel.byteimg.com.example.com/novel-pic/abcdefgh123456"):
            self.assertEqual(catalog.project([self.card(cover=art)], refs, self.day), [])
