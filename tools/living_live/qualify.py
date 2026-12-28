"""One-shot qualification of approved public live inputs with Guovin 3.1.0.
No default subscription lists, playback tokens, screenshots or local HTTP service.
The tool produces a private, candidate-only M3U for an isolated relay test.
"""

import argparse
import concurrent.futures
import configparser
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path
from urllib.parse import urljoin, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, build_opener

from health317 import Progress, enough_video, window

DIRECTORY = "https://iptv-org.github.io/api/streams.json"
DOMESTIC = "https://raw.githubusercontent.com/ralph2009/live/main/output/cctv-sat.m3u"
# A secondary directory is metadata only. Never import its redirects, custom
# headers, access parameters or other channels bearing a similar name.
REGIONAL = {
    "东方卫视": ("DragonTV.cn", "bp-resource-dfl.bestv.cn"),
    "河北卫视": ("HebeiTV.cn", "event.pull.hebtv.com"),
    "浙江卫视": ("ZhejiangSatelliteTV.cn", "ali-m-l.cztv.com"),
    "延边卫视": ("YanbianSatelliteTV.cn", "srs.iyb983.cn"),
}


def directory_entries(data):
    label = None
    for line in data.decode("utf-8-sig").splitlines():
        line = line.strip()
        if line.startswith("#EXTINF:"):
            label = line.rsplit(",", 1)[-1].strip()
        elif label and line:
            if line.startswith("https://") and line.endswith(".m3u8"):
                yield label, line
            label = None


def regional_candidates(data):
    result = {}
    for label, url in directory_entries(data):
        if label in REGIONAL:
            name, host = REGIONAL[label]
            if url.startswith("https://" + host + "/") and approved(name, url):
                result.setdefault(name, url)
    return result


# Only individual public unsigned HTTPS inputs reviewed for this lab.
# Program feeds are distinct even if logos and words overlap.
HOSTS = {
    "ABCNews.au": "abc-news-dmd-streams-1.akamaized.net",
    "CCTV1.cn": "liveplay-srs.voc.com.cn",
    "CGTN.cn": "english-livebkali.cgtn.com",
    "CGTNArabic.cn": "arabic-liveali.cgtn.com",
    "CGTNFrench.cn": "francais-liveali.cgtn.com",
    "CGTNRussian.cn": "russian-liveali.cgtn.com",
    "CGTNSpanish.cn": "espanol-liveali.cgtn.com",
    "LanzhouComprehensiveNewsChannel.cn": "liveplus.lzr.com.cn",
    "YichangSanxiaGeneralChannel.cn": "liveplay.ycrmt.cn",
    "TRTWorld.tr": "tv-trtworld.medya.trt.com.tr",
    **dict(REGIONAL.values()),
}


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def approved(name, url, *, segment=False):
    if not isinstance(url, str):
        return False
    try:
        parsed = urlsplit(url)
    except ValueError:
        return False
    return (
        name in HOSTS
        and parsed.scheme == "https"
        and parsed.netloc == HOSTS[name]
        and (segment or not parsed.query)
        and not parsed.fragment
        and not re.search(r"[\s\\,#$]", url)
    )


def fetch(url, max_bytes, seconds=7):
    # read1 prevents a stalled trickle from extending the transfer indefinitely.
    start = time.monotonic()
    req = build_opener(ProxyHandler({}), NoRedirect())
    with req.open(url, timeout=min(2.5, seconds)) as r:
        output = bytearray()
        while True:
            data = r.read1(65536)
            if time.monotonic() - start > seconds:
                raise TimeoutError("total transfer budget")
            if not data:
                break
            output.extend(data)
            if len(output) > max_bytes:
                raise ValueError("size")
        if r.headers.get("Content-Length") and len(output) != int(
            r.headers["Content-Length"]
        ):
            raise ValueError("incomplete")
        return bytes(output)


def select(name, url, body):
    if not approved(name, url) or not body.lstrip().startswith("#EXTM3U"):
        raise ValueError("untrusted")
    if "#EXT-X-STREAM-INF:" not in body:
        return url
    choices = []
    for entry in body.split("#EXT-X-STREAM-INF:")[1:]:
        if not entry.strip():
            continue
        attrs, *rest = entry.strip().splitlines()
        m = re.search(r"RESOLUTION=\d+x(\d+)", attrs)
        if not (rest and m and 720 <= int(m[1]) <= 1080) or "AUDIO=" in attrs:
            continue
        try:
            media = urljoin(url, rest[0].strip())
        except ValueError:
            continue
        if approved(name, media) and urlsplit(media).path.endswith(".m3u8"):
            choices.append((int(m[1]), media))
    if not choices:
        raise ValueError("no supported rendition")
    return max(choices)[1]


def piece(name, url, body):
    if any(
        tag in body for tag in ("#EXT-X-KEY", "#EXT-X-MAP", "URI=", "#EXT-X-BYTERANGE")
    ):
        raise ValueError("unsupported")
    _, duration = window(body)
    urls = [
        urljoin(url, line.strip())
        for line in body.splitlines()
        if line.strip() and not line.startswith("#")
    ]
    if len(urls) < 2:
        raise ValueError("short window")
    if not all(approved(name, u, segment=True) for u in urls):
        raise ValueError("origin")
    return urls[-2], duration


def inspect(entry, ffmpeg):
    name, url = entry
    try:
        body = fetch(url, 550000).decode("utf-8-sig")
        route = select(name, url, body)
        if route != url:
            body = fetch(route, 550000).decode("utf-8-sig")
        progress = Progress()
        start = time.monotonic()
        progress.check(body, start)
        link, duration = piece(name, route, body)
        last = None
        summary = []
        for i in range(2):
            if i == 1:
                time.sleep(max(0, start + duration + 1 - time.monotonic()))
                body = fetch(route, 550000).decode("utf-8-sig")
                if not progress.check(body, time.monotonic()):
                    raise ValueError("stale")
                link, duration = piece(name, route, body)
            before = time.monotonic()
            packet = fetch(link, 12 * 1024 * 1024, min(5, duration * 0.85))
            ms = round((time.monotonic() - before) * 1000)
            digest = hashlib.sha256(packet).digest()
            if (
                digest == last
                or len(packet) < 10000
                or packet[0] != 71
                or packet[188] != 71
            ):
                raise ValueError("invalid transport")
            last = digest
            child = subprocess.run(
                [
                    ffmpeg,
                    "-nostdin",
                    "-v",
                    "error",
                    "-protocol_whitelist",
                    "pipe",
                    "-f",
                    "mpegts",
                    "-i",
                    "pipe:0",
                    "-map",
                    "0:v:0",
                    "-an",
                    "-sn",
                    "-dn",
                    "-threads",
                    "2",
                    "-progress",
                    "pipe:1",
                    "-f",
                    "null",
                    "-",
                ],
                input=packet,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=9,
            )
            if child.returncode or not enough_video(child.stdout):
                raise ValueError("decode")
            summary.append(ms)
        return name, route, dict(result="decoded", segment_ms=summary)
    except ValueError as error:
        # Never embed exception text supplied by an upstream in a diagnostic.
        code = str(error)
        return (
            name,
            None,
            dict(
                result=code
                if code
                in {
                    "short window",
                    "origin",
                    "stale",
                    "frozen",
                    "regressed",
                    "decode",
                    "unsupported",
                    "invalid transport",
                    "incomplete",
                    "no supported rendition",
                }
                else "invalid"
            ),
        )
    except Exception as error:
        return (
            name,
            None,
            dict(result=str(getattr(error, "code", type(error).__name__))),
        )


def measured(log, result, routes):
    """Reject unmeasured IPv6 candidates and stale results even when exported by upstream."""
    hits = set(result.splitlines())
    accepted = {}
    for row in log:
        key = row.get("name")
        if (
            key not in routes
            or row.get("url") != routes[key]
            or routes[key] not in hits
        ):
            continue
        if row.get("valid") is not True or row.get("status") != "valid":
            continue
        res = re.fullmatch(r"(\d+)x(\d+)", str(row.get("resolution")))
        speed = row.get("speed_mib_s")
        if (
            not res
            or int(res[2]) < 720
            or not isinstance(speed, (float, int))
            or not math.isfinite(speed)
            or speed <= 0
        ):
            continue
        accepted[key] = dict(
            resolution=res[0], speed_mib_s=round(speed, 2), delay_ms=row.get("delay_ms")
        )
    return accepted


def guovin(src, python, routes, workspace):
    if not routes:
        return {}
    src = src.resolve()
    workspace = workspace.resolve()
    if workspace.is_relative_to(src):
        raise ValueError("separate workspace required")
    with tempfile.TemporaryDirectory(dir=workspace) as tmp:
        g = Path(tmp) / "app"
        shutil.copytree(
            src,
            g,
            ignore=shutil.ignore_patterns(
                "output", ".git", "__pycache__", "*.log", "user_config.ini", "local"
            ),
        )
        config = g / "config"
        cfg = configparser.ConfigParser(interpolation=None)
        cfg.read(config / "config.ini", encoding="utf8")
        cfg["Settings"].update(
            dict(
                open_history="False",
                open_update_time="False",
                open_service="False",
                open_rtmp="False",
                open_realtime_write="False",
                open_subscribe="False",
                open_epg="False",
                open_filter_speed="False",
                open_supply="False",
                open_speed_test="True",
                open_local="True",
                ipv6_support="True",
                speed_test_mode="full",
                performance_mode="powersave",
                speed_test_limit="2",
                speed_test_timeout="8",
                logo_url="",
                source_file="config/demo.txt",
                open_stream_screenshot="False",
            )
        )
        with (config / "config.ini").open("w", encoding="utf8") as fh:
            cfg.write(fh)
        for name in (
            "subscribe.txt",
            "epg.txt",
            "blacklist.txt",
            "whitelist.txt",
            "alias.txt",
        ):
            (config / name).write_text("", encoding="utf8")
        (config / "demo.txt").write_text(
            "News,#genre#\n" + "\n".join(routes) + "\n", encoding="utf8"
        )
        (config / "local.txt").write_text(
            "".join(k + "," + v + "\n" for k, v in routes.items()), encoding="utf8"
        )
        # The CLI otherwise stays in a scheduling loop. The general network path is
        # only eligible once actual per-URL measurements were emitted.
        once = "import asyncio; from main import UpdateSource,Reporter; r=Reporter(); op=UpdateSource(reporter=r); op.ipv6_support=True; asyncio.run(op.main()); r.close()"
        subprocess.run(
            [python, "-B", "-X", "utf8", "-c", once],
            cwd=g,
            check=True,
            timeout=105,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        lines = (g / "output/log/speed_test.jsonl").read_text("utf8").splitlines()
        exported = (g / "output/result.m3u").read_text("utf8")
        return measured(map(json.loads, lines), exported, routes)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--guovin", type=Path, required=True)
    parser.add_argument("--python", type=Path, required=True)
    parser.add_argument("--work", type=Path, required=True)
    parser.add_argument(
        "--regional",
        action="store_true",
        help="Also test the four reviewed Chinese satellite feeds.",
    )
    args = parser.parse_args()
    workspace = args.work.resolve()
    workspace.mkdir(exist_ok=True, parents=True)
    raw = json.loads(fetch(DIRECTORY, 11000000, 20))
    picks = {}
    for row in raw:
        if not isinstance(row, dict) or not isinstance(row.get("channel"), str):
            continue
        name = row.get("channel")
        if (
            name not in HOSTS
            or row.get("labels")
            or row.get("user_agent")
            or row.get("referrer")
        ):
            continue
        url = row.get("url")
        if approved(name, url) and url.endswith(".m3u8"):
            picks.setdefault(name, url)
    report = {}
    if args.regional:
        try:
            picks.update(regional_candidates(fetch(DOMESTIC, 3000000, 12)))
        except (OSError, ValueError) as exc:
            report["regional"] = {"result": type(exc).__name__}
    routes = {}
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("FFmpeg not found")
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        for key, route, result in pool.map(
            lambda p: inspect(p, ffmpeg), sorted(picks.items())
        ):
            report[key] = result
            if route:
                routes[key] = route
    allowed = guovin(args.guovin, args.python.resolve(), routes, workspace)
    for key in routes:
        report[key].update(allowed.get(key, dict(result="unmeasured")))
    print(json.dumps(report))
    (workspace / "summary.json").write_text(
        json.dumps(report, indent=2), encoding="utf8"
    )
    if not allowed:
        raise SystemExit("no eligible candidates")
    dest = workspace / "candidates.m3u"
    stage = workspace / "candidates.m3u.part"
    stage.write_text(
        "#EXTM3U\n"
        + "".join(
            '#EXTINF:-1 tvg-id="{0}" group-title="Lab",{0}\n{1}\n'.format(
                key, routes[key]
            )
            for key in sorted(allowed)
        ),
        encoding="utf8",
    )
    os.replace(stage, dest)


if __name__ == "__main__":
    main()
