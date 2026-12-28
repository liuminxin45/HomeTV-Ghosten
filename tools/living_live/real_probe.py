"""Local relay qualification. No raw stream URLs, samples or tokens in published evidence."""

import hashlib
import json
import os
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.error import HTTPError

from health317 import Progress, window
from isolated_probe import BASE, available, client, media, monitor, now, read


def sample(url):
    # Read complete segments without persisting them or allocating a frame-sized buffer.
    if not url.startswith(BASE + "/"):
        raise ValueError("outside relay")
    size = 0
    digest = hashlib.sha256()
    with client.open(url, timeout=10) as response:
        while True:
            block = response.read(65536)
            if not block:
                break
            if size == 0 and (
                len(block) < 377
                or block[0] != 71
                or block[188] != 71
                or block[376] != 71
            ):
                raise ValueError("unexpected container")
            size += len(block)
            if size > 16 * 1024 * 1024:
                raise ValueError("over budget")
            digest.update(block)
        if size < 10000 or (
            response.headers.get("Content-Length")
            and size != int(response.headers["Content-Length"])
        ):
            raise ValueError("truncated")
    return size, digest.digest()


class Feed(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != "/verified.m3u":
            self.send_error(404)
            return
        data = Path("verified.m3u").read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "audio/x-mpegurl")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def startup(url, result):
    for attempt in range(3):
        try:
            return media(url)
        except HTTPError as exc:
            if exc.code != 503 or attempt == 2:
                raise
            result["retry"] = attempt + 1
            wait = exc.headers.get("Retry-After", "1")
            time.sleep(min(2, int(wait)) if wait.isdecimal() else 1)


def main():
    result = {}
    if available() < 75:
        print("memory_guard")
        return
    server = ThreadingHTTPServer(("127.0.0.1", 19536), Feed)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    stop = threading.Event()
    cwd = Path.cwd() / "profile"
    with (cwd / "private-engine.log").open("wb") as log:
        engine = subprocess.Popen(
            [sys.argv[1], "-H", str(cwd), "-p", str(cwd), "-s"],
            cwd=str(cwd),
            stdout=log,
            stderr=subprocess.STDOUT,
            env=dict(os.environ, TOKIO_WORKER_THREADS="1", RAYON_NUM_THREADS="1"),
        )
    try:
        threading.Thread(
            target=monitor, args=(engine, result, stop), daemon=True
        ).start()
        url = (cwd / "private-url").read_text().strip()
        for _ in range(22):
            time.sleep(0.45)
            try:
                listing = read(url).decode().splitlines()
                if any(k.startswith("#EXTINF") for k in listing):
                    break
            except Exception:
                pass
        else:
            result["unavailable"] = True
            return
        for i, line in enumerate(listing):
            if not line.startswith("#EXTINF"):
                continue
            name = line.rsplit(",", 1)[1]
            t = now()
            item = result[name] = {}
            try:
                url, body, links = startup(listing[i + 1], item)
                item["manifest_ms"] = round((now() - t) * 1000)
                item["bytes"] = []
                hashes = set()
                for link in links[-2:]:
                    size, digest = sample(link)
                    hashes.add(digest)
                    item["bytes"].append(size)
                    if "first_segment_ms" not in item:
                        item["first_segment_ms"] = round((now() - t) * 1000)
                item["distinct_segments"] = len(hashes) == 2
                # The segment target can exceed eight seconds. Rotating
                # request parameters alone are not evidence of advancement.
                clock = Progress()
                clock.check(body, t)
                _, target = window(body)
                time.sleep(min(31, target + 1))
                _, updated, _ = media(url)
                item["advanced"] = (
                    clock.check(updated, now()) and item["distinct_segments"]
                )
            except Exception as e:
                item["error"] = getattr(e, "code", type(e).__name__)
            (cwd / "observations.json").write_text(json.dumps(result))
            if engine.poll() is not None:
                break
    finally:
        stop.set()
        if engine.poll() is None:
            engine.terminate()
            engine.wait(timeout=5)
        server.shutdown()
        server.server_close()
        (cwd / "observations.json").write_text(json.dumps(result))
        print(json.dumps(result))


if __name__ == "__main__":
    main()
