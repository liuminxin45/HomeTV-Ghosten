"""Offline release guard tests. Never run a command on a device."""
from contextlib import redirect_stdout
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import standby_154 as task


def snapshot(state='Awake', helper=20429, living=19):
    return f'example-device\n  mWakefulness={state}\n versionCode={helper}\n versionCode={living}\n'


class Standby(unittest.TestCase):
    def test_identity_and_unknown_states_stop(self):
        sample = task.inspect(snapshot('Asleep'))
        self.assertEqual(task.decision(sample, b'wrong'), 'different-device-or-release')
        self.assertEqual(task.decision(task.inspect(snapshot('Dozing', living=task.EXPECTED[1] + 1)), sample[0]),
                         'different-device-or-release')
        self.assertEqual(task.decision(task.inspect(snapshot('Dreaming')), sample[0]), 'waiting-for-standby')
        with self.assertRaises(ValueError):
            task.inspect('unknown\nmWakefulness=Asleep')

    def exercise(self, replies):
        report = Mock()
        with (patch.object(task, 'adb', side_effect=replies) as adb,
              patch.object(task, 'provision', return_value=False) as pair,
              patch.object(task, 'interface_for', return_value=('home',)),
              patch.object(task.time, 'sleep')):
            task.watch(SimpleNamespace(host='192.168.1.1'), [], report)
        return [c.args[1] for c in adb.call_args_list], pair

    def test_no_write_while_awake_or_on_new_build(self):
        calls, pair = self.exercise([snapshot(), snapshot(), snapshot('Dreaming'), snapshot(living=task.EXPECTED[1] + 1)])
        self.assertEqual(set(calls), {task.SNAPSHOT})
        pair.assert_not_called()

    def test_two_idle_stages_then_verify(self):
        calls, pair = self.exercise([snapshot(), snapshot('Asleep'), 'ok', snapshot('Dozing', task.EXPECTED[0]), 'ok',
                                     snapshot('Awake', *task.EXPECTED), '\n'.join(task.DIGESTS)])
        self.assertEqual(calls, [task.SNAPSHOT, task.SNAPSHOT, task.JOB, task.SNAPSHOT, task.JOB,
                                 task.SNAPSHOT, task.CHECK])
        pair.assert_called_once()

    def test_install_only_never_touches_user_state_or_opens_ui(self):
        report = Mock()
        states = [snapshot(), snapshot('Awake'), snapshot('Asleep'), 'ok',
                  snapshot('Dozing',task.EXPECTED[0]), 'ok',
                  snapshot('Awake', *task.EXPECTED), '\n'.join(task.DIGESTS)]
        with (patch.object(task, 'adb', side_effect=states) as adb,
              patch.object(task, 'interface_for', side_effect=AssertionError),
              patch.object(task, 'provision', side_effect=AssertionError),
              patch.object(task.intake, 'run', side_effect=AssertionError),
              patch.object(task.time, 'sleep')):
            task.watch(SimpleNamespace(install_only=True), [], report)
        report.update.assert_called_with('installed', verified=True)
        self.assertEqual([call.args[1] for call in adb.call_args_list],
                         [task.SNAPSHOT,task.SNAPSHOT,task.SNAPSHOT,task.JOB,task.SNAPSHOT,
                          task.JOB,task.SNAPSHOT,task.CHECK])

    def test_wrong_hash_prevents_pairing(self):
        calls, pair = self.exercise([snapshot(), snapshot('Asleep', *task.EXPECTED), 'wrong  base.apk'])
        self.assertEqual(calls[-1], task.CHECK)
        pair.assert_not_called()


    def test_wait_for_paired_tv_then_stop_at_quota(self):
        items, _ = task.intake.parse('\n'.join(
            f'样例{i}\nhttps://pan.quark.cn/s/99999999999{i}' for i in range(3)))
        calls = []
        def local(root, message):
            if message['action'] == 'status':
                return {'lastSeen': time.time(), 'importShares': True}
            calls.append(message['args']['code'])
            return {'commandId': 'c_' + str(len(calls))}
        with (tempfile.TemporaryDirectory() as state,
              patch.object(task, 'DEFAULT_ROOT', Path(state)),
              patch.object(task, 'REPORT', Path(state) / 'test.json'),
              patch.object(task, 'adb', side_effect=[snapshot(), snapshot('Awake', *task.EXPECTED),
                                                    '\n'.join(task.DIGESTS)]),
              patch.object(task, 'provision', return_value=True),
              patch.object(task, 'load', return_value={'grantRef': 'test', 'importShares': True}),
              patch.object(task, 'interface_for', return_value=('home',)),
              patch.object(task, 'local_call', side_effect=local),
              patch.object(task, 'wait_result', side_effect=[
                  {'status': 'applied', 'result': {'status': 'indexed', 'count': 2}},
                  {'status': 'applied', 'result': {'status': 'no_space'}}])):
            task.watch(SimpleNamespace(host='192.168.1.1'), items, task.Report(len(items)))
            result = json.loads(task.REPORT.read_text('utf-8'))
            self.assertEqual(result['counts'], {'indexed': 1, 'no_space': 1})
            self.assertEqual(result['remaining'], 2)
            self.assertEqual(result['status'], 'space-limit')
            self.assertEqual(len(calls), 2)
            for raw in ('样例', '99999999999', 'pan.quark.cn'):
                self.assertNotIn(raw, json.dumps(result, ensure_ascii=False))


class ProgressAndHeartbeat(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.enterContext(patch.object(task, 'DEFAULT_ROOT', root))
        self.enterContext(patch.object(task, 'REPORT', root / 'progress.json'))
        self.local = self.enterContext(patch.object(task, 'local_call'))
        self.sleep = self.enterContext(patch.object(task.time, 'sleep'))
        self.cfg = root / 'config.json'
        self.cfg.write_text('{"importShares": true, "grantRef": "example"}', 'utf-8')
        self.report = task.Report(2)
        self.report.start()

    def read_report(self):
        return json.loads(task.REPORT.read_text('utf-8'))

    def test_exclusive_claim_survives_progress_updates(self):
        self.report.update('waiting-for-device')
        with self.assertRaisesRegex(ValueError, 'one-shot-already-started'):
            task.Report(12).start()
        self.assertEqual(self.read_report()['status'], 'waiting-for-device')

    @unittest.skipUnless(os.name == 'nt', 'Windows sharing semantics')
    def test_windows_reader_releases_during_retry(self):
        with task.REPORT.open('rb') as reader:
            self.sleep.side_effect = lambda delay: reader.close()
            self.report.update('installed', verified=True)
        self.sleep.assert_called_once()
        self.assertTrue(self.read_report()['verified'])

    def test_blocked_report_cannot_interrupt_receipt_or_next_import(self):
        replace = Path.replace
        def block_report(source, target):
            if target == task.REPORT:
                raise PermissionError('locked')
            return replace(source, target)
        items, _ = task.intake.parse('甲\nhttps://pan.quark.cn/s/100000000000\n乙\nhttps://pan.quark.cn/s/200000000000')
        status = {'importShares': True, 'lastSeen': time.time()}
        self.local.side_effect = [status, {'commandId': 'a'}, status, {'commandId': 'b'}]
        wait = Mock(side_effect=[{'status': 'applied', 'result': {'status': 'indexed'}}, {'status': 'applied', 'result': {'status': 'saved'}}])
        with patch.object(Path, 'replace', block_report), redirect_stdout(self.report):
            code = task.intake.run(items, 0, task.DEFAULT_ROOT, self.local, wait)
        self.assertEqual(code, 0)
        self.assertEqual(self.read_report()['status'], 'starting')
        self.assertFalse(list(task.DEFAULT_ROOT.glob('*.next')))
        journal = json.loads((task.DEFAULT_ROOT / 'intake.json').read_text('utf-8'))
        self.assertCountEqual([v['status'] for v in journal.values()], ['indexed', 'saved'])
        self.report.update('finished')
        self.assertEqual(self.read_report()['counts'], {'indexed': 1, 'saved': 1})

    def test_cannot_create_temp_report(self):
        with patch.object(task.tempfile, 'NamedTemporaryFile', side_effect=OSError('unavailable')):
            self.report.update('importing')
        self.assertEqual(self.report.state['status'], 'importing')
        self.assertEqual(self.read_report()['status'], 'starting')

    def test_retry_outage_and_stale_heartbeat(self):
        self.local.side_effect = [ConnectionRefusedError(), TimeoutError(),
                                  task.http.client.IncompleteRead(b''), task.Fault(503, 'not-available'),
                                  {'importShares': True, 'lastSeen': 0},
                                  {'importShares': True, 'lastSeen': time.time()}]
        self.assertTrue(task.wait_for_agent(self.report, time.time() + 300))
        self.assertEqual(self.sleep.call_count, 5)
        self.assertTrue(all(c.args[1] == {'action': 'status'} for c in self.local.call_args_list))

    def test_revoke_disable_or_repair_during_outage_stops(self):
        for change in ({'revoked': True}, {'importShares': False}, {'grantRef': 'different'}):
            initial = {'grantRef': 'initial', 'importShares': True}
            self.cfg.write_text(json.dumps(initial), 'utf-8')
            self.local.reset_mock()
            self.local.side_effect = [ConnectionResetError()]
            self.sleep.side_effect = lambda _: self.cfg.write_text(json.dumps(initial | change), 'utf-8')
            self.assertFalse(task.wait_for_agent(self.report, time.time() + 300))
            self.local.assert_called_once()
            self.assertEqual(self.read_report()['status'], 'imports-disabled')

    def test_explicit_denial_stops_immediately(self):
        for response in (task.Fault(403, 'unpaired'), {'importShares': False}, {'revoked': True}):
            self.local.side_effect = [response]
            self.assertFalse(task.wait_for_agent(self.report, time.time() + 300))
            self.sleep.assert_not_called()
            self.assertEqual(self.read_report()['status'], 'imports-disabled')

    def test_retries_bounded_by_original_deadline(self):
        clock = [100]
        self.local.side_effect = TimeoutError()
        self.sleep.side_effect = lambda delay: clock.append(clock[-1] + delay)
        with patch.object(task.time, 'time', side_effect=lambda: clock[-1]):
            self.assertFalse(task.wait_for_agent(self.report, 120))
        self.assertEqual(self.local.call_count, 2)
        self.assertEqual(self.read_report()['status'], 'agent-timeout')
