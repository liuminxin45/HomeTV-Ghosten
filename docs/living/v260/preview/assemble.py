"""Build a private offline review page from public artwork already on the PC."""
from base64 import b64encode
from pathlib import Path
from io import BytesIO
import hashlib
import json
import os
import re
import tempfile
from fontTools import subset
from fontTools.ttLib import TTFont

here = Path(__file__).resolve().parent
root = here.parents[3]
public = root / 'assets/living'
stage = Path(os.environ['LOCALAPPDATA']) / 'GhostenTV/visuals-stage'
out = Path(tempfile.gettempdir()) / 'GhostenTV/v260-plan'
out.mkdir(parents=True, exist_ok=True)
# The episode, progress and update fields below are mock UI states.
items = [
    ('醉梦', 3, 0.37, '悬疑 · 剧情', '多年后，沈乐水重回拉城。镜头里的旧人，还记得当年那座啤酒厂吗？'),
    ('尚公主', 2, 0.54, '古装 · 爱情', '公主暮晚摇与寒门才子言尚，在动荡的朝局中选择了彼此。'),
    ('绝命毒师', 4, 0.67, '犯罪 · 剧情', '一名化学老师得知自己身患重病，决定给家人留下一笔钱。'),
    ('怪奇物语', 3, 0.22, '科幻 · 悬疑', '一个男孩失踪后，霍金斯镇的孩子们遇见了一位神秘的女孩。'),
    ('甄嬛传', 2, 0.18, '古装 · 剧情', '雍正元年，甄嬛初入紫禁城。宫墙之内，一场看不见的争斗悄然展开。'),
    ('权力的游戏', 5, 0.48, '奇幻 · 剧情', '北境传来异动，维斯特洛的各大家族为铁王座展开角逐。'),
    ('广州风云', 3, 0, '古装 · 商战', '清代广州，林致远与同伴们从一间商行出发，迎向海上风云。'),
    ('隐瞒之事', 4, 0, '悬疑 · 犯罪', '一桩新案牵出十七年前的旧事，池澜开始怀疑自己最亲近的人。'),
    ('聪明镇', 2, 0, '悬疑 · 校园', '小镇用严苛的规则培养优秀学生。平静的校园里藏着什么秘密？'),
    ('唐朝诡事录之长安', 1, 0, '古装 · 悬疑', '先天二年，长安风云骤变，卢凌风与苏无名再度联手。'),
    ('武林外传', 1, 0, '喜剧 · 古装', '郭芙蓉初入江湖便欠下债务，留在了七侠镇的同福客栈。'),
    ('金粉世家', 1, 0, '年代 · 爱情', '二十年代的北平，金燕西与冷清秋相遇。'),
]
wanted = {x[0] for x in items}
def cached(name, kind):
    assert re.fullmatch('[0-9a-f]{64}[.]'+kind, name)
    path = stage / name
    assert not path.is_symlink() and hashlib.sha256(path.read_bytes()).hexdigest() == path.stem
    return path

titles = {}
for fname in json.loads((stage / 'index.json').read_text('utf8'))['records'].values():
    record = json.loads(cached(fname,'json').read_text('utf8'))
    if record['title'] in wanted:
        assert record['title'] not in titles
        titles[record['title']] = record

art,files,works = [],[],[]
def stream(mime, data):
    return 'data:'+mime+';base64,'+b64encode(data).decode('ascii')

def asset(path):
    if path not in files:
        files.append(path)
        mime = 'image/' + {'.jpg':'jpeg','.webp':'webp','.png':'png'}[path.suffix]
        art.append(stream(mime, path.read_bytes()))
    return files.index(path)

# Full-width studies use selected frames of the same work. They do not
# change the catalogue role, imply an official background, or enter the feed.
stills = {'醉梦':'role-87b6f6d86ddc9f199f.png','尚公主':'role-de066e6467730c6f6e.png'}
for name, ep, done, genre, summary in items:
    d = titles[name]
    images = d['images']
    def get(k):
        return asset(cached(images[k], '(?:jpg|webp|png)')) if k in images else -1
    bg = asset(public/stills[name]) if name in stills else (get('hero') if name in ['绝命毒师','怪奇物语','权力的游戏','聪明镇'] else -1)
    people = []
    for person in d['fields'].get('actors','').split(' / '):
        if 'actor.'+person in images and len(people)<5:
            people.append([person, get('actor.'+person)])
    works.append(dict(name=name,year=d['year'],ep=ep,progress=done,genre=genre,summary=summary,
        art=bg,poster=get('poster'),wide=get('landscape'),cast=people,
        stills=[get('still.1.'+str(i)) for i in range(1,6)]))
font = TTFont(public/'titles.otf')
sub = subset.Subsetter()
sub.populate(text=''.join(sorted(wanted)))
sub.subset(font)
font.flavor='woff'
buf=BytesIO()
font.save(buf)
template = (here/'screen.html.in').read_text('utf8')
def safe(data):
    return json.dumps(data, ensure_ascii=False, separators=(',',':')).replace('<',r'\u003c')
credit = (public/'TVmaze.md').read_text('utf8')+'\n'+(public/'noto-license.txt').read_text('utf8')
html = template.replace('%%FONT%%',stream('font/woff',buf.getvalue())).replace('%%ART%%',safe(art)).replace('%%WORKS%%',safe(works)).replace('%%CREDIT%%',safe(credit))
assert '%%' not in html
file = out/'Ghosten-2.6.html'
file.write_text(html,'utf8')
print(file,len(art),file.stat().st_size)
