"""Refresh the fixed set of public movie records and original poster files.

Only the public IMDb IDs below are queried. No library data is read.
"""
import json
import re
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.request import urlopen

ASSETS = Path(__file__).resolve().parents[1] / 'assets/living'
FILMS = {
    'tt1527788': ('孤胆特工', 'The Man from Nowhere', 2010),
    'tt1230385': ('黄海', 'The Yellow Sea', 2010),
    'tt1646959': ('金福南杀人事件始末', 'Bedevilled', 2010),
    'tt9535950': ('姐姐', 'No Mercy', 2019),
    'tt2969522': ('蒙太奇', 'Montage', 2013),
    'tt0281718': ('朋友', 'Friend', 2001),
    'tt2070649': ('熔炉', 'Silenced', 2011),
    'tt11177112': ('神之一手：鬼手篇', 'The Divine Move 2: The Wrathful', 2019),
    'tt2082221': ('与犯罪的战争：坏家伙的全盛时代', 'Nameless Gangster: Rules of the Time', 2012),
    'tt1190539': ('追击者', 'The Chaser', 2008),
    'tt0189219': ('小城之春', 'Spring in a Small Town', 1948),
}

POSTER = re.compile(r'https://m\.media-amazon\.com/images/M/MV5[A-Za-z0-9_-]+@{1,2}\._V1_\.jpg')


def fetch(url, limit):
    for attempt in range(3):
        try:
            with urlopen(url, timeout=15) as response:
                data = response.read(limit + 1)
                if response.geturl() != url or len(data) > limit:
                    raise ValueError('Unexpected response')
                return data
        except OSError:
            if attempt == 2:
                raise
            time.sleep(1 + attempt)


def movie(ident):
    title, original, year = FILMS[ident]
    raw = fetch(f'https://v3.sg.media-imdb.com/suggestion/t/{ident}.json', 256 * 1024)
    record = next((r for r in json.loads(raw)['d'] if r['id'] == ident), None)
    if not record or (record['qid'], record['l'], record['y']) != ('movie', original, year):
        raise ValueError(f'Movie identity mismatch for {ident}')
    image = record['i']
    url = image['imageUrl']
    if not POSTER.fullmatch(url) or not 0 < image['width'] < image['height']:
        raise ValueError(f'Invalid portrait URL or size for {ident}')
    data = fetch(url, 10 * 1024 * 1024)
    if not data.startswith(b'\xff\xd8\xff') or not data.rstrip().endswith(b'\xff\xd9'):
        raise ValueError(f'Incomplete JPEG for {ident}')
    return dict(title=title, id=ident, year=str(year), source='IMDb', cover=url, original=original), data


def main():
    with ThreadPoolExecutor(max_workers=4) as pool:
        movies = list(pool.map(movie, FILMS))
    for item, data in movies:
        (ASSETS / f"movie-{item['id']}.jpg").write_bytes(data)
    payload = {'movies': [item for item, _ in movies]}
    (ASSETS / 'public_movies.json').write_text(
        json.dumps(payload, ensure_ascii=False, indent=2) + '\n', encoding='utf8')
    print('public movies', len(movies))


if __name__ == '__main__':
    main()
