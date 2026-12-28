"""Read-only public metadata mirror. Runs independently of the media writer on DSM."""

import argparse
import datetime
import errno
import hashlib
import hmac
import http.server
import ipaddress
import json
import os
from pathlib import Path
import re
import ssl
import threading
import time

MAX = 235000
FIELDS = set(
    "id title year kind genre text poster hero landscape original area director cast length score label votes preview imdb premiere locale translation roles faces chartRank category".split()
)
IMAGE = re.compile(
    r"https://(?:static\.tvmaze\.com|image\.tmdb\.org|(?:p\d*|p\.ssl|hao\d+)\.qhimg\.com|pic\d+\.iqiyipic\.com|puui\.qpic\.cn|[a-z\d]+\.mgtv\.com)/[a-zA-Z0-9_./-]{4,320}"
)


def capability(token):
    if not re.fullmatch("[a-f0-9]{64}", token):
        raise ValueError()
    return hmac.new(
        token.encode("ascii"), b"ghosten/public-catalogue/read/1", hashlib.sha256
    ).hexdigest()


def validate(blob):
    if not 0 < len(blob) <= MAX:
        raise ValueError()
    obj = json.loads(blob)
    if (
        set(obj) != {"day", "v", "items"}
        or obj["v"] != 1
        or type(obj["items"]) is not list
        or not 1 <= len(obj["items"]) <= 100
    ):
        raise ValueError()
    day = datetime.date.fromisoformat(obj["day"])
    if day > datetime.date.today() + datetime.timedelta(days=1):
        raise ValueError()
    ids = set()

    def check_text(v):
        if (
            not isinstance(v, str)
            or len(v) > 1100
            or any(x in v for x in ("://", "\\\\", "\x00"))
        ):
            raise ValueError()

    def image(v):
        if not IMAGE.fullmatch(v) or ".." in v:
            raise ValueError()

    for row in obj["items"]:
        if (
            type(row) is not dict
            or set(row) - FIELDS
            or not row.get("title")
            or not row.get("poster")
        ):
            raise ValueError()
        if (
            not re.fullmatch(r"(cn|maze|tmdb|suppl)\.[A-Za-z0-9_.-]+", row["id"])
            or row["id"] in ids
        ):
            raise ValueError()
        ids.add(row["id"])
        if (
            row["kind"] not in ("series", "film")
            or type(row["year"]) is not int
            or not 1880 <= row["year"] <= 2100
        ):
            raise ValueError()
        for key, val in row.items():
            if key in ("poster", "hero", "landscape", "preview"):
                if val:
                    image(val)
            elif key in ("roles", "faces"):
                for name, value in val.items():
                    check_text(name)
                    if value:
                        (image if key == "faces" else check_text)(value)
            elif key == "cast":
                if type(val) is not list:
                    raise ValueError()
                for name in val:
                    check_text(name)
            elif key not in ("year", "chartRank", "votes") or type(val) is not int:
                check_text(val)
    return obj


def read(path):
    if path.is_symlink() or not path.is_file() or path.stat().st_size > MAX:
        raise ValueError()
    with path.open("rb") as f:
        raw = f.read(MAX + 1)
    return validate(raw), raw


def latest(folder):
    for name in ("current.json", "previous.json"):
        try:
            return read(folder / name)
        except (ValueError, OSError, KeyError, TypeError, AttributeError):
            continue
    raise ValueError("no public snapshot")


class Catalogue(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if (
            self.path != "/v1/explore"
            or self.headers.get("Transfer-Encoding")
            or self.headers.get("Content-Length", "0") != "0"
        ):
            self.send_error(404)
            return
        keys = self.headers.get_all("Authorization", [])
        if (
            len(keys) != 1
            or not keys[0].isascii()
            or not hmac.compare_digest(keys[0], self.server.auth)
        ):
            self.send_error(403)
            return
        try:
            _, raw = latest(self.server.directory)
        except ValueError:
            self.send_error(503)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)


class ReadOnlyServer(http.server.ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, addr, root, folder):
        self.directory = folder
        self.auth = "Bearer " + capability(
            (root / "token.txt").read_text("ascii").strip()
        )
        self.network = ipaddress.ip_network(addr[0] + "/24", strict=False)
        self.slots = threading.BoundedSemaphore(4)
        self.ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        self.ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        self.ctx.load_cert_chain(str(root / "server.crt"), str(root / "server.key"))
        super().__init__(addr, Catalogue)

    def verify_request(self, request, addr):
        return ipaddress.ip_address(addr[0]) in self.network and self.slots.acquire(
            False
        )

    def process_request_thread(self, request, client_address):
        try:
            request.settimeout(4)
            with self.ctx.wrap_socket(request, server_side=True) as conn:
                self.finish_request(conn, client_address)
        except (OSError, ValueError):
            pass
        finally:
            request.close()
            self.slots.release()


if __name__ == "__main__":
    os.umask(0o077)
    p = argparse.ArgumentParser()
    p.add_argument("--bind", required=True)
    p.add_argument("--root", required=True, type=Path)
    p.add_argument("--snapshot", required=True, type=Path)
    opt = p.parse_args()
    host = ipaddress.IPv4Address(opt.bind)
    if not host.is_private or host.is_loopback or host.is_unspecified:
        raise ValueError("LAN only")
    for i in range(61):
        try:
            with ReadOnlyServer((str(host), 18767), opt.root, opt.snapshot) as server:
                server.serve_forever()
            break
        except OSError as exc:
            if exc.errno != errno.EADDRNOTAVAIL or i == 60:
                raise
            time.sleep(3)
