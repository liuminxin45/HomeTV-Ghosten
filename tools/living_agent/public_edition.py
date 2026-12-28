"""Mutually authenticated playback of the pinned, silent Commons edition."""
import hashlib
import os
import re
import stat
import threading
from pathlib import Path

from operations import ensure

KEY = "fd508a5a099b42a4d08ae2be039a206ee89713a14575d274d00c6ea85b6db01b"
SIZE = 1084977963
SHA = "02d81652440de0ecf785375e1b4b6bebeec261ff28b6a02b419c437b480ce64b"
STAGED = "public-1902.webm"
_LOCK = threading.Lock()
_verified = None
_readers = threading.BoundedSemaphore(3)


def fingerprint(file):
    s = os.fstat(file.fileno())
    ensure(stat.S_ISREG(s.st_mode) and s.st_size == SIZE, 404, "not-found")
    return (s.st_dev, s.st_ino, s.st_size, s.st_ctime_ns, s.st_mtime_ns)


def current(root):
    global _verified
    path = Path(root) / STAGED
    ensure(not path.is_symlink() and path.is_file(), 404, "not-found")
    file = path.open("rb")
    try:
        with _LOCK:
            version = fingerprint(file)
            if _verified != (version, SHA):
                digest = hashlib.sha256()
                while chunk := file.read(2**20):
                    digest.update(chunk)
                ensure(digest.hexdigest() == SHA and version == fingerprint(file), 404, "not-found")
                _verified = version, SHA
                file.seek(0)
        return file
    except Exception:
        file.close()
        raise


def confirmed(root):
    with current(root):
        return dict(status="verified", id="commons.moon1902", bytes=SIZE, duration=842, relay=True)


def extent(header, size):
    if header is None:
        return 0, size
    m = re.fullmatch(r"bytes=(\d{0,16})-(\d{0,16})", header)
    ensure(m and (m[1] or m[2]), 416, "range")
    if m[1]:
        start = int(m[1])
        end = min(size, int(m[2])+1) if m[2] else size
    else:
        start, end = max(0, size-int(m[2])), size
    ensure(start < end, 416, "range")
    return start, end


def deliver(handler, engine):
    # Handler has already checked the peer certificate, grant and method.
    ensure(engine.settings.get("metadata") and not engine.stopping.is_set(), 403, "not-authorized")
    ensure(len(handler.headers.get_all("Range", [])) <= 1, 416, "range")
    header = handler.headers.get("Range")
    start, end = extent(header, SIZE)
    ensure(_readers.acquire(False), 503, "busy")
    try:
        with current(engine.root) as content:
            content.seek(start)
            handler.send_response(206 if header else 200)
            handler.send_header("Content-Type", "video/webm")
            handler.send_header("Content-Length", str(end-start))
            if header:
                handler.send_header("Content-Range", f"bytes {start}-{end-1}/{SIZE}")
            handler.send_header("Accept-Ranges", "bytes")
            handler.send_header("Cache-Control", "no-store")
            handler.send_header("Connection", "close")
            handler.end_headers()
            if handler.command == "HEAD":
                return
            remaining = end-start
            while remaining and engine.settings.get("metadata") and not engine.stopping.is_set():
                block = content.read(min(remaining, 131072))
                if not block:
                    break
                handler.wfile.write(block)
                remaining -= len(block)
    finally:
        _readers.release()
