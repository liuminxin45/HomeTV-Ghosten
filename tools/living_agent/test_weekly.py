"""Release-level checks use only packaged assets, never a real member or LAN."""
import datetime
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import discovery
import film_index
from film_records import ASSETS,from_card
from catalogue_mirror import public

class Weekly(unittest.TestCase):
    def test_specific_action_cannot_be_replaced_by_the_setting(self):
        criteria = film_index.plan({"query": "宇航员在火星种土豆", "mode": "clues"})
        partial = {"title": "旅行", "story": "宇航员飞向火星"}
        correct = {"title": "求生", "story": "宇航员困在火星上种植土豆"}
        self.assertEqual(film_index.clue_score(partial, criteria), 0)
        self.assertGreater(film_index.clue_score(correct, criteria), 0)

    def test_rows_and_original_art(self):
        manifest = json.loads((ASSETS / "weekly.json").read_bytes())
        day=datetime.date.fromisoformat(manifest["day"])
        self.assertEqual(manifest["v"],1)
        rows=manifest["items"]
        self.assertEqual(len(rows),720)
        self.assertEqual(len({row["id"] for row in rows}),720)
        for row in rows:
            self.assertTrue(discovery.fit_public(row,day))
            self.assertIsNotNone(from_card(row))
            self.assertEqual(from_card(row)['year'], row['year'])
            self.assertIn(row["poster"],manifest["art"])
        for url,name in manifest["art"].items():
            self.assertEqual(discovery.photo(url),url)
            self.assertRegex(name,r'^week-[a-f0-9]{24}\.webp$')
            data=(ASSETS/name).read_bytes()
            self.assertEqual(name,"week-"+hashlib.sha256(data).hexdigest()[:24]+".webp")
            self.assertEqual(data[8:12],b"WEBP")

    def test_reject_dates_and_bad_public_fields(self):
        now = datetime.date(2024,3,1)
        row = discovery.card("tmdb.movie.123","示例",2024,"film","剧情","说明",
            "https://image.tmdb.org/t/p/w500/x.jpg","")
        for changes in [{"premiere":"2024-02-30"},{"premiere":"2024-03-02"},
                        {"premiere":"2024-2-1"},{"title":"https://example.com"},
                        {"path":"private"},{"year":2025},{"cast":[4]}]:
            self.assertIsNone(discovery.fit_public({**row,**changes},now))
        ok=discovery.fit_public(dict(row,premiere="2024-02-29",text="片"*1850),now)
        self.assertEqual(len(ok["text"]),1100)
        self.assertEqual(ok["premiere"],"2024-02-29")
        rerun=discovery.fit_public(dict(row,year=2014,premiere="2024-02-29"),now)
        self.assertEqual(rerun["year"],2014)
        self.assertNotIn("premiere",rerun)
        public.validate(discovery.encode(dict(v=1,day=now.isoformat(),items=[ok])))

    def test_installed_pack_is_searchable_without_fresh_feed(self):
        with tempfile.TemporaryDirectory() as tmp:
            idx=film_index.FilmIndex(Path(tmp))
            idx.refresh()
            item=next(r for r in json.loads((ASSETS/"weekly.json").read_bytes())["items"]
                      if r["id"].startswith("tmdb.") and len(r["title"])>=4)
            self.assertIn(from_card(item)["key"],{p["key"] for p in idx.profiles})
