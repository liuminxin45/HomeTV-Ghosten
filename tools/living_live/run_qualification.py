"""Run an isolated Ghosten live qualification. No listener is exposed to the LAN."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urljoin

from isolated_probe import configure, generate, run
from profile317 import prepare
from qualify import (
    DIRECTORY,
    DOMESTIC,
    HOSTS,
    approved,
    directory_entries,
    fetch,
    piece,
)
from real_failover import HOST, SECOND, BACKUP, approved as approved_pair

HERE = Path(__file__).resolve().parent
ORIGIN = "http://127.0.0.1:19536"


def select_pair(rows, cross, domestic=False):
    result = {}
    if domestic:
        rows = list(rows) + [
            {"channel": "CGTN.cn", "feed": "SD", "url": url}
            for label, url in directory_entries(fetch(DOMESTIC, 3000000, 12))
            if label == "CGTN" and url.startswith("https://" + BACKUP + "/")
        ]
    for slot, host, height in [
        ("a", HOST, 1080),
        ("b", BACKUP if domestic else SECOND if cross else HOST, 720),
    ]:
        for row in rows:
            if (
                not isinstance(row, dict)
                or row.get("channel") != "CGTN.cn"
                or row.get("feed") != "SD"
                or any(row.get(x) for x in ("user_agent", "referrer", "labels"))
            ):
                continue
            url = row.get("url")
            if (
                not isinstance(url, str)
                or not url.startswith("https://" + host + "/")
                or not url.endswith(".m3u8")
            ):
                continue
            try:
                source = fetch(approved_pair(url), 550000).decode("utf-8-sig")
            except (OSError, ValueError):
                continue
            if not source.startswith("#EXTM3U"):
                continue
            for item in source.split("#EXT-X-STREAM-INF:")[1:]:
                if not item.strip():
                    continue
                attrs, *parts = item.splitlines()
                if (
                    not parts
                    or not re.search(r"RESOLUTION=\d+x" + str(height) + r"\b", attrs)
                    or "AUDIO=" in attrs
                ):
                    continue
                try:
                    candidate = approved_pair(urljoin(url, parts[0].strip()))
                except ValueError:
                    continue
                if candidate.startswith("https://" + host + "/") and candidate.endswith(
                    ".m3u8"
                ):
                    result[slot] = candidate
                    break
            if slot in result:
                break
    if len(result) != 2 or result["a"] == result["b"]:
        raise ValueError("no compatible pair")
    return result


def write_probe(work, mode, *, cross=False, domestic=False, playlist=None):
    profile = work / "profile"
    if mode == "local":
        generate(work / "samples")
        configure(profile)
        return
    if mode == "relay":
        if playlist is None:
            raise ValueError("provide a locally qualified candidate file")
        lines = playlist.read_text(encoding="utf8").splitlines()
        if (
            not lines
            or lines[0] != "#EXTM3U"
            or len(lines) < 3
            or len(lines) % 2 != 1
            or len(lines) > 2 * len(HOSTS) + 1
        ):
            raise ValueError("invalid channel count")
        seen = set()
        for label, url in zip(lines[1::2], lines[2::2]):
            name = label.rsplit(",", 1)[-1]
            if (
                label != f'#EXTINF:-1 tvg-id="{name}" group-title="Lab",{name}'
                or name in seen
                or not approved(name, url)
            ):
                raise ValueError("unapproved origin")
            seen.add(name)
            piece(name, url, fetch(url, 550000).decode("utf-8-sig"))
        (work / "verified.m3u").write_text("\n".join(lines) + "\n", encoding="utf8")
        sources = [ORIGIN + "/verified.m3u"]
    else:
        pair = select_pair(json.loads(fetch(DIRECTORY, 11000000, 20)), cross, domestic)
        (work / "inputs.json").write_text(json.dumps(pair), encoding="utf8")
        sources = [ORIGIN + "/a.m3u", ORIGIN + "/b.m3u"]
    private = prepare(profile, sources, 19481, lab=mode != "relay", shared=False)
    (profile / "private-url").write_text(private, encoding="utf8")


def execute(exe, work, mode, scenario, no_reopen):
    if mode == "local":
        result = run(exe, work / "samples", work / "profile", rescue=not no_reopen)
        return result, bool(
            result.get("merged")
            and all(
                result.get(key, {}).get("ok")
                for key in ("dead", "cut", "freeze", "slow", "offline")
            )
        )
    if mode == "relay":
        cmd = [str(HERE / "real_probe.py"), str(exe)]
    elif scenario == "offline":
        cmd = [str(HERE / "real_failover.py"), str(exe), scenario]
    else:
        cmd = [str(HERE / "continuous_probe.py"), str(exe), scenario]
        if no_reopen:
            cmd.append("--no-reopen")
    # Children clean up their own relay. Never terminate processes chosen by executable name.
    subprocess.run(
        [sys.executable, "-B", *cmd], cwd=work, check=True, stdout=subprocess.DEVNULL
    )
    result = json.loads(
        (work / "profile" / "observations.json").read_text(encoding="utf8")
    )
    if mode == "relay":
        expected = (work / "verified.m3u").read_text(encoding="utf8").count("#EXTINF")
        return result, sum(
            1
            for item in result.values()
            if isinstance(item, dict) and item.get("advanced")
        ) == expected
    return result, result.get("ok") is True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tuliprox", required=True, type=Path)
    parser.add_argument(
        "--mode", choices=("local", "relay", "playback"), default="local"
    )
    parser.add_argument(
        "--scenario",
        choices=("clean", "cut", "freeze", "slow", "offline"),
        default="clean",
    )
    backup = parser.add_mutually_exclusive_group()
    backup.add_argument("--two-hosts", action="store_true")
    backup.add_argument("--domestic-pair", action="store_true")
    parser.add_argument(
        "--no-reopen",
        action="store_true",
        help="Disable the extra no-progress recovery in the local and playback probes.",
    )
    parser.add_argument("--playlist", type=Path)
    args = parser.parse_args()
    exe = args.tuliprox.resolve(strict=True)
    if (
        subprocess.check_output([str(exe), "-V"], timeout=5).decode().strip()
        != "tuliprox 3.4.0"
    ):
        raise RuntimeError("tested version required: Tuliprox 3.4.0")
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="ghosten-live317-") as d:
        folder = Path(d)
        write_probe(
            folder,
            args.mode,
            cross=args.two_hosts,
            domestic=args.domestic_pair,
            playlist=args.playlist,
        )
        result, ok = execute(exe, folder, args.mode, args.scenario, args.no_reopen)
        print(json.dumps(result, ensure_ascii=False))
        if not ok:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
