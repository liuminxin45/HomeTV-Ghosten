"""Sample actual SurfaceFlinger presentation timestamps on the living TV.
Start on Home with the play action focused and cursor at the first film (fresh launch).
For --featured start on Home with the play action focused. The last
operation refocuses that action (use the default adult navigation order).
For --shelf start in Library > Films, first poster of the first row focused,
with at least seven films. The sequence returns to the same poster.
The catalog and focus must be identical for before/after comparisons.
"""
import argparse
import json
import re
import subprocess
from pathlib import Path

if __package__:
    from .tv_guard import hardware, lease
else:
    from tv_guard import hardware, lease


def shell(device, script):
    return subprocess.check_output(
        ["adb", "-s", device, "shell", script], encoding="utf-8", timeout=60
    ).strip()


def layer_for(device):
    layers = shell(device, "dumpsys SurfaceFlinger --list").splitlines()
    candidates = [s for s in layers if re.fullmatch(
        r"(SurfaceView\[)?local\.ghosten\.living/com\.ghosten\.player\.LivingActivity(\].*BLAST.*?)?#\d+", s
    )]
    if not candidates:
        raise RuntimeError("Missing living layer. Check the active activity.")
    # More recent layer IDs may belong to unused Media3 buffers. Only
    # compare layers with real presentation timestamps, preferring a
    # SurfaceView over the parent window. Do not reset global stats.
    active = []
    for layer in candidates:
        if not re.fullmatch(r"[A-Za-z0-9_./#\[\]()-]+", layer):
            continue
        history = shell(device, f'dumpsys SurfaceFlinger --latency "{layer}"')
        last = max((int(row[1]) for line in history.splitlines()
                    if len(row := line.split()) == 3 and row[1].isdigit()
                    and 0 < int(row[1]) < 2**63 - 1), default=0)
        if last:
            active.append(("BLAST" in layer, last, layer))
    if not active:
        raise RuntimeError("No presented living frames. Confirm focus and wait for the first frame.")
    return max(active)[2]


def summarize(samples, period):
    # Keep the V2.4.4 vsync-rounded metric comparable. Also report the
    # unrounded 16.67 ms threshold separately (it includes timestamp jitter).
    raw = [b-a for times in samples for a,b in zip(times,times[1:])]
    gaps = sorted(round(ns/period) for ns in raw)
    if not raw or sum(raw) <= 0:
        return {"motions": len(samples), "frames": list(map(len,samples)), "intervals":len(gaps),
                "fps":None, "raw_fps":None, "p95_ms":None, "max_ms":None, "over_one":None, "over_16_67_ms":None}
    return {
        "motions":len(samples), "frames":list(map(len,samples)),
        "fps":round(1e9*len(gaps)/(sum(gaps)*period),2) if sum(gaps) else None,
        "raw_fps":round(min(1e9/period,1e9*len(raw)/sum(raw)),2),
        "intervals":len(gaps),
        "one_vsync":gaps.count(1),
        "two_vsync":gaps.count(2),
        "over_one":sum(i>1 for i in gaps),
        "over_16_67_ms":sum(ns>16_670_000 for ns in raw),
        "over_two":sum(i>2 for i in gaps),
        "p95_ms":round(gaps[(95*len(gaps)-1)//100]*period/1e6,2),
        "max_ms":round(max(gaps)*period/1e6,2),
    }


def navigation(device, keys, delay="0.27", settle="0.9"):
    steps = [lease(device).step(k) + f" >/dev/null; sleep {delay}" for k in keys.split()]
    shell(device, "; ".join(steps) + f"; sleep {settle}")


def measure(device, layer, keys):
    # No global latency resets. Compare successive dumps, one key per window.
    dump = f'dumpsys SurfaceFlinger --latency "{layer}"'
    # The receiver supplies uptime just before *local* delivery. System user
    # activity is unrelated and must remain unchanged throughout the test.
    steps = [f'stamp=$({lease(device).step(key)}) || exit 1; sleep 0.64; echo NEXT; {dump}; echo "$stamp"'
             for key in keys.split()]
    output = shell(device, "; ".join([dump, *steps]))
    previous = 0
    result = []
    activity, latency = [], []
    for i,segment in enumerate(output.split('NEXT')):
        event = re.search(r'qaTime=(\d+)',segment)
        segment = segment.partition('qaTime=')[0]
        lines = segment.strip().splitlines()
        period = int(lines[0])
        times = sorted({int(row.split()[1]) for row in lines[1:]
                        if len(row.split())==3 and previous<int(row.split()[1])<2**63-1})
        if times:
            previous=times[-1]
        if i:
            # Preserve raw samples (even outliers). Latency is a proxy, not
            # a measurement of physical key-down or panel illumination.
            result.append(times)
            ms = int(event[1]) if event else None
            activity.append(ms)
            elapsed = next((t/1e6-ms for t in times if ms is not None and t/1e6>=ms), None)
            latency.append(round(elapsed, 2) if elapsed is not None else None)
    assert len(result)==len(keys.split())
    # A late frame from the preceding key can arrive after its 640 ms
    # dump. Keep it in the original data and flag it for manual review.
    # This uptime clock is only a proxy, so it never filters our metric.
    before_input = [sum(t < ms*1_000_000 for t in ts) if ms is not None else None
                    for ts, ms in zip(result, activity)]
    return {'summary':summarize(result,period),'period':period,'keys':keys,'present_ns':result,
            'per_key_fps':[summarize([seq],period)['raw_fps'] for seq in result],
            'before_input_frames':before_input,
            'dispatch_ms':activity,'first_present_delay_ms':latency,'input':'isolated-v1'}


def burst(device, layer, keys="22 22 22 22 22 22 21 21 21 21 21 21"):
    # Keep each continuous run under the 127-entry SurfaceFlinger history.
    dump = f'dumpsys SurfaceFlinger --latency "{layer}"'
    result = []
    for _ in range(3):
        step = lease(device).step(",".join(keys.split()))
        output = shell(device, f'{dump}; {step} >/dev/null; sleep 0.65; echo NEXT; {dump}')
        before,after = output.split("NEXT")
        def times(segment):
            return sorted({int(row.split()[1]) for row in segment.splitlines()
                           if len(row.split())==3 and 0<int(row.split()[1])<2**63-1})
        baseline = times(before)
        if not baseline:
            raise RuntimeError("No presentation baseline. Recheck the focused Living layer.")
        start = baseline[-1]
        frames = times(after)
        period = int(after.strip().splitlines()[0])
        if start not in frames:
            raise RuntimeError("Sample overran SurfaceFlinger history, use a shorter burst")
        result.append([t for t in frames if t>start])
    return {'summary':summarize(result,period),'period':period,'keys':keys,'present_ns':result,
            'per_burst_fps':[summarize([seq],period)['raw_fps'] for seq in result],
            'input':'isolated-v1','burst_delay_ms':40}


def log_summary(label, data):
    # The JSON artifact remains the original evidence. Only typed aggregates
    # go into the bounded trial recorder, never keys, layer names or addresses.
    if __package__:
        from . import trial_log as trial
    else:
        import trial_log as trial
    scene = {
        'home':0,'library':1,'first':1,'warm':1,'music':3,'search':5,'video':11,
        'details':7,'drawer':11,'tabs':12,'navigation':12,'burst_home':13,
        'burst':14,'enter':15,'back':16,'vod':17,'vod_burst':18,'repeat':19,
        'rows':0,'posters':0
    }
    for key, stats in (data.get('by_direction') or {label:data['summary']}).items():
        if (key not in scene or not stats or 'intervals' not in stats or not data.get('period')):
            continue
        values = dict(scene=scene[key],period_us=int(data['period']/1000),
                      intervals=stats['intervals'],over_budget=stats.get('over_one') or 0,
                      over_33ms=stats.get('over_two') or 0)
        if stats.get('fps') is not None:
            values.update(fps=stats['fps'],p95_us=round(stats['p95_ms']*1000),
                          max_gap_us=round(stats['max_ms']*1000))
        status='skip' if 'fps' not in values else 'warn' if values['over_budget'] else 'ok'
        trial.record('display','present',status,metrics=values)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("out", type=Path)
    parser.add_argument("--reserved", action="store_true", help="An explicitly reserved, idle foreground session only.")
    parser.add_argument("--start", choices=["play","first"],default="play")
    parser.add_argument("--burst", action="store_true")
    parser.add_argument("--vod", action="store_true",
                        help="Start in the on-demand list with first of at least seven titles focused.")
    parser.add_argument("--shelf", action="store_true",
                        help="Start in Library > Films, first of at least seven films focused.")
    parser.add_argument("--featured", action="store_true",
                        help="Sample the full Home hero, drawer, navigation, search and Home bursts.")
    args=parser.parse_args()
    if args.featured and (args.shelf or args.burst or args.vod or args.start != "play"):
        parser.error("--featured starts at Play and includes a burst. Run it separately.")
    if args.shelf and (args.vod or args.burst):
        parser.error("--shelf includes its own bursts and cannot be combined with --vod or --burst")
    if args.out.exists():
        parser.error("Specify a new output path.")
    with hardware(args.device, reserved=args.reserved):
        run_frames(args)


def run_frames(args):
    device = args.device
    layer = layer_for(device)
    print(layer, flush=True)

    def travel(keys):
        navigation(device, keys)

    results = {'layer':layer}
    args.out.parent.mkdir(parents=True, exist_ok=True)

    def save(label, data):
        print(label, data['summary'], flush=True)
        log_summary(label,data)
        results[label] = data
        args.out.write_text(json.dumps(results, indent=2), encoding="utf-8")

    def run(label, keys):
        save(label, measure(device, layer, keys))

    if args.featured:
        results["scene"] = "home play action"
        for label in ("home", "repeat"):
            run(label, "20 22 22 21 21 20 19 19")
        run("drawer", "21 22 21 22")
        travel("21")
        run("navigation", "19 20 20 20 20 20 19 19 19 19")
        travel("19 22")
        run("search", "20 22 22 21 21 19")
        travel("21 20 22")
        travel("20")
        save("burst_home",burst(device,layer,"22 22 21 21"))
        travel("19")
        return

    if args.shelf:
        # Original living36-shelf.json sequence. Each segment returns to
        # column 1. Do not use the Home shortcut (Down) in this mode.
        results["scene"] = "library films"
        for label in ("first", "warm"):
            run(label, "22 22 21 22 21 21 20 19")
        save("burst", burst(device, layer, "22 22 22 21 21 21"))
        for label in ("details_first", "details_warm"):
            data = measure(device, layer, "23 4")
            # Averages over both transitions can obscure a slow pop.
            data["by_direction"] = {
                direction: summarize([sample], data["period"])
                for direction, sample in zip(("enter", "back"), data["present_ns"])
            }
            save(label, data)
            for direction, stats in data["by_direction"].items():
                print(label, direction, stats, flush=True)
            if not all(data["present_ns"]):
                raise RuntimeError("No frame for detail entry or return. Verify focus before retrying.")
        return

    if args.vod:
        keys = '20 20 20 20 20 20 19 19 19 19 19 19'
        run("vod",keys)
        results['vod_burst']=burst(device,layer,keys)
        log_summary('vod_burst',results['vod_burst'])
        print('vod_burst',results['vod_burst']['summary'])
        args.out.write_text(json.dumps(results,indent=2),encoding="utf-8")
        return
    if args.start=='play':
        travel("20")
    if args.burst:
        results['burst']=burst(device,layer)
        log_summary('burst_home',results['burst'])
        print(results['burst']['summary'])
        args.out.write_text(json.dumps(results,indent=2),encoding="utf-8")
        travel("4")
        return
    run("posters","22 22 22 22 22 22 21 21 21 21 21 21")
    run("rows","20 19 20 19 20 19")
    travel("19")
    run("drawer","21 22 21 22")
    travel("21")
    # Search is one item above Home. Five moves down from Home reach My. Also measure the new Video panel.
    run("tabs","19 20 20 20 20 20 20 19 19 19 19 19")
    travel("20 22")
    run("library","22 22 21 22 21 21 20 19")
    run("details","23 4")
    travel("4 20 22")
    run("video","19 22 22 21 21 20 20 22 21 19")
    travel("21 20 20 22")
    run("music","20 20 19 19 20 20 19 19")
    travel("4 19 19 19 19 19 22")
    run("search","20 22 22 21 21 19")
    travel("21 20 22")


if __name__=='__main__':
    if __package__:
        from . import trial_log as trial
    else:
        import trial_log as trial
    trial.start('pc')
    try:
        main()
    finally:
        trial.stop()
