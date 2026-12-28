"""Offline, silent V3.11 prefetch test. Interrupt upstream after read-ahead.
Measure recoverable media content, never interpret this as a TV rebuffer rate.
"""
import io
import json
import subprocess
import tempfile
from contextlib import contextmanager
from email.message import Message
from pathlib import Path

import nas_cache as cache
from window_probe import Packet, measure


class Request:
    command = "GET"
    trial_bytes = 0

    def __init__(self, span=None):
        self.headers = Message()
        self.wfile = io.BytesIO()
        if span:
            self.headers["Range"] = span

    def headers_for(self, code, count, mime, content_range):
        self.expected = count
        assert code == (206 if self.headers.get("Range") else 200)


def check(root, kind):
    folder = root / ("drop_" + kind)
    folder.mkdir()
    is_ts = kind == "hls"
    path = "test.m3u8" if is_ts else "fixture.mp4"
    media = (root / "fixture.mp4").read_bytes()
    online = True

    @contextmanager
    def fetch(url, offset=0, validator="", end=None):
        if not online:
            raise ConnectionError("simulated upstream offline")
        if end is None:
            yield Packet((root / url.rsplit("/", 1)[-1]).read_bytes()), url
        else:
            assert validator == '"unit"'
            yield Packet(media[offset:end+1], {"Content-Range": f"bytes {offset}-{end}/{len(media)}"}), url

    key, work, lease = "4"*64, "5"*64, "6"*64
    store = cache.Store(folder, fetcher=fetch, reserve=0, rate=10**9)
    store.post(dict(url="https://media.example.org/"+path, id=key, work=work))
    gate = store.gate

    def interrupt(job, delay=0):
        if job.written and (job.parts or job.written >= cache.MIB):
            raise cache.YieldDownload()
        gate(job, delay)
    store.gate = interrupt
    assert store.step()
    store.gate = gate
    job = store.jobs[key]
    written = job.written
    assert job.state == "queued" and 0 < written < len(media)
    store.hold(dict(session=lease, work=work, seconds=90))
    view = store.windows[key]

    def join_worker():
        assert store.prefetch_io.acquire(timeout=3)
        store.prefetch_io.release()

    def get(i):
        offset = i*cache.MIB
        part = "%06d.ts" % i if is_ts else None
        req = Request(None if is_ts else f"bytes={offset}-{offset+cache.MIB-1}")
        view.deliver(store, lease, req, part)
        join_worker()
        data = req.wfile.getvalue()
        assert len(data) == req.expected == req.trial_bytes
        expected = (root/part).read_bytes() if is_ts else media[offset:offset+cache.MIB]
        assert data == expected
        return data

    if is_ts:
        get(8)
        queued = [9, 10, 11, 12]
    else:
        # Interrupt the consumer after the first block of a longer request.
        class CloseAfterBlock(io.BytesIO):
            def write(self, data):
                if self.tell() >= cache.MIB:
                    raise BrokenPipeError("consumer closed")
                return super().write(data)

        req = Request(f"bytes={2*cache.MIB}-")
        req.wfile = CloseAfterBlock()
        try:
            view.deliver(store, lease, req, None)
            raise AssertionError("client interruption was not injected")
        except BrokenPipeError:
            join_worker()
        assert req.wfile.getvalue() == media[2*cache.MIB:3*cache.MIB]
        queued = [3]
    assert all(i not in view.marks and (view.token, i) in store.hot for i in queued)
    online = False
    data = b"".join(get(i) for i in queued)
    cold = 15 if is_ts else 5
    assert (view.token, cold) not in store.hot and cold not in view.marks
    try:
        get(cold)
        raise AssertionError("missing cold data was provided")
    except ConnectionError:
        pass
    online = True
    get(cold)
    assert job.written == written and not store.lookup(ready=True)["jobs"]
    store.hold(dict(session=lease, work=work, seconds=0))
    assert not store.hot
    try:
        get(cold)
        raise AssertionError("revoked access")
    except cache.Problem:
        pass
    result = dict(offline_bytes=len(data), cold_failed=True, resumed=True, revoked=True)
    if is_ts:
        proc = subprocess.run(["ffmpeg", "-v", "error", "-i", "pipe:0", "-an", "-f", "framemd5", "-"],
                              input=data, stdout=subprocess.PIPE, check=True, timeout=20)
        frames = sum(row.startswith(b"0,") for row in proc.stdout.splitlines())
        assert frames == 192
        result.update(offline_frames=frames, media_seconds=frames/24)
    return result


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder)
        print(json.dumps(dict(seek=measure(root), outage={k: check(root, k) for k in ("hls", "file")})))
