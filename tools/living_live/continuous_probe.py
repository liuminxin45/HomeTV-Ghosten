"""Observe uninterrupted decoding over a single Tuliprox playlist, without audio output."""

import json
import os
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

from isolated_probe import ThreadingHTTPServer, now, read
from real_failover import Manifest


def watch(exe, case):
    if case not in ("clean", "cut", "freeze", "slow"):
        raise ValueError("unknown experiment")
    base = Path("profile").resolve()
    Manifest.upstreams = json.loads(Path("inputs.json").read_text())
    server = ThreadingHTTPServer(("127.0.0.1", 19536), Manifest)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    result = dict(case=case, frames=0, after=0, ok=False)
    ff = None
    engine = subprocess.Popen(
        [exe, "-H", str(base), "-p", str(base), "-s"],
        cwd=str(base),
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        env=dict(os.environ, TOKIO_WORKER_THREADS="1", RAYON_NUM_THREADS="1"),
    )
    try:
        for _ in range(30):
            time.sleep(0.3)
            try:
                options = read((base / "private-url").read_text()).decode()
                link = next(
                    u
                    for u in options.splitlines()
                    if u.startswith("http://127.0.0.1:19481/")
                )
                break
            except Exception:
                continue
        else:
            return result
        start = now()
        last = None
        switched = None

        # Consume only the video. Discard all frames, retaining just sizes, counts and time.
        def player(link):
            return subprocess.Popen(
                [
                    "ffmpeg",
                    "-nostdin",
                    "-hide_banner",
                    "-v",
                    "info",
                    "-re",
                    "-rw_timeout",
                    "5000000",
                    "-i",
                    link,
                    "-map",
                    "0:v:0",
                    "-an",
                    "-sn",
                    "-dn",
                    "-vf",
                    "showinfo",
                    "-threads",
                    "2",
                    "-f",
                    "null",
                    "-",
                ],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
            )

        ff = player(link)

        def record(active):
            nonlocal last, switched
            for ln in iter(active.stderr.readline, b""):
                if b"showinfo" not in ln or b" n:" not in ln:
                    continue
                match = re.search(rb" s:(\d+)x(\d+)", ln)
                if not match:
                    continue
                stamp = now()
                h = int(match[2])
                if last is None:
                    result.update(first_ms=round(1000 * (stamp - start)), height=h)
                else:
                    result["largest_gap_ms"] = max(
                        result.get("largest_gap_ms", 0), round(1000 * (stamp - last))
                    )
                last = stamp
                result["frames"] += 1
                if h == 1080 and not Manifest.failure and result["frames"] >= 60:
                    Manifest.experiment = case
                    Manifest.failure = stamp
                if h == 720 and Manifest.failure and "b" in Manifest.visits:
                    if not switched:
                        switched = stamp
                        result["first_lower_ms"] = round(
                            1000 * (stamp - Manifest.failure)
                        )
                    result["after"] += 1

        def observe(handle):
            worker = threading.Thread(target=record, args=(handle,), daemon=True)
            worker.start()
            return worker

        reader = observe(ff)
        while now() - start < 42:
            stalled = last is not None and now() - last >= 1.8
            if ff.poll() is not None or stalled:
                # One decoder only. Different origins can use unrelated MPEG-TS clocks.
                # Recovery depends only on the frame clock, never on the injected case.
                if result.get("reopened") or "--no-reopen" in sys.argv:
                    if ff.poll() is not None:
                        break
                elif last is not None and not result["after"]:
                    if ff.poll() is None:
                        ff.terminate()
                    ff.wait(timeout=4)
                    reader.join(timeout=2)
                    if reader.is_alive():
                        raise RuntimeError("previous reader did not stop")
                    result["reopened"] = True
                    ff = player("http://127.0.0.1:19536/b/index.m3u8")
                    reader = observe(ff)
                else:
                    break
            if result["after"] >= 60:
                result["ok"] = case != "clean" and result.get("height") == 1080
                break
            if case == "clean" and result["frames"] >= 500:
                result["ok"] = "b" not in Manifest.visits
                break
            time.sleep(0.2)
    finally:
        for proc in (ff, engine):
            if proc and proc.poll() is None:
                proc.terminate()
                proc.wait(timeout=5)
        server.shutdown()
        server.server_close()
        for guard in Manifest.guards.values():
            guard.close()
    result["origins"] = Manifest.visits
    return result


if __name__ == "__main__":
    result = watch(sys.argv[1], sys.argv[2])
    (Path("profile") / "observations.json").write_text(json.dumps(result))
    print(json.dumps(result))
