"""PC publishes only validated public data. No network I/O on the request path."""

import importlib.util
import os
from pathlib import Path
import threading

from trial_pc import log

path = Path(__file__).resolve().parents[1] / "living_cache" / "public_catalogue.py"
spec = importlib.util.spec_from_file_location("public_catalogue36", path)
public = importlib.util.module_from_spec(spec)
spec.loader.exec_module(public)
SHARE = Path(r"\\nas\GhostenMedia\catalogue36")


def enabled(root):
    return (Path(root) / "public-mirror36.enabled").is_file()


def publish(root, folder=SHARE, active=lambda: True):
    doc, blob = public.read(Path(root) / "explore34.json")
    if len(doc["items"]) < 8 or not active():
        return False
    try:
        previous, raw = public.latest(folder)
        if previous["day"] > doc["day"] or (
            previous["day"] == doc["day"] and len(previous["items"]) > len(doc["items"])
        ):
            return False
    except ValueError:
        raw = None
    target = folder / "current.json"
    if (
        raw == blob
        and target.is_file()
        and target.stat().st_size <= public.MAX
        and target.read_bytes() == raw
    ):
        return False

    # Stage complete files in the same SMB directory. An interrupted copy never
    # replaces the current snapshot. A second valid generation survives corruption.
    def write(name, content):
        temp = folder / (name + ".new")
        if temp.is_symlink():
            raise OSError("bad stage")
        temp.write_bytes(content)
        if public.read(temp)[1] != content or not active():
            raise OSError("not-published")
        os.replace(temp, folder / name)

    write("previous.json", raw or blob)
    write("current.json", blob)
    return True


def start(engine):
    if not enabled(engine.root):
        return

    def allowed():
        return (
            not engine.stopping.is_set()
            and engine.settings.get("metadata")
            and enabled(engine.root)
        )

    def run():
        while not engine.stopping.is_set():
            try:
                if allowed() and publish(engine.root, active=allowed):
                    log.record("ai", "film_index", "ok")
            except OSError:
                # Detached share or hibernating drive. Preserve the working PC
                # snapshot and back off independently of interactive lookups.
                log.record("ai", "film_index", "warn", metrics={"reason": 1})
                if engine.stopping.wait(900):
                    break
                continue
            except Exception:
                log.record("ai", "film_index", "error", metrics={"reason": 2})
            engine.stopping.wait(300)

    threading.Thread(name="public-mirror", target=run, daemon=True).start()
