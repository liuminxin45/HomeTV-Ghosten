"""Measure one fixed public sample on an attended, idle TV already displaying Living Home.

No key injection, media URLs, real programme history or global network changes.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import time

if __package__:
    from .tv_guard import hardware, lease
else:
    from tv_guard import hardware, lease


APP = 'local.ghosten.living'
CASES = {'cache': 63, 'online': 95, 'recover': 79, 'controlled': 111, 'public-film': 127}
BEGIN = re.compile(r'TVPLAY mode=(63|79|95|111|127) begin$')
EVENT = re.compile(
    r'TVPLAY mode=(63|79|95|111|127) local=(true|false) '
    r'(?:first=(\d+) since=(\d+) resume=(\d+)|pos=(\d+) ahead=(\d+) starving=(true|false))$'
)


def parse(events, mode):
    first, ticks = [], []
    ended = False
    for line in events:
        if line.endswith(f'TVPLAY mode={mode} end'):
            ended = True
            break
        match = EVENT.search(line)
        if not match or int(match[1]) != mode:
            continue
        local = match[2] == 'true'
        if match[3]:
            first.append(dict(local=local, first_ms=int(match[3]), since_ms=int(match[4]), resume_ms=int(match[5])))
        else:
            ticks.append(dict(local=local, pos_ms=int(match[6]), ahead_ms=int(match[7]), starving=match[8]=='true'))
    result = dict(mode=mode, ended=ended, first=first, ticks=ticks, passed=False)
    if not first or not ticks:
        return result
    if mode in (63, 95, 127):
        local = mode in (63, 127)
        result['passed'] = (
            all(f['local']==local for f in first)
            and first[0]['since_ms'] <= (2000 if local else 5000)
            and any(t['pos_ms']>=3000 and t['local']==local and not t['starving'] for t in ticks)
        )
    else:
        before = max((t['pos_ms'] for t in ticks if t['local']), default=0)
        recovery = next((f for f in first if not f['local']), None)
        result['last_local_ms'] = before
        result['passed'] = bool(
            first[0]['local'] and before >= 2000 and recovery and recovery['resume_ms'] > 0
            and abs(before - recovery['resume_ms']) <= 2000
            and any(t['pos_ms'] >= before+3000 and not t['local'] and not t['starving'] for t in ticks)
        )
    return result


def measure(device, mode):
    def shell(*args):
        return subprocess.check_output(
            ['adb', '-s', device, 'shell', *args], timeout=12,
            encoding='utf8', errors='replace', stderr=subprocess.DEVNULL,
        )

    def require_silent():
        state = shell('cmd', 'media_session', 'volume', '--stream', '3', '--get')
        if not re.search(r'\bvolume is 0 in range\b', state):
            raise RuntimeError('Refusing playback without verified zero TV volume.')

    require_silent()

    def foreground():
        return any('mCurrentFocus' in line and APP+'/' in line for line in shell('dumpsys','window').splitlines())

    def logs():
        data = shell("logcat", "-d", "--pid=" + pid, "-v", "threadtime", "-s", "flutter:I",
                     "|", "grep", "'TVPLAY '", "||", "true")
        return [x.rstrip() for x in data.splitlines() if 'TVPLAY ' in x]

    if (not foreground() or 'mWakefulness=Awake' not in shell('dumpsys','power')
            or re.search(r'state[:=]started',shell('dumpsys','audio'),flags=re.I)):
        raise RuntimeError('Requires a foreground idle TV on the Living Home screen.')
    if not re.search(r'versionCode=(?:6[89]|[7-9]\d|\d{3,})\s', shell('dumpsys','package',APP)):
        raise RuntimeError('Verify Living build version first.')
    pid = shell('pidof', '-s', APP).strip()
    if not pid.isdigit():
        raise RuntimeError('No unique Living process.')
    old = set(logs())
    if not foreground():
        raise RuntimeError('TV focus changed.')
    require_silent()
    lease(device).invoke("sample", mode)
    started = time.monotonic()
    batch = []
    # TCL's shared logcat ring can rotate before a trailer ends. Retain
    # validated events seen after the first start, never unrelated log text.
    seen = set(old)
    began = False
    while time.monotonic()-started < 100:
        time.sleep(1)
        require_silent()
        if not foreground():
            raise RuntimeError('TV focus changed. No further input sent.')
        lease(device).invoke("ping")
        current = [row for row in logs() if row not in seen]
        seen.update(current)
        for row in current:
            if row.endswith(('TVPLAY missing-fixture','TVPLAY diagnostic-unavailable')):
                raise RuntimeError('Check the pairing and run verify_lan.py to stage fixtures.')
            if BEGIN.search(row) and row.endswith(f'mode={mode} begin'):
                if began:
                    raise RuntimeError('A second benchmark started; discard this sample.')
                began = True
            elif began and (EVENT.search(row) or row.endswith(f'TVPLAY mode={mode} end')):
                batch.append(row)
        if not began and time.monotonic()-started > 16:
            raise RuntimeError('No current benchmark. Verify Home focus and the paired media service.')
        if batch and batch[-1].endswith(f'TVPLAY mode={mode} end'):
            break
        # End only the sample associated with this lease, never send Back.
        if batch and (last := EVENT.search(batch[-1])) and last[6] and int(last[6]) >= (10000 if mode == 127 else 50000):
            lease(device).invoke("end")
            for _ in range(6):
                time.sleep(.4)
                require_silent()
                if any(x not in seen and x.endswith(f'TVPLAY mode={mode} end') for x in logs()):
                    batch.append(f'TVPLAY mode={mode} end')
                    break
            break
    require_silent()
    return parse(batch, mode)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('case',choices=CASES.keys())
    parser.add_argument('out',type=Path)
    parser.add_argument("--reserved", action="store_true")
    args=parser.parse_args()
    if args.out.exists():
        parser.error("Choose a new filename.")
    with hardware(args.device, reserved=args.reserved):
        data=measure(args.device,CASES[args.case])
    with args.out.open('x',encoding='utf8') as out:
        json.dump(data,out,indent=2)
    print(json.dumps({k:v for k,v in data.items() if k!='ticks'}))
    if not data['passed'] or not data['ended']:
        raise SystemExit(1)
