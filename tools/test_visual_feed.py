"""Regression cases for the independent public feed. No network or user data."""

from io import BytesIO
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from PIL import Image
from tools import visual_feed as feed

KEY = "catalog.360.2.Sample"
URL = "https://p.ssl.qhimg.com/old.jpg"
NEW = "https://p.ssl.qhimg.com/new.jpg"


def photo(size):
    buf = BytesIO()
    Image.new("RGB", size, "red").save(buf, "JPEG")
    return buf.getvalue()


class PageTest(unittest.TestCase):
    def test_complete_cast_and_distinct_roles(self):
        data = {}
        people = [dict(person=dict(name=f"演员{i}", id=i), character=dict(name=f"角色{i}")) for i in range(42)]
        people[3]["voice"] = True
        people[6]["self"] = True
        people.extend([people[9], dict(person=dict(name="演员7", id=99), character=dict(name="同名")), None])
        feed.vc.credits(data, people, "200")
        self.assertEqual(len(data["actors"].split(" / ")), 42)
        self.assertEqual(data["character.演员41"], "角色41")
        for i in (3, 6, 7):
            self.assertNotIn(f"character.演员{i}", data)

    def test_wire_compatibility_keeps_whole_names(self):
        people = [f"人名编号{i}甲乙丙" for i in range(130)]
        row = {"actors": " / ".join(people), "description": "简介" * 400, "hero": URL}
        wire = feed.draft(KEY, "剧名", "2011", row, {})[0]["fields"]
        self.assertEqual(wire["description"], "简介" * 300)
        self.assertLessEqual(len(wire["actors"]), 600)
        sent = wire["actors"].split(" / ")
        self.assertEqual(sent, people[:len(sent)])

    def setUp(self):
        self.base = dict(ent_id="sample", pubdate="2011", total=76, title="剧名",
                         allepidetail={"site": [dict(playlink_num=i) for i in (*range(1, 18), *range(60, 77))]})

    def test_first_and_last_do_not_mean_complete(self):
        items = [dict(playlink_num=n, v_cover=URL) for n in (1, 18, 19, 21, 59, 60)]
        items.append(dict(playlink_num=21, v_cover=NEW))  # ambiguous, refuse both
        page = dict(self.base, allepidetail={"site": items})
        with patch.object(feed.vc, "get", return_value={"data": page}) as get:
            self.assertEqual(dict(feed.episode_pages(self.base, True)), {
                "still.1.18": URL, "still.1.19": URL, "still.1.59": URL})
            self.assertEqual(get.call_count, 1)
            self.assertIn("start=18&end=59&site=site", get.call_args.args[1])
            self.assertIs(get.call_args.args[2], True)

    def test_scope_and_version_must_agree(self):
        items = [dict(playlink_num=30, v_cover=NEW)]
        page = dict(self.base, allepidetail={"site": items})
        for reject in (dict(ent_id="foreign"), dict(pubdate="2012"), dict(total=75),
                       dict(title="新剧名"), dict(allepidetail={"other": items})):
            with patch.object(feed.vc, "get", return_value={"data": {**page, **reject}}):
                self.assertFalse(list(feed.episode_pages(self.base, False)))
        with patch.object(feed.vc, "get") as get:
            self.assertFalse(list(feed.episode_pages(dict(self.base, upinfo=17), False)))
            get.assert_not_called()


class FeedTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dest = Path(tmp.name) / "out"
        self.cache = Path(tmp.name) / "cache"
        self.cache.mkdir()
        p = patch.object(feed.vc, "CACHE", self.cache)
        p.start()
        self.addCleanup(p.stop)
        self.fields = {
            "poster": URL,
            "director": "张三",
            "token": "secret",
            "description": "https://invalid.test",
        }
        self.read = {URL: (None, True), NEW: (photo((400, 600)), False)}

    def run_feed(self):
        row = feed.draft(KEY, "参考剧", "2003", self.fields, {"poster": [NEW]})
        with (
            patch.object(feed, "candidates", return_value=[row]),
            patch.object(
                feed, "read_image", side_effect=lambda u, offline: self.read[u]
            ),
        ):
            stats = feed.build(self.dest)
        index = json.loads((self.dest / "index.json").read_bytes())
        data = feed.prior(self.dest, index["records"][KEY])
        return stats, data

    def test_incremental_no_secrets_and_verified_alternative(self):
        stats, data = self.run_feed()
        self.assertEqual(stats, {"records": 1, "changed": 1, "images": 1})
        self.assertEqual(data["fields"], {"director": "张三"})
        self.assertNotIn("https:", json.dumps(data))
        path = self.dest / data["images"]["poster"]
        self.assertEqual(feed.digest(path.read_bytes()), path.name[:64])
        stamp = (self.dest / "index.json").stat().st_mtime_ns
        self.assertEqual(self.run_feed()[0]["changed"], 0)
        self.assertEqual((self.dest / "index.json").stat().st_mtime_ns, stamp)
        self.read[NEW] = (None, True)
        self.assertEqual(self.run_feed()[1], data)
        self.fields["director"] = "李四"
        self.assertEqual(self.run_feed()[0]["changed"], 1)

    def test_dead_no_fabricated_still_or_distorted_hero(self):
        self.read[NEW] = (None, True)
        self.fields["still.1.1"] = URL
        self.fields["still.1.2"] = "http://127.0.0.1/test.jpg"
        _, data = self.run_feed()
        self.assertEqual(data["images"], {})
        self.assertEqual(data["dead"], ["poster", "still.1.1"])
        self.assertIsNone(feed.normalize(photo((500, 800)), "hero"))
        self.assertIsNone(feed.normalize(photo((800, 450)), "hero"))
        self.assertIsNone(feed.normalize(photo((1600, 900)), "poster"))
        self.assertIsNotNone(feed.normalize(photo((400, 300)), "still"))

    def test_conflicting_release_data_cannot_be_published(self):
        with self.assertRaises(ValueError):
            feed.counters({}, {"total": 24, "upinfo": 26})
        self.assertIsNone(feed.draft("catalog.360.2.../key", "测试", "2003", {}, {}))
        with (
            patch.object(feed.vc, "collect", return_value=("示例", {"id": "Sample"})),
            patch.object(
                feed.vc,
                "get",
                return_value={
                    "data": {"ent_id": "different", "title": "示例", "pubdate": "2003"}
                },
            ),
        ):
            self.assertIsNone(
                feed.fixed({"id": "Sample", "title": "示例", "year": "2003"}, True)
            )

    def test_reviewed_art_requires_exact_bytes_title_year_identity_and_purpose(self):
        url = "https://images.metahub.space/background/medium/tt1234567/img"
        self.assertEqual(feed.image_url(url), url)
        self.assertFalse(feed.image_url(url + "?key=secret"))
        self.assertFalse(feed.image_url(url.replace("background", "stream")))
        self.assertFalse(feed.image_url(url.replace("tt1234567", "private")))
        raw = photo((1280, 720))
        self.assertIsNone(feed.normalize(raw, "hero"))
        self.assertIsNone(feed.normalize(photo((1024, 576)), "hero", reviewed=True))
        master = {"sha256": feed.digest(raw), "hero": True}
        choice = {"title": "参考剧", "year": "2003", "imdb": "tt1234567", "background": master}
        manifest = self.cache / "manifest.json"
        def run():
            manifest.write_bytes(feed.encoded({KEY: choice}))
            with patch.object(feed, "REVIEWED", manifest):
                return self.run_feed()[1]["images"]
        choice["year"] = "2002"
        self.assertNotIn("hero", run())
        choice["year"] = "2003"
        choice["title"] = "同名续集"
        self.assertNotIn("hero", run())
        choice["title"] = "参考剧"
        self.read[url] = (photo((1920, 1080)), False)
        self.assertNotIn("hero", run())
        self.read[url] = (raw, False)
        master["hero"] = False
        images = run()
        self.assertIn("landscape", images)
        self.assertNotIn("hero", images)
        master["hero"] = True
        images = run()
        self.assertNotEqual(images["landscape"], images["hero"])
        self.read[url] = (None, False)
        self.assertEqual(run(), images)

    def test_transparent_logo_must_have_visible_content(self):
        data = BytesIO()
        Image.new("RGBA", (540, 240), (0, 0, 0, 0)).save(data, "PNG")
        self.assertIsNone(feed.normalize(data.getvalue(), "clearLogo"))

    def test_new_failed_snapshot_does_not_clear_working_data(self):
        self.run_feed()
        index = self.dest / "index.json"
        original = index.read_bytes()
        with (
            patch.object(feed, "candidates", return_value=[]),
            self.assertRaises(ValueError),
        ):
            feed.build(self.dest)
        self.assertEqual(index.read_bytes(), original)

    def test_movie_lookup_requires_public_id_title_kind_and_release_year(self):
        source = {
            "source": "IMDb",
            "id": "tt1234567",
            "title": "测试电影",
            "original": "Sample",
            "year": "2010",
        }
        movie = {
            "id": "tt1234567",
            "l": "Sample",
            "qid": "movie",
            "y": 2010,
            "s": "Jane Doe",
        }
        with patch.object(feed.vc, "get", return_value={"d": [movie]}) as fetch:
            result = feed.film(source, True)
            self.assertEqual(result[0]["fields"], {"actors": "Jane Doe"})
            self.assertEqual(result[0]["id"], "catalog.imdb.1.tt1234567")
            self.assertFalse(any("测试" in str(arg) for arg in fetch.call_args.args))
            movie["y"] = 2011
            self.assertIsNone(feed.film(source, True))
            movie.update(y=2010, qid="tvSeries")
            self.assertIsNone(feed.film(source, True))
        self.assertFalse(
            feed.image_url("https://m.media-amazon.com/images/M/unknown.jpg?key=test")
        )

    def test_public_image_domain_checks_include_redirects(self):
        self.assertIsNone(
            feed._ImagesOnly().redirect_request(
                None, None, 302, "", {}, "https://example.org/pic.jpg"
            )
        )
        self.assertIsNone(
            feed._ImagesOnly().redirect_request(
                None, None, 302, "", {}, "http://127.0.0.1/"
            )
        )
        self.assertIsNone(feed.normalize(photo((320, 180)), "landscape"))
        self.assertIsNone(feed.normalize(photo((480, 360)), "landscape"))
        self.assertIsNotNone(feed.normalize(photo((480, 270)), "landscape"))
