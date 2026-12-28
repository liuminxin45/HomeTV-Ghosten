import tempfile
import threading
import unittest
from pathlib import Path
from source311 import Cooling, Anynab, VERSION, combine

ROW = {"title":"样片","year":2025,"season":1,"episode":3}
SHARE = {"id":"m","kind":"tv","title":"样片 2025 第3集","protocol":"cloudshare",
         "share":{"shareKind":"folder","provider":"quark","url":"https://pan.quark.cn/s/abcdefabcdef"}}


class Sources(unittest.TestCase):
    def test_frozen_index_targets_and_net_gain(self):
        from index_probe311 import matrix, evaluate
        self.assertEqual(len(matrix()),120)
        rows = [dict(A=i<10,B=i<16,C=i<16,wrong=False) for i in range(120)]
        self.assertEqual(evaluate([])["status"],"unmeasured")
        self.assertTrue(evaluate([rows]*3)["eligible"])
        rows[2]["C"]=False
        self.assertFalse(evaluate([rows]*3)["eligible"])
        rows[2]["wrong"]=True
        self.assertEqual(evaluate([rows]*3)["status"],"wrong-episode")

    def test_opt_in_only(self):
        with tempfile.TemporaryDirectory() as root:
            a = Anynab(Path(root))
            self.assertEqual(a.lookup(ROW, threading.Event()),[])
            a.path.write_text('{"enabled":true,"endpoint":"http://localhost/anynab"}')
            self.assertIsNone(a.config())
            a.path.write_text('{"enabled":true,"endpoint":"https://public.example/anynab"}')
            self.assertEqual(a.lookup(ROW, threading.Event(), saving=True),[])

    def test_dedupe_exclude_junk_and_other_versions(self):
        calls = []
        def get(path):
            calls.append(path)
            if path == "manifest":
                return dict(searches=dict(tv=["q","provider","season","episode"]),
                            protocols=["cloudshare"],apiVersions=[VERSION],shares={"providers":[{"id":"quark"}]})
            bad = dict(SHARE["share"],url="https://pan.quark.cn/s/123456123456")
            return {"pagination":{"nextCursor":"page2"},"items":[
                dict(SHARE,id="a",kind="movie",share=bad),dict(SHARE,id="b",share=dict(bad,shareKind="collection")),
                dict(SHARE,id="c",subject=dict(season=4),share=bad),
                dict(SHARE,id="d",share=dict(bad,provider="other")),
                dict(SHARE,id="e",protocol="torrent",share=bad),SHARE]}
        out = Anynab.search(ROW,get)
        self.assertEqual(len(calls),3)
        self.assertIn("episode=3",calls[1])
        self.assertIn("cursor=page2",calls[2])
        self.assertEqual(out,[(SHARE["share"]["url"],"")])
        self.assertEqual(combine(out,out),out)

    def test_empty_success_and_single_half_open_probe(self):
        now = [100]
        c = Cooling(lambda:now[0])
        for pause in (0,0,60,300,900):
            self.assertTrue(c.enter())
            c.finish(False)
            if pause:
                self.assertFalse(c.enter())
                now[0] += pause
        self.assertTrue(c.enter())
        self.assertFalse(c.enter())
        c.finish(True)
        self.assertEqual(c.until,0)
        c.finish(False,1200)
        self.assertFalse(c.enter())
