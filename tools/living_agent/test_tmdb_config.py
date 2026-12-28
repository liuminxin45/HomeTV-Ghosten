"""Offline contract checks for private TMDB storage and verified identities."""

import os
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest.mock import patch, Mock

from film_index import plan
from film_records import work
from film_sources import Remote
from tmdb_config import configure, read_token


class TMDBTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.dict(os.environ))
        os.environ.pop("TMDB_READ_TOKEN", None)
        self.remote = Remote(threading.Event(), time.monotonic() + 6, root=self.root)
        self.remote.token = "fixture"
        self.remote.get = Mock()

    def test_private_storage_is_scoped_and_overrides_do_not_escape(self):
        demo = "fixture.valid.read"
        self.assertEqual(read_token(self.root), "")
        with (
            patch("voice_config._dpapi", side_effect=lambda data, protect: data[::-1]),
            patch.object(
                Remote,
                "get",
                return_value={"id": 157336, "external_ids": {"imdb_id": "tt0816692"}},
            ),
        ):
            configure(self.root, demo)
            self.assertNotIn(demo.encode(), (self.root / "tmdb.dpapi").read_bytes())
            self.assertEqual(read_token(self.root), demo)
            self.assertEqual(read_token(), "")
            self.assertEqual(read_token(self.root / "unrelated"), "")
            self.assertNotIn("TMDB_READ_TOKEN", os.environ)
            os.environ["TMDB_READ_TOKEN"] = ""
            self.assertEqual(read_token(self.root), "")
            os.environ["TMDB_READ_TOKEN"] = "invalid\nheader"
            self.assertEqual(read_token(self.root), "")
            os.environ["TMDB_READ_TOKEN"] = "override"
            self.assertEqual(read_token(self.root), "override")

    def test_failure_preserves_previous_file_and_disables_broken_credentials(self):
        target = self.root / "tmdb.dpapi"
        target.write_bytes(b"previous")
        with (
            patch.object(Remote, "get", return_value={"id": 1}),
            self.assertRaises(ValueError),
        ):
            configure(self.root, "fixture.pending.token")
        self.assertEqual(target.read_bytes(), b"previous")
        with patch("voice_config._dpapi", side_effect=OSError):
            self.assertEqual(read_token(self.root), "")
        with (
            patch.object(Remote, "get", side_effect=AssertionError),
            self.assertRaises(ValueError),
        ):
            configure(self.root, "invalid")
        self.assertEqual(target.read_bytes(), b"previous")

    def test_crosswalk_role_and_joint_credits(self):
        p = plan(
            {
                "query": "演员甲和演员乙一起演的电影",
                "mode": "people",
                "people": ["演员甲", "演员乙"],
                "kind": "movie",
            }
        )
        seed = work(
            "cn.1.abc", "样片", 2018, "movie", ids={"tmdb": "44", "imdb": "tt1234567"}
        )
        cast = [{"name": "演员甲", "id": 12}, {"name": "演员乙", "id": 34}]
        record = {
            "id": 44,
            "release_date": "2018-01-01",
            "external_ids": {"imdb_id": "tt1234567"},
            "credits": {"cast": cast},
        }
        joint = {
            "id": 60,
            "media_type": "movie",
            "title": "共同主演",
            "release_date": "2023-02-01",
        }
        self.remote.get.side_effect = [
            record,
            {"cast": [joint, dict(joint, id=62)]},
            {"cast": [joint, dict(joint, id=63)]},
        ]
        (row,) = list(self.remote.tmdb(p, seed))
        self.assertEqual(row["ids"]["tmdb"], "60")
        self.assertEqual(
            [c.args[1] for c in self.remote.get.call_args_list],
            ["movie/44", "person/12/combined_credits", "person/34/combined_credits"],
        )
        self.remote.get.side_effect = [
            dict(record, release_date="1998-01-01"),
            dict(results=[{"name": "演员甲", "id": 1}, {"name": "演员甲", "id": 2}]),
        ]
        self.assertEqual(list(self.remote.tmdb(p, seed)), [])

    def test_translated_series_verified_against_original_and_year(self):
        seed = work("maze.77", "译名", 2022, "series", aliases=["Original Show"])
        p = plan({"mode": "track", "query": "译名"})
        series = {
            "name": "Original Show",
            "original_name": "Original Show",
            "id": 8,
            "first_air_date": "2022-01-01",
        }
        self.remote.get.side_effect = [
            {"results": [series, dict(series, id=7, first_air_date="2002-06-01")]},
            dict(series, number_of_episodes=19),
        ]
        (row,) = list(self.remote.tmdb(p, seed))
        self.assertEqual(row["episodes"], "19")
        self.assertEqual(row["ids"]["tmdb"], "8")
        self.assertEqual(
            self.remote.get.call_args_list[0].kwargs["query"], "Original Show"
        )
        self.remote.get.side_effect = [{"results": [series, dict(series, id=9)]}]
        self.assertEqual(list(self.remote.tmdb(p, seed)), [])

    def test_auth_only_on_tmdb_header(self):
        with patch("film_sources.urllib.request.build_opener") as op:
            op.return_value.open.return_value.__enter__.return_value.read.return_value = b"{}"
            for station in ("tmdb", "maze", "douban"):
                remote = Remote(threading.Event(), time.monotonic() + 10)
                remote.token = "fixture"
                remote.get(station)
                req = op.return_value.open.call_args.args[0]
                self.assertNotIn("fixture", req.full_url)
                self.assertEqual(
                    req.get_header("Authorization"),
                    "Bearer fixture" if station == "tmdb" else None,
                )
