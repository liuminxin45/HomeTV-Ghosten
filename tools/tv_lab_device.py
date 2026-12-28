"""Signed headless lab only. No path to a foreground or user-confirmation installer."""

from __future__ import annotations

import hashlib
import io
import os
from pathlib import Path
import re
import secrets
import subprocess
import time

if __package__:
    from .tv_guard import LAB, Blocked, adb, checked
else:
    from tv_guard import LAB, Blocked, adb, checked

ROOT = Path(__file__).resolve().parents[1]
APK = ROOT / "build/app/outputs/flutter-apk/app-lab-release.apk"
CERT = "e020eeb79cf150c08885b7f079bd2a7cf0eeb2893bb864a6c1cd11d123ed72b3"


def verify():
    sdk = Path(os.environ["ANDROID_HOME"])
    tools = sdk / "build-tools/35.0.0"

    def output(*args):
        return subprocess.check_output([*args, APK], timeout=25, encoding="utf8", errors="replace")

    certs = output("java", "-jar", tools / "lib/apksigner.jar", "verify", "--print-certs")
    report = output(tools / "aapt.exe", "dump", "badging")
    xml = subprocess.check_output(
        [tools / "aapt.exe", "dump", "xmltree", APK, "AndroidManifest.xml"],
        timeout=20,
        encoding="utf8",
        errors="replace",
    )
    if (
        re.findall(r"Signer #\d+ certificate SHA-256 digest: (\w+)", certs) != [CERT]
        or not report.startswith("package: name='local.ghosten.lab' versionCode='24' versionName='3.16.0'")
        or "native-code: 'armeabi-v7a'" not in report
        or "application-debuggable" in report
        or re.findall(r"E: (activity(?:-alias)?|service|receiver|provider|uses-permission[\w-]*)\b", xml)
        != ["provider"]
        or '"android.permission.DUMP"' not in xml
        or '"local.ghosten.lab.control"' not in xml
        or '"local.ghosten.lab.LabProvider"' not in xml
        or not re.search(r"grantUriPermissions.*0x0\s*$", xml, re.M)
    ):
        raise Blocked("invalid-lab")
    with APK.open("rb") as stream:
        digest = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
        return digest.hexdigest()


def installed(device, digest):
    path = adb(device, "shell", "pm list packages -f " + LAB)
    if not path:
        return False
    match = re.fullmatch(r"package:(/data/app/[A-Za-z0-9./~_+=-]+/base[.]apk)=local[.]ghosten[.]lab", path)
    if not match:
        raise Blocked("unknown-package")
    return adb(device, "shell", "sha256sum " + match[1]).split(" ")[0] == digest


def install(device, anchor, digest):
    if verify() != digest:
        raise Blocked("artifact-changed")
    if installed(device, digest):
        return "present"
    checked(device, anchor)
    permissions = adb(
        device, "shell", "dumpsys package com.android.shell | grep 'android.permission.INSTALL_PACKAGES:'"
    )
    if "granted=true" not in permissions:
        raise Blocked("no-installer")
    # Stage before the final idle check. A changed TV owner cancels the
    # commit. Never send an intent, open a package UI or retry an OEM denial.
    path = "/data/local/tmp/ghosten-lab-" + secrets.token_hex(12) + ".apk"
    try:
        adb(device, "push", APK, path, timeout=150)
        if adb(device, "shell", "sha256sum " + path).split(" ")[0] != digest:
            raise Blocked("stage-mismatch")
        checked(device, anchor)
        result = subprocess.run(
            ["adb", "-s", device, "shell", "pm", "install", "-r", "--user", "0", path],
            capture_output=True,
            timeout=100,
        )
        if result.returncode or result.stdout.strip() != b"Success":
            code = re.search(rb"\b(INSTALL_FAILED_[A-Z_]+)\b", result.stdout + result.stderr)
            raise Blocked(code[1].decode() if code else "install-denied")
        if not installed(device, digest):
            raise Blocked("install-not-verified")
        checked(device, anchor)
        return "installed"
    finally:
        adb(device, "shell", "rm", "-f", path)


def exercise(device, anchor, digest, output, *, bundled=False):
    from PIL import Image, ImageChops

    if bundled:
        authority = "local.ghosten.living.lab"
        if not installed_living(device, digest):
            raise Blocked("needs-living-update")
    else:
        authority = LAB + ".control"
        if not installed(device, digest):
            raise Blocked("needs-lab")
    token = secrets.token_hex(16)

    def send(op):
        if op != "stop":
            checked(device, anchor)
        uri = f"content://{authority}/v1/{token}/{op}"
        data = adb(device, "exec-out", "content", "read", "--uri", uri, binary=True, timeout=15)
        if op == "image":
            if len(data) > 2400000 or not data.startswith(b"\x89PNG\r\n\x1a\n"):
                raise Blocked("invalid-image")
            image = Image.open(io.BytesIO(data), formats=["PNG"])
            if image.size != (960, 540):
                raise Blocked("invalid-size")
            return image.convert("RGB")
        if op == "probe":
            match = re.fullmatch(rb"probe ([01]) ([01])", data)
            if not match or (match[1] == b"1") != anchor.secondary:
                raise Blocked("probe-disagreement")
            return match[2] == b"1"
        if data != {"start": b"ready", "stop": b"stopped"}.get(op, b"ok"):
            raise Blocked("lab-" + op + "-failed")

    private_display = send("probe")
    try:
        send("start")
        time.sleep(0.8)
        home = send("image")
        send("k21")
        time.sleep(0.45)
        sidebar = send("image")
        send("k22")
        time.sleep(0.45)
        returned = send("image")
    finally:
        send("stop")
    checked(device, anchor)
    if (
        not ImageChops.difference(home, sidebar).getbbox()
        or not ImageChops.difference(sidebar, returned).getbbox()
    ):
        raise Blocked("no-response")
    for name, image in (("home", home), ("sidebar", sidebar), ("returned", returned)):
        image.save(output / (name + ".png"))
    return dict(
        private_display=private_display,
        secondary_activities=anchor.secondary,
        backend="bundled" if bundled else "standalone",
        frames=3,
        focus_preserved=True,
    )


def installed_living(device, digest):
    # A cheap read on old firmware avoids repeatedly hashing 154 MB on a
    # constrained TV while it waits for a real standby update.
    version = adb(device, "shell", "dumpsys package local.ghosten.living | grep -m 1 versionCode=")
    if not re.search(r"\bversionCode=103\b", version):
        return False
    return package_hash(device, "local.ghosten.living") == digest


def package_hash(device, package):
    if package not in ("local.hometv", "local.ghosten.living"):
        raise ValueError("unsupported package")
    result = adb(device, "shell", "pm path " + package)
    match = re.fullmatch(r"package:(/data/app/[A-Za-z0-9./~_+=-]+/base[.]apk)", result)
    return adb(device, "shell", "sha256sum " + match[1]).split(" ")[0] if match else None


if __name__ == "__main__":
    print(verify())
