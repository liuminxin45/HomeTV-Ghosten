"""One release, one existing ADB transport. No UI automation or persistent message queue."""
from __future__ import annotations

import argparse
from collections import Counter
from contextlib import redirect_stdout
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import sys
import tempfile
import time

import intake
from agent import DEFAULT_ROOT, local_call, wait_result
from operations import Fault
from pairing import interface_for, load, NO_WINDOW

HOME = Path(__file__).resolve().parent
REPORT = DEFAULT_ROOT.parent / 'standby-154.json'
EXPECTED = (20437, 27)
DIGESTS = ('d24fbe17d559c85aaec19aa162f1e168124a95125a79aa5db36e344ca1042a3d',
           '00d97154a3c46e67277a4bb0c89c2f79d29902842f99b14d47aca46664dce271')
SNAPSHOT = ('getprop ro.serialno; dumpsys power | grep -m 1 mWakefulness=; '
            'dumpsys package local.hometv | grep -m 1 versionCode=; '
            'dumpsys package local.ghosten.living | grep -m 1 versionCode=')
CHECK = ('sha256sum $(pm path local.hometv | cut -d: -f2) '
         '$(pm path local.ghosten.living | cut -d: -f2)')
JOB = 'cmd jobscheduler run -u 0 local.hometv 18765'


def inspect(raw):
    serial = raw.splitlines()[0].strip()
    power = re.search(r'mWakefulness=(\w+)', raw)
    versions = tuple(map(int, re.findall(r'versionCode=(\d+)', raw)))
    if len(serial) < 6 or serial.lower() == 'unknown' or not power or len(versions) != 2:
        raise ValueError('incomplete-status')
    return hashlib.sha256(serial.encode()).digest(), power[1], versions


def decision(snapshot, device):
    ident, power, codes = snapshot
    if device != ident or codes[0] not in (20429, 20432, 20433, 20434, 20435, 20436, EXPECTED[0]) or codes[1] not in (19, 22, 23, 24, 25, 26, EXPECTED[1]):
        return 'different-device-or-release'
    if codes == EXPECTED:
        return 'verify'
    return 'idle-check' if power in ('Asleep', 'Dozing') else 'waiting-for-standby'


def adb(opts, command):
    return subprocess.check_output([opts.adb, '-s', opts.serial, 'shell', command],
                                   timeout=24, creationflags=NO_WINDOW, encoding='utf-8',
                                   stderr=subprocess.DEVNULL)


class Report:
    def __init__(self, total):
        self.state = dict(pid=os.getpid(), started=int(time.time()), eligible=total, verified=False)
        self.counts = Counter()

    def start(self):
        # Claim this one-shot before touching the TV. A failed claim must stop us.
        self.state.update(status='starting', checked=int(time.time()))
        try:
            with REPORT.open('x', encoding='utf-8') as out:
                json.dump(self.state, out)
        except FileExistsError:
            raise ValueError('one-shot-already-started') from None

    def update(self, status, **fields):
        self.state.update(status=status, checked=int(time.time()), **fields)
        # Readers on Windows can briefly prevent replacement. This report is
        # advisory; it must never prevent intake from journaling the receipt.
        data = None
        try:
            with tempfile.NamedTemporaryFile(mode='w', encoding='utf-8', dir=REPORT.parent,
                                             prefix=REPORT.name + '.', suffix='.next', delete=False) as out:
                data = Path(out.name)
                json.dump(self.state, out)
            for delay in (0, .025, .05, .1, .2, .4):
                if delay:
                    time.sleep(delay)
                try:
                    data.replace(REPORT)
                    data = None
                    return
                except PermissionError:
                    continue
        except OSError:
            pass
        finally:
            if data is not None:
                try:
                    data.unlink(missing_ok=True)
                except OSError:
                    pass

    def write(self, s):
        if s.strip():
            event = json.loads(s)
            if 'title' in event:
                self.counts[event['status']] += 1
            self.update(event['status'], counts=dict(self.counts),
                        remaining=event.get('remaining', self.state['eligible'] - sum(self.counts.values())))
        return len(s)

    def flush(self):
        pass


def provision(opts, device, nic):
    # Never renew, replace or change permissions of an existing pair.
    if (DEFAULT_ROOT / 'config.json').exists():
        return False
    if decision(inspect(adb(opts, SNAPSHOT)), device) != 'verify':
        return False
    ip = interface_for(name=nic)[1]
    result = subprocess.run([opts.pwsh, '-NonInteractive', '-File', str(HOME / 'install.ps1'),
                             '-HomeAddress', ip, '-Serial', opts.serial, '-Owner', '家庭',
                             '-Adb', opts.adb, '-Identify', '-AutoApply', '-Management', '-ImportShares'],
                            env=dict(os.environ, PIP_NO_INDEX='1'), timeout=120, creationflags=NO_WINDOW,
                            cwd=HOME, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return result.returncode == 0


def wait_for_agent(report, deadline):
    # Do not forward a pending batch to a different pairing after a restart.
    grant = None
    next_report = time.time() + 60
    while time.time() < deadline:
        try:
            cfg = load(DEFAULT_ROOT)
            if grant is None:
                grant = cfg.get('grantRef')
            if not grant or cfg.get('revoked') or cfg.get('grantRef') != grant or cfg.get('importShares') is not True:
                report.update('imports-disabled')
                return False
            status = local_call(DEFAULT_ROOT, {'action': 'status'})
        except Fault as exc:
            if exc.http in (401, 403):
                report.update('imports-disabled')
                return False
            if exc.http not in (502, 503, 504):
                raise
        except (FileNotFoundError, ssl.SSLCertVerificationError):
            report.update('pairing-needs-check')
            return False
        except (OSError, http.client.HTTPException):
            pass
        else:
            if status.get('revoked') or status.get('importShares') is not True:
                report.update('imports-disabled')
                return False
            if time.time() - status.get('lastSeen', 0) < 25:
                return True
        if time.time() >= next_report:
            report.update('waiting-for-tv-agent')
            next_report = time.time() + 60
        time.sleep(10)
    report.update('agent-timeout')
    return False


def watch(opts, batch, report):
    device, _, _ = inspect(adb(opts, SNAPSHOT))
    install_only = getattr(opts, 'install_only', False)
    nic = None if install_only else interface_for(host=opts.host)[0]
    deadline = time.time() + 86400
    requests = Counter()
    while time.time() < deadline:
        try:
            current = inspect(adb(opts, SNAPSHOT))
            step = decision(current, device)
            report.update(step, installed=current[2])
            if step == 'different-device-or-release':
                return
            if step == 'verify':
                sums = tuple(line.split()[0].lower() for line in adb(opts, CHECK).splitlines() if line.strip())
                if sums != DIGESTS:
                    report.update('checksum-mismatch')
                    return
                report.update('installed', verified=True)
                break
            if step == 'idle-check' and requests[current[2]] < 3:
                # The TV service itself checks automatic updates, isInteractive and
                # audio both on start and before submitting a silent installation.
                requests[current[2]] += 1
                adb(opts, JOB)
                report.update('waiting-for-install', requests=sum(requests.values()))
        except (OSError, ValueError, IndexError, subprocess.SubprocessError):
            report.update('waiting-for-device')
        time.sleep(60)
    else:
        report.update('standby-timeout')
        return
    if install_only:
        return
    if not provision(opts, device, nic):
        report.update('pairing-needs-check')
        return
    report.update('waiting-for-tv-agent', paired=True)
    if not wait_for_agent(report, deadline):
        return
    # Retry only read-only heartbeat probes, never dispatch a batch twice.
    report.update('importing')
    with redirect_stdout(report):
        code = intake.run(batch, 0, DEFAULT_ROOT, local_call, wait_result)
    if code == 0:
        report.update('finished')


def main():
    p = argparse.ArgumentParser()
    global REPORT
    for flag in ('adb', 'serial'):
        p.add_argument('--' + flag, required=True)
    p.add_argument('--host')
    p.add_argument('--pwsh')
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument('--confirm-singles', type=int)
    mode.add_argument('--install-only', action='store_true')
    opts = p.parse_args()
    if opts.install_only:
        # Do not read stdin, pair a device, change account grants or replay shares.
        REPORT = DEFAULT_ROOT.parent / f'standby-install-{EXPECTED[1]}.json'
        report = Report(0)
        report.start()
        try:
            watch(opts, [], report)
        except Exception as exc:
            report.update('needs-check', error=type(exc).__name__)
            return 1
        return 0 if report.state.get('verified') else 1
    if not opts.host or not opts.pwsh:
        p.error('batch mode requires --host and --pwsh')
    data = sys.stdin.buffer.read(400001)
    batch, rejected = intake.parse(data.decode('utf-8-sig'))
    del data
    if not batch or rejected or len(batch) != opts.confirm_singles:
        raise ValueError('batch-mismatch')
    report = Report(len(batch))
    report.start()
    try:
        watch(opts, batch, report)
    except Exception as exc:
        report.update('needs-check', error=type(exc).__name__)
        return 1
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
