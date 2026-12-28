"""Publish a verified HomeTV snapshot to an existing Windows-mounted directory."""
import argparse
import hashlib
import json
import os
import shutil
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile

if __package__:
    from . import nas_feed, serve
else:
    import nas_feed
    import serve


@contextmanager
def publisher_lock(snapshot):
    # The byte-range lock is shared by publishers using the same SMB directory.
    import msvcrt
    with snapshot.with_suffix(".lock").open("a+b") as lock:
        lock.seek(0)
        msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        yield


def read_snapshot(path):
    """Read all four entries, checking the actual APK bytes against their manifests."""
    result = {}
    if not 0 < path.stat().st_size <= nas_feed.ZIP_LIMIT:
        raise ValueError(f"Invalid snapshot size for {path}")
    with nas_feed.Snapshot(path, "rb") as source, ZipFile(source) as archive:
        nas_feed.validate(archive)
        for package, (manifest, payload) in serve.CHANNELS.items():
            size = archive.getinfo(payload).file_size
            info = json.loads(archive.read(manifest))
            if (not isinstance(info, dict) or info.get("package") != package
                    or type(info.get("versionCode")) is not int or info.get("size") != size):
                raise ValueError(f"Invalid manifest for {package}")
            digest = hashlib.sha256()
            with archive.open(payload) as apk:
                while chunk := apk.read(nas_feed.CHUNK):
                    digest.update(chunk)
            if digest.hexdigest() != info.get("sha256"):
                raise ValueError(f"Invalid APK digest for {package}")
            result[package] = info
    return result


def check_staged(path, expected):
    with path.open("r+b") as stream:
        os.fsync(stream.fileno())
    if read_snapshot(path) != expected:
        raise ValueError(f"Snapshot read-back failed for {path}")


def publish(destination, player=serve.PLAYER):
    if not destination.is_dir():
        raise NotADirectoryError(f"Expected an existing release directory: {destination}")
    releases = {serve.ASSISTANT: serve.verify(serve.APK, serve.ASSISTANT),
                serve.GHOSTEN: serve.verify(player, serve.GHOSTEN)}
    expected = {package: info for package, (info, _) in releases.items()}
    live = destination / "lan-release.zip"
    backup = live.with_suffix(".previous.zip")
    with publisher_lock(live):
        old = read_snapshot(live) if live.exists() else None
        if old is None and backup.exists():
            raise ValueError("Missing live snapshot, restore it before publishing")
        if old == expected:
            return expected
        if old:
            for package, info in expected.items():
                code = info["versionCode"]
                if code < old[package]["versionCode"]:
                    raise ValueError(f"Version rollback refused for {package}")
                if code == old[package]["versionCode"] and info != old[package]:
                    raise ValueError(f"Changed APK with same versionCode for {package}")

        # Both renames stay on the same share. Readers always see one complete ZIP.
        with TemporaryDirectory(dir=destination, prefix=".publish-") as tmp:
            candidate = Path(tmp) / "next.zip"
            previous = Path(tmp) / "previous.zip"
            with ZipFile(candidate, "w") as archive:
                for package, (info, apk) in releases.items():
                    manifest, payload = serve.CHANNELS[package]
                    archive.writestr(manifest, json.dumps(info))
                    archive.writestr(payload, apk)
            check_staged(candidate, expected)
            if old:
                shutil.copyfile(live, previous)
                check_staged(previous, old)
            candidate.replace(live)
            try:
                if read_snapshot(live) != expected:
                    raise ValueError("Live snapshot read-back failed")
                if old:
                    previous.replace(backup)
            except Exception:
                if old:
                    previous.replace(live)
                else:
                    live.unlink(missing_ok=True)
                raise
    return expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", type=Path, required=True, help="Existing release directory")
    parser.add_argument("--player", type=Path, default=serve.PLAYER)
    args = parser.parse_args()
    print(json.dumps(list(publish(args.destination, args.player).values())))


if __name__ == "__main__":
    serve.trial.start("release")
    try:
        with serve.measure("publish"):
            main()
    finally:
        serve.trial.stop()
