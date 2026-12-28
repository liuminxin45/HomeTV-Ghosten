"""Fixed, public metadata endpoints. No shell, browser session, account or user URL."""

import json
import re
import threading
import time
import urllib.parse
import urllib.request
from concurrent.futures import ThreadPoolExecutor, wait, FIRST_COMPLETED

from discovery import clean, photo, Direct
from tmdb_config import read_token
from film_records import work, norm, premiere
from film_index import REGION_CODES, accepts, compatible, combine

POOL = ThreadPoolExecutor(4, thread_name_prefix="film-public")
SLOTS = threading.BoundedSemaphore(8)
GENRE = {
    "动作": 28,
    "喜剧": 35,
    "爱情": 10749,
    "科幻": 878,
    "悬疑": 9648,
    "恐怖": 27,
    "犯罪": 80,
    "动画": 16,
    "冒险": 12,
    "纪录": 99,
    "战争": 10752,
    "奇幻": 14,
    "惊悚": 53,
    "家庭": 10751,
    "历史": 36,
    "音乐": 10402,
    "剧情": 18,
}
STATIONS = {
    "douban": "https://movie.douban.com/j/",
    "maze": "https://api.tvmaze.com/",
    "tmdb": "https://api.themoviedb.org/3/",
    "wiki": "https://www.wikidata.org/w/api.php",
    "sparql": "https://wd-mcp.wmcloud.org/tool/execute_sparql",
    "cn": "https://api.so.360kan.com/index",
}
BLOCKED = {}
LOCK = threading.Lock()


def num(v):
    return str(v) if re.fullmatch(r"[1-9]\d{0,11}", str(v)) else ""


def year(v):
    return int(str(v)[:4]) if re.fullmatch(r"[12]\d{3}", str(v)[:4]) else 0


def strings(items):
    return (
        [clean(i, 54) for i in items[:80] if clean(i, 54)]
        if isinstance(items, list)
        else []
    )


def known(r, field):
    return num(r.get("ids", {}).get(field)) if r else ""


class Remote:
    def __init__(self, cancel, deadline, *, root=None):
        self.cancel, self.deadline = cancel, deadline
        self.token = read_token(root)

    def get(self, station, path="", **params):
        if self.cancel.is_set() or time.monotonic() >= self.deadline:
            raise TimeoutError()
        with LOCK:
            if BLOCKED.get(station, 0) > time.monotonic():
                raise ConnectionError()
        headers = {
            "User-Agent": "GhostenTV/3.5 (personal TV; catalogue)",
            "Accept": "application/json",
        }
        if station == "tmdb":
            if not self.token:
                raise ConnectionError()
            headers["Authorization"] = "Bearer " + self.token
            params["language"] = "zh-CN"
        url = STATIONS[station] + path + "?" + urllib.parse.urlencode(params)
        req = urllib.request.Request(
            url, headers=headers, data=b"{}" if station == "sparql" else None
        )
        if station == "sparql":
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.build_opener(Direct()).open(
                req, timeout=max(0.1, min(6, self.deadline - time.monotonic()))
            ) as response:
                data = response.read(1_200_001)
                if len(data) > 1_200_000 or self.cancel.is_set():
                    raise ValueError()
                return json.loads(data)
        except urllib.error.HTTPError as e:
            if e.code in (401, 403, 429):
                with LOCK:
                    BLOCKED[station] = time.monotonic() + 300
            raise

    def douban(self, p, seed):
        ident = known(seed, "douban")
        options = (
            [{"id": ident, "title": seed["title"]}]
            if ident
            else self.get("douban", "subject_suggest", q=p["title"])
        )
        for entry in options[:4]:
            ident = num(entry.get("id"))
            if not ident or entry.get("type", "movie") not in ("movie", "tv"):
                continue
            name = clean(entry.get("title"), 64)
            if not name:
                continue
            r = self.get("douban", "subject_abstract", subject_id=ident)["subject"]
            title = clean(r.get("title")).replace("\u200e", "")
            if (
                num(r.get("id")) != ident
                or type(r.get("is_tv")) is not bool
                or not (title == name or title.startswith((name + " ", name + "(")))
            ):
                continue
            yield work(
                "douban." + ident,
                name,
                year(r.get("release_year")),
                "series" if r["is_tv"] else "movie",
                ids={"douban": ident},
                aliases=[clean(entry.get("sub_title"), 64)],
                genre=clean(r.get("types")),
                score=clean(r.get("rate"), 5),
                cast=strings(r.get("actors")),
                director=clean(r.get("directors")),
                area=clean(r.get("region")),
            )
            if norm(name) == norm(p["title"]):
                break

    def china(self, p, seed):
        payload = self.get("cn", kw=p["title"])
        if str(payload.get("code", 0)) != "0":
            raise ConnectionError()
        group = payload["data"]["longData"]
        if group == []:
            return
        rows = group["rows"]
        if not isinstance(rows, list):
            raise ValueError()
        for r in rows[:8]:
            ident, cat = r.get("en_id", ""), str(r.get("cat_id"))
            if cat not in ("1", "2", "3", "4") or not re.fullmatch(
                "[A-Za-z0-9_-]{2,68}", ident
            ):
                continue
            title = clean(r.get("titleTxt"), 64)
            yield work(
                "cn." + cat + "." + ident,
                title,
                premiere(cat, ident, title, r.get("year")),
                "movie" if cat == "1" else "series",
                genre=clean(r.get("tag")),
                area=clean(r.get("area")),
                story=clean(r.get("description"), 1200),
                cast=strings(r.get("actor")),
                director=clean(r.get("director")),
                poster=photo(r.get("cover")) or "",
            )

    def maze(self, p, seed):
        if p["kind"] == "movie" or seed and seed["type"] == "movie":
            return
        ident = known(seed, "tvmaze")
        if ident:
            shows = [self.get("maze", "shows/" + ident, **{"embed[]": "nextepisode"})]
        else:
            query = next(
                (x for x in (seed or {}).get("aliases", []) if x.isascii()), p["title"]
            )
            shows = [r["show"] for r in self.get("maze", "search/shows", q=query)[:5]]
        for r in shows:
            ident = num(r.get("id"))
            if not ident:
                continue
            title = clean(r.get("name"), 64)
            next_episode = (r.get("_embedded") or {}).get("nextepisode") or {}
            aliases = []
            if seed and (
                ident == known(seed, "tvmaze")
                or norm(title) in [norm(s) for s in seed["aliases"]]
            ):
                aliases = [title]
                title = seed["title"]
            names = []
            if p["mode"] in ("details", "track") and seed:
                names = [
                    i["person"]["name"]
                    for i in self.get("maze", "shows/" + ident + "/cast")[:40]
                ]
            ids = {"tvmaze": ident}
            imdb = (r.get("externals") or {}).get("imdb", "")
            if re.fullmatch("tt[0-9]{5,12}", imdb or ""):
                ids["imdb"] = imdb
            yield work(
                "maze." + ident,
                title,
                year(r.get("premiered")),
                "series",
                aliases=aliases,
                ids=ids,
                genre=clean(r.get("genres")),
                story=clean(r.get("summary"), 1000),
                poster=photo((r.get("image") or {}).get("original")) or "",
                cast=strings(names),
                status=clean(r.get("status")),
                next=clean(next_episode.get("airdate"), 10),
            )

    def wikidata(self, p, seed):
        parts = []
        for actor, prop in [(v, "P161") for v in p["cast"]] + (
            [(p["director"], "P57")] if p["director"] else []
        ):
            matches = self.get(
                "wiki",
                action="wbsearchentities",
                search=actor,
                language="zh",
                format="json",
                limit=5,
            )["search"]
            ids = [
                m["id"]
                for m in matches
                if re.fullmatch("Q[1-9][0-9]{0,10}", m.get("id", ""))
                and norm(actor)
                in [
                    norm(x)
                    for x in [
                        m.get("label", ""),
                        *m.get("aliases", []),
                        (m.get("match") or {}).get("text", ""),
                    ]
                ]
                and re.search(
                    "演员|演員|歌手|导演|導演|actor|actress|director|filmmaker",
                    m.get("description", ""),
                    re.I,
                )
            ]
            if len(ids) != 1:
                return
            parts.append("?film wdt:" + prop + " wd:" + ids[0] + ".")
        if not parts:
            qid = (seed or {}).get("ids", {}).get("wikidata", "")
            if not re.fullmatch("Q[1-9][0-9]{0,10}", qid):
                return
            parts = ["VALUES ?film {wd:" + qid + "}"]
        # Only verified QIDs and constant properties enter this template.
        sparql = (
            "SELECT ?film ?filmLabel ?imdb ?tmdb ?show (MIN(YEAR(?d)) AS ?year) WHERE { "
            + " ".join(parts)
            + " ?film wdt:P577 ?d; wdt:P345 ?imdb. "
            "OPTIONAL { ?film wdt:P4947 ?tmdb. } OPTIONAL { ?film wdt:P4983 ?show. } "
            "FILTER(BOUND(?tmdb) || BOUND(?show)) "
            'SERVICE wikibase:label { bd:serviceParam wikibase:language "zh-hans,zh,en". } '
            "} GROUP BY ?film ?filmLabel ?imdb ?tmdb ?show ORDER BY DESC(?year) LIMIT 40"
        )
        import csv, io

        result = self.get("sparql", sparql=sparql, K=40)["result"]
        for row in csv.DictReader(io.StringIO(result), delimiter=";"):
            qid = row["film"]
            tmdb = num(row.get("tmdb")) or num(row.get("show"))
            if (
                not tmdb
                or not re.fullmatch("Q[1-9][0-9]{0,10}", qid)
                or not re.fullmatch(r"tt\d{5,12}", row["imdb"])
            ):
                continue
            title = clean(row["filmLabel"], 64)
            if title != qid:
                yield work(
                    "wiki." + qid,
                    title,
                    year(row["year"]),
                    "movie" if num(row["tmdb"]) else "series",
                    ids={"wikidata": qid, "imdb": row["imdb"], "tmdb": tmdb},
                    cast=p["cast"],
                    director=p["director"],
                )

    def _reference_people(self, seed, names, director):
        """Resolve ambiguous names against cast/crew on a verified local work."""
        rid = known(seed, "tmdb")
        imdb = (seed or {}).get("ids", {}).get("imdb", "")
        if not rid or not re.fullmatch(r"tt[0-9]{5,12}", imdb):
            return {}
        kind = "movie" if seed["type"] == "movie" else "tv"
        record = self.get(
            "tmdb", kind + "/" + rid, append_to_response="credits,external_ids"
        )
        if (
            num(record.get("id")) != rid
            or record.get("adult")
            or (record.get("external_ids") or {}).get("imdb_id") != imdb
            or year(record.get("release_date") or record.get("first_air_date"))
            != seed["year"]
        ):
            return {}
        verified = {}
        info = record.get("credits") or {}
        for name in names:
            source = info.get("crew" if name == director else "cast") or []
            exact = {
                num(i.get("id"))
                for i in source
                if num(i.get("id"))
                and (name != director or i.get("job") == "Director")
                and norm(name)
                in (norm(i.get("name") or ""), norm(i.get("original_name") or ""))
            }
            if len(exact) == 1:
                verified[name] = next(iter(exact))
        return verified

    def _reference_work(self, seed):
        """Resolve a known original title even when the Chinese catalogue returns its English name."""
        api = "movie" if seed["type"] == "movie" else "tv"
        imdb = seed["ids"].get("imdb", "")
        if re.fullmatch(r"tt[0-9]{5,12}", imdb):
            candidates = self.get(
                "tmdb", "find/" + imdb, external_source="imdb_id"
            ).get(api + "_results", [])
        else:
            original = next((n for n in seed["aliases"] if n.isascii()), seed["title"])
            candidates = self.get(
                "tmdb", "search/" + api, query=original, include_adult="false"
            )["results"]
        names = {norm(n) for n in [seed["title"], *seed["aliases"]]}
        matches = {
            num(i.get("id"))
            for i in candidates
            if num(i.get("id"))
            and not i.get("adult")
            and year(i.get("release_date") or i.get("first_air_date")) == seed["year"]
            and any(
                norm(i.get(k) or "") in names
                for k in ("name", "original_name", "title", "original_title")
                if i.get(k)
            )
        }
        return next(iter(matches)) if len(matches) == 1 else ""

    def tmdb(self, p, seed):
        if not self.token:
            return
        ident = known(seed, "tmdb")
        detail = p["mode"] in ("details", "track")
        if detail and seed and not ident:
            ident = self._reference_work(seed)
            if not ident:
                return
        kinds = [p["kind"]] if p["kind"] else ["movie", "series"]
        credits = None
        people = p["cast"] + ([p["director"]] if p["director"] else [])
        verified = self._reference_people(seed, people, p["director"]) if people else {}
        for name in people:
            person = verified.get(name)
            if not person:
                found = self.get(
                    "tmdb", "search/person", query=name, include_adult="false"
                )["results"]
                exact = {
                    num(i.get("id"))
                    for i in found
                    if num(i.get("id"))
                    and not i.get("adult")
                    and norm(name)
                    in [norm(i.get("name") or ""), norm(i.get("original_name") or "")]
                }
                if len(exact) != 1:
                    return
                person = next(iter(exact))
            record = self.get("tmdb", "person/" + person + "/combined_credits")
            director = name == p["director"]
            items = {
                (x["media_type"], x["id"]): x
                for x in record["crew" if director else "cast"]
                if not director or x.get("job") == "Director"
            }
            credits = (
                items
                if credits is None
                else {k: v for k, v in items.items() if k in credits}
            )
        for kind in kinds:
            api = "movie" if kind == "movie" else "tv"
            if detail and ident:
                if seed["type"] != kind:
                    continue
                matches = [
                    self.get(
                        "tmdb",
                        api + "/" + ident,
                        append_to_response="credits,external_ids",
                    )
                ]
            elif credits is not None:
                matches = [r for (media, _), r in credits.items() if media == api]
            elif p["mode"] == "discover":
                params = {
                    "include_adult": "false",
                    "vote_count.gte": 100,
                    "vote_average.gte": p["score"],
                    "sort_by": "popularity.desc",
                }
                codes = [GENRE[x] for x in p["genre"] if x in GENRE]
                if codes and api == "movie":
                    params["with_genres"] = ",".join(map(str, codes))
                if p["region"]:
                    params["with_origin_country"] = REGION_CODES[p["region"]]
                for field, op, suffix in [
                    ("since", ".gte", "-01-01"),
                    ("until", ".lte", "-12-31"),
                ]:
                    if p[field]:
                        params[
                            (
                                "primary_release_date"
                                if api == "movie"
                                else "first_air_date"
                            )
                            + op
                        ] = str(p[field]) + suffix
                matches = self.get("tmdb", "discover/" + api, **params)["results"]
            else:
                matches = self.get(
                    "tmdb", "search/" + api, query=p["title"], include_adult="false"
                )["results"]
            for r in matches[:100]:
                rid = num(r.get("id"))
                if not rid or r.get("adult") or detail and ident and rid != ident:
                    continue
                ids = {"tmdb": rid}
                imdb = (r.get("external_ids") or {}).get("imdb_id")
                if imdb and re.fullmatch(r"tt\d{5,12}", imdb):
                    ids["imdb"] = imdb

                def art(field, size):
                    path = r.get(field)
                    return (
                        "https://image.tmdb.org/t/p/" + size + path
                        if path and re.fullmatch("/[A-Za-z0-9_-]+[.]jpg", path)
                        else ""
                    )

                info = r.get("credits", {})
                genres = " ".join(
                    k for k, v in GENRE.items() if v in r.get("genre_ids", ())
                )
                area = " ".join(
                    k
                    for k, v in REGION_CODES.items()
                    if v in r.get("origin_country", ())
                )
                yield work(
                    "tmdb." + api + "." + rid,
                    clean(r.get("title") or r.get("name"), 64),
                    year(r.get("release_date") or r.get("first_air_date")),
                    kind,
                    ids=ids,
                    aliases=[
                        clean(r.get("original_title") or r.get("original_name"), 64)
                    ],
                    cast=strings([x["name"] for x in info.get("cast", [])])
                    or p["cast"],
                    director=clean(
                        [
                            x["name"]
                            for x in info.get("crew", [])
                            if x.get("job") == "Director"
                        ]
                    )
                    or p["director"],
                    genre=genres or clean([x["name"] for x in r.get("genres", [])]),
                    area=area or (p["region"] if p["mode"] == "discover" else ""),
                    score=r.get("vote_average"),
                    poster=art("poster_path", "w500"),
                    backdrop=art("backdrop_path", "w1280"),
                    story=clean(r.get("overview"), 1400),
                    episodes=num(r.get("number_of_episodes")),
                    seasons=num(r.get("number_of_seasons")),
                    status=clean(r.get("status")),
                    next=clean(
                        (r.get("next_episode_to_air") or {}).get("air_date"), 10
                    ),
                )


def collect(p, local, cancel, seconds=8, *, root=None):
    start = time.monotonic()
    remote = Remote(cancel, start + seconds, root=root)
    seed = local[0] if len(local) == 1 else None
    if p["cast"] or p["director"]:
        seed = next(
            (r for r in local if known(r, "tmdb") and r["ids"].get("imdb")), seed
        )
    sources = []
    if p["mode"] in ("identify", "details", "track"):
        sources = [remote.china, remote.douban]
        if p["kind"] != "movie" and not (seed and seed["type"] == "movie"):
            sources.append(remote.maze)
    if remote.token and (p["mode"] != "clues" or p["cast"] or p["director"]):
        sources.insert(0, remote.tmdb)
    # Do not spend a public SPARQL request re-reading an already complete crosswalk.
    if (
        p["cast"]
        or p["director"]
        or (
            seed
            and seed["ids"].get("wikidata")
            and not {"imdb", "tmdb"} <= seed["ids"].keys()
        )
    ):
        sources.insert(0, remote.wikidata)

    def read(fn):
        items = []
        try:
            for r in fn(p, seed):
                if r:
                    items.append(r)
            return items, True
        except Exception:
            return items, False
        finally:
            SLOTS.release()

    order = {}
    for i, fn in enumerate(sources):
        if SLOTS.acquire(blocking=False):
            order[POOL.submit(read, fn)] = i
    pending = set(order)
    groups = {}
    ok = 0
    while pending and not cancel.is_set() and time.monotonic() < remote.deadline:
        done, pending = wait(pending, 0.08, return_when=FIRST_COMPLETED)
        for f in done:
            groups[order[f]], success = f.result()
            ok += int(success)
    rows = list(local)
    for i in sorted(groups):
        for r in groups[i]:
            matches = [n for n, b in enumerate(rows) if compatible(b, r)]
            if len(matches) == 1:
                combined = combine(rows[matches[0]], r)
                if accepts(combined, p):
                    rows[matches[0]] = combined
            elif p["mode"] in ("track", "details") and seed:
                continue
            elif accepts(r, p):
                if p["mode"] in ("identify", "details", "track") and not any(
                    norm(p["title"]) in norm(x) for x in [r["title"], *r["aliases"]]
                ):
                    continue
                rows.append(r)
    if p["mode"] in ("people", "discover"):
        rows.sort(
            key=lambda r: (-r["year"] if p["older"] else r["year"], bool(r["story"])),
            reverse=True,
        )
    return rows, len(sources) - ok, ok
