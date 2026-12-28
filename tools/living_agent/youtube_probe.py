"""Explicit PC-only IFrame smoke. Fresh headless browser, no user data or login."""
import contextlib
import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import urllib.request
import websocket

from youtube_gateway import allowed, bridge, clash

ROOT = Path(__file__).resolve().parents[2]
PAGE = ROOT / 'android/app/src/living/assets/ghosten_youtube.html'
VID = 'jNQXAC9IVRw'  # public speech clip, no music
passed = set()
denied = set()


class ProbeServer(http.server.ThreadingHTTPServer):
    def handle_error(self, *_):
        # Edge may cancel speculative connections. No URL or body is logged.
        pass


class Proxy(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_CONNECT(self):
        host, _, port = self.path.partition(':')
        if not allowed(host) or port != '443':
            if any(x in host for x in ('google','ytimg','youtube','doubleclick','ggpht')):
                denied.add(host.split('.')[-2])
            return self.send_error(403)
        switched = False
        try:
            with clash.connect(host) as (s, chain):
                passed.add('media' if host.endswith('.googlevideo.com') else 'player' if host=='www.youtube.com' else 'asset')
                self.send_response(200,'Connection Established')
                self.end_headers()
                switched = True
                bridge(self.connection, s, host, chain, lambda:True, 75)
        except Exception:
            if not switched:
                self.send_error(503)

    def do_GET(self):
        if self.path != '/':
            return self.send_error(404)
        data = PAGE.read_text('utf8').replace('__VIDEO_ID__',VID).replace('__START__','0').replace('__PROBE__','yes').encode()
        self.send_response(200)
        self.send_header('Content-Type','text/html')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def run():
    browser=Path(os.environ['ProgramFiles(x86)'])/'Microsoft/Edge/Application/msedge.exe'
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as temp, ProbeServer(('127.0.0.1',0),Proxy) as server:
        threading.Thread(target=server.serve_forever,daemon=True).start()
        root='http://127.0.0.1:'+str(server.server_port)
        tunnel=os.environ.get('GHOSTEN_LOOPBACK_TEST_PORT')
        endpoint=root
        if tunnel:
            assert tunnel.isdecimal() and 1024 < int(tunnel) < 65536
            endpoint='http://127.0.0.1:'+tunnel
        proc=subprocess.Popen([str(browser),'--headless=new','--mute-audio','--no-first-run',
            '--disable-background-networking','--disable-sync','--disable-quic','--disable-extensions',
            '--disable-component-update','--remote-debugging-port=0','--user-data-dir='+temp,
            '--proxy-server='+endpoint,'--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1',
            '--autoplay-policy=no-user-gesture-required','--window-size=1280,720',root+'/'],
            creationflags=subprocess.CREATE_NO_WINDOW,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        try:
            local=urllib.request.build_opener(urllib.request.ProxyHandler({}))
            debug=Path(temp)/'DevToolsActivePort'
            for _ in range(140):
                if debug.exists():break
                time.sleep(.1)
            port=int(debug.read_text().splitlines()[0])
            pages=json.load(local.open('http://127.0.0.1:%d/json/list'%port,timeout=5))
            page=next(v for v in pages if v['type']=='page')
            ws=websocket.create_connection(page['webSocketDebuggerUrl'],suppress_origin=True,timeout=9,http_no_proxy=['127.0.0.1'])
            try:
                last=None
                stage=0
                scheduled=None
                paused_at=0
                for n in range(52):
                    time.sleep(1)
                    if scheduled:
                        ws.send(json.dumps(dict(id=200+n,method='Runtime.evaluate',params={'expression':scheduled})))
                        scheduled=None
                    ws.send(json.dumps(dict(id=n+1,method='Runtime.evaluate',params={'expression':"typeof snapshot==='function' ? snapshot():[]",'returnByValue':True})))
                    while True:
                        r=json.loads(ws.recv())
                        if r.get('id')==n+1:break
                    state=r['result']['result'].get('value',[])
                    if state!=last: print('seconds',n+1,'snapshot',state,'routes',sorted(passed),flush=True)
                    last=state
                    if state and state[1]:break
                    if not state or not state[5] or not state[6]:
                        continue
                    if stage==0 and state[2]==1 and state[3]>=3 and (tunnel or 'media' in passed):
                        scheduled="remote('pause')"
                        stage=1
                    elif stage==1 and state[2]==2:
                        paused_at=state[3]
                        stage=2
                    elif stage==2 and state[2]==2 and state[3]==paused_at:
                        scheduled="remote('forward');remote('play')"
                        stage=3
                    elif stage==3 and state[2]==1 and state[3]>=paused_at+9:
                        paused_at=state[3]
                        stage=4
                    elif stage==4 and state[2]==1 and state[3]>paused_at:
                        print('verified muted progress, pause, seek and resume')
                        stage=5
                    elif stage==5 and state[2]==0 and state[4]>0 and state[3]>=state[4]-2:
                        print('verified natural end',flush=True)
                        # Repeat the same speech fixture in a fresh player, like a queue transition.
                        scheduled="location.reload()"
                        stage=6
                    elif stage==6 and state[2]==1 and 1<=state[3]<paused_at:
                        print('verified muted next player progress',flush=True)
                        return True
                print('not verified','routes',sorted(passed),'rejected groups',sorted(denied))
                return False
            finally:
                with contextlib.suppress(Exception):ws.send(json.dumps(dict(id=101,method='Browser.close')))
                ws.close()
        finally:
            server.shutdown()
            try: proc.wait(timeout=6)
            except subprocess.TimeoutExpired:proc.terminate();proc.wait(timeout=6)


if __name__=='__main__':
    raise SystemExit(0 if run() else 1)

