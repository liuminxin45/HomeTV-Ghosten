"""Create the TV's small, offline Hongguo index from the community GitHub dataset.
Build-time only. No user data, media requests, playable URLs, or third-party code.
"""
import argparse
import collections
import concurrent.futures
import datetime as dt
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
import time

import requests

ROOT = Path(__file__).resolve().parents[1]
REPO = "wmefanit/hongguo-data"
LIMIT = 160 * 1024 * 1024
# Only public metadata from the project's existing providers. No episode addresses.
CATEGORIES = [(1, 50, "AI漫剧"), (2, 53, "AI漫剧"), (0, 46, "爽文短剧")]
COVER = re.compile(r"https://p[0-9]+-novel(?:-seo)?\.byteimg\.com/novel-pic/[A-Za-z0-9_.:~-]{12,220}$")
EXCLUDE = re.compile(r"预告|解说|擦边|成人|红果解说|番外|推广|剧情速看|片段|混剪|合辑|综艺|[<>/\\\x00-\x1f]")
GROUPS = {"ai", "comic", "short"}


def download(cache):
    release = requests.get(f"https://api.github.com/repos/{REPO}/releases/latest", timeout=16)
    release.raise_for_status()
    doc = release.json()
    asset = next(x for x in doc["assets"] if x["name"] == "catalog.json.gz")
    size, digest = asset["size"], asset["digest"]
    if not 0 < size <= LIMIT or not re.fullmatch("sha256:[a-f0-9]{64}", digest):
        raise ValueError("Invalid release manifest")
    cache.mkdir(exist_ok=True, parents=True)
    target = cache / "catalog.json.gz"
    if target.exists() and target.stat().st_size == size and hashlib.sha256(target.read_bytes()).hexdigest() == digest[7:]:
        return target
    tag = doc["tag_name"]
    if not re.fullmatch(r"full-[0-9-]+", tag):
        raise ValueError("Invalid tag")
    url = f"https://github.com/{REPO}/releases/download/{tag}/catalog.json.gz"
    h = hashlib.sha256()
    end = time.monotonic() + 420
    with tempfile.NamedTemporaryFile(dir=cache, delete=False) as f:
        tmp = Path(f.name)
    try:
        with requests.get(url, stream=True, timeout=(12, 40)) as response, tmp.open("wb") as f:
            response.raise_for_status()
            if not response.url.startswith("https://"):
                raise ValueError("Invalid transport")
            for chunk in response.iter_content(65536):
                if time.monotonic() > end or f.tell() + len(chunk) > size:
                    raise ValueError("Release over budget")
                f.write(chunk)
                h.update(chunk)
        if tmp.stat().st_size != size or h.hexdigest() != digest[7:]:
            raise ValueError("Release verification failed")
        tmp.replace(target)
    finally:
        tmp.unlink(missing_ok=True)
    return target


def clean(text):
    return re.sub(r"\s+", "", text.strip()).translate(str.maketrans("！？：，（）", "!?:,()"))


def candidate(row, site, category, kind):
    if row.get("type_name") != kind or str(row.get("type_id")) != str(category):
        return None
    title = row.get("vod_name", "").strip()
    if not 2 <= len(title) <= 92 or EXCLUDE.search(title):
        return None
    edition = row.get("vod_remarks", "").strip()
    number = re.fullmatch(r"全([1-9][0-9]{0,2})集[（(]合全集[）)]", edition)
    if not number and edition not in ("全集完结", "全集", "全剧完结"):
        return None
    key = str(row.get("vod_id", ""))
    if not re.fullmatch("[1-9][0-9]{0,11}", key):
        return None
    label = "ai" if kind == "AI漫剧" else "comic" if re.search(r"\s+漫剧$", title) else "short"
    title = re.sub(r"\s+(?:AI漫剧|漫剧|短剧)$", "", title)
    return (clean(title), int(number[1]) if number else 0, label, site, int(key))


def public_rows(config, pages):
    def work(args):
        i, category, kind = args
        api = config[i]["api"]
        out = []
        with requests.Session() as session:
            for page in range(1, pages + 1):
                try:
                    r = session.get(api, params={"ac": "list", "t": category, "pg": page},
                                    timeout=(4, 9), allow_redirects=False)
                    if r.status_code != 200 or len(r.content) > 512 * 1024:
                        continue
                    for row in r.json()["list"][:40]:
                        item = candidate(row, i, category, kind)
                        if item:
                            out.append(item)
                except (ValueError, TypeError, KeyError, AttributeError, requests.RequestException):
                    continue
                time.sleep(.18)
        return out
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        return [item for batch in pool.map(work, CATEGORIES) for item in batch]


def project(data, wanted, today):
    # Drop ambiguous same-title rows instead of taking the first title in a list.
    names = {row[0] for row in wanted}
    by_title = collections.defaultdict(dict)
    for r in data:
        if not isinstance(r, dict) or not isinstance(r.get("title"), str):
            continue
        title = r["title"].strip()
        if len(title) > 88 or EXCLUDE.search(title) or clean(title) not in names:
            continue
        try:
            date = dt.date.fromisoformat(r["new_at"])
            total = int(r["eps"])
            key = str(r["id"])
            cover = r["cover"]
            if not (2 <= total <= 500 and 0 <= (today - date).days <= 365 and
                    re.fullmatch(r"[1-9]\d{15,19}", key) and isinstance(cover, str) and COVER.fullmatch(cover)):
                continue
        except (ValueError, KeyError, TypeError):
            continue
        by_title[clean(title)][key] = (key, title, date.isoformat(), total, cover)
    result = {}
    for name, number, label, site, remote in wanted:
        valid = [x for x in by_title[name].values() if not number or number == x[3]]
        if len(valid) != 1 or (not number and len(name) < 4):
            continue
        key, title, date, total, cover = valid[0]
        card = result.setdefault(key, dict(id=key, title=title, new_at=date, eps=total,
                                           cover=cover, kind=label, refs={}))
        if label == "ai":
            card["kind"] = label
        card["refs"].setdefault(str(site), remote)
    return sorted(result.values(), key=lambda item: (item["new_at"], item["id"]), reverse=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--catalog", type=Path, help="Already verified catalog.json.gz")
    ap.add_argument("--pages", type=int, default=16, choices=range(1, 41))
    ap.add_argument("--out", type=Path, default=ROOT / "assets/living/hongguo.json")
    args = ap.parse_args()
    source = args.catalog or download(Path(os.environ["LOCALAPPDATA"]) / "GhostenTV/hongguo")
    if source.stat().st_size > LIMIT:
        raise ValueError("Compressed catalog too large")
    config = json.loads((ROOT / "docs/living/v132/three-sites.json").read_text("utf-8"))["sites"]
    matches = public_rows(config, args.pages)
    with gzip.open(source, "rb") as f:
        payload = f.read(480 * 1024 * 1024 + 1)
        if len(payload) > 480 * 1024 * 1024:
            raise ValueError("Catalog too large")
    data = json.loads(payload)
    del payload
    today = dt.date.today()
    rows = project(data, matches, today)
    counts = collections.Counter(x["kind"] for x in rows)
    print("Community rows", len(data), "matched", len(rows), dict(counts))
    if len(rows) < 24 or not counts["ai"] or not counts["comic"]:
        raise ValueError("Incomplete catalog, retaining previous version")
    raw = json.dumps({"version": 1, "source": REPO, "built": str(today), "entries": rows},
                     ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(raw) > 2 * 1024 * 1024:
        raise ValueError("Oversize catalog")
    dest = args.out
    tmp = dest.with_suffix(".partial")
    tmp.write_bytes(raw)
    tmp.replace(dest)


if __name__ == "__main__":
    main()
