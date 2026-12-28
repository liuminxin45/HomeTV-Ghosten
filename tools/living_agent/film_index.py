"""One public catalogue, incrementally updated from trusted releases and the rotating discovery feed."""

import hashlib
import json
import re
import sqlite3
import threading
import time
from collections import defaultdict
from contextlib import closing
from datetime import date
from pathlib import Path

from film_records import ASSETS, DART, bundled, from_card, norm, readings, terms

GENRES = "动作 喜剧 爱情 科幻 悬疑 恐怖 犯罪 动画 冒险 纪录 战争 古装 奇幻 惊悚 灾难 家庭 历史 音乐 综艺 短片 剧情 武侠".split()
REGIONS = {
    "韩国": "韩国",
    "韩剧": "韩国",
    "韩片": "韩国",
    "美剧": "美国",
    "美国": "美国",
    "日本": "日本",
    "日剧": "日本",
    "国产": "中国",
    "中国": "中国",
    "港片": "香港",
    "香港": "香港",
    "台剧": "台湾",
    "英国": "英国",
    "英剧": "英国",
    "法国": "法国",
}
REGION_CODES = {
    "韩国": "KR",
    "英国": "GB",
    "香港": "HK",
    "中国": "CN",
    "台湾": "TW",
    "美国": "US",
    "法国": "FR",
    "日本": "JP",
}
PEOPLE = {
    "诺兰": "克里斯托弗·诺兰",
    "小李子": "莱昂纳多·迪卡普里奥",
    "华仔": "刘德华",
    "卡梅隆": "詹姆斯·卡梅隆",
    "Christopher Nolan": "克里斯托弗·诺兰",
    "Tony Leung": "梁朝伟",
    "Andy Lau": "刘德华",
}
SYNONYMS = (
    ("梦里套梦|一层.*梦|梦套梦|梦里.*梦", "梦境 梦中梦"),
    (
        "下班.*(忘|记不|不记)|回家.*(忘|不记)|上班.*(忘|不记|换了个人)|公司.*失忆",
        "工作 记忆 分开",
    ),
    ("钻进梦里|潜入梦里", "梦境 潜意识"),
    ("癌症|绝症", "患癌 肺癌"),
    ("线人|打入黑帮|内奸", "卧底"),
    ("太空|宇宙", "太空"),
    ("地底下|地下城", "地下 地堡"),
    ("垃圾.*机器|捡破烂", "清理 垃圾"),
    ("船.*冰山", "冰山 邮轮"),
)
STOP = set(
    "一个 这个 那个 电影 朋友 那部 上次 好像 看过 找一 一部 部片 有个 说的 讲的 里面 最后 叫什 什么 那种 发生 很多 事情 电视 视剧 剧集 男主 女主 普通 一直 个人 记得 忘记 一下 帮我 一起 有一 我想 我记 的那 这是 他们 自己 他的 的一 主角 这个 找找 的事 真的 剧情 美国 中国 韩国 日本 公司 大家 知道 不是 有没有 那个 是个 的人 这部 的电 个电".split()
)


CREDIT_LABELS = set(
    "未知 其他 不详 暂无 导演 编剧 演员 制片人 出品人 监制 主演 配音 主持 主持人 嘉宾 客串 友情出演 特别出演 表演 联合导演 导演组 饰演".split()
)


def credited_names(row):
    # Some feeds append a role to one name. Never infer a performer from a role label.
    for raw in [*row["cast"], *re.split(r"[/、,，]", row["director"])]:
        name = re.sub(
            r"(?:\s+|[（(])(?:导演|演员|主演|配音|客串|编剧|监制|主持人)[）)]?$",
            "",
            raw.strip(),
        )
        for part in re.split(r"(?<=[\u3400-\u9fff])\s+(?=[\u3400-\u9fff])", name):
            if 2 <= len(part) <= 32 and part not in CREDIT_LABELS:
                yield part


def plan(data, known=()):
    q = data["query"].strip()
    mode = data.get("mode", "identify")
    title = re.sub(
        r"^(?:麻烦|请|帮我|给我|我要|我想)*(?:搜索一下|搜一下|查一下|找一下|搜索|播放|搜|找|看)",
        "",
        q,
    )
    title = title.strip(" 《》。，？！!?")
    if mode in ("identify", "details", "track"):
        return dict(
            query=q,
            title=title or q,
            mode=mode,
            since=data.get("since", 0),
            until=data.get("until", 0),
            kind=data.get("kind", ""),
            cast=[],
            director="",
            region="",
            genre=[],
            omit=[],
            terms=set(),
            score=0,
            older=False,
            exclude=set(data.get("exclude", [])),
        )
    year = re.search(r"(?<!\d)((?:19|20)\d\d)年?", q)
    start, end = data.get("since", 0), data.get("until", 0)
    if year and mode != "identify" and not (start or end):
        value = int(year[1])
        if re.search(r"以来|之后|以后", q):
            start = value
        elif re.search(r"之前|以前", q):
            end = value
        else:
            start = end = value
    recent = re.search("(?:近|最近)([12345一两二三四五])年", q)
    now = date.today().year
    if recent:
        start = (
            now
            - {"一": 1, "两": 2, "二": 2, "三": 3, "四": 4, "五": 5}.get(
                recent[1], int(recent[1]) if recent[1].isdigit() else 2
            )
            + 1
        )
    genre = [x for x in GENRES if x in q and (x != "剧情" or "剧情片" in q)]
    if "动漫" in q:
        genre.append("动画")
    omit = [
        g for g in genre if re.search(r"(?:不是|不要|排除|不看)(?:看|那种)?" + g, q)
    ]
    genre = [g for g in genre if g not in omit]
    typ = data.get("kind", "")
    if not typ:
        typ = (
            "series"
            if re.search("电视剧|美剧|台剧|日剧|英剧|韩剧|剧集|连续剧|综艺", q)
            else "movie"
            if re.search("电影|影片|港片|韩片|短片|老片", q)
            else ""
        )
    if not data.get("kind"):
        if re.search(r"(?:不是|不要)电影", q):
            typ = "series" if re.search("剧集|电视剧", q) else ""
        elif re.search(r"(?:不是|不要)(?:电视剧|剧集)", q):
            typ = "movie" if "电影" in q else ""
    region = next((v for k, v in REGIONS.items() if k in q), "")
    cast = list(dict.fromkeys(PEOPLE.get(n, n) for n in data.get("people", [])))
    director = PEOPLE.get(data.get("director"), data.get("director", ""))
    if mode != "identify":
        for name in sorted(set(known) | set(PEOPLE), key=len, reverse=True):
            if len(name) < 2 or name not in q or name in CREDIT_LABELS:
                continue
            value = PEOPLE.get(name, name)
            if any(norm(value) in norm(n) for n in [*cast, director]):
                continue
            if name in ("诺兰", "卡梅隆", "Christopher Nolan") or re.search(
                re.escape(name) + r".{0,2}(执导|导演)", q
            ):
                director = value
            elif len(cast) < 3:
                cast.append(value)
    score = re.search(r"([0-9](?:\.[0-9])?)分(?:以上|起)", q)
    clues = q + " " + " ".join(data.get("terms", []))
    for person in [*cast, director]:
        if person:
            clues = clues.replace(person, " ")
    # Strip filler *before* forming n-grams. Removing only the words afterwards
    # leaves fragments straddling adjacent words as spurious plot evidence.
    content = re.sub(r"一个普通人|普通人|普通的|一位|有个|有一部|发生了?|很多|事情|那部|去了|我只记得", " ", clues)
    useful = set(terms(content)) - STOP - set(terms("共同出演 两个人 合作 一起演的 导演"))
    for rx, extra in SYNONYMS:
        if re.search(rx, clues):
            useful.update(terms(extra))
    return dict(
        query=q,
        title=title or q,
        mode=mode,
        since=start,
        until=end,
        kind=typ,
        cast=cast,
        director=director,
        region=region,
        genre=genre,
        omit=omit,
        terms=useful,
        score=data.get("score", float(score[1]) if score else 7 if "高分" in q else 0),
        older=bool(re.search("老版|早期|老片", q)),
        exclude=set(data.get("exclude", [])),
    )


def accepts(r, p):
    if not r or r["key"] in p["exclude"] or p["kind"] and r["type"] != p["kind"]:
        return False
    if p["since"] and r["year"] < p["since"] or p["until"] and r["year"] > p["until"]:
        return False
    if not all(any(norm(n) == norm(m) for m in r["cast"]) for n in p["cast"]):
        return False
    if p["director"] and norm(p["director"]) not in norm(r["director"]):
        return False
    if any(x in r["genre"] for x in p["omit"]):
        return False
    if (
        p["region"]
        and p["region"] not in r["area"]
        or not all(x in r["genre"] for x in p["genre"])
    ):
        return False
    if p["score"] and (
        not re.fullmatch(r"\d+(?:\.\d+)?", r["score"]) or float(r["score"]) < p["score"]
    ):
        return False
    return True


def compatible(a, b):
    if (a["type"], a["year"]) != (b["type"], b["year"]):
        return False
    if any(a["ids"][k] != b["ids"][k] for k in a["ids"].keys() & b["ids"].keys()):
        return False
    if a["key"] == b["key"] or (a["ids"].keys() & b["ids"].keys()):
        return True
    if a["key"].split(".")[0] == b["key"].split(".")[0]:
        return False
    return bool(
        {norm(x) for x in [a["title"], *a["aliases"]]}
        & {norm(x) for x in [b["title"], *b["aliases"]]}
    )


def combine(a, b):
    """Caller verified kind, year, aliases and namespace conflicts. Keep the durable reference."""
    out = dict(a)
    for k, v in b.items():
        if v and (
            not out.get(k)
            or k
            in (
                "episodes",
                "next",
                "seasons",
                "status",
                "score",
                "poster",
                "roles",
                "backdrop",
            )
        ):
            out[k] = v
    out["ids"] = {**a["ids"], **b["ids"]}
    out["aliases"] = list(
        dict.fromkeys(
            s for s in [*a["aliases"], b["title"], *b["aliases"]] if s != a["title"]
        )
    )[:9]
    out["cast"] = list(dict.fromkeys([*a["cast"], *b["cast"]]))[:80]
    out["genre"] = " ".join(dict.fromkeys((a["genre"] + " " + b["genre"]).split()))[:95]
    if b["story"] and b["story"] != a["story"] and b["story"] not in a["story"]:
        out["story"] = (a["story"] + " " + b["story"]).strip()[:1900]
    return out


def union(rows):
    out = []
    for r in rows:
        if not r:
            continue
        hits = [i for i, x in enumerate(out) if compatible(x, r)]
        if len(hits) == 1:
            out[hits[0]] = combine(out[hits[0]], r)
        else:
            out.append(r)
    return out


def clue_score(row, criteria):
    """Do not suppress external verification on a couple of coincidental words."""
    source = row["title"] + " " + row["story"]
    found = criteria["terms"] & set(terms(source))
    anchors = {w for w in found if not re.search(r"^[个这那的了在]|[的了个]$", w)}
    anchors.difference_update(
        {
            "意外",
            "男人",
            "女人",
            "后来",
            "最后",
            "开始",
            "结束",
            "里面",
            "一直",
            "同一",
            "好像",
            "进入",
            "出来",
            "看到",
        }
    )
    required = min(8, max(2, (len(criteria["terms"]) + 4) // 5))
    if criteria["director"] or criteria["cast"]:
        required = max(1, required - 1)
    # Generic relationships are weak evidence by themselves. They should not
    # displace objects and locations in a much shorter matching synopsis.
    relatives = {"父亲","母亲","孩子","儿子","女儿","家庭","父母","爸爸","妈妈","妻子","丈夫","亲人"}
    if not (anchors - relatives):
        return 0
    if not anchors or (len(anchors) < 2 and required > 1):
        return 0
    if required > 1 and len(set("".join(anchors))) < 4:
        return 0
    # Longer continuous scene fragments are stronger evidence than unrelated bigrams.
    spans = {
        word[i : i + 3]
        for word in re.findall(r"[\u3400-\u9fff]+", criteria["query"])
        for i in range(len(word) - 2)
        if word[i : i + 2] in anchors and word[i + 1 : i + 3] in anchors
    }
    bonus = sum(chunk in source for chunk in spans)
    if len(found) + min(2, bonus) < required:
        return 0
    # Reject partial matches that mention an occupation and a setting but
    # omit a specific action/object. Let the existing resolver verify instead.
    actions = re.findall(r"(?:种植|(?<![那这各一])种(?!族|类|种|子|人|感|了)|捡到|偷走|藏在|寻找|挖出|救出|拿着|戴着)([\u3400-\u9fff]{2})", criteria["query"])
    if actions and not any(a in source for a in actions) and len(anchors - relatives) < 4:
        return 0
    return 2 * len(anchors - relatives) + min(1, len(anchors & relatives)) + bonus


def typo(a, b):
    if (
        min(len(a), len(b)) < 3
        or abs(len(a) - len(b)) > 1
        or re.findall(r"\d+", a) != re.findall(r"\d+", b)
    ):
        return False
    if len(a) == len(b):
        return sum(x != y for x, y in zip(a, b)) == 1
    if len(a) < len(b):
        a, b = b, a
    i = next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), len(b))
    return a[i + 1 :] == b[i:]


class FilmIndex:
    def __init__(self, root):
        self.root = Path(root)
        self.path = self.root / "public-search35.sqlite"
        self.lock = threading.RLock()
        self.writer = threading.Lock()
        self.stamp = None
        self.names = {}
        self.undated = {}
        self.people = set()
        self.profiles = ()
        self.fingerprint = hashlib.sha256(
            b"".join(
                p.read_bytes()
                for p in [
                    ASSETS / "public_catalog.json.gz",
                    ASSETS / "weekly.json",
                    ASSETS / "public_series.json",
                    ASSETS / "public_movies.json",
                    ASSETS / "cinema.json",
                    DART / "initials_table.dart",
                    DART / "work_identity.dart",
                    DART / "simplified_media_table.dart",
                    *(
                        Path(__file__).with_name(n)
                        for n in [
                            "public_works.json",
                            "film_records.py",
                            "catalog_zh.py",
                            "film_index.py",
                        ]
                    ),
                ]
            )
        ).hexdigest()

    def refresh(self, extra=()):
        """Import public candidates before the TV carousel's image and size limits."""
        with self.writer:
            source = self.root / "explore34.json"
            stamp = source.stat().st_mtime_ns if source.is_file() else 0
            if not extra and stamp == self.stamp and self.path.exists():
                return
            from discovery import read_snapshot

            rows = [*extra, *read_snapshot(self.root)["items"]]
            with closing(sqlite3.connect(self.path)) as db, db:
                db.execute("PRAGMA journal_mode=WAL")
                db.executescript("""
                  CREATE TABLE IF NOT EXISTS state(build TEXT);
                  CREATE TABLE IF NOT EXISTS feed(k TEXT PRIMARY KEY, doc TEXT, seen INTEGER);
                  CREATE TABLE IF NOT EXISTS works(id INTEGER PRIMARY KEY, k TEXT UNIQUE, doc TEXT, seen INTEGER);
                  CREATE VIRTUAL TABLE IF NOT EXISTS texts USING fts5(name, story, people);
                """)
                db.execute("BEGIN IMMEDIATE")
                if db.execute("SELECT build FROM state").fetchone() != (
                    self.fingerprint,
                ):
                    for table in ("state", "works", "texts"):
                        db.execute("DELETE FROM " + table)
                    for r in bundled():
                        if r:
                            self._put(db, r, 0)
                    # Same verified public selection as the offline TV. Its artwork table
                    # and image assets never enter the text search index.
                    weekly = json.loads((ASSETS / "weekly.json").read_bytes())
                    for card in weekly["items"]:
                        r = from_card(card)
                        if r:
                            self._put(db, r, 0)
                    for doc, seen in db.execute("SELECT doc,seen FROM feed"):
                        self._put(db, json.loads(doc), seen)
                    db.execute("INSERT INTO state VALUES (?)", (self.fingerprint,))
                now = int(time.time())
                for raw in rows:
                    try:
                        r = from_card(raw)
                    except (ValueError, KeyError, AttributeError, TypeError):
                        continue
                    if r:
                        prior = db.execute(
                            "SELECT doc FROM feed WHERE k=?", (r["key"],)
                        ).fetchone()
                        if prior:
                            prev = json.loads(prior[0])
                            if not compatible(prev, r):
                                continue
                            r = combine(prev, r)
                        db.execute(
                            "INSERT OR REPLACE INTO feed VALUES (?,?,?)",
                            (
                                r["key"],
                                json.dumps(
                                    r, ensure_ascii=False, separators=(",", ":")
                                ),
                                now,
                            ),
                        )
                        self._put(db, r, now)
                db.execute(
                    "DELETE FROM feed WHERE k IN (SELECT k FROM feed ORDER BY seen DESC,k LIMIT -1 OFFSET 20000)"
                )
                # Bound only the rotating public metadata, never media, the library or a member's history.
                for (rid,) in db.execute(
                    "SELECT id FROM works WHERE seen>0 AND NOT EXISTS(SELECT 1 FROM feed WHERE feed.k=works.k)"
                ).fetchall():
                    db.execute("DELETE FROM texts WHERE rowid=?", (rid,))
                    db.execute("DELETE FROM works WHERE id=?", (rid,))
                names = defaultdict(list)
                people = set()
                profiles = []
                for rid, doc in db.execute("SELECT id,doc FROM works"):
                    r = json.loads(doc)
                    for n in [r["title"], *r["aliases"]]:
                        names[norm(n)].append(rid)
                    if r["story"] or r["cast"] or r["genre"] or r["director"]:
                        profiles.append(r)
                    people.update(credited_names(r))
                # Build the next projection off the read lock. Publish it at
                # the same instant as the SQL row IDs it references.
                next_names = {n: (ids, readings(n)) for n, ids in names.items() if n}
                import gzip
                undated = {
                    n: readings(n)
                    for cat, key, n, y, _ in json.loads(gzip.decompress((ASSETS / "public_catalog.json.gz").read_bytes()))
                    if not y and norm(n) not in next_names
                }
                with self.lock:
                    db.commit()
                    self.names = next_names
                    self.people = people
                    self.profiles = tuple(profiles)
                    self.undated = undated
                    self.stamp = stamp

    @staticmethod
    def _put(db, r, now):
        old = db.execute(
            "SELECT id,doc,seen FROM works WHERE k=?", (r["key"],)
        ).fetchone()
        if old:
            prev = json.loads(old[1])
            if not compatible(prev, r):
                return
            r = combine(prev, r)
            if not old[2]:
                now = 0
        doc = json.dumps(r, ensure_ascii=False, separators=(",", ":"))
        if old and doc == old[1]:
            if now:
                db.execute("UPDATE works SET seen=? WHERE id=?", (now, old[0]))
            return
        if old:
            rid = old[0]
            db.execute("UPDATE works SET doc=?,seen=? WHERE id=?", (doc, now, rid))
            db.execute("DELETE FROM texts WHERE rowid=?", (rid,))
        else:
            rid = db.execute(
                "INSERT INTO works(k,doc,seen) VALUES(?,?,?)", (r["key"], doc, now)
            ).lastrowid
        fields = [
            " ".join([r["title"], *r["aliases"]]),
            r["story"],
            " ".join([*r["cast"], r["director"]]),
        ]
        db.execute(
            "INSERT INTO texts(rowid,name,story,people) VALUES(?,?,?,?)",
            (rid, *(" ".join(terms(x)) for x in fields)),
        )

    def search(self, data):
        # A running import leaves the previous committed generation readable.
        if self.stamp is None or not self.writer.locked():
            self.refresh()
        with self.lock, closing(sqlite3.connect(self.path)) as db:
            p = plan(data, self.people)
            raw = norm(p["query"])
            if p["mode"] in ("identify", "details", "track") and raw in self.names:
                p["title"] = p["query"]
            key = norm(p["title"])

            def docs(ids):
                return [
                    json.loads(
                        db.execute(
                            "SELECT doc FROM works WHERE id=?", (rid,)
                        ).fetchone()[0]
                    )
                    for rid in list(dict.fromkeys(ids))[:100]
                ]

            if data.get("key"):
                rows = [
                    json.loads(d)
                    for (d,) in db.execute(
                        "SELECT doc FROM works WHERE k=?", (data["key"],)
                    )
                ]
                return p, [r for r in rows if accepts(r, p)], "id"
            if p["mode"] in ("identify", "details", "track"):
                exact = self.names.get(key, ([], []))[0]
                if exact:
                    return (
                        p,
                        union(r for r in docs(exact) if accepts(r, p))[:5],
                        "title",
                    )
                if key.isascii() and 2 <= len(key) <= 16:
                    ids = [
                        i
                        for matches, bits in self.names.values()
                        if len(bits) == len(key)
                        and all(c in b for c, b in zip(key, bits))
                        for i in matches
                    ]
                    rows = union(r for r in docs(ids) if accepts(r, p))
                    if rows:
                        return p, rows[:5], "initials"
                    pending = [
                        n
                        for n, bits in self.undated.items()
                        if len(bits) == len(key)
                        and all(c in b for c, b in zip(key, bits))
                    ]
                    if len(pending) == 1:
                        p["title"] = pending[0]
                candidates = [
                    i for n, (ids, _) in self.names.items() if typo(n, key) for i in ids
                ]
                return (
                    p,
                    union(r for r in docs(candidates) if accepts(r, p))[:5],
                    "similar",
                )
            if (
                p["mode"] == "discover"
                or p["mode"] == "people"
                or (p["cast"] or p["director"])
                and not p["terms"]
            ):
                if p["mode"] == "people" and not p["cast"] and not p["director"]:
                    return p, [], "people"
                matches = [r for r in self.profiles if accepts(r, p)]
                matches.sort(
                    key=lambda r: (
                        -r["year"] if p["older"] else r["year"],
                        float(r["score"])
                        if re.fullmatch(r"\d+(\.\d+)?", r["score"])
                        else 0,
                        bool(r["story"]),
                    ),
                    reverse=True,
                )
                return p, union(matches[:30])[:5], "filter"
            tokens = sorted(p["terms"])[:90]
            if not tokens:
                return p, [], "clues"
            query = " OR ".join('"' + t + '"' for t in tokens)
            rows = []
            # Require a substantive clue after subtracting names and generic words.
            for (doc,) in db.execute(
                "SELECT w.doc FROM texts JOIN works w ON w.id=texts.rowid "
                "WHERE texts MATCH ? ORDER BY bm25(texts,2,1,1.5) LIMIT 80",
                (query,),
            ):
                r = json.loads(doc)
                if not accepts(r, p):
                    continue
                weight = clue_score(r, p)
                if weight:
                    rows.append((weight, r))
            if not rows:
                return p, [], "clues"
            rows.sort(key=lambda pair: pair[0], reverse=True)
            return p, union(r for n, r in rows if n * 2 >= rows[0][0])[:5], "clues"
