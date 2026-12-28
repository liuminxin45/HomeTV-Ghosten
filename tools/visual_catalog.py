"""Build the role-specific public artwork supplement; never reads a viewer's media or history."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from collections import Counter
import json
import hashlib
import os
from pathlib import Path
import re
import time
from urllib.request import urlopen
from urllib.parse import urlparse, urlencode
from io import BytesIO

from PIL import Image

BASE = Path(__file__).resolve().parents[1]
ASSETS = BASE / "assets/living"
DEST = BASE / "lib/pages_tv/living/release_visuals.dart"
CACHE = (
    Path(os.environ.get("LOCALAPPDATA", str(Path.home() / ".cache")))
    / "GhostenTV/catalog248"
)
SOURCE = re.compile(
    r"^(?:static\.tvmaze\.com|image\.tmdb\.org|assets\.fanart\.tv|assets\d+\.fanart\.tv|s\d+m\d+\.fenxi\.com|(?:vpic-cover\.)?puui\.qpic\.cn|pic\d+\.iqiyipic\.com|\d+img\.mgtv\.com|[mv]\.ykimg\.com|vthumb\.ykimg\.com|v\.img\.cctvpic\.com|(?:p\d*|p\.ssl|hao\d+)\.qhimg\.com)$"
)
CAST = {
    "Chen Jianbin": "陈建斌",
    "Lan Xi": "斓曦",
    "Tao Xin Ran": "陶昕然",
    "Ying Er": "颖儿",
    "Tan Song Yun": "谭松韵",
    "Sun Li": "孙俪",
    "Ada Choi": "蔡少芬",
    "Jiang Xin": "蒋欣",
}
# Only independently identified titles. TVmaze 12493 is the six-episode recut.
LOCAL = {"后宫甄嬛传": "甄嬛传"}
TMDB = {
    "权力的游戏": ("tv", 1399),
    "龙之家族": ("tv", 94997),
    "阿凡达": ("movie", 19995),
    "阿凡达：水之道": ("movie", 76600),
    "阿凡达：火与烬": ("movie", 83533),
}
FANART = {
    "权力的游戏": ("tv", 121361),
    "阿凡达": ("movies", 19995),
    "阿凡达：水之道": ("movies", 76600),
    "阿凡达：火与烬": ("movies", 83533),
}


def valid(url):
    if not isinstance(url, str) or len(url) > 420:
        return ""
    u = urlparse(url)
    if (
        not SOURCE.fullmatch(u.netloc)
        or u.scheme not in ("http", "https")
        or u.query
        or u.fragment
        or not re.fullmatch(r"/[a-zA-Z0-9_./-]+", u.path)
    ):
        return ""
    return u._replace(scheme="https").geturl()


def get(key, url, offline):
    path = CACHE / (key + ".json")
    if not offline and (
        not path.is_file() or time.time() - path.stat().st_mtime > 7 * 86400
    ):
        try:
            with urlopen(url, timeout=9) as res:
                payload = res.read(4_000_000)
            data = json.loads(payload)
            if data and not (
                isinstance(data, dict)
                and ("error" in data or data.get("success") is False)
            ):
                temp = path.with_suffix(".tmp")
                temp.write_bytes(payload)
                temp.replace(path)
        except (OSError, ValueError):
            pass
    return json.loads(path.read_text("utf8")) if path.is_file() else None


def optional(name, row, offline):
    tmdb = os.getenv("TMDB_API_KEY")
    fan = os.getenv("FANART_API_KEY")
    if tmdb and name in TMDB:
        kind, n = TMDB[name]
        url = f"https://api.themoviedb.org/3/{kind}/{n}/images?" + urlencode(
            dict(api_key=tmdb, include_image_language="zh,null,en")
        )
        images = get("tmdb-" + str(n), url, offline) or {}
        for field, items, size in [
            ("hero", "backdrops", "original"),
            ("poster", "posters", "w500"),
            ("clearLogo", "logos", "w500"),
        ]:
            for r in sorted(
                images.get(items, []), key=lambda x: x.get("iso_639_1") != "zh"
            ):
                if field == "hero" and (r.get("iso_639_1") or r.get("width", 0) < 1500):
                    continue
                path = r.get("file_path", "")
                if field == "clearLogo" and not path.endswith(".png"):
                    continue
                image = valid("https://image.tmdb.org/t/p/" + size + path)
                if image:
                    row[field] = image
                    if field == "clearLogo":
                        row.pop("mask", None)
                    break
    if fan and name in FANART:
        kind, n = FANART[name]
        images = (
            get(
                "fanart-" + str(n),
                f"https://webservice.fanart.tv/v3/{kind}/{n}?"
                + urlencode(dict(api_key=fan)),
                offline,
            )
            or {}
        )
        for slot in ("hdtvlogo", "hdmovielogo", "clearlogo", "movielogo"):
            logos = [
                r
                for r in images.get(slot, [])
                if r.get("lang") in ("zh", "en", "00") and valid(r.get("url"))
            ]
            if logos:
                row["clearLogo"] = valid(
                    min(logos, key=lambda r: r.get("lang") != "zh")["url"]
                )
                row.pop("mask", None)
                break


def credits(row, source, n):
    """Keep textual credits independent of the number of bundled headshots."""
    names = {}
    for entry in source[:160]:
        if not isinstance(entry, dict) or not isinstance(entry.get("person"), dict):
            continue
        person = entry["person"]
        name = person.get("name")
        if not isinstance(name, str) or not 0 < len(name) <= 54 or re.search(r"[:<>/\\|\x00-\x1f]", name):
            continue
        actor = CAST.get(name, name) if n == "3339" else name
        if actor in names and names[actor] != person.get("id"):
            row.pop("character." + actor, None)
            row.pop("actor." + actor, None)
            names[actor] = -1
            continue
        names[actor] = person.get("id")
        character = entry.get("character") or {}
        role = character.get("name") if isinstance(character,dict) else None
        if (isinstance(role,str) and 0 < len(role) <= 96 and role != name
                and not re.search(r"[:<>/\\|\x00-\x1f]", role) and not entry.get("self")
                and not entry.get("voice")):
            row.setdefault("character." + actor, role)
        photo = person.get("image")
        url = valid(photo.get("medium")) if isinstance(photo,dict) else None
        if url:
            row["actor." + actor] = url
    if names:
        row["actors"] = " / ".join(names)


def collect(source, offline):
    key = source["id"]
    title = source["title"]
    name = LOCAL.get(title, title)
    row = {"id": key, "year": source["year"], "kind": "series"}
    if key.startswith("tvmaze-") or name == "甄嬛传":
        n = "3339" if name == "甄嬛传" else key.split("-")[-1]

        def api(kind):
            return get(
                n + ("_" + kind if kind else ""),
                f"https://api.tvmaze.com/shows/{n}" + ("/" + kind if kind else ""),
                offline,
            )

        if name != "甄嬛传":
            eps = api("episodes") or []
            for e in eps:
                if (
                    not e.get("number")
                    or not e.get("season")
                    or e.get("type") != "regular"
                ):
                    continue
                art = valid((e.get("image") or {}).get("medium"))
                if art:
                    row[f"still.{e['season']}.{e['number']}"] = art
            wide = valid(source.get("cdn_h_cover"))
            if wide:
                row["landscape"] = wide
                # Only backgrounds from the TVmaze artwork collection, never a vertical fallback.
                row["hero"] = wide
            images = api("images") or []
            for im in images:
                orig = im["resolutions"]["original"]
                if (
                    im["type"] == "background"
                    and orig["width"] >= 1500
                    and 1.68 <= orig["width"] / orig["height"] <= 1.86
                ):
                    row["hero"] = valid(orig["url"])
                    break
            # These original "backgrounds" include large titles or sponsor
            # blocks. Only a separate reviewed master can serve as hero.
            if (row.get("hero") or "").endswith(("/653/1633298.jpg", "/658/1645794.jpg")):
                row.pop("hero", None)
            masks = {"82": 535427, "44778": 975190}
            for im in images:
                if im["type"] == "typography" and im["id"] == masks.get(n):
                    row.update(
                        clearLogo=valid(im["resolutions"]["original"]["url"]),
                        mask="whitePaper",
                    )
            show = api("") or {}
            # Short Chinese synopses of the named public premieres. Do not
            # attach English copy automatically to the Chinese home screen.
            zh_synopses = {
                "82": "北境传来异动，维斯特洛的各大家族为铁王座展开角逐。",
                "44778": "征服七国近两百年后，坦格利安家族因王位继承走向分裂。",
                "91604": "小镇用严苛的规则培养优秀学生，平静的校园里却藏着秘密。",
            }
            if n in zh_synopses:
                row["description"] = zh_synopses[n]
            score = (show.get("rating") or {}).get("average")
            if score and 0 < float(score) <= 10:
                row.update(rating=str(score), ratingSource="TVmaze")
        if name == "甄嬛传":
            show = api("") or {}
        if str(show.get("id")) == n and (name == "甄嬛传" or
                (str(show.get("premiered"))[:4] == row["year"] and show.get("name") == source.get("original"))):
            credits(row, api("cast") or [], n)
    if not key.startswith("tvmaze-"):
        data = (
            get(
                "360" + title,
                "https://api.web.360kan.com/v1/detail?"
                + urlencode(dict(cat=2, id=key)),
                offline,
            )
            or {}
        ).get("data") or {}
        if (
            data.get("title") != title
            or str(data.get("pubdate", ""))[:4] != row["year"]
        ):
            return name, {}
        if valid(source.get("cover")):
            row["poster"] = valid(source["cover"])
        description = re.sub(
            r"<[^>]*>|\s+", " ", str(data.get("description") or "")
        ).strip()
        if description and not re.search(
            "https?://|www[.]|二维码|加群|提取码|公众号|添加微信", description
        ):
            row["description"] = description[:4096]
        if data.get("director") and isinstance(data["director"], list):
            row["director"] = " / ".join(data["director"][:4])
        actors = data.get("actor")
        if isinstance(actors, list):
            row["actors"] = " / ".join(
                a for a in actors[:160] if isinstance(a, str) and 0 < len(a) <= 54
                and not re.search(r"[:<>/\\|\x00-\x1f]", a)
            )
        for parts in (data.get("allepidetail") or {}).values():
            for ep in parts:
                number = str(ep.get("playlink_num", ""))
                url = valid(ep.get("v_cover"))
                if (
                    not url
                    or not number.isdecimal()
                    or not 0 < int(number) <= int(source.get("total") or 9999)
                ):
                    continue
                row.setdefault("still.1." + str(int(number)), url)
    optional(name, row, offline)
    return name, row


def cache_one(url, offline):
    if not valid(url):
        return None
    key = hashlib.sha256(url.encode()).hexdigest()[:18]
    file = CACHE / ("picture-" + key)
    try:
        if file.exists():
            raw = file.read_bytes()
        elif not offline:
            with urlopen(url, timeout=6) as r:
                if not valid(r.geturl()):
                    return None
                raw = r.read(4_000_001)
        else:
            return None
        if not 1200 < len(raw) <= 4_000_000:
            return None
        with Image.open(BytesIO(raw)) as im:
            suffix = {"JPEG": "jpg", "PNG": "png", "WEBP": "webp"}.get(im.format)
            w, h = im.size
            if not suffix or min(w, h) < 80 or w * h > 16000000:
                return None
            im.verify()
        if not file.exists():
            file.write_bytes(raw)
        return key, raw, w, h, suffix
    except (OSError, ValueError, SyntaxError):
        return None


def main(offline=False):
    CACHE.mkdir(exist_ok=True, parents=True)
    rows = json.loads((ASSETS / "public_series.json").read_text("utf8"))["series"]
    with ThreadPoolExecutor(3) as pool:
        result = dict(pool.map(lambda s: collect(s, offline), rows))
    for name, year in [
        ("阿凡达", "2009"),
        ("阿凡达：水之道", "2022"),
        ("阿凡达：火与烬", "2025"),
    ]:
        row = {"kind": "film", "year": year, "id": str(TMDB[name][1])}
        optional(name, row, offline)
        if len(row) > 3:
            result[name] = row
    files = []
    for name, row in result.items():
        for k, u in row.items():
            if (
                k in ("poster", "clearLogo")
                or k.startswith("actor.")
                or k
                in (
                    "still.1.1",
                    "still.1.2",
                    "still.1.3",
                    "still.1.4",
                    "still.1.5",
                    "still.1.6",
                )
            ):
                if valid(u):
                    files.append(u)
    urls = list(dict.fromkeys(files))
    existing = set()
    with ThreadPoolExecutor(6) as pool:
        cache = dict(zip(urls, pool.map(lambda s: cache_one(s, offline), urls)))
    for name, row in result.items():
        for k, u in list(row.items()):
            if u not in cache or cache[u] is None:
                continue
            key, raw, w, h, ext = cache[u]
            if k.startswith("still.") and w / h < 1.23 or k == "poster" and w > h:
                row.pop(k)
                continue
            if len(raw) > 1850000:
                continue
            path = ASSETS / ("role-" + key + "." + ext)
            if not path.exists():
                path.write_bytes(raw)
            existing.add(path)
            row[k] = "assets/living/" + path.name
            if k.startswith("still.") and w >= 400 and 1.58 < w / h < 1.92:
                row.setdefault("landscape", row[k])
    table = {k: v for k, v in result.items() if len(v) > 3}
    # The public subscription has generic artwork. The original
    # release poster only applies to the signed 1948 IMDb snapshot.
    for movie in json.loads((ASSETS / "public_movies.json").read_bytes())["movies"]:
        if (
            (movie["id"], movie["title"], movie["year"], movie["source"])
            != ("tt0189219", "小城之春", "1948", "IMDb")
            or not (ASSETS / "movie-tt0189219.jpg").is_file()
        ):
            continue
        table["小城之春"] = {
            "id": "tt0189219",
            "year": "1948",
            "kind": "film",
            "poster": movie["cover"],
        }
    draft = DEST.with_suffix(".tmp")

    # Dart and Python share single-quoted UTF-8 string literals. Protect interpolation.
    def literal(s):
        return repr(s).replace("$", r"\$")

    lines = [
        "// Generated by tools/visual_catalog.py. Fixed public releases only.",
        "// dart format off",
        "const releaseVisuals = <String, Map<String, String>>{",
    ]
    for title, values in table.items():
        lines.append("  " + literal(title) + ": {")
        for field, value in values.items():
            lines.append("    " + literal(field) + ": " + literal(value) + ",")
        lines.append("  },")
    draft.write_text("\n".join(lines + ["};", ""]), encoding="utf8")
    draft.replace(DEST)
    print(
        len(table),
        "titles",
        len(existing),
        "images",
        sum(p.stat().st_size for p in existing) // 1024,
        "KiB",
        Counter(k.split(".")[0] for row in table.values() for k in row),
    )
    print("cache failures", sum(v is None for v in cache.values()))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--offline", action="store_true")
    main(ap.parse_args().offline)
