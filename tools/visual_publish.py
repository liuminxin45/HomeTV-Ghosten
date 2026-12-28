"""Build the public feed on the PC. Publish immutable assets before the manifest."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import uuid

CACHE = (
    Path(os.environ.get("LOCALAPPDATA", Path.home())) / "GhostenTV" / "visuals-stage"
)
NAS = Path(r"\\nas\home\GhostenVisuals")


def mirror(cache, dest):
    raw = (cache / "index.json").read_bytes()
    data = json.loads(raw)
    if data["version"] != 1 or not data["records"] or len(raw) > 262144:
        raise ValueError("bad index")
    dest.mkdir(parents=True, exist_ok=True)
    known = {f.name: f.stat().st_size for f in dest.iterdir() if f.is_file()}
    seen = set()
    changed = 0

    def publish(name, blob):
        nonlocal changed
        tmp = dest / ("." + uuid.uuid4().hex + ".new")
        try:
            tmp.write_bytes(blob)
            tmp.replace(dest / name)
            changed += 1
        finally:
            tmp.unlink(missing_ok=True)

    def copy(name):
        if name in seen:
            return
        if not re.fullmatch("[0-9a-f]{64}[.](?:json|jpg|webp|png)", name):
            raise ValueError("invalid object")
        body = (cache / name).read_bytes()
        if hashlib.sha256(body).hexdigest() != name[:64] or len(body) > (
            262144 if name.endswith("json") else 4000000
        ):
            raise ValueError("corrupt local asset")
        if name.endswith(".json"):
            for f in json.loads(body).get("images", {}).values():
                copy(f)
        if known.get(name) != len(body):
            publish(name, body)
        seen.add(name)

    for record in data["records"].values():
        copy(record)
    if not (dest / "index.json").exists() or (dest / "index.json").read_bytes() != raw:
        publish("index.json", raw)
    print(dict(records=len(data["records"]), objects=len(seen), changed=changed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--mirror-only", action="store_true")
    parser.add_argument("--destination", type=Path, default=NAS)
    opt = parser.parse_args()
    if not opt.mirror_only:
        subprocess.run(
            [
                sys.executable,
                "-X",
                "utf8",
                "-B",
                str(Path(__file__).with_name("visual_feed.py")),
                "--destination",
                str(CACHE),
            ],
            check=True,
            timeout=1800,
        )
    mirror(CACHE, opt.destination)
