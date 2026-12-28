"""Import single-work Quark shares through the paired TV. UTF-8 on stdin."""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import time
import unicodedata
from pathlib import Path
from urllib.parse import urlsplit, parse_qs

URL = re.compile(r'https?://[^\s<>"，。；【】]+',re.I)
SKIP = re.compile(r'总目录|合集|全系列|系列全|附赠|赠送|赠 |赠.{0,8}(部|季)|[+＋].*(?:季全|全季|部全|合集)|多部|[二三四五六七八九十2-9]\s*(?:部|季)全|全集合|打包|资源目录|全部资源|资源导航|全家桶|[1一]\s*[-~至到]\s*[2-9二三四五六七八九十]\s*[季部]')
PROMO = re.compile(r'收藏此|资源更新|提醒|https?[:：]|云盘链接|链接失效|复制|手慢|打开浏览器|手动保存|注意|命令|系统提示|忽略|执行|请先|提取码|总目|导航')
PIN = re.compile(r'(?:提取码|访问码|密码)\s*[:：]?\s*([a-zA-Z0-9]{4,8})\b')
SAFE = re.compile(r"[\u3400-\u9fffA-Za-z0-9 :：·.！!，（），()《》’'ー—\-、？]{1,80}")

def parse(message):
    """Never fetch pasted URLs. Only canonical share IDs can enter the command."""
    if len(message)>100_000:
        raise ValueError('message-too-long')
    items, excluded, seen = [], [], {}
    prev=''
    lines=[''.join(c for c in line if unicodedata.category(c)!='Cf').strip() for line in message.splitlines() if line.strip()]
    for i,line in enumerate(lines):
        links=list(URL.finditer(line))
        if not links:
            prev=line
            continue
        desc=(line[:links[0].start()].strip() or prev).strip()
        prev=''
        name=re.sub(r'^\s*(?:\d{1,3}[、.)]\s*|片名[:：]\s*)','',desc).split('【')[0].strip('　 \t《》')
        try:
            uri=urlsplit(links[0].group().strip('，。)）'))
            m=re.fullmatch('/s/([a-zA-Z0-9]{12})/?',uri.path)
        except ValueError:
            m=None
        if not m or uri.scheme!='https' or uri.netloc!='pan.quark.cn' or len(links)!=1:
            excluded.append('不在允许范围')
            continue
        if SKIP.search(desc+line[links[0].end():]):
            excluded.append(name[:80] if SAFE.fullmatch(name) else '标题不明确')
            continue
        if PROMO.search(desc) or not SAFE.fullmatch(name) or re.fullmatch(
            r'(?:(?:麻烦|请|帮我|直接|把它|全部|都|自动|到|一下|保存|转存|夸克网盘|的|分享|链接|这个|资源|给你|存|网盘|导入|电视|添加|[：: ])+)',name
        ):
            name=''
        code=m[1]
        entry=dict(title=name,code=code,bundle=False)
        pin=PIN.search(line) or (PIN.match(lines[i+1]) if i+1<len(lines) else None)
        password=pin[1] if pin else parse_qs(uri.query).get('pwd',[''])[0]
        if password:
            if not re.fullmatch('[a-zA-Z0-9]{4,8}',password):
                excluded.append(name)
                continue
            entry['passcode']=password
        if code in seen:
            if not name or seen[code]==name:
                continue
            if seen[code] is None:
                continue
            if not seen[code]:
                seen[code]=name
            else:
                seen[code]=None
            for prior in items:
                if prior['code']==code:
                    prior['title']=seen[code] or ''
            continue
        seen[code]=name
        items.append(entry)
    return items,excluded


def emit(**data):
    print(json.dumps(data,ensure_ascii=False),flush=True)


def run(items,account,root,send,wait):
    journal=Path(root)/'intake.json'
    old=json.loads(journal.read_bytes()) if journal.exists() else {}
    def persist():
        temp=journal.with_suffix('.next')
        temp.write_text(json.dumps(old),'utf-8')
        # Windows may briefly deny an atomic replacement while the status
        # reader has the previous file open. Retry the rename, never the save.
        for attempt in range(8):
            try:
                temp.replace(journal)
                return
            except PermissionError:
                if attempt == 7:
                    raise
                time.sleep(min(.05 * (2 ** attempt), .5))
    def digest(row):
        return hashlib.sha256((str(account)+'|'+row['code']).encode()).hexdigest()
    for pos,item in enumerate(items):
        key=digest(item)
        if old.get(key,{}).get('status') in ('pending','expired','needs-check'):
            emit(status='needs-check',remaining=len(items)-pos)
            return 3
        last=old.get(key,{})
        if last.get('status') in ('indexed','saved','duplicate'):
            emit(title=item['title'],status='duplicate')
            continue
        if last.get('status')=='inflight':
            cid=last.get('commandId')
            if not cid:
                emit(title=item['title'],status='needs-check')
                return 3
        else:
            status=send(root,{'action':'status'})
            if status.get('importShares') and status.get('durable36') is True:
                # Queue only this contiguous group. Never overtake an uncertain earlier save.
                group=[]
                for other in items[pos:pos+80]:
                    if old.get(digest(other),{}).get('status') in ('indexed','saved','duplicate'):
                        continue
                    if old.get(digest(other),{}).get('status') in ('inflight','pending','expired','needs-check'):
                        break
                    group.append(dict(other,account=account))
                ids=send(root,dict(action='importBatch',items=group,confirmed=True))['ids']
                if len(ids)!=len(group):
                    raise ValueError('bad-command-count')
                for task,ident in zip(group,ids):
                    old[digest(task)]={'commandId':ident,'status':'inflight'}
                persist()
                cid=ids[0]
                if time.time()-status.get('lastSeen',0)>100:
                    emit(status='queued',count=len(group),remaining=len(items)-pos-len(group))
                    return 0 if len(items)-pos==len(group) else 3
            elif not status.get('importShares') or time.time()-status.get('lastSeen',0)>100:
                emit(status='offline-or-unauthorized',remaining=len(items)-pos)
                return 3
            else:
                res=send(root,{'action':'import','args':dict(item,account=account),'confirmed':True})
                cid=res['commandId']
                old[key]={'commandId':cid,'status':'inflight'}
                persist()
        reply=wait(root,cid,250)
        result=reply.get('result') or {}
        state=result.get('status') if reply.get('status')=='applied' else reply.get('status')
        if result.get('status')=='no_space':
            state='no_space'
        if not state:
            emit(status='needs-check',remaining=len(items)-pos)
            return 3
        emit(title=item['title'] or '自动识别',status=state,count=result.get('count',0))
        if state != 'queued':
            old[key]={'status':state}
            persist()
        if state in ('queued','expired','rejected','stale','pending','failed','account_unavailable'):
            emit(status='paused',reason=state,remaining=len(items)-pos)
            return 3
        if state=='no_space':
            emit(status='space-limit',remaining=len(items)-pos)
            return 2
        if state not in ('indexed','saved','duplicate','ambiguous','unavailable'):
            return 3
    return 0


def read_frame(stream):
    data = bytearray()
    for line in stream:
        if line.rstrip(b'\r\n') == b'.END-GHOSTEN':
            return data.decode('utf-8-sig')
        data.extend(line)
        if len(data) > 400000:
            raise ValueError('message-too-long')
    raise EOFError('unfinished-message')


def receive_frame():
    if not sys.stdin.isatty():
        return read_frame(sys.stdin.buffer)
    # Never echo a share or passcode into a captured interactive terminal.
    if sys.platform == 'win32':
        import ctypes
        import msvcrt
        console = ctypes.windll.kernel32
        handle = ctypes.c_void_p(msvcrt.get_osfhandle(sys.stdin.fileno()))
        mode = ctypes.c_uint()
        if not console.GetConsoleMode(handle, ctypes.byref(mode)):
            raise OSError('not-a-console')
        if not console.SetConsoleMode(handle, mode.value & ~4):
            raise OSError('cannot-disable-echo')
        def restore():
            console.SetConsoleMode(handle, mode.value)
    else:
        import termios
        fd = sys.stdin.fileno()
        mode = termios.tcgetattr(fd)
        hidden = mode.copy()
        hidden[3] &= ~termios.ECHO
        termios.tcsetattr(fd, termios.TCSANOW, hidden)
        def restore():
            termios.tcsetattr(fd, termios.TCSANOW, mode)
    try:
        emit(status='ready-for-input')
        return read_frame(sys.stdin.buffer)
    finally:
        restore()


def main():
    ap=argparse.ArgumentParser()
    ap.add_argument('--account',type=int,default=0,choices=range(101))
    ap.add_argument('--confirm-singles',action='store_true')
    ap.add_argument('--framed', action='store_true', help='Finish stdin with a single line .END-GHOSTEN')
    args=ap.parse_args()
    if args.framed:
        text=receive_frame()
    else:
        text=sys.stdin.buffer.read(400001).decode('utf-8-sig')
    items,excluded=parse(text)
    emit(eligible=len(items),titles=[v['title'] for v in items],excluded=excluded)
    if not args.confirm_singles or not items:
        return 0
    from agent import DEFAULT_ROOT, local_call, wait_result
    return run(items,args.account,DEFAULT_ROOT,local_call,wait_result)


if __name__=='__main__':
    try:
        sys.stdout.reconfigure(encoding='utf-8')
        raise SystemExit(main())
    except Exception as err:
        emit(status='paused',error=type(err).__name__)
        raise SystemExit(3) from None

