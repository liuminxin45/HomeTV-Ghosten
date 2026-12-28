"""Silent V3.11 storage/seek experiment. No household identities, network or player."""
import io
import json
import math
import subprocess
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path
import nas_cache as cache


class Packet(io.BytesIO):
    def __init__(self,data,headers=None):
        super().__init__(data)
        self.meta={"Content-Length": str(len(data)), "ETag":'"unit"', **(headers or {})}
        self.status=206 if headers else 200

    def getheader(self,k,default=None):
        return self.meta.get(k,default)


def silent(*args):
    return subprocess.run(["ffmpeg","-v","error",*args],check=True,timeout=90,stdout=subprocess.PIPE)


def measure(root):
    source = root / "fixture.mp4"
    silent("-f","lavfi","-i","testsrc2=s=640x360:r=24","-t","42","-an","-pix_fmt","yuv420p",
           "-c:v","libx264","-threads","2","-preset","ultrafast","-g","48","-sc_threshold","0",
           "-movflags","+faststart",str(source))
    silent("-i",str(source),"-c","copy","-an","-hls_time","2","-hls_list_size","0","-hls_playlist_type","vod",
           "-hls_segment_filename",str(root/"%06d.ts"),str(root/"test.m3u8"))
    media=source.read_bytes()
    assert len(media)>2*cache.MIB
    results={}
    for kind in ("file","hls"):
        folder=root/kind
        folder.mkdir()
        @contextmanager
        def fetch(url,offset=0,validator="",end=None):
            if end is None:
                data = (root / url.rsplit("/",1)[-1]).read_bytes()
                yield Packet(data),url
            else:
                assert validator=='"unit"'
                yield Packet(media[offset:end+1],{"Content-Range":f"bytes {offset}-{end}/{len(media)}"}),url

        store=cache.Store(folder,fetcher=fetch,reserve=0,rate=10**9)
        key,work,lease="1"*64,"2"*64,"3"*64
        url="https://media.example.org/"+("test.m3u8" if kind=="hls" else "fixture.mp4")
        store.post(dict(url=url,id=key,work=work))
        job=store.jobs[key]
        original=store.gate

        def interrupt(j,delay=0):
            if j.written>0 and (j.parts or j.written>=cache.MIB):
                raise cache.YieldDownload()
            original(j,delay)
        store.gate=interrupt
        assert store.step() and job.state=="queued" and 0<job.written<len(media)
        store.gate=original
        view=store.windows[key]
        store.hold(dict(session=lease,work=work,seconds=90))
        assert not store.lookup(ready=True)["jobs"]
        elapsed=[]
        for n in range(30):
            start=time.perf_counter_ns()
            if kind=="hls":
                index=16 if n==0 else (7*n+3)%len(view.segments)
                expected=root/("%06d.ts"%index)
                data=view.packet(store,lease,index,n)
                elapsed.append((time.perf_counter_ns()-start)//1000)
                assert data==expected.read_bytes()
                if n==0:
                    proc=subprocess.run(["ffmpeg","-v","error","-i","pipe:0","-an","-f","framemd5","-"],
                                        input=data,stdout=subprocess.PIPE,check=True,timeout=20)
                    decoded=sum(row.startswith(b"0,") for row in proc.stdout.splitlines())
                    assert decoded>=24
            else:
                blocks=math.ceil(len(media)/cache.MIB)
                index=blocks-1 if n==0 else (n*3+2)%blocks
                data=view.packet(store,lease,index,n)
                elapsed.append((time.perf_counter_ns()-start)//1000)
                assert data==media[index*cache.MIB:(index+1)*cache.MIB]
        info={"requests":len(elapsed),"store_p95_us":sorted(elapsed)[28],"partial":job.written}
        if kind=="hls":
            info["decoded_ts_frames"]=decoded
        else:
            rebuild=root/"ranges.mp4"
            with rebuild.open("wb") as f:
                for i in range(blocks):
                    f.write(view.packet(store,lease,i,view.generation))
            assert rebuild.read_bytes()==media
            proc=silent("-ss","32","-i",str(rebuild),"-an","-frames:v","24","-f","framemd5","-")
            info["decoded_mp4_frames"]=sum(row.startswith(b"0,") for row in proc.stdout.splitlines())
            assert info["decoded_mp4_frames"]==24
        assert job.written==info["partial"] and not store.lookup(ready=True)["jobs"]
        store.hold(dict(session=lease,work=work,seconds=0))
        results[kind]=info
    return results


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as folder:
        print(json.dumps(measure(Path(folder))))
