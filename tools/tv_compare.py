"""On-device QA. Run on a verified idle LivingActivity at Home / play.

Uses tv_frames' key guards and never presses Select. No log file is sent
over the network. Only the numeric timing records for this process survive.
"""
import argparse
import json
import math
from pathlib import Path
import re
import time

try:
    from .tv_frames import hardware, lease, shell, measure, layer_for
except ImportError:
    from tv_frames import hardware, lease, shell, measure, layer_for

PACKAGE = 'local.ghosten.living'
HOME = "20 22 22 21 21 20 19 19"
DRAWER = "21 22 21 22"


def control(device, mask):
    if not -1 <= mask <= 15 and mask not in (31, 47):
        raise ValueError("Effects require a four-bit mask, 31, 47 or -1.")
    lease(device).invoke("effect", mask)


def phase_records(raw, mask):
    marker = f'TVPERF effects={mask}'
    if marker not in raw:
        raise RuntimeError("No timing handshake, check DUMP permission and version.")
    rows = []
    for line in raw.rsplit(marker, 1)[1].splitlines():
        if 'TVPERF ' not in line:
            continue
        fields = line.partition('TVPERF ')[2].strip()
        if re.fullmatch(r'(?:input=\d+|image=\d+ ready=\d+|frame=\d+ build=\d+ raster=\d+ end=\d+)', fields):
            rows.append({k: int(v) for k, v in re.findall(r'(\w+)=(\d+)', fields)})
    return rows


def read(device, mask):
    pid = shell(device, f'pidof {PACKAGE}').split()[0]
    if not pid.isdigit():
        raise ValueError('Invalid target process')
    # Filter before adb transports anything and restrict to numerical counters.
    return phase_records(shell(device, f"logcat -d --pid={pid} -v raw -s flutter:I | grep '^TVPERF '"), mask)


def stats(values):
    if not values:
        return None
    v = sorted(values)
    return [len(v), round(v[math.ceil(len(v) * .95)-1], 2), round(v[-1], 2)]


def phases(rows):
    frames = sorted((r for r in rows if 'frame' in r), key=lambda r:r['frame'])
    inputs = [r['input'] for r in rows if 'input' in r]
    first = []
    for i, start in enumerate(inputs):
        limit = min(start+600000, inputs[i+1] if i+1 < len(inputs) else start+600000)
        end = next((f['end'] for f in frames if start <= f['frame'] < limit), None)
        if end is not None and end >= start:
            first.append((end-start)/1000)
    return dict(inputs=len(inputs), toRaster=stats(first), build=stats([f['build']/1000 for f in frames]),
                raster=stats([f['raster']/1000 for f in frames]),
                image=stats([(r['ready']-r['image'])/1000 for r in rows if 'image' in r]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('out', type=Path)
    parser.add_argument("--reserved", action="store_true")
    parser.add_argument('--masks', type=int, nargs='+', default=[0, 14, 13, 11, 7, 15])
    args = parser.parse_args()
    if args.out.exists():
        parser.error("Choose a new filename.")
    with hardware(args.device, reserved=args.reserved):
        run_compare(args)


def run_compare(args):
    device = args.device
    layer = layer_for(device)
    results = []
    args.out.parent.mkdir(parents=True, exist_ok=True)
    try:
        for mask in args.masks:
            control(device, mask)
            time.sleep(.35)
            read(device, mask)
            record = {'mask':mask, 'home':measure(device, layer, HOME), 'drawer':measure(device, layer, DRAWER)}
            time.sleep(1.15)  # Flutter release engine batches timings.
            rows = read(device, mask)
            if not any('frame' in r for r in rows):
                raise RuntimeError("No frame data")
            record.update(phases=phases(rows), timings=rows)
            results.append(record)
            args.out.write_text(json.dumps(results, indent=2), encoding='utf8')
            print(mask, record['home']['summary']['raw_fps'], record['drawer']['summary']['raw_fps'], record['phases'], flush=True)
    finally:
        control(device, -1)


if __name__ == '__main__':
    main()
