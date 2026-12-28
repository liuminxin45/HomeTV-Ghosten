"""Opt-in PC qualification of the three previously selected public catalogues.
Never run on the TV or from the app. No cookies, key requests, stored media,
playback session, cloud storage writes or audio output. Private result files
contain counters and positions within the fixed public sample only.
"""

import argparse
import concurrent.futures
import hashlib
import http.client
import ipaddress
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import tempfile
import time
import urllib.parse as up
from collections import Counter
from datetime import datetime, timezone, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / "docs/living/v132/three-sites.json"
CHECKSUM = (
    "7ffb211b37c575309b9560014dee0483835dc14a1e1484b62f99ed700724d780"
)
ZONE = timezone(timedelta(hours=8))
TITLES = "执笔 有花在洲 时限三天爱上我 盲心千金 心动的他 卿卿三思 以爱为契 千年情劫 噬心 前男友成了我上司".split()
LAST = [24, 28, 24, 30, 20, 24, 24, 22, 22, 24]
SITES = []


def now():
    return datetime.now(ZONE)


def positions(k):
    n = LAST[k]
    return (1, 2, 3, (n + 1) // 2, n)


def read_sources():
    raw = CONFIG.read_bytes()
    if hashlib.sha256(raw).hexdigest() != CHECKSUM:
        raise ValueError("source list changed")
    return json.loads(raw.decode("utf-8-sig"))["sites"]


class Blocked(Exception):
    pass


def openreq(url, byte=None, limit=4 * 1024 * 1024, T=8):
    for i in range(4):
        u = up.urlsplit(url)
        if (
            u.scheme != "https"
            or u.port not in (443, None)
            or not u.hostname
            or u.username is not None
            or u.password is not None
            or any(ord(s) < 32 for s in url)
            or len(url) > 4096
        ):
            raise Blocked("scheme")
        host = u.hostname
        ids = socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
        if not ids or not all(
            ipaddress.ip_address(v[4][0]).is_global
            and not ipaddress.ip_address(v[4][0]).is_multicast
            for v in ids
        ):
            raise Blocked("ip")
        ctx = ssl.create_default_context()
        addr = sorted(ids, key=lambda x: x[0] != socket.AF_INET)[0][4][0]
        session = http.client.HTTPSConnection(host, timeout=T, context=ctx)
        session.auto_open = False
        try:
            session.sock = ctx.wrap_socket(
                socket.create_connection((addr, 443), timeout=T), server_hostname=host
            )
            headers = {
                "Accept-Encoding": "identity",
                "Accept": "*/*",
                "User-Agent": "GhostenTV-Living/3.9.9 ReadOnlyTest",
                "Connection": "close",
            }
            if byte:
                headers["Range"] = byte
            session.request(
                "GET",
                up.urlunsplit(("", "", u.path or "/", u.query, "")),
                headers=headers,
            )
            r = session.getresponse()
            if r.status in [301, 302, 303, 307, 308] and r.getheader("Location"):
                url = up.urljoin(url, r.getheader("Location"))
                continue
            if r.status not in (200, 206):
                raise Blocked("http" + str(r.status))
            data = r.read(limit + 1)
            if not byte and len(data) > limit:
                raise Blocked("over")
            if (
                byte
                and r.status == 206
                and not r.getheader("Content-Range", "").startswith("bytes 0-")
            ):
                raise Blocked("range")
            return data[:limit], url, r.status, r.getheader("Content-Range", "")
        finally:
            session.close()
    raise Blocked("redirect")


def meta(j, **kwargs):
    api = SITES[j]["api"]
    url = api + ("&" if "?" in api else "?") + up.urlencode(kwargs)
    data, _, status, _ = openreq(url)
    return json.loads(data.decode("utf-8-sig"))


def error(e):
    if isinstance(e, Blocked):
        return str(e)
    return type(e).__name__


def dataset(k):
    # Only exact titles, native HLS and a known episode span. Never follow a web player.
    found = {}
    rows = meta(0, ac="detail", pg=1, wd=TITLES[k])["list"]
    for r in rows:
        if (
            not isinstance(r, dict)
            or re.sub(
                r"[\s·.()（）]|(?:19|20)\d\d|第一季|第1季|完整版",
                "",
                str(r.get("vod_name", "")),
            )
            != TITLES[k]
        ):
            continue
        if re.search(
            "花絮|预告|演唱|解说|音乐|歌曲|擦边|推广", str(r.get("type_name", ""))
        ):
            continue
        row = {}
        for line in (r.get("vod_play_url") or "").split("$$$"):
            for item in line.split("#")[:500]:
                tag, sep, url = item.partition("$")
                m = re.fullmatch(
                    r"(?:第|[Ee][Pp])?0*(\d+)(?:集|话|話)?(?:已?完结|大结局|收官)?",
                    tag.strip(),
                )
                if not (
                    sep
                    and m
                    and url.strip().startswith("https://")
                    and up.urlsplit(url.strip()).path.endswith(".m3u8")
                ):
                    continue
                n = int(m[1])
                if n < 1 or n > 300:
                    continue
                bucket = row.setdefault(n, [])
                if url.strip() not in bucket:
                    bucket.append(url.strip())
        if row and max(row) == LAST[k]:
            if found:
                return {}
            found = row
    return found


def readmeta(url):
    for iteration in range(3):
        data, final, _, _ = openreq(url, limit=1024 * 1024, T=7)
        text = data.decode("utf-8-sig")
        if not text.startswith("#EXTM3U"):
            raise Blocked("unrecognized")
        entries = [
            up.urljoin(final, it.strip())
            for it in text.splitlines()
            if it.strip() and not it.startswith("#")
        ]
        if not entries:
            raise Blocked("empty")
        if "#EXT-X-STREAM-INF:" in text:
            url = entries[0]
            continue
        if any(
            x in text
            for x in ("#EXT-X-MAP:", "#EXT-X-BYTERANGE:", "#EXT-X-SESSION-KEY")
        ):
            raise Blocked("special")
        sealed = any(
            "METHOD=NONE" not in a
            for a in text.splitlines()
            if a.startswith("#EXT-X-KEY:")
        )
        if "#EXT-X-ENDLIST" not in text:
            raise Blocked("not_vod")
        dur = [float(v) for v in re.findall(r"#EXTINF:([\d.]+)", text)]
        if len(entries) != len(dur) or not dur or len(dur) > 4096:
            raise Blocked("structure")
        return entries, dur, sealed
    raise Blocked("nested")


def inspectstream(url):
    st = time.monotonic()
    try:
        segs, dur, enc = readmeta(url)
        ts = round((time.monotonic() - st) * 1000)
        if enc:
            return ["hls_tagged", len(segs), round(sum(dur)), ts]
        if sum(dur) < 45 or sum(dur) > 2400:
            return ["duration", len(segs), round(sum(dur)), ts]
        buff = b""
        dt = 0
        for i in range(min(len(segs), 3)):
            if len(buff) > 2100000:
                break
            part, _, status, b = openreq(
                segs[i], byte="bytes=0-2097151", limit=2097152, T=10
            )
            if len(part) < 1880 or not any(
                part[b] == 71 and part[b + 188] == 71 and part[b + 376] == 71
                for b in range(188)
            ):
                raise Blocked("invalid_ts")
            buff += part
            dt += dur[i]
            if dt >= 2.2 or len(part) >= 2097152:
                break
        leg = round((time.monotonic() - st) * 1000)
        pr = subprocess.run(
            [
                "ffmpeg",
                "-nostdin",
                "-v",
                "error",
                "-nostats",
                "-protocol_whitelist",
                "pipe",
                "-threads",
                "2",
                "-f",
                "mpegts",
                "-i",
                "pipe:0",
                "-map",
                "0:v:0",
                "-an",
                "-sn",
                "-dn",
                "-t",
                "2",
                "-progress",
                "pipe:1",
                "-f",
                "null",
                "-",
            ],
            input=buff,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=10,
            creationflags=subprocess.CREATE_NO_WINDOW,
        )
        frames = max([int(v) for v in re.findall(rb"frame=\s*(\d+)", pr.stdout)] + [0])
        ms = max(
            [int(v) // 1000 for v in re.findall(rb"out_time_us=\s*(\d+)", pr.stdout)]
            + [0]
        )
        status = (
            "ok" if not pr.returncode and frames >= 20 and ms >= 1500 else "no_frames"
        )
        return [
            status,
            len(segs),
            round(sum(dur)),
            ts,
            leg,
            round((time.monotonic() - st) * 1000),
            frames,
            ms,
            round(len(buff) / 1024),
        ]
    except Exception as e:
        return [error(e), round((time.monotonic() - st) * 1000)]


def runfirst(k):
    events = []
    hints = {}
    for attempt in range(2):
        try:
            hints = dataset(k)
            if hints:
                break
        except Exception as ex:
            events.append(["load", k + 1, attempt + 1, error(ex)])
            if error(ex) in ("http403", "http429"):
                break
        if attempt == 0:
            time.sleep(1.4)
    for pos in positions(k):
        tries = hints.get(pos, [])
        if not tries:
            events.append(["miss", k + 1, pos])
            continue
        for step in range(2):
            link = tries[min(step, len(tries) - 1)]
            result = inspectstream(link)
            events.append(
                [
                    "decode",
                    k + 1,
                    pos,
                    step + 1,
                    len(tries),
                    int(step == 1 and len(tries) > 1),
                ]
                + result
            )
            if result[0] in ["ok", "http403", "http429"] or (
                result[0] in ["hls_tagged", "special", "duration"] and len(tries) == 1
            ):
                break
            if step == 0:
                time.sleep(1)
    return events


def native():
    # Domestic public test only. The application rejects system-proxy probes.
    # Do not change the PC proxy, the paired gateway or the YouTube route.
    with tempfile.TemporaryDirectory() as d:
        tmp = Path(d) / "public-counters.ndjson"
        env = {
            k: v
            for k, v in os.environ.items()
            if k.lower() not in ("https_proxy", "http_proxy")
        }
        env["GHOSTEN_310_COUNTERS"] = str(tmp)
        env["FLUTTER_SUPPRESS_ANALYTICS"] = "true"
        proc = subprocess.run(
            [
                shutil.which("flutter"),
                "test",
                "--no-pub",
                "--flavor",
                "living",
                "-r",
                "expanded",
                "--dart-define=LIVE_CATALOG=true",
                "tools/short_drama_310_probe.dart",
            ],
            cwd=ROOT,
            env=env,
            timeout=1000,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        if proc.returncode or not tmp.exists():
            raise RuntimeError("native probe unavailable")
        return [json.loads(s) for s in tmp.read_text(encoding="utf8").splitlines()]


def summarize(points, decodes):
    expected = {(i + 1, p) for i in range(len(TITLES)) for p in positions(i)}
    done = any(r[0] == "done" for r in points)
    prefixes = [r for r in points if r[0] == "segment" and r[6] == "prefix"]
    successes = [
        r
        for r in decodes
        if r[0] == "decode" and r[6] == "ok" and r[12] >= 20 and r[13] >= 1500
    ]

    def got(rows, first):
        return len(
            {(r[1], r[2]) for r in rows if first is None or r[first] == 1} & expected
        )

    def stats(vals):
        a = sorted(vals)
        if not a:
            return None
        return {
            "n": len(a),
            "p50": a[(len(a) - 1) // 2],
            "p95": a[(95 * len(a) - 1) // 100],
            "max": a[-1],
        }

    return dict(
        expected=len(expected),
        prefix_first=got(prefixes, 5),
        prefix_final=got(prefixes, None),
        decode_first=got(successes, 3),
        decode_final=got(successes, None),
        prefix_attempt_ms=stats([r[10] for r in prefixes]),
        video_sample_attempt_ms=stats([r[11] for r in successes]),
        faults=dict(
            Counter(r[6] for r in decodes if r[0] == "decode" and r[6] != "ok")
        ),
        complete=done
        and got(prefixes, None) == len(expected)
        and got(successes, None) == len(expected),
    )


def entry():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", choices=["day", "evening"], required=True)
    options = parser.parse_args()
    initial = now()
    if (
        "evening"
        if 18 <= initial.hour < 24
        else "day"
        if 8 <= initial.hour < 18
        else None
    ) != options.run:
        parser.error("outside the requested observation window")
    if not shutil.which("ffmpeg") or not shutil.which("flutter"):
        parser.error("ffmpeg and flutter required")
    SITES.extend(read_sources())
    directory = Path(os.environ["LOCALAPPDATA"]) / "GhostenTV" / "short-probe-310"
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / (
        initial.strftime("%Y-%m-%d-%H%M%S") + "-" + options.run + ".json"
    )
    points = native()
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        decodes = [r for rows in pool.map(runfirst, range(len(TITLES))) for r in rows]
    final = now()
    result = summarize(points, decodes)
    if initial.date() != final.date() or (initial.hour < 18 <= final.hour):
        result["complete"] = False
    with path.open("x", encoding="utf8") as f:
        json.dump(
            dict(
                start=initial.isoformat(),
                end=final.isoformat(),
                summary=result,
                prefixes=points,
                video=decodes,
            ),
            f,
            ensure_ascii=True,
        )
    print(json.dumps(result))
    return 0 if result["complete"] else 2


if __name__ == "__main__":
    try:
        raise SystemExit(entry())
    except Exception as exc:
        raise SystemExit("probe failed: " + type(exc).__name__) from None
