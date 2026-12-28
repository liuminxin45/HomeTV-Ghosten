"""Extra same-device samples for the Living TV remote suite.

Use only on an idle foreground TV. Start at Home > play for focus, at the
first poster for films and at the second episode for episodes. No Select
or Play key is sent. Pair with tv_frames.py --featured and --shelf.
"""
import argparse
import json
from pathlib import Path
import time

try:
    from .tv_frames import hardware, layer_for, measure, navigation
    from .tv_compare import control, phases, read
except ImportError:
    from tv_frames import hardware, layer_for, measure, navigation
    from tv_compare import control, phases, read


def sequence(scene):
    if scene == "focus":
        return [
            ("drawer", "21 22 " * 13),
            (None, "21"),
            ("navigation", "19 20 20 20 20 20 19 19 19 19 " * 2),
            (None, "19 22"),
            ("search", "20 22 22 21 21 19 " * 4),
            (None, "21 20 22"),
            ("home", "20 22 22 21 21 20 19 19 " * 2),
        ]
    if scene == "films":
        return [("wall", "22 22 21 22 21 21 20 19 " * 2)]
    if scene == "episodes":
        return [("episodes", "22 " * 10 + "21 " * 10 + "22 " * 5 + "21 " * 5)]
    raise ValueError(scene)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("scene", choices=["focus", "films", "episodes"])
    parser.add_argument("out", type=Path)
    parser.add_argument("--reserved", action="store_true")
    args = parser.parse_args()
    if args.out.exists():
        parser.error("Choose a new filename to preserve earlier samples.")
    with hardware(args.device, reserved=args.reserved):
        run_regression(args)


def run_regression(args):
    args.out.parent.mkdir(parents=True, exist_ok=True)
    layer = layer_for(args.device)
    result = dict(layer=layer, scene=args.scene)

    def save():
        args.out.write_text(json.dumps(result, indent=2), encoding="utf-8")

    try:
        control(args.device, 15)
        time.sleep(.65)
        read(args.device, 15)
        for label, keys in sequence(args.scene):
            keys = keys.strip()
            if not label:
                navigation(args.device, keys, "0.32", "0.6")
                continue
            event = measure(args.device, layer, keys)
            result[label] = event
            save()
            print(label, event["summary"]["raw_fps"], event["summary"]["max_ms"], flush=True)
        time.sleep(1.2)
        rows = read(args.device, 15)
        result.update(phases=phases(rows), timings=rows)
        save()
        print(result["phases"], flush=True)
    finally:
        control(args.device, -1)


if __name__ == "__main__":
    main()
