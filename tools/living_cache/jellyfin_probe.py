"""Isolated Jellyfin client compatibility experiment. No LAN service or account.
Only a synthetic, silent, fully published fixture is in scope. The optional
client lives in a test environment, never in the TV/PC agent dependencies.
"""
import hashlib
import http.client
import io
import json
import re
import secrets
import subprocess
import tempfile
import threading
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

import nas_cache as cache


class ReadOnly(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, data=None):
        buf = json.dumps(data).encode() if data is not None else b""
        self.send_response(status)
        self.send_header("Content-Type","application/json")
        self.send_header("Content-Length",str(len(buf)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(buf)

    def do_GET(self):
        server = self.server
        auth = self.headers.get("Authorization","")
        tokens = re.findall(r'(?:^MediaBrowser |,\s*)Token="([a-f0-9]{64})"',auth)
        if not server.enabled or len(tokens)!=1 or not secrets.compare_digest(tokens[0],server.secret):
            return self.reply(401)
        path = urlsplit(self.path).path
        user = "/Users/" + server.user
        entry = server.cache.lookup(key=server.media)
        if entry.get("state") != "ready":
            return self.reply(404)
        if path == user+"/Views":
            return self.reply(200, {"Items":[{"Name":"Fixture","Id":"f"*32,"Type":"CollectionFolder"}],
                                    "TotalRecordCount":1})
        if path == user+"/Items":
            return self.reply(200,{"Items":[server.item],"TotalRecordCount":1})
        if path == user+"/Items/"+server.item["Id"]:
            return self.reply(200, server.item)
        if path != "/Videos/"+server.item["Id"]+"/stream":
            return self.reply(404)
        with server.cache.media(server.media,None) as (stream,pos,size,mime):
            interval = self.headers.get("Range")
            try:
                start,count=cache.interval(interval,size)
            except cache.Problem:
                return self.reply(416)
            self.send_response(206 if interval else 200)
            self.send_header("Content-Type",mime)
            self.send_header("Accept-Ranges","bytes")
            self.send_header("Content-Length",str(count))
            if interval:
                self.send_header("Content-Range","bytes %d-%d/%d"%(start,start+count-1,size))
            self.end_headers()
            stream.seek(pos+start)
            while count and server.enabled and self.command != "HEAD":
                data = stream.read(min(count,65536))
                if not data:
                    return
                self.wfile.write(data)
                count -= len(data)

    do_HEAD = do_GET

    def do_POST(self):
        self.reply(405)

    do_DELETE = do_POST


class Response(io.BytesIO):
    status=200
    def getheader(self,name,default=None):
        return {"Content-Length":str(len(self.getbuffer())),"ETag":'"fixture"'}.get(name,default)


def run(root):
    from jellyfin_apiclient_python import JellyfinClient
    from importlib.metadata import version
    path = root / "test.mp4"
    subprocess.run(["ffmpeg","-v","error","-f","lavfi","-i","testsrc2=size=480x270:rate=24",
                    "-t","8","-an","-c:v","mpeg4","-movflags","+faststart",str(path)],check=True,timeout=30)
    data = path.read_bytes()

    @contextmanager
    def fetch(*args):
        yield Response(data),args[0]

    with ThreadingHTTPServer(("127.0.0.1",0),ReadOnly) as server:
        server.secret=secrets.token_hex(32)
        server.user=secrets.token_hex(16)
        server.enabled=True
        server.cache=cache.Store(root,reserve=0,fetcher=fetch)
        server.media=hashlib.sha256(data).hexdigest()
        server.cache.post(dict(id=server.media,work="a"*64,url="https://media.example.org/sample.mp4"))
        assert server.cache.step()
        server.item={"Id":secrets.token_hex(16),"Type":"Episode","Name":"Fixture","MediaType":"Video",
                     "IndexNumber":1,"ParentIndexNumber":1,"RunTimeTicks":80000000}
        thread=threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        try:
            client=JellyfinClient()
            base="http://127.0.0.1:%d"%server.server_port
            client.config.app("GhostenTest","3.11","Loopback","isolated")
            client.config.auth(base,server.user,server.secret)
            client.http.start_session()
            client.http.session.trust_env=False
            assert client.jellyfin.get_views()["Items"][0]["Name"] == "Fixture"
            ident=client.jellyfin.get_media_folders()["Items"][0]["Id"]
            assert client.jellyfin.get_item(ident)["IndexNumber"] == 1
            target=client.jellyfin.video_url(ident,include_apikey=False)
            assert target.startswith(base+"/") and server.secret not in target

            def request(action="GET",part=None):
                conn=http.client.HTTPConnection("127.0.0.1",server.server_port,timeout=3)
                try:
                    headers={"Authorization":client.http._get_authenication_header()}
                    if part:
                        headers["Range"]=part
                    conn.request(action,target[len(base):],headers=headers)
                    response=conn.getresponse()
                    return response.status,response.read()
                finally:
                    conn.close()

            assert request("GET","bytes=70000-99999")== (206,data[70000:100000])
            assert request("DELETE")[0]==405
            code,content=request()
            assert code==200 and content==data
            decoded=subprocess.run(["ffmpeg","-v","error","-i","pipe:0","-ss","4","-an","-frames:v","24",
                                    "-f","framemd5","-"],input=content,stdout=subprocess.PIPE,timeout=12,check=True)
            frames=sum(s.startswith(b"0,") for s in decoded.stdout.splitlines())
            assert frames==24
            server.enabled=False
            assert request()[0]==401
            client.http.stop_session()
            return dict(version=version("jellyfin-apiclient-python"),views=1,episodes=1,
                        range_ok=True,decoded_frames=frames,write=405,revoked=401,scope="loopback")
        finally:
            server.shutdown()
            thread.join(2)


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as directory:
        print(json.dumps(run(Path(directory))))
