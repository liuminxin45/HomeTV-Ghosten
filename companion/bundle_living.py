"""Stage an optional, verified local TV build without adding a third LAN channel."""
import argparse
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile

if __package__:
    from . import serve
else:
    import serve


ASSETS = serve.HOME / "app/build/generated/livingAssets"


def prepare(source):
    for name in ("living.apk", "living.json"):
        (ASSETS / name).unlink(missing_ok=True)
    if source is None:
        return
    if not source.is_absolute():
        raise ValueError("Expected an absolute path to a living APK")
    info, data = serve.verify(source, serve.LIVING)
    ASSETS.mkdir(parents=True, exist_ok=True)
    (ASSETS / "living.apk").write_bytes(data)
    (ASSETS / "living.json").write_text(json.dumps(info), encoding="utf-8")
    print(json.dumps(info))


def check(source):
    # serve.py separately checks the final APK signatures and the embedded metadata.
    with ZipFile(serve.APK) as archive:
        if source is None:
            if {"assets/living.json", "assets/living.apk"} & set(archive.namelist()):
                raise ValueError("Unexpected living APK in a build without -Living")
            return
        digest = hashlib.sha256(source.read_bytes()).hexdigest()
        manifest = json.loads(archive.read("assets/living.json"))
        if manifest["sha256"] != digest or hashlib.sha256(archive.read("assets/living.apk")).hexdigest() != digest:
            raise ValueError("Assistant does not contain the requested APK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--living", type=Path)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    (check if args.check else prepare)(args.living)
