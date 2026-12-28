"""Publish a complete HomeTV build, then serve that snapshot to the home LAN."""
import argparse
import hashlib
import ipaddress
import json
import os
import re
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import NamedTemporaryFile
from zipfile import BadZipFile, ZipFile

HOST = "192.168.0.110"
LAN = ipaddress.ip_network(HOST + "/24", strict=False)
APK = Path(__file__).resolve().parent / "build/app/outputs/flutter-apk/app-tv-release.apk"
SDK = Path(os.environ["LOCALAPPDATA"]) / "HomeTV"
TOOLS = SDK / "build-tools/35.0.0"
SIGNER = "e020eeb79cf150c08885b7f079bd2a7cf0eeb2893bb864a6c1cd11d123ed72b3"
PUBLISHED = Path(__file__).resolve().parent / "build/lan-release.zip"


def verified(expect=None):
    # Read the real Android manifest, not the Flutter version defaults or a stale Gradle JSON.
    apk = APK.read_bytes()
    if not 0 < len(apk) <= 256 * 1024 * 1024:
        raise ValueError("Invalid APK size")
    with NamedTemporaryFile(dir=APK.parent, suffix=".apk", delete=False) as temp:
        path = Path(temp.name)
        temp.write(apk)
    try:
        def output(*args):
            return subprocess.check_output(args).decode("utf-8", "replace")
        signing = output(SDK / "jdk-17.0.21.1+2/bin/java.exe", "-jar",
                         TOOLS / "lib/apksigner.jar", "verify", "--print-certs", path)
        if re.findall(r"Signer #\d+ certificate SHA-256 digest: (\w+)", signing) != [SIGNER]:
            raise ValueError("The APK must be signed with the installed HomeTV certificate")
        report = output(TOOLS / "aapt.exe", "dump", "badging", path)
        match = re.search(r"package: name='local\.hometv' versionCode='(\d+)' versionName='([\d.]+)'", report)
        if (not match or "application-debuggable" in report or
                "leanback-launchable-activity" not in report or "application-label:'Ghosten Player'" not in report):
            raise ValueError("Expected a release build of Ghosten Player for Android TV")
        code, name = match.groups()
        if int(code) < 10 or (expect and (name, code) != tuple(expect)):
            raise ValueError(f"Unexpected version {name} ({code})")
        with ZipFile(path) as archive:
            for so in ("libapi.so", "libapp.so", "libflutter.so"):
                archive.getinfo("lib/armeabi-v7a/" + so)
        if not all("android.permission." + permission in report for permission in
                   ("REQUEST_INSTALL_PACKAGES", "UPDATE_PACKAGES_WITHOUT_USER_ACTION")):
            raise ValueError("Missing update permissions")
        info = dict(package="local.hometv", versionCode=int(code), versionName=name,
                    size=len(apk), sha256=hashlib.sha256(apk).hexdigest())
        return info, apk
    finally:
        path.unlink(missing_ok=True)


def publish():
    info, apk = verified()
    PUBLISHED.parent.mkdir(exist_ok=True)
    with NamedTemporaryFile(dir=PUBLISHED.parent, delete=False) as temp:
        path = Path(temp.name)
    try:
        with ZipFile(path, "w") as release:
            release.writestr("latest.json", json.dumps(info))
            release.writestr("HomeTV.apk", apk)
        path.replace(PUBLISHED)
    finally:
        path.unlink(missing_ok=True)
    print("Published", info["versionName"], info["sha256"], flush=True)


class Server(ThreadingHTTPServer):
    def verify_request(self, request, client_address):
        request.settimeout(15)
        return ipaddress.ip_address(client_address[0]) in LAN


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path not in ("/latest.json", "/HomeTV.apk"):
            return self.send_error(404)
        try:
            with ZipFile(PUBLISHED) as release:
                body = release.read(self.path[1:])
            mime = "application/json" if self.path == "/latest.json" else "application/vnd.android.package-archive"
        except (OSError, BadZipFile, KeyError):
            return self.send_error(503)
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--publish", action="store_true", help="refresh an already running server")
    parser.add_argument("--verify-only", action="store_true", help="inspect the build without publishing")
    parser.add_argument("--expect", nargs=2, metavar=("VERSION", "CODE"))
    args = parser.parse_args()
    if args.verify_only:
        print(json.dumps(verified(args.expect)[0]))
        raise SystemExit(0)
    if args.publish:
        publish()
        raise SystemExit(0)
    with Server((HOST, 18765), Handler) as server:
        publish()
        server.serve_forever()
