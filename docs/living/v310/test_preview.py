import itertools
import unittest
from dataclasses import replace

if __package__:
    from .preview import Episode, Plan, preview
else:
    from preview import Episode, Plan, preview


class Examples(unittest.TestCase):
    def setUp(self):
        self.items = [Episode(1, 1, 5), Episode(1, 2, 6), Episode(2, 3, 7), Episode(3, 4, 4060, True)]

    def test_no_request_no_expiry(self):
        self.assertEqual(preview(self.items, free=0), Plan("idle"))
        self.assertEqual(preview(self.items, remaining=2), Plan("admit"))

    def test_entire_titles_and_stop(self):
        self.assertEqual(preview(self.items, incoming=4, remaining=10), Plan("recheck", 8, (1,)))
        self.assertEqual(preview(self.items, incoming=4, remaining=15), Plan("recheck", 13, (1, 2)))
        self.assertEqual(preview(self.items, incoming=4, remaining=21), Plan("wait", 19))

    def test_partial_and_protected(self):
        self.items[1] = replace(self.items[1], protected=True)
        self.assertEqual(preview(self.items, incoming=4, remaining=7), Plan("recheck", 5, (2,)))
        self.assertEqual(preview(self.items, incoming=4, remaining=10), Plan("wait", 8))
        self.assertEqual(preview([], incoming=1, remaining=81, staged=4000), Plan("online"))

    def test_safety(self):
        self.assertEqual(preview(self.items, remaining=10, verified=False), Plan("inspect"))
        self.assertEqual(preview(self.items, remaining=10, busy=True), Plan("yield"))
        self.assertEqual(preview(self.items, remaining=10), Plan("wait", 8))

    def test_matrix(self):
        for free, size, priority, protected in itertools.product(
                (2600, 2644, 2650, 2772, 3000, 7093), (1, 2, 3, 4, 8, 9, 10, 11, 20, 21), (False, True), (False, True)):
            self.items[0] = replace(self.items[0], protected=protected)
            result = preview(self.items, incoming=4, remaining=size, free=free, priority=priority)
            allowed = 7 if protected else 18
            if result.shortage > allowed:
                self.assertEqual(result.action, "wait")
                self.assertFalse(result.titles)
            elif result.shortage == 0:
                self.assertEqual(result.action, "admit")
            else:
                self.assertEqual(result.titles, (2,) if protected else (1,) if result.shortage <= 11 else (1, 2))
