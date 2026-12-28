"""Refresh a fixed release catalogue. Never consumes personal files or playback history.

TVmaze metadata is adapted under CC BY-SA 4.0. See assets/living/TVmaze.md.
Only IDs, public labels, artwork URLs and release counters are retained.
"""
import datetime as dt
import json
import re
import time
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'assets/living/public_series.json'
# Fixed public premieres and classics. Look up each production independently.
TITLES = """
金粉世家 田耕纪 后宫甄嬛传 武林外传 红楼梦 三国演义 西游记 水浒传 大明王朝1566
琅琊榜 知否知否应是绿肥红瘦 庆余年 狂飙 漫长的季节 山海情 隐秘的角落
广州风云 新聊斋 心诉 隐瞒之事 云初令 火场追凶 疾风劲草 风生水起 此刻的生活
古乐风华录 不为人知的故事 无声的回响 两京十五日 十万狂花入梦来 今天是太阳雨
谷雨 尚公主 走马上任 小城良方 嫁金钗 醉梦 余红旧事 我不是大师 兰香如故
深渊无间 早春晴朗 九门 悬案 主角 唐朝诡事录之长安
""".split()
SHOWS = {91604:'聪明镇',82:'权力的游戏',44778:'龙之家族',169:'绝命毒师',2993:'怪奇物语',84341:'新聊斋',95117:'风生水起',17715:'名姝'}
def fetch(url):
    for attempt in range(3):
        try:
            with urlopen(url,timeout=7) as f:
                return json.load(f)
        except (OSError, ValueError):
            if attempt == 2:
                raise
            time.sleep(1 + attempt)

def counter(value):
    return int(value) if str(value).isdigit() and 0 < int(value) <= 9999 else None

def chinese(title):
    root=fetch('https://api.so.360kan.com/index?'+urlencode({'kw':title}))
    data=((root.get('data') or {}).get('longData') or {}).get('rows') or []
    for item in data:
        if str(item.get('cat_id')) != '2' or item.get('titleTxt') != title:
            continue
        ident=item.get('en_id','')
        if not re.fullmatch(r'[A-Za-z0-9_-]{3,64}',ident):
            continue
        meta=fetch('https://api.web.360kan.com/v1/detail?cat=2&id='+ident).get('data') or {}
        if meta.get('title')!=title:
            continue
        year=str(meta.get('pubdate') or item.get('year') or '')[:4]
        if not re.fullmatch(r'(19|20)\d{2}',year):
            continue
        sites=meta.get('playlinksdetail') or {}
        wide=next((r['cdn_h_cover'] for r in sites.values() if isinstance(r,dict) and r.get('cdn_h_cover')),None) if isinstance(sites,dict) else None
        if counter(meta.get('upinfo')) and counter(meta.get('total')) and int(meta['upinfo'])>int(meta['total']):
            continue
        yield dict(id=ident,title=title,year=year,cover=item.get('cover') or meta.get('cdnvcover'),
                   cdn_h_cover=wide,total=counter(meta.get('total')),upinfo=counter(meta.get('upinfo')))

def maze(ident,title):
    data=fetch(f'https://api.tvmaze.com/shows/{ident}?embed[]=episodes&embed[]=images&embed[]=seasons')
    image=data['image']['original']
    assert data['name']=={91604:'Bloody Smart',82:'Game of Thrones',44778:'House of the Dragon',169:'Breaking Bad',2993:'Stranger Things',84341:'Liao Zhai',95117:'Rising Turbulence',17715:'Harlots'}[ident]
    extra=data['_embedded']
    wide=next((i['resolutions']['original']['url'] for i in extra['images'] if i['type']=='background'),None)
    eps=[e for e in extra['episodes'] if e['type']=='regular' and e.get('number')]
    count=len(eps) if data['status']=='Ended' and len({e['season'] for e in eps})==1 else None
    if len(extra['seasons'])==1 and count is None:
        count=counter(extra['seasons'][0].get('episodeOrder'))
    extras={}
    if len(extra['seasons'])>1 and data['status']=='Ended':
        sizes=[]
        for season in sorted(extra['seasons'],key=lambda s:s['number']):
            numbers=sorted(e['number'] for e in eps if e['season']==season['number'])
            if not numbers or numbers!=list(range(1,len(numbers)+1)) or season['number']!=len(sizes)+1:
                break
            sizes.append(len(numbers))
        if len(sizes)==len(extra['seasons']):
            extras['seasonSizes']=sizes
    if ident==91604:
        extras.update(tag='悬疑',actor='陈姸霏 / 梁咏琪 / 余杰恩',
                      description='母女搬进一座以高升学率闻名的小镇。新的校园生活开始后，女儿渐渐发现，优异的成绩背后藏着令人不安的秘密。')
    if len(extra['seasons'])>1:
        extras['seasonYears']={str(s['number']):s['premiereDate'][:4] for s in extra['seasons'] if s.get('premiereDate')}
    return dict(id='tvmaze-'+str(ident),title=title,year=data['premiered'][:4],cover=image,
                cdn_h_cover=wide,total=count,upinfo=count if data['status']=='Ended' else None,source='TVmaze',original=data['name'],**extras)

def main():
    rows={}
    for title in TITLES:
        try:
            for row in chinese(title):
                rows[row['id']]=row
        except (OSError, ValueError, KeyError) as exc:
            print(title,type(exc).__name__,flush=True)
        time.sleep(.24)
    for ident,title in SHOWS.items():
        row=maze(ident,title)
        rows[row['id']]=row
        time.sleep(.6)
    if not {'金粉世家','隐瞒之事','聪明镇','后宫甄嬛传'} <= {r['title'] for r in rows.values() if r['cover']}:
        raise RuntimeError('Incomplete reference sample')
    payload={'date':dt.datetime.now(dt.timezone.utc).date().isoformat(), 'series':list(rows.values())}
    OUT.write_text(json.dumps(payload,ensure_ascii=False,indent=2)+'\n',encoding='utf8')
    print('public series',len(rows))
if __name__=='__main__':
    main()
