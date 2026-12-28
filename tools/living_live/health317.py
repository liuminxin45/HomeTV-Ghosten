"""Small HLS checks, shared by the LAN qualification run and the source updater."""

import re
from concurrent.futures import ThreadPoolExecutor
from concurrent.futures import TimeoutError as FutureTimeout
from threading import Lock
from time import monotonic
from urllib.parse import urlsplit


def enough_video(progress):
    """Check the final frame count after draining the complete transport stream."""
    frames = re.findall(rb"(?m)^frame=\s*(\d+)\s*$", progress)
    return (
        bool(frames)
        and int(frames[-1]) >= 60
        and b"progress=end" in progress.splitlines()
    )


class ManifestError(ValueError):
    pass


def window(body):
    """Media sequence + final segment, ignoring expiring parameters."""
    lines = [line.strip() for line in body.splitlines() if line.strip()]
    if not lines or lines[0] != "#EXTM3U" or "#EXT-X-ENDLIST" in lines:
        raise ManifestError("not live")
    interval = re.search(r"(?m)^#EXT-X-TARGETDURATION:(\d+)\s*$", body)
    seq = re.search(r"(?m)^#EXT-X-MEDIA-SEQUENCE:(\d+)\s*$", body)
    if not interval or not 1 <= int(interval[1]) <= 30:
        raise ManifestError("invalid target")
    parts = [line for line in lines if not line.startswith("#")]
    if not parts or len(parts) != sum(line.startswith("#EXTINF:") for line in lines):
        raise ManifestError("incomplete")
    return (int(seq[1]) + len(parts) if seq else None, urlsplit(parts[-1]).path), int(
        interval[1]
    )


class FetchGuard:
    """One outstanding request per origin. Timed-out results can never revive an old session."""

    def __init__(self, deadline=1.5, cooldown=15):
        self.lock = Lock()
        self.last = None
        self.deadline = deadline
        self.cooldown = cooldown
        self.retry_at = 0
        self.pool = ThreadPoolExecutor(max_workers=1)

    def read(self, fetch):
        with self.lock:
            if (
                monotonic() < self.retry_at
                or self.last is not None
                and not self.last.done()
            ):
                raise ManifestError("busy")
            task = self.pool.submit(fetch)
            self.last = task
        try:
            return task.result(timeout=self.deadline)
        except FutureTimeout as exc:
            with self.lock:
                self.retry_at = monotonic() + self.cooldown
            raise ManifestError("timeout") from exc

    def close(self):
        self.pool.shutdown(wait=False)


class Progress:
    """Use elapsed monotonic time. Reloads must not extend the age of the last advance."""

    def __init__(self):
        self.lock = Lock()
        self.previous = None
        self.last_change = None

    def check(self, body, at):
        key, target = window(body)
        with self.lock:
            if self.previous is not None:
                old, _ = self.previous
                if old is not None and key[0] is not None and key[0] < old:
                    raise ManifestError("regressed")
                if self.previous == key:
                    if at - self.last_change >= max(3, target * 1.5):
                        raise ManifestError("frozen")
                    return False
            self.previous = key
            self.last_change = at
            return True
