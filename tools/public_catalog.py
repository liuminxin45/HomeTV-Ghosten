"""Build the display-only public title and cover index used by the living flavor.

Run from the project root with python tools/public_catalog.py --year 2026.
Only fixed public category pages are requested. No private titles are inputs.
"""
import argparse
import datetime
import gzip
import json
import re
import time
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import urlopen


def requests(year):
    for cat, count in ((2, 16), (1, 10), (3, 9), (4, 9)):
        for page in range(1, count + 1):
            yield dict(catid=cat, rank="rankhot", size=50, pageno=page)
    for cat in (2, 1):
        for page in range(1, 7):
            yield dict(catid=cat, rank="rankpoint", size=50, pageno=page)
    for y in (year, year - 1):
        for cat, count in ((2, 14 if y == year else 21), (1, 11 if y == year else 14), (3, 7), (4, 11)):
            for page in range(1, count + 1):
                yield dict(catid=cat, rank="rankhot", size=50, pageno=page, year=y)


def get(query):
    url = "https://api.web.360kan.com/v1/filter/list?" + urlencode(query)
    for attempt in range(3):
        try:
            with urlopen(url, timeout=10) as response:
                data = json.load(response)
            if not data.get("data") and data.get("errno") == 0:
                return []
            return data["data"]["movies"]
        except (OSError, ValueError, TypeError, KeyError):
            if attempt == 2:
                raise
            time.sleep(2 ** attempt)


def index(year):
    items = {}
    for i, query in enumerate(requests(year)):
        if i:
            time.sleep(0.25)
        cat = query["catid"]
        rows = get(query)
        print(i + 1, query, len(rows), len(items), flush=True)
        for row in rows:
            title = row.get("title", "").strip()
            ident = row.get("id", "")
            if not re.fullmatch(r"[a-zA-Z0-9_-]{3,64}", ident):
                continue
            if not title or len(title) > 80 or re.search(r"https?://|www\.|[<>\x00-\x1f]", title, re.I):
                continue
            date = str(row.get("year") or row.get("pubdate") or "")[:4]
            if not re.fullmatch(r"(?:19|20)\d\d", date):
                date = ""
            covers = (row.get(k, "") for k in ("cdnvcover", "cdncover"))
            picture = next((match[1] for value in covers if value and
                            (match := re.fullmatch(r"(?:https?:)?//((?:p[0-9]*|p\.ssl|hao[0-9]+)\.qhimg\.com/[a-zA-Z0-9_./-]+)", value))), "")
            key = (cat, ident)
            if key not in items or (picture and not items[key][-1]):
                items[key] = [cat, ident, title, date, picture]
    if min(sum(1 for item in items.values() if item[0] == c and item[-1]) for c in range(1, 5)) < 100:
        raise ValueError("Insufficient public coverage, leaving previous catalog intact")
    return list(items.values())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--year", type=int, default=datetime.date.today().year)
    args = parser.parse_args()
    output = Path(__file__).resolve().parents[1] / "assets/living/public_catalog.json.gz"
    data = index(args.year)
    raw = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    packed = gzip.compress(raw, mtime=0)
    print(f"{len(data)} entries, {len(packed)} bytes")
    output.write_bytes(packed)
