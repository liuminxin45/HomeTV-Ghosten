"""One-shot PC handover after the isolated updater has verified both APK hashes."""

import hashlib
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import time

from agent import local_call
from pairing import DEFAULT_ROOT, load

BUILD = 103
HERE = Path(__file__).resolve().parent
PRIVATE = DEFAULT_ROOT / "paired-release3169.json"
JOBS = DEFAULT_ROOT.parent / "lab" / "queue.sqlite3"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def manifest():
    # Fixed local sources only. A job or receipt can never supply an executable.
    paths = [
        *HERE.glob("*.py"),
        HERE.parent / "living_cache" / "public_catalogue.py",
        HERE.parent / "trial_log.py",
    ]
    return hashlib.sha256(
        "".join(
            digest(p) for p in sorted(paths) if not p.name.startswith("test_")
        ).encode()
    ).hexdigest()


def store(data):
    from voice_config import _atomic

    _atomic(PRIVATE, json.dumps(data).encode())


def current():
    cfg = load(DEFAULT_ROOT)
    if cfg.get("revoked"):
        raise ValueError()
    return hashlib.sha256(cfg["grantRef"].encode()).hexdigest()


def lookup(number):
    from contextlib import closing

    with closing(
        sqlite3.connect(JOBS.as_uri() + "?mode=ro", uri=True, timeout=2)
    ) as db:
        db.row_factory = sqlite3.Row
        row = db.execute(
            "SELECT id,digest,helper,status,reason FROM jobs WHERE id=? AND kind='update'",
            (number,),
        ).fetchone()
        if not row:
            raise ValueError()
        return dict(row)


def arm(number):
    row = lookup(number)
    if row["status"] not in ("waiting", "running", "done"):
        raise ValueError()
    releases = HERE.parents[2] / "HomeTV-build/releases"
    helper = HERE.parents[1] / "companion/app/build/outputs/apk/release/app-release.apk"
    if row["digest"] != digest(releases / "Ghosten-Living-3.16.9-103.apk") or row[
        "helper"
    ] != digest(helper):
        raise ValueError()
    store(
        dict(
            build=BUILD,
            id=number,
            digest=row["digest"],
            helper=row["helper"],
            grant=current(),
            manifest=manifest(),
            phase="waiting",
        )
    )


def verified(state, row):
    return (
        state["build"] == BUILD
        and row["status"] == "done"
        and row["reason"] == "verified"
        and all(state[k] == row[k] for k in ("id", "digest", "helper"))
    )


def status():
    return local_call(DEFAULT_ROOT, {"action": "status"})


def activate():
    state = json.loads(PRIVATE.read_bytes())
    if state["phase"] == "active":
        return "active"
    if not verified(state, lookup(state["id"])):
        return "waiting-tv"
    if state["grant"] != current() or state["manifest"] != manifest():
        return "changed"
    # Only the paired local management endpoint may stop this specific process.
    # Do not attempt any OS-level process termination, even after a timeout.
    try:
        caps = status()
    except ConnectionRefusedError:
        caps = None
    if caps and not caps.get("video316"):
        if caps.get("pending") or caps.get("queuedWrites") or caps.get("remaining") == 0:
            return "busy"
        local_call(DEFAULT_ROOT, {"action": "stop"})
        for _ in range(80):
            time.sleep(0.25)
            try:
                status()
            except ConnectionRefusedError:
                break
            except Exception:
                continue
        else:
            return "draining"
        caps = None
    if caps is None:
        exe = DEFAULT_ROOT.parent / "agent-venv" / "Scripts" / "pythonw.exe"
        subprocess.Popen(
            [str(exe), "-X", "utf8", "-B", str(HERE / "agent.py"), "serve"],
            cwd=HERE,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=subprocess.CREATE_NO_WINDOW
            | subprocess.CREATE_NEW_PROCESS_GROUP,
        )
    for _ in range(25):
        try:
            result = status()
            if (
                result.get("video316") and result.get("weekly312") and result.get("voiceSave3117") and result.get("media311")
                and result.get("youtube399")
                and result.get("durable36")
                and result.get("movies35")
                and "search27" not in result
            ):
                store(dict(state, phase="active", at=int(time.time())))
                return "active"
        except Exception:
            pass
        time.sleep(0.5)
    return "waiting-agent"


if __name__ == "__main__":
    try:
        if len(sys.argv) == 3 and sys.argv[1] == "arm":
            arm(int(sys.argv[2]))
            print("armed")
        elif len(sys.argv) == 2 and sys.argv[1] == "check":
            print(activate())
        else:
            raise ValueError()
    except Exception:
        raise SystemExit("release-check-failed") from None
