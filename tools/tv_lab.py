"""Ghosten TV lab. Default work never contacts a TV. See docs/living/v320/SPEC.md."""

from __future__ import annotations

import argparse
from contextlib import closing
import datetime
import hashlib
import json
import subprocess
import os
from pathlib import Path
import re
import secrets
import shutil
import sqlite3
import time

if __package__:
    from . import trial_log as trial, tv_guard as guard, tv_lab_device as device_lab, tv_preview
else:
    import trial_log as trial
    import tv_guard as guard
    import tv_lab_device as device_lab
    import tv_preview


ROOT = device_lab.ROOT
STORE = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "GhostenTV/lab"
SDK = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "HomeTV"
LIVING = ROOT.parent / "HomeTV-build/releases/Ghosten-Living-3.16.9-103.apk"
HELPER = ROOT / "companion/app/build/outputs/apk/release/app-release.apk"
PLAY = ("cache", "online", "controlled", "recover", "public-film")
FRAMES = ("featured", "shelf", "vod", "compare", "focus", "films", "episodes")
MUSIC_LOGIN = {'music-qr': 'SHOW_MUSIC_QR', 'music-phone': 'SHOW_MUSIC_PHONE'}
ATTENDED = FRAMES + PLAY + ('explore', 'observe', 'explore-focus', *MUSIC_LOGIN)
JOBS = ("update", "bundled", "standalone", *ATTENDED)
TRANSIENT = {
    "transport",
    "other-app",
    "recent-input",
    "screen-state",
    "media-active",
    "device-load",
    "volume-not-zero",
    "takeover",
    "needs-living-update",
    "needs-lab",
    "incomplete-state",
    "incomplete-audio",
    "missing-load",
    "waiting-for-standby",
    "pending-install",
    "explicit-reservation-required",
}


def environment():
    flutter = ROOT.parent / "HomeTV-build/flutter"
    java = SDK / "jdk-17.0.21.1+2"
    if SDK.is_dir() and flutter.is_dir():
        os.environ.update(
            ANDROID_HOME=str(SDK),
            ANDROID_SDK_ROOT=str(SDK),
            JAVA_HOME=str(java),
            GRADLE_USER_HOME=str(SDK / "cache"),
            FLUTTER_ROOT=str(flutter),
        )
        os.environ["PATH"] = os.pathsep.join(
            [str(flutter / "bin"), str(SDK / "platform-tools"), str(java / "bin"), os.environ["PATH"]]
        )


def folder(label):
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    target = STORE / (stamp + "-" + label + "-" + secrets.token_hex(3))
    target.mkdir(parents=True, exist_ok=False)
    return target


def checksum(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def init(db):
    db.row_factory = sqlite3.Row
    db.execute("""CREATE TABLE IF NOT EXISTS jobs (
        id INTEGER PRIMARY KEY, kind TEXT NOT NULL, identity TEXT NOT NULL, digest TEXT NOT NULL,
        helper TEXT NOT NULL, status TEXT NOT NULL, reason TEXT NOT NULL, updated INTEGER NOT NULL,
        attempts INTEGER DEFAULT 0, output TEXT DEFAULT '', UNIQUE(kind, identity, digest, helper))""")
    db.commit()


def enqueue(db, state, kind, digest, helper=""):
    if kind not in JOBS or not re.fullmatch("[0-9a-f]{64}", digest):
        raise ValueError("invalid-job")
    with db:
        db.execute(
            """INSERT INTO jobs(kind,identity,digest,helper,status,reason,updated)
            VALUES(?,?,?,?,'waiting','queued',?)
            ON CONFLICT(kind,identity,digest,helper) DO UPDATE SET status='waiting',reason='queued',
            attempts=0,output='',updated=excluded.updated WHERE jobs.status IN ('failed','done','cancelled')""",
            (kind, state.identity, digest, helper, int(time.time())),
        )


def stage_update(db, previous):
    """Queue an offline update only for the last verified TV. All live checks stay in tick()."""
    digest, helper = checksum(LIVING), checksum(HELPER)
    with db:
        db.execute("BEGIN IMMEDIATE")
        last = db.execute(
            """SELECT id,identity,digest,helper FROM jobs
            WHERE kind='update' AND status='done' AND reason='verified'
            ORDER BY updated DESC,id DESC LIMIT 1"""
        ).fetchone()
        if not last or last["id"] != previous or not all(
            re.fullmatch("[a-f0-9]{64}", v)
            for v in (last["identity"], last["digest"], last["helper"], digest, helper)
        ):
            raise guard.Blocked("no-verified-pair")
        if digest == last["digest"] or helper == last["helper"]:
            raise guard.Blocked("not-new-pair")
        if db.execute("SELECT 1 FROM jobs WHERE status IN ('running','waiting')").fetchone():
            raise guard.Blocked("queue-busy")
        cursor = db.execute(
            """INSERT OR IGNORE INTO jobs(kind,identity,digest,helper,status,reason,updated)
               VALUES('update',?,?,?,'waiting','queued',?)""",
            (last["identity"], digest, helper, int(time.time())),
        )
        if cursor.rowcount != 1:
            raise guard.Blocked("already-bound")
        return cursor.lastrowid


def report(db):
    return [
        dict(row)
        for row in db.execute(
            "SELECT id,kind,status,reason,attempts,output FROM jobs ORDER BY id DESC LIMIT 50"
        )
    ]


def claim(db, reserved):
    # One cross-process owner. A crashed job cannot replay hardware input.
    now = int(time.time())
    with db:
        db.execute("BEGIN IMMEDIATE")
        db.execute(
            """UPDATE jobs SET status='failed',reason='interrupted'
                       WHERE status='running' AND updated<?""",
            (now - 600,),
        )
        if db.execute("SELECT 1 FROM jobs WHERE status='running'").fetchone():
            return None
        for row in db.execute("SELECT * FROM jobs WHERE status='waiting' ORDER BY updated,id"):
            if (row["kind"] in ATTENDED) != (reserved is not None):
                continue
            if reserved is not None and row["id"] != reserved:
                continue
            db.execute(
                "UPDATE jobs SET updated=?,status='running',attempts=attempts+1 WHERE id=?", (now, row["id"])
            )
            return row
    return None


def verify_update(db, device, number):
    """Read-only device check for an explicitly installed, previously bound pair.
    Never call update(), launch UI, issue an install, inject input or alter policy.
    """
    row = db.execute(
        "SELECT * FROM jobs WHERE id=? AND kind='update' AND status='waiting'", (number,)
    ).fetchone()
    if not row:
        raise guard.Blocked("not-waiting")
    if guard.inspect(device).identity != row["identity"]:
        raise guard.Blocked("different-device")
    if checksum(LIVING) != row["digest"] or checksum(HELPER) != row["helper"]:
        raise guard.Blocked("artifact-changed")
    started = time.monotonic()
    trial.record("lab", "queue", "start")
    try:
        if not device_lab.installed_living(device, row["digest"]) or (
            device_lab.package_hash(device, "local.hometv") != row["helper"]
        ):
            raise guard.Blocked("pending-install")
        if guard.inspect(device).identity != row["identity"]:
            raise guard.Blocked("different-device")
        with db:
            record = db.execute(
                """UPDATE jobs SET status='done',reason='verified',updated=?,attempts=attempts+1
                WHERE id=? AND kind='update' AND status='waiting' AND identity=? AND digest=? AND helper=?""",
                (int(time.time()), number, row["identity"], row["digest"], row["helper"]),
            )
            if record.rowcount != 1:
                raise guard.Blocked("changed")
    except Exception:
        trial.record("lab", "queue", "skip", started=started)
        raise
    trial.record("lab", "queue", "ok", started=started)


def update(device, anchor, row):
    # The existing updater verifies signed packages and rechecks standby
    # before commit. Never use -f, wake, open an installer or approve UI.
    if (
        device_lab.installed_living(device, row["digest"])
        and device_lab.package_hash(device, "local.hometv") == row["helper"]
    ):
        return {"verified": True}
    if anchor.awake not in ("Asleep", "Dozing"):
        raise guard.Blocked("waiting-for-standby")
    if checksum(HELPER) != row["helper"] or checksum(LIVING) != row["digest"]:
        raise guard.Blocked("artifact-changed")
    guard.checked(device, anchor)
    guard.adb(device, "shell", "cmd jobscheduler run -u 0 local.hometv 18765")
    raise guard.Blocked("pending-install")


def attended(device, kind, output, state):
    if kind in MUSIC_LOGIN:
        # Manual reservation only. No component launch, screen export, keys,
        # login material or automatic retry. The app itself checks the home
        # scene, adult profile and network consent. A dispatch is not a login.
        with guard.hardware(device, previous=state, reserved=True) as owner:
            guard.checked(device, state, foreground=True)
            owner.invoke("ping")
            reply = guard.adb(device, "shell", f"am broadcast -a {guard.APP}.{MUSIC_LOGIN[kind]} -p {guard.APP}")
            if not re.search(r"Broadcast completed: result=0\b", reply):
                raise guard.Blocked("music-not-dispatched")
            # Preserve receipt even if loading the website trips the exit
            # load guard. Neither result is evidence of a rendered form.
            receipt = {"requested": True}
            (output / "result.json").write_text(json.dumps(receipt, indent=2), encoding="utf8")
        return receipt
    if __package__:
        from . import tv_compare, tv_frames, tv_playback, tv_regression, tv_report
    else:
        import tv_compare
        import tv_frames
        import tv_playback
        import tv_regression
        import tv_report
    args = argparse.Namespace(
        device=device,
        out=output / "raw.json",
        featured=kind == "featured",
        shelf=kind == "shelf",
        start="play",
        burst=False,
        vod=kind == "vod",
        scene=kind,
        masks=[0, 14, 13, 11, 7, 15],
    )
    with guard.hardware(device, previous=state, reserved=True):
        if kind in ('explore', 'observe', 'explore-focus'):
            if __package__:
                from . import tv_explore
            else:
                import tv_explore
            return tv_explore.review(device, output, state, start=kind == 'explore', focus=kind == 'explore-focus')
        if kind in PLAY:
            data = tv_playback.measure(device, tv_playback.CASES[kind])
            args.out.write_text(json.dumps(data, indent=2), encoding="utf8")
            if not data["ended"] or not data["passed"]:
                raise guard.Blocked("playback-failed")
        elif kind == "compare":
            tv_compare.run_compare(args)
        elif kind in ("focus", "films", "episodes"):
            tv_regression.run_regression(args)
        elif kind in ("featured", "shelf", "vod"):
            tv_frames.run_frames(args)
        else:
            raise guard.Blocked("unknown-test")
    if kind in FRAMES:
        text = tv_report.effects(args.out) if kind == "compare" else tv_report.report(args.out)
        (output / "frames.md").write_text(text + "\n", encoding="utf8")
    return {"captured": True}


def tick(db, device, reserved=None):
    row = claim(db, reserved)
    if row is None:
        return
    started = time.monotonic()
    status, reason, target = "failed", "execution-error", None
    kind = row["kind"]
    trial.record("lab", "queue", "start")
    try:
        anchor = guard.inspect(device)
        if anchor.identity != row["identity"]:
            raise guard.Blocked("different-device")
        anchor.require(foreground=kind != "update")
        if kind == "update":
            result = update(device, anchor, row)
        else:
            if kind != "standalone" and not device_lab.installed_living(device, row["digest"]):
                raise guard.Blocked("needs-living-update")
            if kind == "standalone" and not device_lab.installed(device, row["digest"]):
                raise guard.Blocked("needs-lab")
            time.sleep(1)
            guard.checked(device, anchor, foreground=True)
            target = folder(kind)
            if kind in ("standalone", "bundled"):
                trial.record("lab", "probe", "start")
                result = device_lab.exercise(device, anchor, row["digest"], target, bundled=kind == "bundled")
                trial.record("lab", "probe", "ok", started=started)
            elif kind in ATTENDED and reserved == row["id"]:
                result = attended(device, kind, target, anchor)
            else:
                raise guard.Blocked("explicit-reservation-required")
            if kind not in MUSIC_LOGIN:
                (target / "result.json").write_text(json.dumps(result, indent=2), encoding="utf8")
        status, reason = "done", "verified" if kind not in ATTENDED else "captured"
        if kind in MUSIC_LOGIN:
            reason = "requested"
    except guard.Blocked as exc:
        reason = str(exc)
        if kind in MUSIC_LOGIN:
            # If the result was lost, the sign-in page may already be live.
            # A new attempt must be explicitly enqueued and reserved again.
            if target and (target / "result.json").is_file():
                reason = "requested-then-" + reason
            status = "failed"
        elif reason in TRANSIENT and row["attempts"] < 2015:
            status = "waiting"
        elif reason in TRANSIENT:
            reason = "retry-limit"
    finally:
        with db:
            db.execute(
                "UPDATE jobs SET status=?,reason=?,updated=?,output=? WHERE id=?",
                (status, reason, int(time.time()), target.name if target else "", row["id"]),
            )
        outcome = {"done": "ok", "waiting": "skip", "failed": "error"}[status]
        trial.record("lab", "queue", outcome, started=started)
        if target and kind in ("bundled", "standalone") and status != "done":
            trial.record("lab", "probe", outcome, started=started)
        if status != "done":
            trial.record("lab", "guard", outcome)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "op",
        choices=(
            "preview",
            "baseline",
            "status",
            "enqueue",
            "stage-update",
            "tick",
            "list",
            "cancel",
            "verify-update",
            "install-lab",
            "inspect",
        ),
    )
    parser.add_argument("jobs", nargs="*", metavar="TEST")
    parser.add_argument("--device", default=os.getenv("GHOSTEN_TV"))
    parser.add_argument("--reserved", type=int, help="One foreground job ID, in a dedicated test window only")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--id", type=int)
    opts = parser.parse_args()
    if opts.op != "tick":
        trial.start("pc")
    environment()
    STORE.mkdir(parents=True, exist_ok=True)
    if opts.op in ("preview", "baseline"):
        ref = STORE / "baseline-v3150"
        if opts.op == "baseline" and ref.exists():
            parser.error("Baseline already exists. Preserve and review it before replacement.")
        target = folder("preview")
        before = time.monotonic()
        trial.record("lab", "preview", "start")
        try:
            result = tv_preview.run(target, ref if ref.is_dir() else None, opts.full)
            if opts.op == "baseline":
                shutil.copytree(target, ref)
        except Exception:
            trial.record("lab", "preview", "error", started=before)
            raise
        trial.record(
            "lab",
            "preview",
            "warn" if result["changed"] else "ok",
            started=before,
            metrics={"count": len(result["scenes"])},
        )
        print(target)
        print(json.dumps({k: v for k, v in result.items() if k != "scenes"}))
        return 1 if result["changed"] else 0
    if opts.op not in ("list", "cancel", "stage-update") and not opts.device:
        parser.error("Provide one already authorised --device or GHOSTEN_TV")
    if opts.op == "inspect":
        return print(json.dumps(guard.inspect(opts.device).public()))
    if opts.op == "install-lab":
        digest = device_lab.verify()
        anchor = guard.checked(opts.device)
        started = time.monotonic()
        trial.record("lab", "install", "start")
        try:
            print(device_lab.install(opts.device, anchor, digest))
            trial.record("lab", "install", "ok", started=started)
        except Exception:
            trial.record("lab", "install", "error", started=started)
            raise
        return
    with closing(sqlite3.connect(STORE / "queue.sqlite3", timeout=10)) as db:
        init(db)
        if opts.op == "enqueue":
            if not opts.jobs or not all(job in JOBS for job in opts.jobs):
                parser.error("Choose from " + ", ".join(JOBS))
            anchor = guard.inspect(opts.device)
            for job in opts.jobs:
                digest = device_lab.verify() if job == "standalone" else checksum(LIVING)
                enqueue(db, anchor, job, digest, checksum(HELPER) if job == "update" else "")
        elif opts.op == "stage-update":
            if opts.id is None or opts.jobs or opts.reserved is not None or opts.full:
                parser.error("Supply the most recent verified update --id only")
            stage_update(db, opts.id)
        elif opts.op == "verify-update":
            if opts.id is None or opts.jobs or opts.reserved is not None:
                parser.error("Supply only the existing update --id and --device")
            verify_update(db, opts.device, opts.id)
        elif opts.op == "tick":
            if db.execute("SELECT 1 FROM jobs WHERE status IN ('waiting','running') LIMIT 1").fetchone():
                trial.start("pc")
            tick(db, opts.device, opts.reserved)
            # No deployment without an explicitly armed, pinned pair of builds.
            marker=STORE.parent/'living-agent-v1'/'paired-release3169.json'
            if marker.is_file():
                try:
                    state=json.loads(marker.read_bytes())
                    if state.get('phase')=='waiting' and db.execute(
                        "SELECT 1 FROM jobs WHERE id=? AND kind='update' AND status='done' AND reason='verified'",
                        (state.get('id'),)
                    ).fetchone():
                        result=subprocess.run([str(STORE.parent/'agent-venv/Scripts/python.exe'),'-B',
                                               str(ROOT/'tools/living_agent/activate_release.py'),'check'],
                                              timeout=55,capture_output=True)
                        if result.returncode!=0:
                            trial.record('lab','install','error')
                except (OSError,ValueError,KeyError,TimeoutError,subprocess.TimeoutExpired):
                    trial.record('lab','install','error')
        elif opts.op == "cancel":
            with db:
                db.execute(
                    "UPDATE jobs SET status='cancelled',reason='operator' WHERE status='waiting' AND id=?",
                    (opts.id,),
                )
        elif opts.op == "status":
            print(json.dumps(guard.inspect(opts.device).public()))
        print(json.dumps(report(db), indent=2))


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except guard.Blocked as error:
        trial.record("lab", "guard", "skip")
        raise SystemExit(str(error)) from None
    finally:
        trial.stop()
