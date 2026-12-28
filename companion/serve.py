"""Serve verified assistant and official Ghosten TV builds on the home LAN."""
import argparse
import hashlib
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import time
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import NamedTemporaryFile
from zipfile import BadZipFile, ZipFile

HOME = Path(__file__).resolve().parent
sys.path.insert(0, str(HOME.parent / "tools"))
try:
    import trial_log as trial
finally:
    sys.path.pop(0)


@contextmanager
def measure(event):
    started = time.monotonic()
    try:
        yield
    except BaseException:
        trial.record("release", event, "error", started=started)
        raise
    else:
        trial.record("release", event, started=started)

APK = HOME / "app/build/outputs/apk/release/app-release.apk"
PLAYER = HOME.parent.parent / "HomeTV-build/Ghosten-Player-official-2.4.7-armeabi-v7a-tv.apk"
PUBLISHED = HOME / "build/lan-release.zip"
SDK = Path(os.environ["LOCALAPPDATA"]) / "HomeTV"
TOOLS = SDK / "build-tools/35.0.0"
HOST = "192.168.0.110"
LAN = ipaddress.ip_network(HOST + "/24", strict=False)
ASSISTANT = "local.hometv"
GHOSTEN = "com.ghosten.player"
LIVING = "local.ghosten.living"
SIGNERS = {
    ASSISTANT: "e020eeb79cf150c08885b7f079bd2a7cf0eeb2893bb864a6c1cd11d123ed72b3",
    GHOSTEN: "936b3d7d5eec7d463454a240f18c9091cd96b0c3e37134ef7e6194e85e23386c",
}
SIGNERS[LIVING] = SIGNERS[ASSISTANT]
CHANNELS = {ASSISTANT: ("latest.json", "HomeTV.apk"), GHOSTEN: ("player.json", "player.apk")}
ROUTES = {"/" + name for pair in CHANNELS.values() for name in pair}


def output(*args):
    return subprocess.check_output(args).decode("utf-8", "replace")


def verify(source, package):
    with source.open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        if not 0 < size <= 256 * 1024 * 1024:
            raise ValueError(f"Invalid APK size for {package}")
        apk = stream.read(size + 1)
        if len(apk) != size:
            raise ValueError(f"APK changed while reading {package}")
    return verify_bytes(apk, package)


def verify_bytes(apk, package):
    with NamedTemporaryFile(suffix=".apk", delete=False) as tmp:
        path = Path(tmp.name)
        tmp.write(apk)
    try:
        signing = output(SDK / "jdk-17.0.21.1+2/bin/java.exe", "-jar",
                         TOOLS / "lib/apksigner.jar", "verify", "--print-certs", path)
        if re.findall(r"Signer #\d+ certificate SHA-256 digest: (\w+)", signing) != [SIGNERS[package]]:
            raise ValueError(f"Unexpected signer for {package}")
        report = output(TOOLS / "aapt.exe", "dump", "badging", path)
        match = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([0-9a-zA-Z.+-]{1,40})'", report, re.M)
        label = "更新助手" if package == ASSISTANT else "Ghosten Player"
        if (not match or match[1] != package or "application-debuggable" in report
                or (package != LIVING and f"application-label:'{label}'" not in report.splitlines())
                or not re.search(r"^leanback-launchable-activity: name='[^']+'", report, re.M)):
            raise ValueError(f"Expected release TV APK for {package}")
        code = int(match[2])
        if not {ASSISTANT: 20409, GHOSTEN: 20407, LIVING: 1}[package] <= code <= 2100000000:
            raise ValueError(f"Invalid version {code} for {package}")
        with ZipFile(path) as archive:
            libs = {p for p in archive.namelist() if p.startswith("lib/") and p.endswith(".so")}
            if libs and not any(p.startswith("lib/armeabi-v7a/") for p in libs):
                raise ValueError("Unsupported ABI")
            if package == GHOSTEN:
                for so in ("libapi.so", "libapp.so", "libflutter.so"):
                    if "lib/armeabi-v7a/" + so not in libs:
                        raise ValueError("Missing ARM32 library " + so)
            if package == LIVING:
                if (not re.fullmatch(r"\d+\.\d+\.\d+", match[3])
                        or not re.search(r"^leanback-launchable-activity: name='com\.ghosten\.player\.LivingActivity'", report, re.M)
                        or not {"lib/armeabi-v7a/libapp.so", "lib/armeabi-v7a/libflutter.so"} <= libs
                        or any(not p.startswith("lib/armeabi-v7a/") for p in libs)):
                    raise ValueError("Expected ARMv7 Ghosten living release")
            if package == ASSISTANT:
                verify_embedded(archive)
        if package == ASSISTANT:
            for permission in ("REQUEST_INSTALL_PACKAGES", "UPDATE_PACKAGES_WITHOUT_USER_ACTION"):
                if f"uses-permission: name='android.permission.{permission}'" not in report.splitlines():
                    raise ValueError("Missing update permission " + permission)
        info = dict(package=package, versionCode=code, versionName=match[3],
                    size=len(apk), sha256=hashlib.sha256(apk).hexdigest())
        return info, apk
    finally:
        path.unlink(missing_ok=True)


def verify_embedded(archive):
    manifest, payload = "assets/living.json", "assets/living.apk"
    names = archive.namelist()
    if manifest not in names and payload not in names:
        return
    if (names.count(manifest) != 1 or names.count(payload) != 1
            or not 0 < archive.getinfo(manifest).file_size <= 8192
            or not 0 < archive.getinfo(payload).file_size <= 256 * 1024 * 1024):
        raise ValueError("Incomplete or invalid living assets")
    info, _ = verify_bytes(archive.read(payload), LIVING)
    declared = json.loads(archive.read(manifest))
    if declared != info or type(declared["versionCode"]) is not int or type(declared["size"]) is not int:
        raise ValueError("Bundled living APK does not match its manifest")


def changed(releases):
    if not PUBLISHED.exists():
        return True
    different = False
    with ZipFile(PUBLISHED) as before:
        for package, (info, _) in releases.items():
            manifest, payload = CHANNELS[package]
            old = json.loads(before.read(manifest))
            if info["versionCode"] < old["versionCode"]:
                raise ValueError(f"Version rollback refused for {package}")
            if info != old or hashlib.sha256(before.read(payload)).hexdigest() != info["sha256"]:
                different = True
    return different


@contextmanager
def publisher_lock():
    # The Windows kernel releases the byte-range lock even if a publisher exits early.
    import msvcrt
    with PUBLISHED.with_suffix(".lock").open("a+b") as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        yield


@contextmanager
def staged(destination):
    with NamedTemporaryFile(dir=destination.parent, delete=False) as tmp:
        path = Path(tmp.name)
    try:
        yield path
        path.replace(destination)
    finally:
        path.unlink(missing_ok=True)


def publish(player, verify_only=False):
    releases = {ASSISTANT: verify(APK, ASSISTANT), GHOSTEN: verify(player, GHOSTEN)}
    if verify_only:
        changed(releases)
    else:
        PUBLISHED.parent.mkdir(parents=True, exist_ok=True)
        with publisher_lock():
            # Check both version floors while holding the same lock as the atomic swap.
            if changed(releases):
                with staged(PUBLISHED) as path:
                    with ZipFile(path, "w") as archive:
                        for package, (info, apk) in releases.items():
                            manifest, payload = CHANNELS[package]
                            archive.writestr(manifest, json.dumps(info))
                            archive.writestr(payload, apk)
                    if PUBLISHED.exists():
                        with staged(PUBLISHED.with_suffix(".previous.zip")) as previous:
                            shutil.copyfile(PUBLISHED, previous)
    print(json.dumps([pair[0] for pair in releases.values()]), flush=True)


class Server(ThreadingHTTPServer):
    def verify_request(self, request, client_address):
        request.settimeout(15)
        return ipaddress.ip_address(client_address[0]) in LAN


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send_response(self, code, message=None):
        self.trial_code = code
        return super().send_response(code, message)

    def do_GET(self):
        started, self.trial_code, self.trial_bytes = time.monotonic(), 503, 0
        try:
            Handler._serve(self)
        except OSError:
            self.trial_code = 499
        finally:
            kind = "request" if self.path not in ROUTES else (
                "manifest" if self.path.endswith(".json") else "apk")
            trial.http("release", kind, self.trial_code, started, None, bytes=self.trial_bytes)

    def _serve(self):
        if self.path not in ROUTES:
            return self.send_error(404)
        try:
            with ZipFile(PUBLISHED) as release:
                body = release.read(self.path[1:])
        except (OSError, BadZipFile, KeyError):
            return self.send_error(503)
        mime = "application/json" if self.path.endswith(".json") else "application/vnd.android.package-archive"
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)
        self.trial_bytes = len(body)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--player", type=Path, default=PLAYER)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--publish", action="store_true")
    mode.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    trial.start("release")
    try:
        if args.publish or args.verify_only:
            with measure("verify" if args.verify_only else "publish"):
                publish(args.player, args.verify_only)
        else:
            with Server((HOST, 18765), Handler) as server:
                with measure("publish"):
                    publish(args.player)
                server.serve_forever()
    finally:
        trial.stop()
