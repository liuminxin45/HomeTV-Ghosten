"""Read-only LAN mirror of serve.py's lan-release.zip, for Python 3.8+.

Run as an unprivileged user. Publish by renaming a complete replacement ZIP
on the same filesystem so an open download keeps its original snapshot.
"""
import argparse
import errno
import io
import ipaddress
import os
import stat
import threading
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from zipfile import BadZipFile, ZIP_STORED, ZipFile



_trial = None


def _start_trial(root):
    """Optional helper staged beside this file. Isolated Python ignores PYTHONPATH."""
    global _trial
    import importlib.util
    try:
        helper = Path(__file__).resolve().with_name("trial_log.py")
        if helper.is_symlink() or not helper.is_file():
            return
        spec = importlib.util.spec_from_file_location("_ghosten_trial", helper)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.start("release", Path(root) / "trial")
        _trial = module
    except Exception:
        # Older DSM installations must still work without the optional recorder.
        _trial = None

HOME = Path(__file__).resolve().parent
LAN = ipaddress.IPv4Network("192.168.0.0/24")
APK_LIMIT = 256 * 1024 * 1024
LIMITS = {"latest.json": 4096, "HomeTV.apk": APK_LIMIT,
          "player.json": 4096, "player.apk": APK_LIMIT}
ZIP_LIMIT = sum(LIMITS.values()) + 16384
CHUNK = 128 * 1024
MAX_CLIENTS = 4
TIMEOUT = 15


def lan_host(host):
    try:
        ip = ipaddress.IPv4Address(host)
    except ValueError:
        return False
    return str(ip) == host and LAN.network_address < ip < LAN.broadcast_address


class Snapshot(io.FileIO):
    def read(self, size=-1):
        # Bound ZIP directory reads too, before zipfile constructs the entry list.
        if size > CHUNK:
            raise BadZipFile("Oversized ZIP directory")
        return super().read(CHUNK if size < 0 else size)


def validate(archive):
    entries = archive.infolist()
    if len(entries) != len(LIMITS) or set(archive.namelist()) != set(LIMITS):
        raise BadZipFile("Invalid feed entries")
    for item in entries:
        if (item.orig_filename != item.filename or item.flag_bits != 0
                or item.compress_type != ZIP_STORED or item.compress_size != item.file_size
                or not 0 < item.file_size <= LIMITS[item.filename]):
            raise BadZipFile("Invalid feed member")


@contextmanager
def open_member(path, name):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise BadZipFile("Invalid snapshot")
    with Snapshot(path, "rb") as source:
        if not 0 < os.fstat(source.fileno()).st_size <= ZIP_LIMIT:
            raise BadZipFile("Invalid snapshot size")
        with ZipFile(source) as archive:
            validate(archive)
            item = archive.getinfo(name)
            with archive.open(item) as stream:
                yield stream, item.file_size


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def headers_for(self, status, size, mime=None):
        self.trial_code = status
        self.send_response_only(status)
        self.send_header("Connection", "close")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(size))
        if mime:
            self.send_header("Content-Type", mime)
        self.end_headers()

    def send_error(self, code, message=None, explain=None):
        # Never echo or log a malformed request, path or internal error.
        self.close_connection = True
        self.headers_for(code, 0)

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        started = time.monotonic()
        self.trial_code, self.trial_bytes = 503, 0
        try:
            self._serve()
        finally:
            if _trial:
                kind = "request" if self.path[1:] not in LIMITS else (
                    "manifest" if self.path.endswith(".json") else "apk")
                _trial.http("release", kind, self.trial_code, started, None, bytes=self.trial_bytes)

    def _serve(self):
        name = self.path[1:]
        # Some Python versions collapse leading double slashes during parsing.
        if (name not in LIMITS or self.path != "/" + name or
                self.requestline.split() != [self.command, self.path, self.request_version]):
            return self.send_error(404)
        sent = False
        try:
            with open_member(self.server.snapshot, name) as (stream, size):
                data = stream.read(CHUNK) if self.command == "GET" else b""
                mime = ("application/json" if name.endswith(".json")
                        else "application/vnd.android.package-archive")
                sent = True
                self.headers_for(200, size, mime)
                while data:
                    self.wfile.write(data)
                    self.trial_bytes += len(data)
                    data = stream.read(CHUNK)
        except (BadZipFile, OSError, EOFError, ValueError, NotImplementedError):
            if not sent:
                self.send_error(503)
            else:
                self.trial_code = 499
            # A mid-transfer failure closes the connection with a short body.


class Server(ThreadingHTTPServer):
    def __init__(self, address, root=HOME):
        # Only in-process tests may select loopback, and then only local peers.
        self.loopback = address[0] == "127.0.0.1"
        if not self.loopback and not lan_host(address[0]):
            raise ValueError("Invalid LAN address")
        self.snapshot = Path(root) / "lan-release.zip"
        self.slots = threading.BoundedSemaphore(MAX_CLIENTS)
        super().__init__(address, Handler)

    def verify_request(self, request, client_address):
        request.settimeout(TIMEOUT)
        host = client_address[0]
        return host == "127.0.0.1" if self.loopback else lan_host(host)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            return self.shutdown_request(request)
        try:
            super().process_request(request, client_address)
        except Exception:
            self.slots.release()
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.slots.release()


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", default="192.168.0.250")
    parser.add_argument("--port", type=int, default=18765)
    parser.add_argument("--root", type=Path, default=HOME)
    args = parser.parse_args(argv)
    if not lan_host(args.bind):
        parser.error("--bind requires a host address in 192.168.0.0/24")
    if not 1024 <= args.port <= 65535:
        parser.error("--port must be between 1024 and 65535")
    return args


def start_server(options):
    # DSM can run a boot task before its static LAN interface is ready.
    for attempt in range(61):
        try:
            return Server((options.bind, options.port), options.root)
        except OSError as error:
            if error.errno != errno.EADDRNOTAVAIL or attempt == 60:
                raise
            time.sleep(3)


if __name__ == "__main__":
    options = parse_args()
    with start_server(options) as server:
        _start_trial(options.root)
        try:
            server.serve_forever()
        finally:
            if _trial:
                _trial.stop()
