import unittest
from unittest.mock import patch
if __package__:
    from .tv_playback import parse, measure
else:
    from tv_playback import parse, measure


class PerformanceTests(unittest.TestCase):
    def test_verified_public_film_has_its_own_silent_sample(self):
        rows = ['TVPLAY mode=127 local=true first=800 since=1000 resume=0',
                'TVPLAY mode=127 local=true pos=5300 ahead=5000 starving=false',
                'TVPLAY mode=127 end']
        self.assertTrue(parse(rows,127)['passed'])
        self.assertFalse(parse(rows,95)['passed'])
        self.assertFalse(parse(rows[:1],127)['passed'])

    def test_logcat_rotation_keeps_the_first_frame_and_does_not_count_old_samples(self):
        old = '01 TVPLAY mode=111 begin'
        polls = iter([
            old,
            old+'\n02 TVPLAY mode=111 begin\n03 TVPLAY mode=111 local=true first=100 since=300 resume=0',
            '04 TVPLAY mode=111 local=true pos=6000 ahead=120 starving=true',
            '05 TVPLAY mode=111 local=false first=550 since=11000 resume=6000',
            '06 TVPLAY mode=111 local=false pos=9400 ahead=20000 starving=false\n07 TVPLAY mode=111 end',
        ])
        def query(args, **_):
            if 'pidof' in args:
                return '1234'
            if 'volume' in args:
                return 'volume is 0 in range [0..100]'
            if 'logcat' in args:
                return next(polls)
            if 'window' in args:
                return 'mCurrentFocus local.ghosten.living/Activity'
            if 'power' in args:
                return 'mWakefulness=Awake'
            if 'package' in args:
                return 'versionCode=74 minSdk=23'
            return ''
        with patch('subprocess.check_output', side_effect=query), patch('time.sleep'), patch(measure.__module__+'.lease'):
            result = measure('fake',111)
        self.assertTrue(result['passed'])
        self.assertEqual(len(result['first']),2)
        self.assertEqual(len(result['ticks']),2)

    def test_refuses_nonzero_or_unknown_volume_before_any_play_request(self):
        for reply in ('','volume is 1 in range [0..100]', 'volume is 10 in range [0..100]'):
            with patch('subprocess.check_output', return_value=reply) as shell:
                with self.assertRaisesRegex(RuntimeError,'zero TV volume'):
                    measure('fake',111)
                self.assertEqual(shell.call_count,1)
                self.assertIn('--get',shell.call_args.args[0])
                self.assertNotIn('--set',shell.call_args.args[0])

    def test_latency_is_end_to_end(self):
        rows = [
            'foo TVPLAY mode=63 local=true first=800 since=1800 resume=0',
            'TVPLAY mode=63 local=true pos=3300 ahead=11000 starving=false',
            'TVPLAY mode=63 end',
        ]
        self.assertTrue(parse(rows,63)['passed'])
        self.assertFalse(parse(rows,95)['passed'])
        rows[0]=rows[0].replace('1800','2600')
        self.assertFalse(parse(rows,63)['passed'])

    def test_refuse_false_progress_after_blank_frame_or_restart_at_zero(self):
        events = [
            'TVPLAY mode=79 local=true first=300 since=1100 resume=0',
            'TVPLAY mode=79 local=true pos=7900 ahead=200 starving=true',
            'TVPLAY mode=79 local=false first=3600 since=21600 resume=7850',
            'TVPLAY mode=79 local=false pos=11100 ahead=12100 starving=false',
            'TVPLAY mode=79 end',
        ]
        self.assertTrue(parse(events,79)['passed'])
        self.assertFalse(parse(events[:3],79)['passed'])
        events[2]=events[2].replace('7850','0')
        self.assertFalse(parse(events,79)['passed'])

    def test_ignore_unrelated_metadata_and_late_ticks(self):
        rows=['TVPLAY mode=111 end','TVPLAY mode=111 local=false pos=11100 ahead=12100 starving=false','private']
        result=parse(rows,111)
        self.assertFalse(result['passed'])
        self.assertTrue(result['ended'])
        self.assertEqual(result['ticks'],[])
        self.assertNotIn('private',str(result))
