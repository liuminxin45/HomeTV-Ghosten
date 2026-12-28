"""Public metadata only. Private media queries stay in the existing paired rescue path."""
from __future__ import annotations

import html
import json
import os
import re
import threading
import time
import urllib.request
from datetime import datetime, timedelta
from pathlib import Path
from urllib.parse import urlencode

from operations import ensure
import catalog_zh as zh
from film_records import correct, premiere
from tmdb_config import read_token

UA = "GhostenTV/3.4 (personal TV; catalogue)"
MOON = "https://upload.wikimedia.org/wikipedia/commons/5/59/Le_Voyage_dans_la_lune_(1902).webm"
OPEN = {"commons.moon1902": (MOON, 842)}
MAX = 235000


class Direct(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def read(url, limit=2200000, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": UA, **(headers or {})})
    with urllib.request.build_opener(Direct()).open(req, timeout=7) as response:
        data = response.read(limit + 1)
        if len(data) > limit:
            raise ValueError()
        return json.loads(data)


def clean(value, length=80):
    if isinstance(value, list):
        value = " / ".join(s for s in value[:12] if isinstance(s, str))
    if not isinstance(value, str):
        return ""
    value = " ".join(re.sub("<[^>]*>", "", html.unescape(value)).split())
    if re.search(r"://|www\.|提取码|加群|网盘|公众号|二维码|微信号", value, re.I):
        return ""
    return value[:length]


def photo(value):
    if not isinstance(value, str):
        return ""
    if value.startswith("http://"):
        value = "https:" + value[5:]
    if value.startswith("//"):
        value = "https:" + value
    if not re.fullmatch(r"https://(?:static\.tvmaze\.com|image\.tmdb\.org|(?:p\d*|p\.ssl|hao\d+)\.qhimg\.com|pic\d+\.iqiyipic\.com|puui\.qpic\.cn|[a-z\d]+\.mgtv\.com)/[a-zA-Z0-9_./-]{4,320}", value):
        return ""
    return value if ".." not in value else ""


def weight(score, voters, mean=6.8, floor=150):
    n = max(0, int(voters or 0))
    return round((n * min(10, max(0, float(score or 0))) + floor * mean) / (n + floor), 4)


def card(key, title, year, kind, genre, synopsis, poster, wide, **extra):
    stamp = str(year)[:10]
    title, year = clean(title), str(year)[:4]
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}",stamp):
        extra["premiere"] = stamp
    if (not title or not re.fullmatch(r"(?:18|19|20)\d\d", year) or not photo(poster)
            or not re.fullmatch(r"[a-zA-Z0-9._-]{2,95}", key)
            or re.search("预告|花絮|解说|片段|混剪", title)):
        return None
    data = dict(id=key, title=title, year=int(year), kind=kind, genre=clean(genre, 38),
                text=clean(synopsis, 950), poster=photo(poster), hero=photo(wide))
    data.update({k: v for k, v in extra.items() if v})
    return data


def china(cat, page, year=None):
    # The charts do not share a schema. Many drama rows have no rating.
    # Never treat a provider's internal rank as a Douban rating.
    order = "rankpoint" if cat in (1, 2) and not year else "rankhot"
    params = {"catid": cat, "rank": order, "size": 50, "pageno": page}
    if year:
        params["year"] = year
    url = "https://api.web.360kan.com/v1/filter/list?" + urlencode(params)
    data = read(url).get("data") or {}
    details = 0
    for rank, item in enumerate(data.get("movies") or [], 1):
        if not isinstance(item, dict):
            continue
        r = dict(item)
        key = r.get("id")
        if not isinstance(key, str) or not re.fullmatch("[A-Za-z0-9_-]{2,70}", key):
            continue
        if not r.get("title") or re.search("新闻联播|天气预报|新闻直播|短视频|精彩片段",r["title"]):
            continue
        if year and str(r.get("pubdate") or r.get("year") or "")[:4] != str(year):
            continue
        if cat != 1 and not r.get("area") and details < (2 if year else 7):
            details += 1
            try:
                extra = read(f"https://api.web.360kan.com/v1/detail?cat={cat}&id={key}").get("data") or {}
                if (str(extra.get("ent_id")) == key and clean(extra.get("title")) == clean(r["title"]) and
                        (not r.get("pubdate") or str(r["pubdate"])[:4] == str(extra.get("pubdate"))[:4])):
                    for field in ("pubdate","area","moviecategory","actor","director","description","doubanscore","cdn_h_cover"):
                        if extra.get(field):
                            r[field] = extra[field]
            except Exception:
                pass
        if cat in (3, 4) and not r.get("pubdate"):
            continue
        rating = str(r.get("doubanscore") or "")
        rated = bool(re.fullmatch(r"(?:[1-9](?:\.\d+)?|10(?:\.0+)?)", rating))
        if (rated and float(rating) < 7) or (cat == 1 and not rated and not year):
            continue
        area = clean(r.get("area"))
        tag = clean(r.get("moviecategory") or r.get("tag"))
        kind = "film" if cat == 1 else "series"
        cast = [clean(n, 54) for n in (r.get("actor") or [])[:80] if isinstance(n, str) and clean(n,54) not in ("","未知","其他")] if isinstance(r.get("actor"), list) else []
        catname = {3:"综艺",4:"动画"}.get(cat)
        if catname and catname not in tag:
            tag = " / ".join(filter(None,(catname, tag)))
        director = clean(r.get("director"))
        yield card(f"cn.{cat}.{key}", r.get("title"), r.get("pubdate") or r.get("year"),
                   kind, tag or ("电影" if cat == 1 else "剧集"), r.get("description") or r.get("comment"),
                   r.get("cdnvcover") or r.get("cdncover") or r.get("cover"), r.get("cdn_h_cover"),
                   area=area, cast=cast, director=director if director != "未知" else "",
                   label="豆瓣 · 360 资料" if rated else "", score=f"{float(rating):.1f}" if rated else "",
                   category=catname, chartRank=rank if order=="rankhot" and rank<=10 else None)


# Missing synopsis in legacy packaged records. Match the canonical series
# identifiers, year and type. Never reuse a same-named film's biography.
def packaged_supplements():
    yield card("suppl.tvmaze-169", "绝命毒师", 2008, "series", "剧情 / 犯罪",
               "新墨西哥州的化学老师沃尔特·怀特得知自己患了癌症。为了给家人留下一笔钱，他找上了昔日学生杰西。两个人打算靠沃尔特的化学知识赚钱，却一步步把家人也卷进了危险。",
               "https://static.tvmaze.com/uploads/images/original_untouched/501/1253519.jpg", "",
               original="Breaking Bad", area="美国")



def rated_films(date, active):
    """Use only the public recent list. Never send a household query or reuse user reviews."""
    params = dict(type="movie", tag="最新", sort="rank", page_limit=50, page_start=0)
    movies = read("https://movie.douban.com/j/search_subjects?" + urlencode(params)).get("subjects") or []
    # Rotate a bounded window after the leaders. A single failed lookup is optional.
    rest = movies[5:]
    offset = (date.toordinal() * 5) % max(len(rest), 1)
    for item in (movies[:5] + rest[offset:] + rest[:offset])[:10]:
        if not active():
            return
        try:
            ident = item["id"]
            title = clean(item["title"])
            if not title or not re.fullmatch(r"\d{1,12}", ident) or not 7.5 <= float(item["rate"]) <= 10:
                continue
            facts = read("https://movie.douban.com/j/subject_abstract?subject_id=" + ident)["subject"]
            year = int(facts["release_year"])
            rating = float(facts["rate"])
            name = re.sub("[\u200e\u200f]", "", clean(facts["title"], 240))
            if (facts["id"] != ident or facts["is_tv"] is not False or facts.get("subtype") != "Movie"
                    or not (name == title or name.startswith((title + " ", title + "(")))
                    or not date.year - 4 <= year <= date.year or not 7.5 <= rating <= 10):
                continue
            data = read("https://api.so.360kan.com/index?" + urlencode({"kw": title}))["data"]
            for match in data["longData"]["rows"]:
                key = match.get("en_id", "")
                if (str(match.get("cat_id")) != "1" or clean(match.get("titleTxt")) != title
                        or str(match.get("year")) != str(year) or not re.fullmatch(r"[A-Za-z0-9_-]{2,70}", key)):
                    continue
                r = card("cn.1." + key, title, year, "film", facts.get("types") or match.get("tag"),
                         match.get("description"), match.get("cover"), match.get("cdn_h_cover"),
                         area=clean(facts.get("region")), director=clean(facts.get("directors")),
                         cast=[clean(a, 54) for a in (facts.get("actors") or [])[:40] if clean(a, 54)],
                         length=clean(facts.get("duration")), score=f"{rating:.1f}", label="豆瓣")
                if r and r["text"]:
                    yield r
                    break
        except (OSError, ValueError, AttributeError, KeyError, TypeError, IndexError):
            continue


def series_card(r, floor):
    rating = (r.get("rating") or {}).get("average")
    if not isinstance(rating, (int, float)) or not floor <= rating <= 10 or r.get("type") == "Adult":
        return None
    kinds = {"Drama": "剧情", "Comedy": "喜剧", "Documentary": "纪录片", "Animation": "动画",
             "Crime": "犯罪", "Thriller": "惊悚", "Science-Fiction": "科幻", "Fantasy": "奇幻"}
    genres = [kinds[g] for g in r.get("genres", []) if g in kinds]
    return card(f"maze.{r['id']}", r["name"], r.get("premiered"), "series",
                kinds.get(r.get("type")) or " / ".join(genres[:2]) or "剧集",
                r.get("summary"), (r.get("image") or {}).get("original"), None,
                preview=photo((r.get("image") or {}).get("medium")),
                imdb=(r.get("externals") or {}).get("imdb"),
                label="TVmaze", score=str(rating), area=r.get("language"))


def maze(page):
    for r in read(f"https://api.tvmaze.com/shows?page={page}"):
        yield series_card(r, 8)


def streamed(day, today):
    # A new episode of a classic does not make it a new show.
    seen = set()
    for episode in read(f"https://api.tvmaze.com/schedule/web?date={day.isoformat()}"):
        row = (episode.get("_embedded") or {}).get("show") or {}
        stamp = row.get("premiered") or ""
        if (not row.get("id") or row["id"] in seen or not stamp or
                not f"{today.year - 4}-01-01" <= stamp <= today.isoformat()):
            continue
        seen.add(row["id"])
        yield series_card(row, 7.5)


def stream_days(today):
    # Rotate several different weeks instead of polling all episodes every day.
    last = today - timedelta(days=(today.weekday() - 4) % 7 + 7)
    cycle = today.toordinal() % 4
    return [last - timedelta(weeks=w + cycle) for w in (0, 9, 21, 36, 54, 71, 88, 116)]


def tmdb(token, kind, page, today=None):
    today = today or datetime.now().date()
    field = "primary_release_date" if kind == "movie" else "first_air_date"
    data = read("https://api.themoviedb.org/3/discover/" + kind + "?" + urlencode({
        "language": "zh-CN", "include_adult": "false", "sort_by": "vote_average.desc",
        field + ".gte": f"{today.year-1}-01-01", field + ".lte": today.isoformat(),
        "vote_count.gte": 100, "vote_average.gte": 7, "page": page}),
        headers={"Authorization": "Bearer " + token})
    for r in sorted(data["results"], key=lambda x: -weight(x["vote_average"], x["vote_count"])):
        if r.get("adult") or not r.get("poster_path"):
            continue
        genres = r.get("genre_ids", [])
        yield card(f"tmdb.{kind}.{r['id']}", r.get("title") or r.get("name"),
                   r.get("first_air_date") or r.get("release_date"), "film" if kind == "movie" else "series",
                   "纪录片" if 99 in genres else "动画" if 16 in genres else "剧情",
                   r.get("overview"), "https://image.tmdb.org/t/p/w500" + r["poster_path"],
                   "https://image.tmdb.org/t/p/w1280" + r["backdrop_path"] if r.get("backdrop_path") else None,
                   score=str(round(r["vote_average"], 1)), label="TMDB", area=r.get("original_language"),
                   votes=int(r["vote_count"]), original=clean(r.get("original_title") or r.get("original_name")))


def encode(doc):
    return json.dumps(doc, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf8")


def read_snapshot(root):
    try:
        data = (Path(root) / "explore34.json").read_bytes()
        value = json.loads(data)
        if len(data) <= MAX and value.get("v") == 1 and isinstance(value["items"], list):
            # Existing installations may have fetched today's old-language snapshot.
            # Migrate in memory without clobbering the last complete file on disk.
            for row in value['items']:
                if isinstance(row, dict) and isinstance(row.get("id"), str) and isinstance(row.get("year"), int):
                    correct(row)
                    zh.localize(row)
            if len(encode(value)) <= MAX:
                return value
            return json.loads(data)
    except (OSError, ValueError, KeyError, AttributeError, TypeError):
        pass
    return {"v": 1, "day": "", "items": []}


def enrich(r, token):
    key = r["id"].split(".")
    if key[0] == "cn":
        data = read(f"https://api.web.360kan.com/v1/detail?cat={key[1]}&id={key[2]}")["data"]
        if (str(data.get("ent_id")) != key[2] or clean(data.get("title")) != r["title"]
                or premiere(key[1],key[2],r['title'],data.get('pubdate')) != r['year']):
            return
        for item in (data.get("playlinksdetail") or {}).values():
            if isinstance(item, dict) and photo(item.get("cdn_h_cover")):
                r["hero"] = photo(item["cdn_h_cover"])
                break
        if len(clean(data.get("description"), 1900)) > len(r["text"]):
            r["text"] = clean(data["description"], 1900)
    elif key[0] == "maze":
        base = "https://api.tvmaze.com/shows/" + key[1]
        images = read(base + "/images")
        r["hero"] = next((photo(i["resolutions"]["original"]["url"]) for i in images
                         if i["type"] == "background" and "original" in i["resolutions"]), "")
        credits = read(base + "/cast")
        r["cast"] = [clean(i["person"]["name"], 54) for i in credits[:80]]
        r["roles"] = {clean(i["person"]["name"]): clean(i["character"]["name"]) for i in credits[:36]
                      if i.get("character") and not i.get("voice") and not i.get("self")}
        r["faces"] = {clean(i["person"]["name"]): photo((i["person"].get("image") or {}).get("medium"))
                      for i in credits[:10]}
    elif key[0] == "tmdb" and token:
        ep = "credits" if key[1] == "movie" else "aggregate_credits"
        cast = read(f"https://api.themoviedb.org/3/{key[1]}/{key[2]}/{ep}?language=zh-CN",
                    headers={"Authorization":"Bearer " + token})["cast"]
        r["cast"] = [clean(i["name"], 54) for i in cast[:80]]
        r["roles"] = {clean(i["name"]): clean(i.get("character") or (i.get("roles") or [{}])[0].get("character"))
                      for i in cast[:36]}
        r["faces"] = {clean(i["name"]): photo("https://image.tmdb.org/t/p/w185" + i["profile_path"])
                      for i in cast[:10] if i.get("profile_path")}


def fit_public(row, today):
    """Do not let one damaged item poison the entire read-only NAS mirror."""
    from catalogue_mirror import public
    try:
        row = dict(row)
        if row.get("text"):
            row["text"] = clean(row["text"], 1100)
        stamp = row.get("premiere")
        if stamp:
            released = datetime.strptime(stamp, "%Y-%m-%d").date()
            if released > today or released.isoformat() != stamp:
                return None
            if row["year"] != released.year:
                # Corrected original year can differ from a regional rerelease.
                row.pop("premiere")
        if row["year"] > today.year:
            return None
        public.validate(encode({"v":1, "day":today.isoformat(), "items":[row]}))
        return row
    except (AttributeError, TypeError, KeyError, ValueError, OverflowError):
        return None


def refresh(root, active=lambda: True, *, on_public=None):
    today = datetime.now()
    before = read_snapshot(root)
    old = {i["id"]: i for i in before["items"]}
    token = read_token(root)
    page = 1 + today.toordinal() % 4
    date = today.date()
    sources = [rated_films(date, active), china(1, 1, date.year), china(1, 1, date.year - 1), china(2, 1, date.year),
               china(2, 1, date.year - 1), china(1, 1), china(2, 1), china(3, 1), china(4, 1),
               maze(today.toordinal() % 12)]
    sources.extend(streamed(day, date) for day in stream_days(date))
    if token:
        sources.extend(tmdb(token, k, page) for k in ("movie", "tv"))
    groups = []
    for source in sources:
        if not active():
            return before
        try:
            items = [correct(r) for r in source if r and r["text"] and r.get("premiere", "") <= date.isoformat()
                     and r["year"] <= date.year]
            if items:
                offset = 0 if items[0].get("chartRank") else today.toordinal() % min(14, len(items))
                groups.append(items[offset:] + items[:offset])
        except Exception:
            continue
    if not groups:
        return before
    picked = {i["id"]: i for i in packaged_supplements() if i}
    for i in range(24):
        for group in groups:
            if i >= len(group):
                continue
            row = group[i]
            if not active():
                return before
            previous = old.get(row["id"])
            zh.localize(row, previous)
            if previous and zh.same_release(row, previous):
                for k in ("cast", "roles", "hero", "faces"):
                    if previous.get(k) and not row.get(k):
                        row[k] = previous[k]
                if (len(previous.get("text", "")) > len(row["text"]) and
                        zh.chinese(previous["text"]) == zh.chinese(row["text"]) and not row.get("translation")):
                    row["text"] = previous["text"]
            existing = picked.get(row["id"])
            if existing:
                if (existing["title"], existing["year"], existing["kind"]) != (row["title"], row["year"], row["kind"]):
                    continue
                if row.get("score") and (not existing.get("score") or row.get("label") == "豆瓣"):
                    existing.update(score=row["score"], label=row["label"])
                for k in ("cast", "area", "director", "hero", "premiere", "chartRank"):
                    if row.get(k) and not existing.get(k):
                        existing[k] = row[k]
                continue
            picked[row["id"]] = row
    for row in old.values():
        if row.get("year", 9999) <= date.year and row.get("premiere", "") <= date.isoformat():
            # Yesterday's chart position is not today's popularity signal.
            kept = {k: v for k, v in row.items() if k != "chartRank"}
            zh.localize(kept)
            current = picked.setdefault(row["id"], kept)
            if (kept.get("score") and not current.get("score") and
                    all(current.get(k) == kept.get(k) for k in ("title", "year", "kind"))):
                current.update(score=kept["score"], label=kept.get("label", ""))

    # Protect valuable recent candidates from truncation when the API budget fills.
    def priority(r):
        if r["id"].startswith("suppl."):
            return 0
        if r["year"] >= date.year - 1:
            if float(r.get("score", 0)) >= 7.5:
                return 1
            if r.get("chartRank", 100) <= 10:
                return 2
        if r["year"] >= date.year - 4 and float(r.get("score", 0)) >= 7.5:
            return 3
        return 4

    pool = sorted(picked.values(), key=priority)
    # Never block TV navigation on third-party translation. Only previously unseen
    # public releases enter this optional, bounded daily enrichment pass.
    if token:
        budget = 6
        for row in pool[:100]:
            if not active():
                return before
            if budget == 0:
                break
            if row["id"].startswith("maze.") and row.get("imdb") and not zh.localized(row):
                budget -= 1
                try:
                    zh.supplement(row, token, read, clean)
                except (OSError, KeyError, TypeError, AttributeError, ValueError):
                    continue
    attempted = 0
    for row in pool:
        if not active():
            return before
        if attempted >= 9:
            break
        if row.get("hero") and row.get("cast") or not row["id"].startswith(("maze.", "tmdb.", "cn.1.")):
            continue
        if not row.get("score"):
            continue
        attempted += 1
        try:
            enrich(row, token)
        except Exception:
            pass
    out = {"v": 1, "day": (today-timedelta(hours=9)).date().isoformat(), "items": []}
    size = 200
    for row in pool:
        if len(out["items"]) >= 100:
            break
        row = fit_public(row, date)
        if not row:
            continue
        length = len(encode(row)) + 1
        if size + length > MAX:
            continue
        size += length
        out["items"].append(row)
    if len(out["items"]) < max(1, min(8,len(old)), len(old)*3//4) or not active():
        return before
    target = Path(root) / "explore34.json"
    tmp = target.with_suffix(".new")
    tmp.write_bytes(encode(out))
    os.replace(tmp, target)
    if on_public and active():
        # Reuse already-fetched public metadata. Do not retain links or the raw feed on TV.
        candidates = {r["id"]:r for group in groups for r in group}
        candidates.update(picked)
        on_public(list(candidates.values())[:1600])
    return out


def schedule(engine):
    def work():
        while not engine.stopping.is_set():
            now = datetime.now()
            day = (now - timedelta(hours=9)).date().isoformat()
            if engine.settings.get("metadata") and read_snapshot(engine.root)["day"] < day:
                try:
                    refresh(engine.root, lambda: not engine.stopping.is_set() and engine.settings.get("metadata"),
                            on_public=engine.catalog.resolver.index.refresh)
                except Exception:
                    pass
            engine.stopping.wait(900)
    threading.Thread(target=work, daemon=True, name="public-catalog").start()

def inspect_open(ident):
    """Only allow listed public-domain editions. Inspect actual non-overlapping ranges."""
    url, seconds = OPEN[ident]
    size = 0
    start = time.monotonic()
    for offset in (0, None):
        offset = 0 if offset == 0 else size // 2
        req = urllib.request.Request(url, headers={
            "User-Agent": UA, "Range": f"bytes={offset}-{offset+65535}", "Accept-Encoding":"identity"})
        with urllib.request.build_opener(Direct()).open(req, timeout=14) as res:
            header = res.headers.get("Content-Range", "")
            chunk = res.read(65537)
            total = int(header.split("/")[-1])
            if (res.status != 206 or len(chunk) != 65536 or total < 1000000 or
                    header != f"bytes {offset}-{offset+65535}/{total}" or
                    res.headers.get_content_type() != "video/webm"):
                raise ValueError()
            if not offset:
                if not chunk.startswith(b"\x1aE\xdf\xa3") or b"V_VP9" not in chunk:
                    raise ValueError()
                size, first = total, chunk
            elif total != size or first == chunk or len(set(chunk)) < 12:
                raise ValueError()
    return dict(status="verified", id=ident, url=url, bytes=size, duration=seconds,
                probeMs=int((time.monotonic()-start)*1000))


class OpenJobs:
    def __init__(self, root=None):
        self.root = root
        self.lock = threading.Lock()
        self.current = {}

    def submit(self, ident):
        ensure(isinstance(ident,str) and ident in OPEN)
        with self.lock:
            previous = self.current.get(ident)
            if previous and previous[0] > time.monotonic():
                return previous[1]
            result = {"status":"pending", "id":ident}
            self.current[ident] = (time.monotonic()+45, result)

        def run():
            try:
                if self.root and (Path(self.root) / "public-1902.webm").exists():
                    from public_edition import confirmed
                    answer = dict(confirmed(self.root), url=MOON)
                else:
                    answer = inspect_open(ident)
            except Exception:
                answer = {"status":"unavailable", "id":ident}
            with self.lock:
                if self.current[ident][1] is result:
                    self.current[ident] = (time.monotonic()+(600 if answer["status"]=="verified" else 30), answer)
        threading.Thread(target=run, daemon=True, name="public-edition").start()
        return result
