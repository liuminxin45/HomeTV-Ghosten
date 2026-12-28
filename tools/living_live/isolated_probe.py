"""Run two independent, silent, locally generated HLS origins against a real Tuliprox.
The DSM leg uses Python 3.8 stdlib only. Test-only listeners bind to loopback.
"""

import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ORIGIN = "http://127.0.0.1:19536"
BASE = "http://127.0.0.1:19481"
SCENARIOS = ("dead", "cut", "freeze", "slow", "offline")
now = time.monotonic
client = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def generate(folder):
    for tag, color in (("a", "red"), ("b", "blue")):
        directory = folder / tag
        directory.mkdir(exist_ok=True, parents=True)
        subprocess.run(
            [
                "ffmpeg",
                "-hide_banner",
                "-loglevel",
                "error",
                "-nostdin",
                "-y",
                "-f",
                "lavfi",
                "-i",
                "color=c=%s:s=1280x720:r=25" % color,
                "-t",
                "50",
                "-an",
                "-vf",
                "drawbox=x=50:y=50:w=120:h=120:color=white:t=fill",
                "-c:v",
                "libx264",
                "-preset",
                "ultrafast",
                "-pix_fmt",
                "yuv420p",
                "-g",
                "25",
                "-sc_threshold",
                "0",
                "-threads",
                "2",
                "-f",
                "hls",
                "-hls_time",
                "1",
                "-hls_list_size",
                "0",
                "-hls_segment_filename",
                str(directory / "%d.ts"),
                str(directory / "static.m3u8"),
            ],
            check=True,
            timeout=35,
        )


def playlist(origin, scenarios):
    return "#EXTM3U\n" + "".join(
        '#EXTINF:-1 tvg-id="{k}" group-title="Fixture",{k}\n{base}/{k}/{o}/index.m3u8\n'.format(
            base=ORIGIN, k=k, o=origin
        )
        for k in scenarios
    )


class Origin(BaseHTTPRequestHandler):
    def handle(self):
        try:
            super().handle()
        except ConnectionError:
            pass

    def log_message(self, *args):
        pass

    def reply(self, body, mime="application/vnd.apple.mpegurl"):
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except OSError:
            pass

    def do_GET(self):
        uri = urllib.parse.urlsplit(self.path).path
        if uri in ("/a.m3u", "/b.m3u"):
            self.reply(playlist(uri[1], SCENARIOS).encode())
            return
        hit = re.fullmatch(r"/([a-z]+)/([ab])/(index\.m3u8|[0-9]+\.ts)", uri)
        if not hit or hit[1] not in SCENARIOS:
            self.send_error(404)
            return
        case, origin, filename = hit.groups()
        start = self.server.starts.setdefault(case, now())
        elapsed = now() - start
        if origin == "a":
            if case == "dead" or (case == "cut" and elapsed >= 4):
                self.send_error(503)
                return
            if case == "freeze":
                elapsed = min(4, elapsed)
            if case == "slow" and elapsed >= 4 and filename.endswith(".ts"):
                time.sleep(3.5)
        if filename == "index.m3u8":
            head = int(elapsed)
            data = (
                "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:1\n"
                "#EXT-X-MEDIA-SEQUENCE:%s\n" % head
            )
            data += "".join(
                "#EXTINF:1.000,\n%s.ts\n" % i for i in range(head, head + 6)
            )
            self.reply(data.encode())
        else:
            self.reply(
                (self.server.samples / origin / filename).read_bytes(), "video/mp2t"
            )


def origin_server(folder):
    server = ThreadingHTTPServer(("127.0.0.1", 19536), Origin)
    server.samples = Path(folder)
    server.starts = {}
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def read(url, timeout=4, limit=2 * 1024 * 1024):
    if not url.startswith((BASE + "/", ORIGIN + "/")):
        raise ValueError("outside loopback")
    with client.open(url, timeout=timeout) as response:
        data = response.read(limit + 1)
        if len(data) > limit:
            raise ValueError("oversize")
        return data


def media(url):
    for _ in range(3):
        body = read(url).decode()
        lines = [s for s in body.splitlines() if s and not s.startswith("#")]
        if not lines:
            raise ValueError("no segments")
        if "#EXT-X-STREAM-INF" not in body:
            return url, body, [urllib.parse.urljoin(url, s) for s in lines]
        url = urllib.parse.urljoin(url, lines[0])
    raise ValueError("manifest loop")


def available():
    try:
        return (
            int(
                re.search(r"MemAvailable:\s+(\d+)", Path("/proc/meminfo").read_text())[
                    1
                ]
            )
            // 1024
        )
    except FileNotFoundError:
        return 99999


def monitor(proc, results, stop):
    while not stop.wait(0.4) and proc.poll() is None:
        try:
            stats = Path("/proc/%s/status" % proc.pid).read_text()
            rss = int(re.search(r"VmRSS:\s+(\d+)", stats)[1]) // 1024
        except (OSError, TypeError):
            continue
        results["rss_peak_mib"] = max(results.get("rss_peak_mib", 0), rss)
        free = available()
        results["min_available_mib"] = min(
            results.get("min_available_mib", 99999), free
        )
        if free < 46 or rss > 95:
            results["memory_guard"] = True
            proc.terminate()
            return


def direct_rescue(state, last, t, enabled):
    # One attempt after three missed 1s fixtures. This decision sees no fault type.
    return (
        enabled
        and last is not None
        and t - last >= 3
        and not state.get("direct_rescue")
    )


def probe_channel(case, stream, server, hashes, proc, rescue=False):
    started = now()
    first = None
    last = None
    seen = set()
    state = dict(order="", pending=0, segments=0)
    while now() - started < 25:
        if direct_rescue(state, last, now(), rescue) and proc.poll() is None:
            stream = ORIGIN + "/" + case + "/b/index.m3u8"
            state["direct_rescue"] = True
            state["rescue_delay_ms"] = round(1000 * (now() - last))
        try:
            stream, body, urls = media(stream)
            if "#EXT-X-DISCONTINUITY\n" in body:
                state["discontinuity"] = True
            for url in urls[-3:]:
                if url in seen:
                    continue
                raw = read(url)
                mark = hashlib.sha256(raw).hexdigest()
                which = hashes.get(mark)
                if not which:
                    raise RuntimeError("unknown segment")
                seen.add(url)
                state["segments"] += 1
                if which not in state["order"]:
                    state["order"] += which
                if first is None:
                    first = now()
                    state["first_ms"] = round(1000 * (first - started))
                if which == "a":
                    last = now()
                if which == "b":
                    state["recovery_ms"] = round(
                        1000
                        * (now() - server.starts[case] - (0 if case == "dead" else 4))
                    )
                    state["gap_ms"] = round(1000 * (now() - (last or started)))
                    state["ok"] = state["order"] == ("b" if case == "dead" else "ab")
                    return state
            if (
                case == "offline"
                and proc.poll() is None
                and "a" in state["order"]
                and now() - started > 4
            ):
                proc.terminate()
                proc.wait(timeout=4)
        except Exception as exc:
            state["pending"] += 1
            state["last_status"] = getattr(exc, "code", type(exc).__name__)
            if case == "offline" and proc.poll() is not None:
                stream = ORIGIN + "/offline/b/index.m3u8"
        time.sleep(0.33)
    state["ok"] = False
    return state


def run(exe, samples, directory, cases=SCENARIOS, *, rescue=False):
    directory = Path(directory).resolve()
    samples = Path(samples).resolve()
    assert (directory / "config.yml").is_file()
    result = {}

    def report():
        (directory / "observations.json").write_text(json.dumps(result, indent=2))

    if available() < 72:
        result["memory_guard"] = True
        report()
        return result
    hashes = {
        hashlib.sha256(f.read_bytes()).hexdigest(): f.parent.name
        for f in samples.glob("*/*.ts")
    }
    server = origin_server(samples)
    stop = threading.Event()
    env = dict(os.environ, TOKIO_WORKER_THREADS="1", RAYON_NUM_THREADS="1")
    with (directory / "private-engine.log").open("wb") as log:
        proc = subprocess.Popen(
            [str(exe), "-H", str(directory), "-p", str(directory), "-s"],
            env=env,
            cwd=str(directory),
            stdout=log,
            stderr=subprocess.STDOUT,
        )
    try:
        threading.Thread(target=monitor, args=(proc, result, stop), daemon=True).start()
        list_url = (directory / "private-url").read_text().strip()
        for _ in range(40):
            if proc.poll() is not None:
                break
            try:
                listing = read(list_url, 2).decode()
                if "#EXTINF:" in listing:
                    channels = dict(re.findall(r",([a-z]+)\r?\n(http[^\s]+)", listing))
                    result["entries"] = listing.count("#EXTINF:")
                    result["merged"] = (
                        len(channels) == len(SCENARIOS) == result["entries"]
                    )
                    report()
                    if not result["merged"]:
                        return result
                    for case in cases:
                        result[case] = probe_channel(
                            case, channels[case], server, hashes, proc, rescue
                        )
                        report()
                        if result.get("memory_guard"):
                            break
                    return result
            except (OSError, ValueError, http.client.HTTPException) as exc:
                result["startup_error"] = type(exc).__name__
            time.sleep(0.25)
        result["no_playlist"] = True
        return result
    finally:
        stop.set()
        if proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=6)
        server.shutdown()
        server.server_close()
        report()


def configure(directory):
    from profile317 import prepare

    url = prepare(
        directory, [ORIGIN + "/a.m3u", ORIGIN + "/b.m3u"], 19481, lab=True, shared=True
    )
    (Path(directory) / "private-url").write_text(url)


if __name__ == "__main__":
    exe, samples, directory = sys.argv[1:4]
    if "--generate" in sys.argv:
        generate(Path(samples))
        configure(directory)
    print(json.dumps(run(exe, samples, directory)))
