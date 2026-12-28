"""All writes are in a new test root. No network, user cache, clock or volume settings."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from .test_nas_cache import cache, Source, Response, DATA, TS, VOD, video
else:
    from test_nas_cache import cache, Source, Response, DATA, TS, VOD, video


def key(i):
    return "%064x" % i


def group(i):
    return key(1000000 + i)


class Rolling(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.s = self.open()

    def open(self):
        return cache.Store(self.root, reserve=0, rate=10**10, fetcher=Source())

    def put(self, i, work, size=1, priority=True):
        self.s.fetch = Source(Response(DATA * size))
        self.s.post(video(key(i), work=group(work), priority=priority))
        self.assertTrue(self.s.step())
        return self.s.jobs[key(i)]

    def fill(self):
        for i, work in enumerate([10, 10, 20, 30], 1):
            row = self.put(i, work)
            row.added = i
            self.s.save(row)
        self.s.quota = 4 * len(DATA)

    def keys(self):
        return sorted(int(k, 16) for k in self.s.jobs)

    def test_idle_backup_daemon_does_not_starve_downloads(self):
        self.assertFalse(cache.DiskTraffic.transfer_process(b"synobackupd"))
        self.assertTrue(cache.DiskTraffic.transfer_process(b"synobkpworker"))
        self.assertTrue(cache.DiskTraffic.transfer_process(b"synobackup"))

    def test_whole_show_fifo_and_no_automatic_redownload(self):
        self.fill()
        unrelated = self.s.folder / "personal.mp4"
        unrelated.write_bytes(b"kept")
        self.s.play(dict(id=key(1), seconds=0, watched=True))
        self.assertEqual(self.put(5, 40).state, "ready")
        self.assertEqual(self.keys(), [3, 4, 5])
        self.assertEqual(unrelated.read_bytes(), b"kept")
        self.s = self.open()
        self.assertEqual(self.keys(), [3, 4, 5])
        with self.assertRaises(cache.Problem) as exc:
            self.s.post(video(key(6), work=group(10), priority=False))
        self.assertEqual(exc.exception.code, 409)
        self.assertEqual(self.put(6, 10).state, "ready")

    def test_second_group_only_if_needed(self):
        self.fill()
        self.assertEqual(self.put(5, 40, 3).state, "ready")
        self.assertEqual(self.keys(), [4, 5])
        self.assertFalse(self.s.journal.exists())

    def test_new_episode_refreshes_whole_show(self):
        self.fill()
        self.s.jobs[key(2)].added = 10
        self.s.save(self.s.jobs[key(2)])
        self.put(5, 40)
        self.assertEqual(self.keys(), [1, 2, 4, 5])

    def test_dont_evict_group_being_extended(self):
        self.fill()
        self.put(5, 10)
        self.assertEqual(self.keys(), [1, 2, 4, 5])

    def test_reader_protects_all_episodes(self):
        self.fill()
        with self.s.media(key(2), None):
            self.put(5, 40)
        self.assertEqual(self.keys(), [1, 2, 4, 5])

    def test_two_independent_paused_sessions(self):
        self.fill()
        for session in [8, 9]:
            self.s.hold(dict(session=key(session), work=group(10), seconds=90))
        self.s.hold(dict(session=key(8), work=group(10), seconds=0))
        self.put(5, 40)
        self.assertEqual(self.keys(), [1, 2, 4, 5])

    def test_queued_or_pinned_series_protected_and_no_partial_reclaim(self):
        self.fill()
        self.s.play(dict(id=key(1), seconds=90))
        self.assertIsNone(self.s.next_job())
        self.s.play(dict(id="", seconds=0))  # Allow downloads without releasing the episode.
        self.s.post(video(key(7), work=group(20), night=True, priority=False))
        row = self.put(5, 40, 2)
        self.assertEqual(row.state, "waiting_space")
        self.assertEqual(self.keys(), [1, 2, 3, 4, 5, 7])
        self.assertEqual(self.s.lookup(key(4))["state"], "ready")

    def test_unknown_legacy_group_and_untrusted_input_never_drive_cleanup(self):
        self.fill()
        self.s.post(video(key(5)))
        self.s.fetch = Source(Response(DATA))
        self.s.step()
        self.assertEqual(self.keys(), [1, 2, 3, 4, 5])
        self.assertEqual(self.s.lookup(key(5))["state"], "failed")
        for bad in ["", "..", None, "a" * 65]:
            with self.assertRaises(cache.Problem):
                self.s.post(video(key(6), work=bad))

    def test_too_large_or_rejected_content_does_not_evict(self):
        self.fill()
        self.assertEqual(self.put(5, 40, 5).state, "failed")
        self.s.fetch = Source(Response(b"<html>bad</html>"))
        self.s.post(video(key(6), work=group(50)))
        self.s.step()
        self.assertEqual(self.keys(), [1, 2, 3, 4, 5, 6])
        self.assertFalse(self.s.suppressed)

    def test_pressure_from_floor_alone(self):
        self.fill()
        self.s.quota *= 10
        self.s.reserve = 5000000
        disk = cache.shutil.disk_usage(self.root)
        def free(_):
            released = 4 - sum(j.state == "ready" for j in self.s.jobs.values())
            return disk._replace(free=self.s.reserve + max(0, released) * len(DATA))
        with patch.object(cache.shutil, "disk_usage", side_effect=free):
            self.put(5, 40)
        self.assertEqual(self.keys(), [3, 4, 5])

    def test_crash_and_resume_committed_work(self):
        self.fill()
        parts = [self.s.jobs[key(i)] for i in [1, 2]]
        record = dict(work=group(10), rows=[self.s._snapshot(j) for j in parts])
        self.s._atomic(self.s.journal, record)
        self.s.data(parts[0]).unlink()
        self.s = self.open()
        self.assertEqual(self.keys(), [3, 4])
        self.assertIn(group(10), self.s.suppressed)
        self.assertFalse(self.s.journal.exists())

    def test_preflight_rejects_modified_sibling_before_first_unlink(self):
        self.fill()
        self.s.data(self.s.jobs[key(2)]).write_bytes(b"changed")
        self.assertEqual(self.put(5, 40).state, "failed")
        self.assertEqual(self.keys(), [1, 2, 3, 4, 5])
        self.assertFalse(self.s.journal.exists())

    def test_no_roll_for_incomplete_hls_size(self):
        self.fill()
        self.s.fetch = Source(Response(VOD), Response(TS), Response(b"<html>"))
        self.s.post(video(key(5), work=group(40)))
        self.s.step()
        self.assertEqual(self.keys(), [1, 2, 3, 4, 5])

    def test_catalog_paging_and_stale_revision(self):
        for i in range(4096):
            j = cache.Job(key(i), "a" * 64, False, "file", "", work=group(i // 10), state="ready")
            self.s.jobs[j.id] = j
        ids = []
        cursor = rev = 0
        while True:
            page = self.s.page(dict(cursor=cursor, revision=rev))
            ids.extend(r["id"] for r in page["jobs"])
            cursor, rev = page["next"], page["revision"]
            if not cursor:
                break
        self.assertEqual(len(set(ids)), 4096)
        self.assertEqual(len(self.s.lookup()["jobs"]), 128)
        self.s.post(video(key(4100), work=group(1000)))
        with self.assertRaises(cache.Problem) as exc:
            self.s.page(dict(cursor=64, revision=rev))
        self.assertEqual(exc.exception.code, 409)
