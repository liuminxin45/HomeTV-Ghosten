"""Build a reproducible, offline selection from the paired public metadata feed.
Only approved public artwork is used. No provider secret or playback links in
assets. Running without --fetch operates entirely on the last local inputs.
"""
import argparse
import concurrent.futures
import hashlib
import io
import json
import os
import re
import sys
import time
import urllib.request
from collections import Counter
from datetime import date, timedelta
from pathlib import Path
from urllib.parse import urlencode

from PIL import Image

BASE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BASE / "tools" / "living_agent"))
import discovery as feed
from film_records import correct
import catalogue_mirror
from pairing import DEFAULT_ROOT

CACHE = Path(os.environ["LOCALAPPDATA"]) / "GhostenTV" / "public-weekly"
ASSETS = BASE / "assets/living"
LIMIT = 720
GENRES = {16:"动画",99:"纪录片",10764:"真人秀",10767:"综艺",10751:"家庭",878:"科幻",
          10765:"科幻",9648:"悬疑",80:"犯罪",36:"历史",12:"冒险",14:"奇幻",10749:"爱情",
          35:"喜剧",28:"动作",10759:"动作冒险",18:"剧情",53:"惊悚",27:"恐怖",37:"西部",
          10768:"战争",10752:"战争",10402:"音乐",10762:"儿童",10766:"连续剧",10770:"电视电影"}

def safe(r, today):
    if not r or r.get("kind") not in ("film", "series"):
        return False
    try:
        first = date.fromisoformat(r.get("premiere") or f"{r['year']}-01-01")
        if first > today or first.year != r["year"] or not r.get("text"):
            return False
        if not re.search(r"[\u3400-\u9fff]",r["text"]):
            return False
        if r.get("label") == "TMDB" and r.get("votes",0) < 100:
            return False
        if not 7 <= float(r.get("score") or 0) <= 10:
            return False
        catalogue_mirror.public.validate(feed.encode(dict(v=1,day=today.isoformat(),items=[r])))
        return True
    except (AttributeError,TypeError,KeyError,ValueError):
        return False

def windows(today):
    for delta, end, pages in ((1,0,13),(4,2,9),(80,5,5)):
        since = date(today.year-delta,1,1)
        until = today if not end else date(today.year-end,12,31)
        for kind in ("movie","tv"):
            for page in range(1,pages+1):
                yield kind,since,until,page,{}
            for key in ({"with_original_language":"zh|cn"},{"with_genres":"99"},
                        {"with_genres":"16"},{"with_runtime.lte":40} if kind=="movie" else {"with_genres":"10764|10767"}):
                for page in range(1,3 if not end else 2):
                    yield kind,since,until,page,key

def get_page(job,token,today):
    kind,start,end,page,extra=job
    field = "primary_release_date" if kind=="movie" else "first_air_date"
    params={"language":"zh-CN","include_adult":"false","sort_by":"vote_average.desc",
            field+".gte":start.isoformat(), field+".lte":end.isoformat(),"vote_count.gte":100,
            "vote_average.gte":7 if start.year>=today.year-4 else 7.9, "page":page,**extra}
    url="https://api.themoviedb.org/3/discover/"+kind+"?"+urlencode(params)
    source=feed.read(url,headers={"Authorization":"Bearer "+token})
    for obj in source["results"]:
        if obj.get("adult") or not obj.get("poster_path") or obj.get("video"):
            continue
        tags=[s for gid,s in GENRES.items() if gid in obj.get("genre_ids",[])]
        if "with_runtime.lte" in extra: tags.insert(0,"短片")
        if "真人秀" in tags:tags.insert(0,"综艺")
        raw=feed.card("tmdb."+kind+"."+str(obj["id"]), obj.get("title") or obj.get("name"),
            obj.get("release_date") or obj.get("first_air_date"), "film" if kind=="movie" else "series",
            " / ".join(tags[:3]),obj.get("overview"),"https://image.tmdb.org/t/p/w500"+obj["poster_path"],
            "https://image.tmdb.org/t/p/w1280"+obj["backdrop_path"] if obj.get("backdrop_path") else "",
            score=str(round(obj["vote_average"],1)),label="TMDB",votes=int(obj["vote_count"]),
            area=obj.get("original_language"),original=feed.clean(obj.get("original_title") or obj.get("original_name")))
        if safe(raw,today):yield raw

def fetch(today):
    token=feed.read_token(DEFAULT_ROOT)
    if not token:raise ValueError("no paired metadata provider")
    rows={}; failed=Counter()
    def batch(job):
        for n in (1,2):
            try:
                if isinstance(job,tuple):return list(get_page(job,token,today))
                return [r for r in feed.china(job,1) if safe(r,today)]
            except Exception as ex:
                if n==2:failed[type(ex).__name__]+=1
                else: time.sleep(1)
        return []
    live=feed.read_snapshot(DEFAULT_ROOT)
    for row in live["items"]:
        if safe(row,today):rows[row["id"]]=row
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        for group in pool.map(batch,[1,2,3,4,*windows(today)]):
            for r in group:
                old=rows.get(r["id"])
                if old:
                    if "短片" in r["genre"] or len(r["genre"])>len(old.get("genre","")):
                        old["genre"]=r["genre"]
                    continue
                rows[r["id"]]=r
    print("candidate count",len(rows),"source faults",failed,Counter(i["year"] for i in rows.values()).most_common(7))
    if len(rows)<LIMIT:raise ValueError("insufficient public catalogue, retaining the last package")
    path=CACHE/"eligible.json"
    temp=path.with_suffix(".next")
    temp.write_bytes(feed.encode(dict(day=today.isoformat(),items=list(rows.values()))))
    temp.replace(path)


def candidates(rows,today,live):
    """Prefer fresh, well-rated releases; preserve series, languages and shorter works."""
    used=set(); buckets=[[],[],[]]
    def score(r):
        return (r["id"] in live, bool(re.search("[\u4e00-\u9fff]",r["title"])),
                feed.weight(r.get("score"),r.get("votes",500)), r["id"])
    for row in sorted(rows,key=score,reverse=True):
        if not safe(row,today): continue
        ids={(str(n).casefold().strip(),row["year"],row["kind"]) for n in
             (row["title"],row.get("original")) if n}
        if ids & used:continue
        used.update(ids)
        bucket=0 if row["year"]>=today.year-1 else 1 if row["year"]>=today.year-4 else 2
        buckets[bucket].append(row)
    ranked=[];rest=[]
    for group,size in zip(buckets,(408,216,96)):
        def special(r):
            return (r['id'] in live or r.get("area") in ("cn","zh","大陆","香港","台湾")
                    or re.search("综艺|短片|纪录",r["genre"]) is not None)
        ordered=[r for r in group if special(r)]
        for kind in ("film","series"):
            remaining=[r for r in group if not special(r) and r['kind']==kind]
            ordered+=remaining[:max(0,size//2-sum(i['kind']==kind for i in ordered))]
        chosen={r["id"] for r in ordered[:size]}
        selected=[r for r in group if r['id'] in chosen]
        other=[r for r in group if r['id'] not in chosen]
        ranked.extend(selected+other[:size-len(selected)])
        rest.extend(other[size-len(selected):])
    return ranked+rest

def artwork(r,role,online):
    """Bounded ingest into the app's WebP raster cache. No redirects or private hosts."""
    url=feed.photo(r.get(role))
    if not url:return None
    if role=="poster" and url.startswith("https://image.tmdb.org/t/p/w500/"):
        url=url.replace("/w500/","/w342/")
    key=hashlib.sha256((role+url).encode()).hexdigest()
    file=CACHE/(key+".webp")
    if file.is_file():
        try:
            with Image.open(file) as img:
                if img.format=="WEBP":
                    img.load()
                    return file
        except (ValueError,OSError):pass
    if not online:return None
    for n in range(2):
        try:
            req=urllib.request.Request(url,headers={"User-Agent":feed.UA})
            with urllib.request.build_opener(feed.Direct()).open(req,timeout=8) as reply:
                data=reply.read(4_194_305)
            if len(data)>4_194_304:return None
            with Image.open(io.BytesIO(data)) as img:
                if img.format not in ('JPEG','WEBP','PNG') or img.width*img.height>14_000_000:return None
                ratio=img.width/img.height
                if role=="poster":
                    if not (.55<=ratio<=.82 and img.width>=184):return None
                    bounds=(342,560)
                else:
                    if not (1.61<=ratio<=2.02 and img.width>=1200):return None
                    bounds=(1280,780)
                img.thumbnail(bounds,Image.Resampling.LANCZOS)
                img=img.convert("RGB")
                tmp=file.with_suffix(f".{id(r)}.new")
                img.save(tmp,format="WEBP",quality=78 if role=="poster" else 69,method=4)
                tmp.replace(file)
            return file
        except (ValueError,OSError,Image.DecompressionBombError):
            if not n:time.sleep(.45)
    return None

def credits(row,token):
    filename=CACHE/(row["id"]+".cast.json")
    if not filename.exists() and token and row['id'].startswith('tmdb.') and not row.get('cast'):
        try:
            item=dict(row)
            feed.enrich(item,token)
            info=dict(id=row['id'],year=row['year'],kind=row['kind'],title=row['title'])
            for name in ("cast","roles","faces"):
                if item.get(name):info[name]=item[name]
            if not safe(item,date.today()):return
            filename.write_bytes(feed.encode(info))
        except Exception:return
    if filename.exists():
        info=json.loads(filename.read_bytes())
        if all(row[k]==info[k] for k in ("id","year","kind","title")):
            row.update(info)
    if row.get("cast"):
        row["cast"]=row["cast"][:32]
        row["roles"]={k:v for k,v in row.get("roles",{}).items() if k in row['cast'][:16] and v}
        row["faces"]={k:v for k,v in row.get("faces",{}).items() if k in row['cast'][:8] and v}

def prepare(online):
    doc=json.loads((CACHE/"eligible.json").read_bytes())
    today=date.fromisoformat(doc["day"])
    live={r["id"] for r in feed.read_snapshot(DEFAULT_ROOT)["items"]}
    ordered=candidates(doc["items"],today,live)
    token=feed.read_token(DEFAULT_ROOT) if online else None
    picked=[]
    with concurrent.futures.ThreadPoolExecutor(5) as pool,concurrent.futures.ThreadPoolExecutor(2) as actors:
        pos=0
        while len(picked)<LIMIT and pos<len(ordered):
            group=ordered[pos:pos+min(40,LIMIT-len(picked))]
            pos+=len(group)
            for r,poster in zip(group,pool.map(lambda m:artwork(m,"poster",online),group)):
                if poster is not None:
                    actors.submit(credits,r,token)
                    picked.append((r,poster))
            print("posters",len(picked),"/",LIMIT)
        if len(picked)<LIMIT: raise ValueError("not enough decoded posters")
        wide=[(r["id"],r) for r,p in picked if r.get("hero") and
              (r["year"]>=today.year-1 and float(r["score"])>=7.5 or r['id'] in live)][:232]
        backgrounds=dict(zip((k for k,r in wide),pool.map(lambda j:artwork(j[1],"hero",online),wide)))
    print("landscape",sum(bool(v) for v in backgrounds.values()),"with cast",sum(bool(r.get("cast"))for r,_ in picked))
    doc["items"]=[dict(info=r,poster=p.name,hero=backgrounds[r['id']].name if backgrounds.get(r["id"]) else "") for r,p in picked]
    (CACHE/"prepared.json").write_bytes(feed.encode(doc))


def emit():
    snapshot=json.loads((CACHE/"prepared.json").read_bytes())
    today=date.fromisoformat(snapshot["day"])
    assert len(snapshot["items"])==LIMIT
    atlas=Image.new("RGB",(30*48,24*72))
    items=[];files={};keys=set()
    for slot,item in enumerate(snapshot["items"]):
        row=feed.fit_public(correct(dict(item["info"])), today)
        assert safe(row,today) and row["id"] not in keys
        keys.add(row["id"])
        for role in ("poster","hero"):
            filename=item[role]
            if not filename:continue
            assert re.fullmatch("[a-f0-9]{64}\.webp",filename)
            p=CACHE/filename
            with Image.open(p) as im:
                im.load()
                assert im.format=="WEBP" and (im.width>=184 if role=="poster" else im.width>=1200)
                if role=="poster":
                    # 2:3 preview of this exact cover with the same centre-fit as the rail.
                    from PIL import ImageOps
                    tile=ImageOps.fit(im,(48,72),Image.Resampling.LANCZOS)
                    atlas.paste(tile,(slot%30*48,slot//30*72))
            files[row[role]]=p
        items.append(row)
    assert len(items)==LIMIT
    assets={}
    for key,p in files.items():
        data=p.read_bytes()
        name="week-"+hashlib.sha256(data).hexdigest()[:24]+".webp"
        assets[key]=name
        if not (ASSETS/name).is_file() or (ASSETS/name).read_bytes()!=data:
            (ASSETS/name).write_bytes(data)
    buf=io.BytesIO()
    atlas.save(buf,format="WEBP",quality=72,method=5)
    manifest=feed.encode(dict(v=1,day=today.isoformat(),items=items,art=assets))
    size=sum((ASSETS/name).stat().st_size for name in set(assets.values()))+len(manifest)+len(buf.getvalue())
    if size>61*1024*1024:raise ValueError("weekly bundle exceeds release budget")
    for file,data in (("weekly-atlas.webp",buf.getvalue()),("weekly.json",manifest)):
        tmp=ASSETS/(file+".next")
        tmp.write_bytes(data)
        tmp.replace(ASSETS/file)
    print("bytes",size,"manifest",len(manifest),"covers",len(items),"assets",len(set(assets.values())))
    print("year ranges",Counter(min((today.year-x["year"])//2,3) for x in items),min(x['year'] for x in items),max(x['year'] for x in items))
    print(Counter(r["kind"] for r in items))

if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("--fetch",action="store_true")
    parser.add_argument("--pack-only",action="store_true")
    opt=parser.parse_args()
    CACHE.mkdir(exist_ok=True,parents=True)
    if opt.fetch:fetch(date.today())
    if not opt.pack_only:prepare(opt.fetch)
    emit()
