"""Incremental, display-only public artwork feed for the paired living-room agent.

Reads public reference IDs and public lists, never a member's library. Run as
a single scheduled writer. The index is committed only after all referenced
objects have been published. Older objects remain usable during a sync.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import re
import tempfile
import time
from urllib.parse import urlencode
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, build_opener

from PIL import Image

if __package__:
    from . import visual_catalog as vc
else:
    import visual_catalog as vc

TEXT = {
    "description",
    "director",
    "actors",
    "rating",
    "ratingSource",
    "episodeUpdated",
    "episodeTotal",
}
ROLE = re.compile(
    r"poster|landscape|hero|clearLogo|actor\.[^:/\\<>\x00-\x1f]{1,54}|still\.[1-9]\d{0,2}\.[1-9]\d{0,3}"
)
PUBLIC = re.compile(r"catalog\.(?:360\.[12]|tvmaze\.2|imdb\.1)\.[A-Za-z0-9_-]{3,64}")
FILENAME = re.compile(r"[a-f0-9]{64}\.(?:json|jpg|png|webp)")
MAX_BYTES = 4_000_000
REVIEWED = Path(__file__).with_name("visual_reviewed.json")
METAHUB = re.compile(
    r"https://images\.metahub\.space/(?:background|logo)/medium/tt[0-9]{7,10}/img"
)


def image_url(value):
    if isinstance(value, str) and METAHUB.fullmatch(value):
        return value
    if (
        isinstance(value, str)
        and len(value) < 420
        and re.fullmatch(
            r"https://m[.]media-amazon[.]com/images/M/MV5[A-Za-z0-9_-]+@{1,2}[.]_V1_[.]jpg",
            value,
        )
    ):
        return value
    return vc.valid(value)


class _ImagesOnly(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if image_url(newurl) != newurl:
            return None
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def encoded(data):
    return json.dumps(
        data, sort_keys=True, ensure_ascii=False, separators=(",", ":")
    ).encode()


def atomic(path, raw):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temp = Path(f.name)
        f.write(raw)
    try:
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)


def publish(dest, raw, ext):
    name = digest(raw) + "." + ext
    path = dest / name
    if (
        not path.is_file()
        or path.stat().st_size != len(raw)
        or digest(path.read_bytes()) != name[:64]
    ):
        atomic(path, raw)
    return name


def valid_text(v):
    return (
        isinstance(v, str)
        and 0 < len(v) <= 600
        and not re.search(
            r"://|www\.|二维码|加群|提取码|公众号|添加微信|[<>\x00-\x1f]", v, re.I
        )
    )


def normalize(raw, role, masked=False, *, reviewed=False):
    """Decode and re-encode. Strip embedded metadata, never crop or upscale."""
    with Image.open(BytesIO(raw)) as im:
        w, h = im.size
        if (
            im.format not in {"JPEG", "PNG", "WEBP"}
            or min(w, h) < 80
            or w * h > 16_000_000
        ):
            return None
        ratio = w / h
        if role == "poster" and (ratio > 0.94 or w < 160):
            return None
        if role == "hero" and (
            w < (1280 if reviewed else 1500) or h < 720 or not 1.68 <= ratio <= 1.86
        ):
            return None
        if role == "landscape" and (w < 384 or not 1.55 <= ratio <= 1.98):
            return None
        if role == "still" and (w < 180 or not 1.23 <= ratio <= 2.5):
            return None
        if role == "actor" and ratio > 1.15:
            return None
        alpha = role == "clearLogo" and not masked
        if alpha and "A" not in im.getbands() and "transparency" not in im.info:
            return None
        img = im.convert("RGBA" if alpha else "RGB")
        if alpha:
            minimum, maximum = img.getchannel("A").getextrema()
            if minimum > 10 or maximum < 128:
                return None
        width = {
            "hero": 1920,
            "landscape": 768,
            "poster": 640,
            "clearLogo": 864,
            "actor": 240,
            "still": 512,
        }[role]
        img.thumbnail((width, 1080), Image.Resampling.LANCZOS)
        buf = BytesIO()
        img.info.clear()
        img.save(buf, "PNG" if alpha else "JPEG", quality=89)
        return buf.getvalue(), "png" if alpha else "jpg"


def read_image(url, offline):
    key = digest(url.encode())[:18]
    path = vc.CACHE / ("picture-" + key)
    negative = vc.CACHE / ("unavailable-" + key)
    if negative.is_file() and time.time() - negative.stat().st_mtime < 86400:
        return None, negative.read_bytes() == b"dead"
    if path.is_file():
        if image_url(url) and 1200 < path.stat().st_size <= MAX_BYTES:
            raw = path.read_bytes()
            try:
                with Image.open(BytesIO(raw)) as img:
                    img.verify()
                return raw, False
            except (SyntaxError, OSError, ValueError, Image.DecompressionBombError):
                pass
    if offline:
        return None, False
    try:
        with build_opener(_ImagesOnly()).open(url, timeout=5) as response:
            if not image_url(response.geturl()):
                raise ValueError()
            raw = response.read(MAX_BYTES + 1)
        if not 1200 < len(raw) <= MAX_BYTES:
            raise ValueError()
        with Image.open(BytesIO(raw)) as img:
            if (
                img.format not in ("JPEG", "PNG", "WEBP")
                or img.width * img.height > 16_000_000
            ):
                raise ValueError()
            img.load()
        atomic(path, raw)
        negative.unlink(missing_ok=True)
        return raw, False
    except (OSError, ValueError, SyntaxError, Image.DecompressionBombError) as e:
        dead = isinstance(e, HTTPError) and e.code in (404, 410)
        atomic(negative, b"dead" if dead else b"retry")
        return None, dead


def counters(row, data):
    total = str(data.get("total"))
    updated = str(data.get("upinfo"))
    if not re.fullmatch(r"[1-9]\d{0,3}", total):
        return
    if re.fullmatch(r"[1-9]\d{0,3}", updated):
        if int(updated) > int(total):
            raise ValueError("conflicting episode count")
        row["episodeUpdated"] = updated
    row["episodeTotal"] = total


def episode_pages(data, offline):
    """Fetch only validated season-one segments of a fixed public series."""
    key = data.get("ent_id", "")
    if not isinstance(key, str) or not re.fullmatch(r"[A-Za-z0-9_-]{3,64}", key):
        return
    total = str(data.get("total", ""))
    latest = str(data.get("upinfo") or total)
    if not total.isdecimal() or not latest.isdecimal() or not 1 <= int(total) <= 800:
        return
    end = min(int(total), int(latest))
    for site, items in (data.get("allepidetail") or {}).items():
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,30}", site) or not isinstance(items, list):
            continue
        numbers = {int(n) for e in items if isinstance(e, dict)
                   if (n := str(e.get("playlink_num", ""))).isdecimal()}
        # Don't expand incomplete lists of unreleased episodes.
        if len(numbers) < 30:
            continue
        missing = sorted(set(range(1, end + 1)) - numbers)
        if not missing:
            continue
        for first in range(missing[0], missing[-1] + 1, 50):
            last = min(first + 49, missing[-1])
            url = "https://api.web.360kan.com/v1/detail?" + urlencode(
                dict(cat=2, id=key, start=first, end=last, site=site))
            try:
                page = vc.get(f"page-{key}-{site}-{first}-{last}", url, offline) or {}
                block = page.get("data") or {}
                if (page.get("errno", 0) != 0 or block.get("ent_id") != key
                        or block.get("title") != data.get("title")
                        or str(block.get("pubdate"))[:4] != str(data.get("pubdate"))[:4]
                        or str(block.get("total")) != total):
                    continue
                rows = (block.get("allepidetail") or {}).get(site) or []
                found = {}
                for ep in rows:
                    num = str(ep.get("playlink_num", ""))
                    ref = image_url(ep.get("v_cover"))
                    if ref and num.isdecimal() and first <= int(num) <= last and int(num) not in numbers:
                        found.setdefault(int(num), set()).add(ref)
                for number, urls in found.items():
                    if len(urls) == 1:
                        yield f"still.1.{number}", next(iter(urls))
            except (OSError, TypeError, ValueError, AttributeError):
                continue


# Public TMDB IDs verified against title, year and media type. Only these
# manually inspected, text-free background bytes qualify as a hero. Artwork
# from search pages is never downloaded at runtime. No user terms leave here.
_BACKDROPS = {
    ("catalog.360.1.hKfiaRH8QnXAUR", "阿凡达：火与烬", "2025"): (
        "movie/83533",
        "https://image.tmdb.org/t/p/w1920/u8DU5fkLoM5tTRukzPC31oGPxaQ.jpg",
        "d8bee502d78b75dde8e6f0e40d33b3431bd0289509ca3dfa5c25c7b0a5dc384c",
    ),
    ("catalog.360.2.PLNvcX7oRzDuNn", "心诉", "2026"): (
        "tv/279405",
        "https://image.tmdb.org/t/p/original/oZhY9CSogvkBTeSixwOALOxYTSL.jpg",
        "4bf4388b1de044a18a192e8a714c32e03b30bfbcc92bd24492694996951af6dc",
    ),
    ("catalog.360.2.PLhxc07oRzDsNn", "隐瞒之事", "2026"): (
        "tv/254364",
        "https://image.tmdb.org/t/p/original/h6DWV2OsrX6Bzg7ngZKg3CsWs68.jpg",
        "7c9b722e02b475d048c367112fd5baf47a1073487499eeb0960d0c83f3987edb",
    ),
    ("catalog.tvmaze.2.tvmaze-95117", "风生水起", "2026"): (
        "tv/339341",
        "https://image.tmdb.org/t/p/original/eW18v5kDVz07OJDPxchkxJJbux.jpg",
        "a39af508bb4478d192ec530054895f2c2a40a01c02e60f8f52b54fd5eec3f18c",
    ),
    ("catalog.360.2.QbFran7nTGXlMH", "嫁金钗", "2026"): (
        "tv/300146",
        "https://image.tmdb.org/t/p/w1920/q6VPQREsEGFccpWVF7wFvy9oc25.jpg",
        "f30cc607a6e9ad640335d70e73795d0cec2b7d18e461ec1f4dd73f0242248c29",
    ),
}
_MASTER_HASHES = {url: sha for _, url, sha in _BACKDROPS.values()}

# https://www.themoviedb.org/tv/{id}/season/1?language=zh-CN
# Only episodes with their own published production still are listed. Use
# explicit episode numbers, never listing order or a cover for several rows.
_EPISODE_STILLS = {
    ("catalog.tvmaze.2.tvmaze-84341", "新聊斋", "2026"): (284200, {
        1: "oZ2s6fklB6RbHQBPwSSMKVbZlGQ.jpg",
        2: "3OBuef99Ubp2h28rH13tfjUO59A.jpg",
        3: "5pBRcSIFauxdbWjv9tYytwBRarf.jpg",
        4: "pQustnJC2mOeoTJa0KoRD3SMdpO.jpg",
        5: "neCrvFWeb23LWY3FbaKMDV48751.jpg",
        6: "qsG7ncPcFrmmxVnsSSLzaleO7Ro.jpg",
        7: "qG1hC2hkD5VmpBXl8J7O5JWBuA5.jpg",
        8: "8jgeEtFQhZWYM586OpAyYUUXbwS.jpg",
        9: "4ExclVMRSfdDxtbY809DsBZOW9i.jpg",
        10: "34Qeo11E3tEqcE06zsdA4ua5Zvh.jpg",
        11: "kFojrQ7pWwNrfN8yc3mxjrGSUuz.jpg",
        12: "7zZEqjV7LeqvQzUxT4HhMnjshn2.jpg",
        13: "8xlbnv3EGnBWmH59KiJaf15GO8Z.jpg",
        14: "iuqiPPJ4WFuaXmXimYSBeAHLmM6.jpg",
        15: "erIL1QEfpmR9iLpnqWIaQ7JXvwn.jpg",
        16: "69OvwmMJjAhyCfEuXoZubWW549W.jpg",
        17: "4xgLMQLyA2mThnQDzcnzAcqLCfQ.jpg",
        18: "1LXLFvTDR01a4oM8jVVSv9qg4lv.jpg",
        19: "8WuuIh6jpFWd39Ur1L8f607sP62.jpg",
    }),
    ("catalog.tvmaze.2.tvmaze-95117", "风生水起", "2026"): (339341, {
        1: "5EVShNRzxbbdpDBxkco4vYBC0PT.jpg",
        2: "85LivgmDpd9A78iL2C4waBquZdl.jpg",
        3: "5I76Ozl9TpKRo1RypffcwON5gSE.jpg",
        4: "6tJNKALBOX10P5Ad7fDHYIdBOSF.jpg",
        5: "jgVsdr655L2zOtxPqVJkWhSF0cw.jpg",
        6: "zv6LI1puXD1inmvEBcGH8UpCxd9.jpg",
        7: "33uZHS6Rw1tOwCgwLsn3jvAvJsq.jpg",
        8: "21QOefKf5u0GbD2ofWOFQA2r5LK.jpg",
        9: "rrvB2f0hvtqv1pLj8cg1ZME5LL0.jpg",
        10: "pVFnjdqYGybW4ZohmX533KD1cSq.jpg",
        11: "1eZ3p2cHiITWJYPwcn1eoACgnu0.jpg",
        12: "pYHG4NtRaHQF0Sw63Dxayk3aXxs.jpg",
        13: "uaf4AjQqa2Sq37wMABLq08xHiut.jpg",
        14: "uLoE1qRMPwkDLvgcORztIjAfjUr.jpg",
        15: "lOLNrPfhdk08fBQ4vOpaiTJ7ULU.jpg",
        16: "rpmKzdk4AeA7mlXsoqX2YLuUkGf.jpg",
        17: "h2aJY3M4xx7VerNaE1Pj7Dx5iZZ.jpg",
        18: "6SAwpFG4Vgo646ZRsZAqLw15JR.jpg",
        19: "mHMQoZbyoNhqwonMmgqSflXLzHP.jpg",
        20: "b5xkj5BuZCSunO7R4r0kKxn7Qnh.jpg",
        21: "2QKfPttS42crmiJmzCp7SYl8MaM.jpg",
        22: "AenciBSeWqKuvYLmFX8SaH5klkA.jpg",
        23: "wNXd53CGw86idpAD0P8YkEIQzju.jpg",
        24: "yz5qGyKXzQZylHmZoCR0ijfZJjD.jpg",
    }),
}


def supplemental_art(uid, title, year, images):
    identity = uid, title, year
    if identity in _BACKDROPS:
        _, url, _ = _BACKDROPS[identity]
        images.setdefault("hero", []).append(url)
    if identity in _EPISODE_STILLS:
        _, episodes = _EPISODE_STILLS[identity]
        for number, filename in episodes.items():
            url = "https://image.tmdb.org/t/p/w500/" + filename
            images.setdefault(f"still.1.{number}", []).append(url)


def alternate_stills(data, offline):
    """The original CNTV thumbnails of this release are no longer served."""
    key = "PbZpb3OoRG8nM3"
    def matches(d):
        return (isinstance(d, dict) and d.get("ent_id") == key
                and d.get("title") == "金粉世家"
                and str(d.get("pubdate"))[:4] == "2003"
                and str(d.get("total")) == "40")

    if not matches(data):
        return
    url = "https://api.web.360kan.com/v1/detail?" + urlencode(
        dict(cat=2, id=key, start=1, end=40, site="qq"))
    try:
        page = vc.get(f"page-{key}-qq-1-40", url, offline) or {}
        block = page.get("data")
        if page.get("errno", 0) != 0 or not matches(block):
            return
        found = {}
        for ep in (block.get("allepidetail") or {}).get("qq", []):
            num = str(ep.get("playlink_num", ""))
            vid = ep.get("api_video_id", "")
            if not num.isdecimal() or not 1 <= int(num) <= 40:
                continue
            if not isinstance(vid, str) or not re.fullmatch("[a-zA-Z0-9]{11}", vid):
                continue
            cover = f"https://puui.qpic.cn/vpic_cover/{vid}/{vid}_hz.jpg"
            episode = f"https://v.qq.com/x/cover/4fliytyekbsojpb/{vid}.html"
            if (ep.get("api_id") == "53588" and image_url(ep.get("v_cover")) == cover
                    and str(ep.get("url")).split("?")[0] == episode):
                found.setdefault(int(num), set()).add(cover)
        for number, choices in found.items():
            if len(choices) == 1 and sum(choices == row for row in found.values()) == 1:
                yield f"still.1.{number}", next(iter(choices))
    except (OSError, ValueError, TypeError, AttributeError):
        return


def fixed(source, offline):
    key, title, year = source["id"], source["title"], source["year"]
    maze = key.startswith("tvmaze-")
    origin = "tvmaze" if maze else "360"
    uid = f"catalog.{origin}.2.{key}"
    name, row = vc.collect(source, offline)
    if not row:
        return None
    alt = {}
    if maze:
        data = vc.get(key[7:], "", True) or {}
        if (
            str(data.get("id")) != key[7:]
            or data.get("name") != source["original"]
            or str(data.get("premiered"))[:4] != year
        ):
            return None
        alt["poster"] = [(data.get("image") or {}).get("original"), source.get("cover")]
    else:
        data = (vc.get("360" + title, "", True) or {}).get("data") or {}
        if (
            data.get("ent_id") != key
            or data.get("title") != title
            or str(data.get("pubdate"))[:4] != year
        ):
            return None
        counters(row, data)
        if source.get("total") and row.get("episodeTotal") not in (
            None,
            str(source["total"]),
        ):
            return None
        alt["poster"] = [
            data.get("cdnvcover"),
            data.get("cdncover"),
            source.get("cover"),
        ]
        alt["landscape"] = [source.get("cdn_h_cover"), data.get("cdn_h_cover")]
        for site in (data.get("playlinksdetail") or {}).values():
            if isinstance(site, dict):
                alt["landscape"].append(site.get("cdn_h_cover"))
        for parts in (data.get("allepidetail") or {}).values():
            for ep in parts:
                n = str(ep.get("playlink_num", ""))
                if n.isdecimal() and 0 < int(n) <= int(row.get("episodeTotal", "9999")):
                    alt.setdefault("still.1." + str(int(n)), []).append(
                        ep.get("v_cover")
                    )
        for role, url in alternate_stills(data, offline):
            alt.setdefault(role, []).append(url)
        for role, url in episode_pages(data, offline):
            alt.setdefault(role, []).append(url)
    # Reviewed 16:9 frames may fill an absent small horizontal card. They
    # must pass a separate size/aspect check and never become a hero.
    for n in range(1, 7):
        k = f"still.1.{n}"
        alt.setdefault("landscape", []).extend([row.get(k), *alt.get(k, [])])
    return draft(uid, name, year, row, alt)


def draft(uid, name, year, row, alt):
    # Remain compatible with installed receivers. Never ship a partial name.
    row = dict(row)
    description = row.get("description")
    if isinstance(description, str) and len(description.encode("utf-16-le")) > 1200:
        row["description"] = description.encode("utf-16-le")[:1200].decode("utf-16-le", "ignore").rstrip()
    for field in ("actors", "director"):
        raw = row.get(field)
        if isinstance(raw, str) and len(raw.encode("utf-16-le")) > 1200:
            people = []
            for person in raw.split(" / "):
                if not valid_text(person) or len(person) > 54:
                    continue
                if len(" / ".join(people + [person]).encode("utf-16-le")) > 1200:
                    break
                people.append(person)
            row[field] = " / ".join(people)

    if (
        not PUBLIC.fullmatch(uid)
        or not valid_text(name)
        or not re.fullmatch(r"(19|20)\d{2}", year)
    ):
        return None
    result = {
        "id": uid,
        "title": name,
        "year": year,
        "fields": {k: v for k, v in row.items() if k in TEXT and valid_text(v)},
    }
    images = {}
    for k in sorted(set(row) | set(alt)):
        if not ROLE.fullmatch(k):
            continue
        urls = dict.fromkeys(image_url(v) for v in [row.get(k), *alt.get(k, [])])
        images[k] = [u for u in urls if u and ".." not in u.split("/")]
    supplemental_art(uid, name, year, images)
    return result, images, row.get("mask") == "whitePaper"


def film(source, offline):
    ident = source["id"]
    if source.get("source") != "IMDb" or not re.fullmatch(r"tt[0-9]{7,10}", ident):
        return None
    title, year = source["title"], source["year"]
    raw = (
        vc.get(
            "feed-imdb-" + ident,
            f"https://v3.sg.media-imdb.com/suggestion/t/{ident}.json",
            offline,
        )
        or {}
    )
    hits = [r for r in raw.get("d", []) if r.get("id") == ident]
    if len(hits) != 1:
        return None
    r = hits[0]
    if (r.get("l"), str(r.get("y")), r.get("qid")) != (
        source["original"],
        year,
        "movie",
    ):
        return None
    row = {"poster": (r.get("i") or {}).get("imageUrl"), "actors": r.get("s")}
    return draft(
        "catalog.imdb.1." + ident, title, year, row, {"poster": [source.get("cover")]}
    )


def features(offline):
    # The 2009 premiere of Avatar and the verified 2010 distribution ID are
    # kept distinct. The client still insists on the exact local year.
    for ident, name, year in [
        ("gaLiYkT5Qnb3Sx", "阿凡达", "2010"),
        ("gqLiYRH7R0j7SB", "阿凡达：水之道", "2022"),
        ("hKfiaRH8QnXAUR", "阿凡达：火与烬", "2025"),
    ]:
        result = (
            vc.get(
                "feed-film-" + ident,
                "https://api.web.360kan.com/v1/detail?"
                + urlencode(dict(cat=1, id=ident)),
                offline,
            )
            or {}
        )
        data = result.get("data") or {}
        if (data.get("ent_id"), data.get("title"), str(data.get("pubdate"))[:4]) != (
            ident,
            name,
            year,
        ):
            continue
        row = {
            "poster": data.get("cdncover"),
            "description": data.get("description"),
            "landscape": data.get("cdn_h_cover"),
        }
        for key, src in [("actors", "actor"), ("director", "director")]:
            if isinstance(data.get(src), list):
                row[key] = " / ".join(
                    a for a in data[src][:160] if valid_text(a) and len(a) <= 54
                )
        vc.optional(name, row, offline)
        yield draft(
            "catalog.360.1." + ident,
            name,
            year,
            row,
            {"poster": [data.get("cdncover")]},
        )


def discover(offline):
    """Two fixed rolling public pages also cover new releases between APK builds."""
    for cat in (1, 2):
        data = (
            vc.get(
                f"feed-rank-{cat}",
                "https://api.web.360kan.com/v1/filter/list?"
                + urlencode(dict(catid=cat, rank="rankhot", size=50, pageno=1)),
                offline,
            )
            or {}
        )
        for r in ((data.get("data") or {}).get("movies") or [])[:50]:
            if not isinstance(r, dict):
                continue
            row = {
                "description": r.get("description"),
                "poster": r.get("cdnvcover"),
                "landscape": r.get("cdn_h_cover"),
            }
            if cat == 2:
                try:
                    counters(row, r)
                except ValueError:
                    continue
            yield draft(
                f"catalog.360.{cat}.{r.get('id', '')}",
                r.get("title"),
                str(r.get("year") or r.get("pubdate"))[:4],
                row,
                {"poster": [r.get("cdncover")]},
            )


def candidates(offline):
    rows = json.loads((vc.ASSETS / "public_series.json").read_text("utf8"))["series"]

    movies = json.loads((vc.ASSETS / "public_movies.json").read_text("utf8"))["movies"]

    def collect(r):
        try:
            return film(r, offline) if r.get("source") == "IMDb" else fixed(r, offline)
        except (OSError, TypeError, ValueError, KeyError, AttributeError):
            return None

    with ThreadPoolExecutor(3) as pool:
        yield from pool.map(collect, rows + movies)
    yield from features(offline)
    yield from discover(offline)


def attach_reviewed(drafts, reviews):
    """Join by exact public identity. Never send a member's data to the CDN.

    The image endpoint can change its bytes over time. Only the exact master
    audited for composition, language, resolution and lettering is eligible.
    """
    pins = {}
    for uid, review in reviews.items():
        if uid not in drafts:
            continue
        record, images, _ = drafts[uid]
        imdb = review["imdb"]
        if (
            record["title"] != review["title"]
            or record["year"] != review["year"]
            or not re.fullmatch("tt[0-9]{7,10}", imdb)
            or uid.startswith("catalog.imdb.") and uid.split(".")[-1] != imdb
        ):
            continue
        for kind in ("background", "logo"):
            art = review.get(kind)
            if not art or not re.fullmatch("[a-f0-9]{64}", art["sha256"]):
                continue
            url = f"https://images.metahub.space/{kind}/medium/{imdb}/img"
            if kind == "logo":
                if art["language"] != "zh":
                    continue
                roles = ("clearLogo",)
            else:
                roles = ("landscape", "hero") if art.get("hero") else ("landscape",)
            pins[url] = art
            for role in roles:
                images.setdefault(role, []).insert(0, url)
    return pins


def prior(dest, file):
    if not file or not FILENAME.fullmatch(file):
        return {}
    try:
        raw = (dest / file).read_bytes()
        return json.loads(raw) if digest(raw) == file[:64] else {}
    except (OSError, ValueError):
        return {}


def build(dest, offline=False, budget=120):
    vc.CACHE.mkdir(parents=True, exist_ok=True)
    dest.mkdir(parents=True, exist_ok=True)
    index = dest / "index.json"
    before = (
        json.loads(index.read_bytes())
        if index.is_file()
        else {"version": 1, "records": {}}
    )
    if (
        before.get("version") != 1
        or not isinstance(before.get("records"), dict)
        or any(
            not PUBLIC.fullmatch(key)
            or not isinstance(file, str)
            or not FILENAME.fullmatch(file)
            or not file.endswith(".json")
            for key, file in before.get("records", {}).items()
        )
    ):
        raise ValueError("unknown visual index")
    records = dict(before["records"])
    drafts = {}
    for item in candidates(offline):
        if item:
            drafts.setdefault(item[0]["id"], item)
    if not drafts:
        raise ValueError("no validated public records")
    pins = attach_reviewed(drafts, json.loads(REVIEWED.read_text("utf8")))
    tasks = {}
    for record, images, mask in drafts.values():
        for role, urls in images.items():
            for url in urls:
                tasks.setdefault(url, []).append((record["id"], role, mask))

    def priority(url):
        role = tasks[url][0][1]
        return (
            2 if role.startswith("still.") else 1 if role.startswith("actor.") else 0,
            int(role.rsplit(".", 1)[-1]) if role.startswith("still.") else 0,
        )

    pending = []
    for url in sorted(tasks, key=priority):
        key = digest(url.encode())[:18]
        neg = vc.CACHE / ("unavailable-" + key)
        if not (vc.CACHE / ("picture-" + key)).is_file() and not (
            neg.exists() and time.time() - neg.stat().st_mtime < 86400
        ):
            if offline or budget <= 0:
                continue
            budget -= 1
        pending.append(url)

    def convert(url):
        try:
            raw, dead = read_image(url, offline)
            if raw is None:
                return {}, dead
            if url in _MASTER_HASHES and digest(raw) != _MASTER_HASHES[url]:
                return {}, False
            if METAHUB.fullmatch(url) and digest(raw) != pins.get(url, {}).get("sha256"):
                return {}, False
            converted = {}
            for _, key, mask in tasks[url]:
                role = key.split(".")[0]
                if role in converted:
                    continue
                result = normalize(raw, role, mask and url not in pins, reviewed=url in pins)
                if result:
                    converted[role] = publish(dest, *result)
            return converted, True
        except (OSError, ValueError, SyntaxError, Image.DecompressionBombError):
            return {}, False

    with ThreadPoolExecutor(5) as pool:
        files = dict(zip(pending, pool.map(convert, pending)))
    count = changed = 0
    for ident, (record, images, mask) in drafts.items():
        old = prior(dest, records.get(ident))
        if old and (record["title"], record["year"], ident) != (
            old.get("title"),
            old.get("year"),
            old.get("id"),
        ):
            continue
        art = {}
        dead = []
        for k, urls in images.items():
            role = k.split(".")[0]
            selected = next(
                (u for u in urls if u in files and role in files[u][0]),
                None,
            )
            file = files[selected][0][role] if selected else None
            if k == "clearLogo" and selected in pins:
                mask = False
                if pins[selected].get("monochrome"):
                    record["monochrome"] = True
            if not file:
                previous = old.get("images", {}).get(k)
                if (
                    previous
                    and FILENAME.fullmatch(previous)
                    and (dest / previous).is_file()
                ):
                    file = previous
                    if k == "clearLogo":
                        mask = old.get("mask") == "whitePaper"
                        if old.get("monochrome"):
                            record["monochrome"] = True
                elif urls and all(u in files and files[u][1] for u in urls):
                    dead.append(k)
            if file:
                art[k] = file
        if mask and "clearLogo" in art:
            record["mask"] = "whitePaper"
        record.update(images=art, dead=dead)
        if not art and not dead and not record["fields"]:
            continue
        raw = encoded(record)
        if len(raw) > 262144 or len(art) > 1000:
            continue
        f = publish(dest, raw, "json")
        changed += int(f != records.get(ident))
        records[ident] = f
        count += len(art)
    if not records or len(records) > 1600 or len(encoded(records)) > 260000:
        raise ValueError("unexpected visual index size")
    result = {"version": 1, "records": records}
    if result != before:
        atomic(index, encoded(result))
    return {"records": len(records), "changed": changed, "images": count}


if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--destination", type=Path, required=True)
    ap.add_argument("--offline", action="store_true")
    ap.add_argument(
        "--budget",
        type=int,
        default=120,
        help="maximum uncached image requests per pass",
    )
    opt = ap.parse_args()
    print(build(opt.destination, opt.offline, opt.budget))
