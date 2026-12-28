import unittest
from unittest.mock import patch

from .tv_compare import phase_records, phases


class CompareTest(unittest.TestCase):
    def test_focus_probes_preserve_the_four_effects(self):
        from . import tv_compare
        with patch.object(tv_compare, "lease") as session:
            for mask in (31, 47, 15, -1):
                tv_compare.control("dummy", mask)
            self.assertEqual(session.return_value.invoke.call_count, 4)
            for mask in (16, 23, 32, 48, -2):
                with self.assertRaises(ValueError):
                    tv_compare.control("dummy", mask)

    def test_only_numeric_rows_of_this_session(self):
        rows = phase_records(
            'TVPERF effects=0\nTVPERF input=2\nTVPERF effects=15\n'
            'TVPERF input=30\nTVPERF image=40 ready=2040\n'
            'TVPERF frame=35 build=134 raster=50 end=3030\n'
            'TVPERF frame=45 build=10 raster=5 end=9999 title=do-not-collect\n', 15)
        self.assertEqual(len(rows), 3)
        self.assertEqual(phases(rows)['image'], [1, 2, 2])
        self.assertEqual(phases(rows)['toRaster'], [1, 3, 3])
        with self.assertRaises(RuntimeError):
            phase_records('TVPERF effects=0', 8)

    def test_no_assumption_for_skipped_key_or_idle_gap(self):
        result = phases([{'input':10}, {'input':100}, {'frame':700101,'end':810000,'build':12,'raster':23}])
        self.assertEqual(result['inputs'], 2)
        self.assertIsNone(result['toRaster'])
