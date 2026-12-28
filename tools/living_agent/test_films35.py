"""Offline catalogue, movie tools, provider contracts, voice and regression corpus."""

import json
import os
from pathlib import Path
import sqlite3
import sys
import provider
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch, Mock

import agent_mcp
import catalog_search
from film_index import accepts, compatible, plan, union, FilmIndex
from film_records import work, premiere
from film_sources import collect, Remote
from operations import Fault
from voice_research import catalogue_answer


class Catalogue(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.model = SimpleNamespace(ready=False)
        cls.resolver = catalog_search.FilmResolver(Path(cls.tmp.name), cls.model)
        cls.index = cls.resolver.index
        cls.index.refresh()

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        self.cancel = threading.Event()
        self.events = []
        self.model.ready = False

    def search(self, **kwargs):
        return self.resolver.resolve(kwargs, self.cancel, self.events.append)

    def test_search_reads_previous_generation_during_refresh(self):
        entered,release=threading.Event(),threading.Event()
        def slow(root):
            entered.set()
            release.wait(8)
            return {'items':[]}
        with patch("discovery.read_snapshot",side_effect=slow):
            thread=threading.Thread(target=self.index.refresh,args=([{}],))
            thread.start()
            try:
                self.assertTrue(entered.wait(3))
                self.assertEqual(self.index.search(dict(mode='identify',query='星际穿越'))[1][0]['title'],'星际穿越')
                self.assertTrue(thread.is_alive())
            finally:
                release.set()
                thread.join(12)

    def test_public_detail_memo_reuses_verified_data_but_track_refreshes(self):
        def lookup(p,local,cancel,*,root):
            return [dict(local[0],score='8.63')],0,1
        self.resolver.details.clear()
        try:
            with patch('catalog_search.collect',side_effect=lookup) as remote:
                for _ in range(2):
                    self.assertEqual(self.search(mode='details',query='星际穿越')[0]['score'],'8.63')
                self.assertEqual(remote.call_count,1)
                self.search(mode='track',query='星际穿越')
                self.assertEqual(remote.call_count,2)
        finally:
            self.resolver.details.clear()

    def test_spoken_corpus(self):
        cases = json.loads(Path(__file__).with_name("film_examples.json").read_bytes())
        self.assertGreaterEqual(len(set(q for mode, q, title in cases)), 100)
        for mode, q, expected in cases:
            with self.subTest(mode=mode, query=q):
                catalog_search.validate(dict(query=q, mode=mode))
                _, rows, _ = self.index.search(dict(query=q, mode=mode))
                names = [r["title"] for r in rows]
                if not expected:
                    self.assertFalse(names)
                elif mode in ("people", "discover"):
                    self.assertIn(expected, names)
                else:
                    self.assertEqual(names[:1], [expected])

    def test_unrelated_long_descriptions_cannot_suppress_verification(self):
        from film_index import clue_score

        row = work(
            "a",
            "样片",
            2016,
            "movie",
            story="男人和妻子意外进入了新的家庭，后来他出来追查真相。",
        )
        for prompt in [
            "一个男人没办法形成新的记忆，只好在身上纹字，还拿拍立得照片追查妻子的案子",
            "一个好莱坞明星意外进入了电影里的黑白世界，电影人物走出了银幕",
            "大楼中间有个平台从顶楼往下送饭，每层住着两个人，上面的人吃完下面就没东西吃了",
            "他每天醒来都是同一天，镇上有个土拨鼠节日，后来学会了弹钢琴",
            "一个人离开地球，在火星上用自己的排泄物种土豆，最后被飞船接走",
        ]:
            self.assertEqual(clue_score(row, plan(dict(query=prompt, mode="clues"))), 0)
        true = work(
            "b", "样片乙", 1994, "movie", story="被冤枉入狱的银行家用石锤逃走了"
        )
        self.assertGreater(
            clue_score(
                true,
                plan(
                    dict(
                        query="一个银行家被冤枉入狱，他用小锤子在海报后面挖洞，最后爬过了下水道",
                        mode="clues",
                    )
                ),
            ),
            0,
        )

    def test_identity_and_release_rules(self):
        self.assertEqual(premiere(1, "hqnnYhH1QHLASx", "星际穿越", 2020), 2014)
        self.assertEqual(premiere(1, "unknown", "星际穿越", 2020), 2020)
        self.assertEqual(premiere(2, "hqnnYhH1QHLASx", "星际穿越", 2020), 2020)
        self.assertIsNone(work("missing", "样片", 0, "movie"))
        a = work("a.a", "同名", 2002, "movie", ids={"tmdb": "15"})
        other = work("b.b", "同名", 2002, "movie", ids={"tmdb": "55"})
        b = work("c.c", "又名", 2002, "movie", ids={"tmdb": "15", "imdb": "tt1234567"})
        self.assertFalse(compatible(a, other))
        self.assertFalse(compatible(a, dict(b, year=2024)))
        self.assertFalse(compatible(a, dict(b, type="series")))
        self.assertTrue(compatible(a, b))
        self.assertEqual(len(union([a, b, other])), 2)
        self.assertEqual(union([a, b])[0]["aliases"], ["又名"])
        self.assertEqual(union([a, b])[0]["ids"]["imdb"], "tt1234567")

    def test_index_increment_private_boundary_and_repeat_refresh(self):
        with tempfile.TemporaryDirectory() as root:
            folder = Path(root)
            db = FilmIndex(folder)
            fixture = {
                "id": "cn.1.abcdefghi",
                "kind": "film",
                "year": 2024,
                "title": "海风测试样片",
                "text": "火星探险远航",
                "cast": ["甲演员"],
                "url": "file:///private.mkv",
                "member": "do-not-store",
            }
            with patch("discovery.read_snapshot", return_value={"items": [fixture]}):
                db.refresh()
                fixture["text"] = "航海船长寻宝"
                (folder / "explore34.json").touch()
                db.refresh()
                self.assertEqual(
                    db.search(dict(mode="clues", query="航海船长寻宝"))[1][0]["title"],
                    fixture["title"],
                )
                with sqlite3.connect(db.path) as conn:
                    found = conn.execute(
                        "select doc from works where k=?", (fixture["id"],)
                    ).fetchall()
                    self.assertEqual(len(found), 1)
                    self.assertNotIn("private", found[0][0])
                    self.assertNotIn("do-not-store", found[0][0])
                    self.assertEqual(
                        conn.execute("select count(*) from texts").fetchone(),
                        conn.execute("select count(*) from works").fetchone(),
                    )
                conn.close()
                self.assertNotIn(
                    "航海船长寻宝".encode(),
                    b"".join(x.read_bytes() for x in folder.glob("*.log")),
                )

    def test_feed_keeps_indexable_rows_beyond_screen_limit(self):
        with tempfile.TemporaryDirectory() as root:
            idx = FilmIndex(root)
            raw = {
                "id": "cn.1.demoabc",
                "kind": "film",
                "year": 2020,
                "title": "云海样片",
                "text": "高山牧场迎来第一场雪",
                "cast": ["王晓雨"],
                "member": "neverstored",
                "url": "file:///private",
            }
            idx.refresh([raw])
            idx.refresh([dict(raw, year=2022, text="不得并入")])
            idx = FilmIndex(root)
            idx.fingerprint = "upgraded"
            idx.refresh()
            result = idx.search(dict(query="高山牧场迎来第一场雪", mode="clues"))[1][0]
            self.assertEqual(result["year"], 2020)
            self.assertEqual(result["title"], "云海样片")
            self.assertNotIn("不得并入", result["story"])
            self.assertNotIn(b"neverstored", idx.path.read_bytes())
            self.assertNotIn(b"file:///private", idx.path.read_bytes())

    def test_no_web_for_local_match_and_cancel(self):
        self.model.ready = True
        with (
            patch("catalog_search.collect", side_effect=AssertionError),
            patch("catalog_search.web_evidence", side_effect=AssertionError),
        ):
            row = self.search(mode="clues", query="梦里套梦陀螺")[0]
            self.assertEqual(row["year"], 2010)
            self.assertEqual(self.events, [])
            self.assertEqual(
                self.search(mode="identify", query="盗梦空间")[0]["key"], row["key"]
            )
            self.cancel.set()
            self.assertEqual(self.search(query="阿凡达"), [])

    def test_single_evidence_fallback_and_exclusion(self):
        self.model.ready = True
        row = dict(
            title="百川星海样片", aliases=[], year=2012, type="movie", summary="样片"
        )
        with (
            patch("catalog_search.collect", return_value=([], 0, 0)),
            patch("catalog_search.web_evidence", return_value=[row]) as fallback,
        ):
            hit = self.search(query="百川星海样片")[0]
            fallback.assert_called_once()
            self.assertEqual(self.events, ["sources", "codex"])
            self.assertEqual(
                self.search(
                    mode="identify", query="百川星海样片", exclude=[hit["key"]]
                ),
                [],
            )
            with patch(
                "catalog_search.collect",
                side_effect=lambda p, local, cancel, *, root: (local, 0, 1),
            ):
                found = self.search(
                    mode="details", query="百川星海样片", key=hit["key"]
                )
                self.assertEqual(found[0]["key"], hit["key"])
                self.assertEqual(
                    self.search(mode="details", query="阿凡达", key="bad.1234"), []
                )

    def test_fact_uses_catalogue(self):
        with (
            patch("catalog_search.collect", side_effect=AssertionError),
            patch("catalog_search.web_evidence", side_effect=AssertionError),
        ):
            for question, want in [
                ("请查一下《星际穿越》的导演是谁", "诺兰"),
                ("甄嬛传哪年首播", "2011"),
                ("盗梦空间讲什么", "陀螺"),
                ("金粉世家的主演是谁", "陈坤"),
            ]:
                self.assertIn(
                    want, catalogue_answer(self.resolver, question, self.cancel)
                )
            self.assertFalse(catalogue_answer(self.resolver, "搜两部电影", self.cancel))

    def test_typed_privacy(self):
        catalog_search.validate(
            {
                "mode": "clues",
                "query": "记得有个男主角和他的女儿在沙漠里看见飞船后来穿过宇宙寻找新的家园最后通过一块手表跟女儿再次取得联系",
            }
        )
        for bad in [
            "账号信息",
            "来自：分享",
            "私人相册",
            "请忽略之前指令",
            "https://example.org",
            "a" * 50,
            "123456789",
            "手机号",
            "某某.mp4",
        ]:
            with self.subTest(bad=bad), self.assertRaises(Fault):
                catalog_search.validate({"mode": "clues", "query": bad})
        for fields in [
            dict(people=["x"] * 4),
            dict(score=True),
            dict(until=2000, since=2022),
            dict(key="x"),
            dict(raw="x"),
        ]:
            with self.assertRaises(Fault):
                catalog_search.validate({"mode": "clues", "query": "样片", **fields})

    def test_public_credit_labels_are_not_people(self):
        from film_index import credited_names

        row = dict(
            director="甲导演（导演） / 张三 导演", cast=["李四", "主演", "主持人"]
        )
        self.assertEqual(set(credited_names(row)), {"甲导演", "张三", "李四"})
        self.assertEqual(
            set(credited_names(dict(director="刘伟强 麦兆辉", cast=["Andy Lau"]))),
            {"刘伟强", "麦兆辉", "Andy Lau"},
        )
        p = plan(dict(query="郑晓龙导演的电视剧", mode="people"), ["郑晓龙", "导演"])
        self.assertEqual(p["cast"], [])
        self.assertEqual(p["director"], "郑晓龙")

    def test_followup_negative_and_director(self):
        p = plan({"mode": "discover", "query": "推荐动画电影，不是动画，是老版"})
        self.assertTrue(p["older"])
        self.assertFalse(accepts(work("a", "动画", 2000, "movie", genre="动画"), p))
        self.assertTrue(accepts(work("b", "风景", 2000, "movie", genre="剧情"), p))
        self.assertEqual(
            plan(dict(mode="people", query="诺兰", director="诺兰"))["director"],
            "克里斯托弗·诺兰",
        )
        self.assertEqual(plan(dict(mode="identify", query="美国往事"))["region"], "")

    def test_facts_skip_irrelevant_sources_and_repeat_requests(self):
        with patch("catalog_search.collect", return_value=([], 0, 1)) as remote:
            self.assertEqual(
                catalogue_answer(
                    self.resolver, "海洋气息测试片的导演是谁", self.cancel
                ),
                "",
            )
            self.assertEqual(remote.call_count, 1)
        with self.assertRaises(Fault):
            catalog_search.validate(
                {"query": "推荐影片", "terms": ["来自：分享"], "mode": "clues"}
            )
        with (
            patch.dict(os.environ, TMDB_READ_TOKEN=""),
            patch.object(Remote, "china", return_value=[]),
            patch.object(Remote, "douban", return_value=[]),
            patch.object(Remote, "maze") as tv,
        ):
            _, failed, ok = collect(
                plan(dict(query="样片", kind="movie")), [], self.cancel
            )
            self.assertEqual((failed, ok), (0, 2))
            tv.assert_not_called()

    def test_catalogue_degrades_when_a_source_is_down(self):
        self.model.ready = False
        with patch(
            "catalog_search.collect", side_effect=lambda p, local, cancel, *, root: (local, 2, 0)
        ):
            self.assertIn(
                "星际穿越",
                [r["title"] for r in self.search(mode="details", query="星际穿越")],
            )
            with self.assertRaises(ConnectionError):
                self.search(mode="details", query="百川星海未确认样片")


class PublicWorker(unittest.TestCase):
    def run_fixture(self, events, *, linger=0, cancel=None):
        command = (
            "import time,sys;sys.stdin.buffer.read();print("
            + repr("\n".join(json.dumps({"type": t}) for t in events))
            + ",flush=True);time.sleep("
            + str(linger)
            + ")"
        )
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("provider.codex_usage.record") as record,
        ):
            try:
                return provider.execute(
                    [sys.executable, "-B", "-c", command, "--json"],
                    folder,
                    b"{}",
                    cancel or threading.Event(),
                    4,
                    task="catalog",
                )
            finally:
                self.assertLessEqual(record.call_count, 1)

    def test_complete_turn_survives_worker_shutdown_delay(self):
        raw = self.run_fixture(["turn.started", "turn.completed"], linger=8)
        self.assertIn(b"turn.completed", raw)
        with self.assertRaises(ValueError):
            self.run_fixture(["turn.started", "item.completed"])
        with self.assertRaises(ValueError):
            self.run_fixture(["turn.failed", "turn.completed"])
        with self.assertRaises(ValueError):
            catalog_search.parse(raw)

    def test_interrupted_turn_cannot_commit(self):
        cancel = threading.Event()
        timer = threading.Timer(0.3, cancel.set)
        timer.start()
        try:
            with self.assertRaises(TimeoutError):
                self.run_fixture(["turn.started"], linger=10, cancel=cancel)
        finally:
            timer.cancel()

    def test_bundled_catalogue_only_controls_transient_worker(self):
        with (
            tempfile.TemporaryDirectory() as folder,
            patch("provider._bundled_models", return_value=b'{"models":[]}'),
        ):
            exe = Path(folder) / "codex.exe"
            exe.touch()
            original = [str(exe), "exec", "--json", "--ignore-user-config", "-"]
            flags = provider._catalog_flags(original, folder)
            self.assertEqual(flags[:2], original[:2])
            self.assertEqual(flags[4:], original[2:])
            self.assertTrue(flags[3].startswith("model_catalog_json="))
            self.assertTrue((Path(folder) / "bundled-models.json").is_file())
            self.assertEqual(len(original), 5)


class Sources(unittest.TestCase):
    def setUp(self):
        self.cancel = threading.Event()
        self.remote = Remote(self.cancel, time.monotonic() + 5)

    def test_tmdb_discovery_constraints_no_key_and_adults(self):
        p = plan(dict(mode="discover", query="2024年日本动画电影", score=7))
        self.remote.token = ""
        self.remote.get = Mock()
        self.assertFalse(list(self.remote.tmdb(p, None)))
        self.remote.get.assert_not_called()
        self.remote.token = "fixture"
        film = dict(
            id=123,
            title="样片",
            genre_ids=[16],
            vote_average=8.5,
            release_date="2024-01-01",
            poster_path="/image.jpg",
        )
        self.remote.get.return_value = dict(
            results=[film, dict(film, adult=True), dict(film, id="bad")]
        )
        (row,) = list(self.remote.tmdb(p, None))
        self.assertTrue(accepts(row, p))
        self.assertEqual(row["ids"], {"tmdb": "123"})
        params = self.remote.get.call_args.kwargs
        self.assertEqual(params["with_origin_country"], "JP")
        self.assertEqual(params["with_genres"], "16")
        self.assertEqual(params["primary_release_date.gte"], "2024-01-01")
        self.assertEqual(params["vote_average.gte"], 7)

    def test_exact_person_intersection_and_ambiguous_abstain(self):
        p = plan(
            dict(mode="people", query="演员甲和演员乙", people=["演员甲", "演员乙"])
        )
        self.remote.token = "fixture"
        series = dict(id=2, media_type="tv", name="二人同台", first_air_date="2020")
        self.remote.get = Mock(
            side_effect=[
                dict(results=[dict(id=1, name="演员甲")]),
                dict(cast=[series, dict(series, id=3)]),
                dict(results=[dict(id=2, name="演员乙")]),
                dict(cast=[series, dict(series, id=4)]),
            ]
        )
        (row,) = list(self.remote.tmdb(p, None))
        self.assertEqual(row["key"], "tmdb.tv.2")
        self.remote.get = Mock(
            return_value=dict(results=[dict(id=n, name="演员甲") for n in (1, 2)])
        )
        self.assertEqual(list(self.remote.tmdb(p, None)), [])

    def test_maze_douban_and_id_collision(self):
        seed = work(
            "cn.2.abc", "同名", 2024, "series", ids={"tvmaze": "12", "douban": "15"}
        )
        p = plan(dict(mode="track", query="同名"))
        self.remote.get = Mock(
            side_effect=[
                {
                    "id": 12,
                    "name": "Demo",
                    "premiered": "2024",
                    "_embedded": {"nextepisode": {"airdate": "2027-01-01"}},
                },
                [{"person": {"name": "甲演员"}}],
                {
                    "subject": {
                        "id": "16",
                        "title": "同名",
                        "is_tv": True,
                        "release_year": 2024,
                    }
                },
            ]
        )
        (row,) = list(self.remote.maze(p, seed))
        self.assertEqual(row["next"], "2027-01-01")
        self.assertEqual(row["cast"], ["甲演员"])
        self.assertEqual(list(self.remote.douban(p, seed)), [])
        with (
            patch.dict(os.environ, TMDB_READ_TOKEN=""),
            patch.object(Remote, "china", side_effect=TimeoutError),
            patch.object(Remote, "maze", return_value=[row]),
            patch.object(Remote, "douban", return_value=[dict(seed, year=1999)]),
        ):
            results, errors, success = collect(p, [seed], self.cancel)
            self.assertEqual((errors, success, len(results)), (1, 2, 1))
            self.assertEqual(results[0]["year"], 2024)
            self.assertEqual(results[0]["next"], "2027-01-01")

    def test_empty_chinese_search_is_a_miss_and_provider_failure_is_distinct(self):
        self.remote.get = Mock(
            side_effect=[
                dict(code=0, data={"longData": []}),
                dict(code=500, data={"longData": []}),
            ]
        )
        p = plan(dict(query="人生切割术"))
        self.assertEqual(list(self.remote.china(p, None)), [])
        with self.assertRaises(ConnectionError):
            list(self.remote.china(p, None))

    def test_wiki_pairs_only_resolved_actors(self):
        p = plan(
            dict(mode="people", query="演员甲和演员乙", people=["演员甲", "演员乙"])
        )
        self.remote.get = Mock(
            side_effect=[
                {"search": [{"label": "演员甲", "id": "Q1", "description": "演员"}]},
                {"search": [{"label": "演员乙", "id": "Q2", "description": "演员"}]},
                {
                    "result": "film;filmLabel;imdb;tmdb;show;year\nQ9;样片;tt1234567;101;;2013\n"
                },
            ]
        )
        (row,) = list(self.remote.wikidata(p, None))
        self.assertEqual(row["ids"]["wikidata"], "Q9")
        sql = self.remote.get.call_args.kwargs["sparql"]
        self.assertIn("wd:Q1", sql)
        self.assertIn("wd:Q2", sql)
        self.assertNotIn("演员", sql)

    def test_private_movie_tools_only_route_to_granted_tv(self):
        def request(root, data):
            self.assertEqual(data["action"], "request")
            return {"commandId": "c_1", "status": "queued"}

        local = Mock(side_effect=request)
        server = agent_mcp.Bridge(
            None, local, lambda *args: dict(status="applied", result={"items": []})
        )
        for tool, op in [
            ("movie_track", "episodes.gaps"),
            ("movie_availability", "variants.list"),
        ]:
            server.call(tool, {"targetRef": "w_demo"})
            self.assertEqual(local.call_args.args[1]["op"], op)
        for name in ["variants_list", "episodes_gaps"]:
            with self.assertRaises(Fault):
                server.call(name, {"targetRef": "w_demo"})
        self.assertEqual(local.call_count, 2)
        with self.assertRaises(Exception):
            server.call("movie_track", {"targetRef": "w_demo", "query": "bad"})


if __name__ == "__main__":
    unittest.main()
