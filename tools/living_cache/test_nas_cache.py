"""Run with python -B -m unittest discover -s tools/living_cache.

All media and certificates are ephemeral test fixtures. No household service
or external address is contacted. The optional TLS test uses the project's
agent development environment (cryptography); the server is stdlib only.
"""

import ast
import datetime as dt
import hashlib
import http.client
import io
import importlib.util
import ipaddress
import json
import os
import secrets
import socket
import ssl
import tempfile
import threading
import time
import unittest
from contextlib import contextmanager, redirect_stderr
from pathlib import Path
from unittest.mock import Mock, patch

if __package__:
    from . import nas_cache as cache
else:
    import nas_cache as cache


ID = "e" * 64
OTHER = "a" * 64
URL = "https://media.example.org/1.mp4"
DATA = b"\0\0\0\x18ftypmp42" + b"abcd" * 80000
TS = (b"G" + bytes(187)) * 90
SEG = b"#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-TARGETDURATION:10\n"
VOD = SEG + b"#EXTINF:10.0,name\n1.ts?sig=private\n#EXTINF:9,\n2.ts\n#EXT-X-ENDLIST\n"


class Response(io.BytesIO):
    def __init__(self, data, status=200, **headers):
        super().__init__(data)
        self.status = status
        self.headers = {"Content-Length": str(len(data)), "ETag": '"abc"', **headers}

    def getheader(self, name, default=None):
        return self.headers.get(name, default)


class Source:
    def __init__(self, *responses):
        self.calls = []
        self.responses = list(responses)

    @contextmanager
    def __call__(self, url, offset=0, validator=""):
        self.calls.append((url, offset, validator))
        response = self.responses.pop(0)
        if isinstance(response, Exception):
            raise response
        with response:
            yield response, url


def video(key=ID, url=URL, **extra):
    return {"id": key, "url": url, **extra}


class Safety(unittest.TestCase):
    def test_python38_and_private_bind(self):
        ast.parse(Path(cache.__file__).read_text("utf8"), feature_version=(3, 8))
        self.assertEqual(cache.settings([]).port, 18766)
        for host in ["127.0.0.1", "0.0.0.0", "8.8.8.8", "192.168.0.255", "192.168.1.30", "::1"]:
            with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
                cache.settings(["--bind", host])

    def test_url_whitelist(self):
        for url in [
            "http://media.example.org/file.mp4",
            "https://127.0.0.1/a",
            "https://[::1]/a",
            "ftp://x/a",
            "https://192.168.1.2/a",
            "https://0.0.0.0/a",
            "https://media.foo:8080/a",
            "https://localhost/a",
            "https://169.254.169.254/a",
            "https://100.64.0.1/a",
            "https://192.0.0.12/a",
            "https://224.0.0.1/a",
            "https://127.1/a",
            "https://2130706433/a",
            "https://media.example.org\\bad/a",
            "https://name.local/a",
            "https://a:b@media.example.org/a",
            "https://a@media.example.org/a",
            URL + "\r\n",
            URL + "#param",
        ]:
            with self.subTest(url=url), self.assertRaises(cache.Problem):
                cache.source(url)
        self.assertEqual(cache.source(URL).hostname, "media.example.org")

    def test_mixed_dns_never_connects(self):
        def rec(ip):
            return (socket.AF_INET, socket.SOCK_STREAM, 0, "", (ip, 443))

        with patch.object(socket, "getaddrinfo", return_value=[rec("8.8.8.8"), rec("10.0.0.5")]), patch.object(
            socket, "socket"
        ) as sock:
            with self.assertRaises(cache.Problem), cache.fetch(URL):
                pass
            sock.assert_not_called()

    def test_redirect_rechecks_target_and_auth_is_not_forwarded(self):
        conn = Mock()
        conn.getresponse.return_value = Response(b"", 302, Location="https://169.254.169.254/q")
        with patch.object(cache, "PinnedConnection", return_value=conn) as cls:
            with self.assertRaises(cache.Problem), cache.fetch(URL):
                pass
            cls.assert_called_once()
            self.assertNotIn("Authorization", conn.request.call_args.kwargs["headers"])
            self.assertNotIn("Cookie", conn.request.call_args.kwargs["headers"])

    def test_range_validation(self):
        self.assertEqual(cache.interval(None, 100), (0, 100))
        self.assertEqual(cache.interval("bytes=9-500", 100), (9, 91))
        self.assertEqual(cache.interval("bytes=50-", 100), (50, 50))
        self.assertEqual(cache.interval("bytes=-9", 100), (91, 9))
        for invalid in ("bytes=100-", "bytes=-0", "bytes=-", "bytes=4-0", "bytes=1-2,4-5", "other=1-9"):
            with self.assertRaises(cache.Problem):
                cache.interval(invalid, 100)


class Jobs(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        self.store = self.new()

    def new(self, *responses):
        return cache.Store(self.root, rate=10**10, reserve=0, fetcher=Source(*responses))

    def download(self, *responses, **options):
        self.store.fetch = Source(*responses)
        self.store.post(video(**options))
        self.assertTrue(self.store.step())
        return self.store.lookup(options.get("key", ID))

    def test_file_idempotence_restart_and_lease(self):
        job = self.download(Response(DATA))
        self.assertEqual(job["state"], "ready")
        self.assertNotIn(URL.encode(), (self.store.folder / (ID + ".json")).read_bytes())
        self.assertEqual(self.store.jobs[ID].sha256, hashlib.sha256(DATA).hexdigest())
        self.assertEqual(self.store.post(video(url=URL + "?v=2")), job)
        reboot = self.new()
        self.assertEqual(reboot.lookup(ready=True)["jobs"], [job])
        with reboot.media(ID, None) as (stream, start, size, mime):
            self.assertEqual((start, size, mime), (0, len(DATA), "video/mp4"))
            self.assertEqual(stream.read(), DATA)
            with self.assertRaises(cache.Problem):
                reboot.cancel(ID)
        reboot.play({"seconds": 90, "id": ID})
        with self.assertRaises(cache.Problem):
            reboot.cancel(ID)
        reboot.play({"seconds": 0, "id": ID, "watched": True})
        self.assertGreater(reboot.jobs[ID].watched, 0)
        self.assertEqual(reboot.cancel(ID), {"ok": True})
        self.assertFalse(reboot.lookup()["jobs"])
        self.assertFalse(self.new().lookup()["jobs"])

    def test_integrity_and_external_files(self):
        self.download(Response(DATA))
        j = self.store.jobs[ID]
        self.store.data(j).write_bytes(DATA[:1000])
        with self.assertRaises(cache.Problem):
            with self.store.media(ID, None):
                pass
        self.assertEqual(self.store.lookup(ID)["error"], "integrity")
        job = self.download(Response(DATA))
        self.assertEqual(job["state"], "ready")
        self.store.data(self.store.jobs[ID]).write_bytes(DATA[:1000])
        self.assertEqual(self.new().lookup(ID)["error"], "integrity")
        with self.assertRaises(cache.Problem):
            self.store.post(video(key="../../wrong"))
        with self.assertRaises(cache.Problem):
            self.store.post(video(headers={"Cookie": "bad"}))

    def test_signed_request_not_persisted_or_disclosed(self):
        address = URL + "?sig=secret-value"
        self.store.post(video(url=address))
        self.assertNotIn("secret-value", str(self.store.lookup()))
        self.assertNotIn("secret-value", repr(self.store.jobs[ID]))
        self.assertNotIn(b"secret-value", (self.store.folder / (ID + ".json")).read_bytes())
        reboot = self.new(Response(DATA))
        self.assertEqual(reboot.lookup(ID)["error"], "refresh")
        self.assertEqual(reboot.post(video(url=URL + "?sig=new"))["state"], "queued")
        self.assertTrue(reboot.step())
        self.assertEqual(reboot.lookup(ID)["state"], "ready")

    def test_failure_expiry_and_refresh(self):
        job = self.download(cache.Problem("expired"))
        self.assertEqual((job["state"], job["error"]), ("failed", "expired"))
        self.assertFalse(self.store.step())
        job = self.download(Response(DATA), url=URL + "?valid")
        self.assertEqual(job["state"], "ready")

    def test_partial_is_hidden_then_resume_after_restart(self):
        at = 12345
        partial = Response(DATA[:at], **{"Content-Length": str(len(DATA))})
        status = self.download(partial)
        self.assertEqual((status["state"], status["error"]), ("retry", "network"))
        with self.assertRaises(cache.Problem), self.store.media(ID, None):
            pass
        response = Response(DATA[at:], 206, **{"Content-Range": "bytes %d-%d/%d" % (at, len(DATA) - 1, len(DATA))})
        reboot = self.new(response)
        reboot.jobs[ID].after = 0
        reboot.step()
        self.assertEqual(reboot.fetch.calls, [(URL, at, '"abc"')])
        self.assertEqual(reboot.lookup(ID)["state"], "ready")
        self.assertEqual(reboot.data(reboot.jobs[ID]).read_bytes(), DATA)

    def test_restart_refuses_a_corrupt_prefix_and_recovers_removed_files(self):
        self.download(Response(DATA[:10000], **{"Content-Length": str(len(DATA))}))
        with self.store.data(self.store.jobs[ID]).open("r+b") as out:
            out.seek(90)
            out.write(b"wrong")
        response = Response(DATA[10000:], 206, **{"Content-Range": "bytes 10000-%d/%d" % (len(DATA) - 1, len(DATA))})
        reboot = self.new(response)
        reboot.jobs[ID].after = 0
        reboot.step()
        self.assertEqual(reboot.lookup(ID)["error"], "integrity")
        self.assertEqual(reboot.lookup(ready=True)["jobs"], [])
        (reboot.folder / (ID + ".json")).replace(reboot.folder / (ID + ".removed"))
        recovered = self.new()
        self.assertFalse(list(recovered.folder.iterdir()))

    def test_bad_ranges_or_changed_validator_restart_cleanly(self):
        at = 15000
        self.download(Response(DATA[:at], **{"Content-Length": str(len(DATA))}))
        replacement = DATA[:64] + b"new" * 6000
        invalid = Response(
            DATA[at:], 206, ETag='"different"', **{"Content-Range": "bytes %d-%d/%d" % (at, len(DATA) - 1, len(DATA))}
        )
        reboot = self.new(invalid, Response(replacement))
        reboot.jobs[ID].after = 0
        reboot.step()
        self.assertEqual(reboot.fetch.calls, [(URL, at, '"abc"'), (URL, 0, "")])
        self.assertEqual(reboot.data(reboot.jobs[ID]).read_bytes(), replacement)

    def test_error_page_and_capacity_fail_closed(self):
        self.assertEqual(self.download(Response(b"<html>invalid</html>"))["error"], "unsupported")
        self.store.quota = 100
        self.assertEqual(self.download(Response(DATA))["error"], "storage")
        self.assertFalse(self.store.lookup(ready=True)["jobs"])
        self.store.quota = cache.GIB
        self.store.reserve = 10**18
        self.assertEqual(self.download(Response(DATA))["error"], "storage")
        self.assertFalse(self.store.lookup(ready=True)["jobs"])

    def test_no_expiry_or_cleanup_at_admission_even_after_years(self):
        self.download(Response(DATA), work=ID)
        self.store.play({"id": ID, "seconds": 0, "watched": True})
        with patch.object(time, "time", return_value=time.time() + 3650 * cache.DAY):
            self.assertFalse(self.store.step())
            self.store.post(video(OTHER, work=OTHER))
            self.assertEqual(self.store.lookup(ID)["state"], "ready")
            self.assertEqual(self.new().lookup(ID)["state"], "ready")

    def test_hls_is_rewritten_and_range_reads_align(self):
        master = b"#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=2000000\nmovie.m3u8\n"
        job = self.download(Response(master), Response(VOD), Response(TS), Response(TS * 2), url=URL + ".m3u8")
        self.assertEqual((job["state"], job["kind"], job["total"]), ("ready", "hls", len(TS) * 3))
        reboot = self.new()
        with reboot.media(ID, "index.m3u8") as (stream, _, _, mime):
            self.assertEqual(mime, cache.M3U8)
            data = stream.read()
            self.assertNotIn(b"sig", data)
            self.assertIn(b"000000.ts", data)
            self.assertIn(b"000001.ts", data)
        with reboot.media(ID, "000001.ts") as (stream, pos, size, mime):
            self.assertEqual((pos, size, mime), (len(TS), len(TS) * 2, cache.TS))
            stream.seek(pos)
            self.assertEqual(stream.read(size), TS * 2)
        with self.assertRaises(cache.Problem), reboot.media(ID, "000002.ts"):
            pass
        self.assertNotIn(b"private", (reboot.folder / (ID + ".json")).read_bytes())

    def test_hls_restart_at_last_complete_segment(self):
        url = URL + ".m3u8"
        first = self.download(Response(VOD), Response(TS), cache.Problem("network"), url=url)
        self.assertEqual((first["state"], first["bytes"]), ("retry", len(TS)))
        reboot = self.new(Response(VOD), Response(TS * 2))
        reboot.jobs[ID].after = 0
        reboot.step()
        self.assertEqual([v[0] for v in reboot.fetch.calls], [url, "https://media.example.org/2.ts"])
        self.assertEqual(reboot.lookup(ID)["state"], "ready")

    def test_hls_unknown_or_unsafe_not_accepted(self):
        for bad in (
            VOD.replace(b"#EXT-X-ENDLIST", b""),
            VOD.replace(b"1.ts", b"https://192.168.0.250/a.ts"),
            VOD.replace(b"#EXTINF:10", b'#EXT-X-KEY:METHOD=AES-128,URI="secret"\n#EXTINF:10'),
            VOD.replace(b"#EXTINF:10", b"#EXT-X-BYTERANGE:400\n#EXTINF:10"),
            VOD.replace(b"#EXTINF:10", b"#EXT-X-MAP:URI=abc\n#EXTINF:10"),
        ):
            with self.assertRaises(cache.Problem):
                cache.playlist(URL, bad.decode().splitlines()[1:])
        self.assertEqual(self.download(Response(VOD), Response(DATA))["error"], "unsupported")

    def test_night_window_priority_pause_and_resume(self):
        for hour in (0, 1, 6, 7, 12, 23):
            stamp = dt.datetime(2026, 10, 3, hour, tzinfo=cache.CST).timestamp()
            self.assertEqual(cache.night_time(stamp), 1 <= hour < 7)
        self.store.fetch = Source(Response(DATA), Response(DATA))
        self.store.post(video(night=True))
        with patch.object(cache, "night_time", return_value=False):
            self.assertFalse(self.store.step())
        self.store.post(video(key=OTHER))
        with patch.object(cache, "night_time", return_value=True):
            self.store.play({"id": "", "seconds": 30})
            self.assertFalse(self.store.step())
            self.store.play({"id": "", "seconds": 0})
            self.store.step()
            self.assertEqual(self.store.lookup(OTHER)["state"], "ready")
            self.assertEqual(self.store.lookup(ID)["state"], "queued")
            self.store.step()
            self.assertEqual(self.store.lookup(ID)["state"], "ready")

    def test_background_shutdown_and_cancel_stop_future_writes(self):
        def wait_for(check):
            limit = time.monotonic() + 3
            while not check() and time.monotonic() < limit:
                time.sleep(0.01)
            self.assertTrue(check())

        store = self.store
        store.rate = 4096
        store.fetch = Source(Response(DATA), Response(DATA), Response(DATA))
        store.start()
        try:
            store.post(video())
            wait_for(lambda: store.lookup(ID)["bytes"] > 0)
            store.play({"id": "", "seconds": 90})
            wait_for(lambda: store.lookup(ID)["state"] == "queued")
            self.assertLess(store.lookup(ID)["bytes"], len(DATA))
            store.play({"id": "", "seconds": 0})
            wait_for(lambda: store.lookup(ID)["state"] == "downloading")
            store.cancel(ID)
            wait_for(lambda: store.current is None)
            self.assertFalse(store.lookup()["jobs"])
            self.assertFalse(list(store.folder.iterdir()))
        finally:
            store.stop()
        self.assertFalse(store.worker.is_alive())

    @unittest.skipUnless(hasattr(os, "link"), "hard links unavailable")
    def test_does_not_truncate_foreign_file(self):
        self.store.post(video())
        victim = self.root / "family.txt"
        victim.write_text("kept", encoding="utf8")
        try:
            os.link(victim, self.store.data(self.store.jobs[ID]))
        except OSError:
            self.skipTest("file system does not support hard links")
        self.store.fetch = Source(Response(DATA))
        self.store.step()
        self.assertEqual(self.store.lookup(ID)["error"], "storage")
        self.assertEqual(victim.read_text(encoding="utf8"), "kept")


class TLS(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        try:
            from cryptography import x509
            from cryptography.hazmat.primitives import hashes
            from cryptography.hazmat.primitives.asymmetric import ec
            from cryptography.hazmat.primitives.serialization import Encoding, NoEncryption, PrivateFormat
        except ImportError:
            raise unittest.SkipTest("Use the project agent venv for an in-memory signing key")
        key = ec.generate_private_key(ec.SECP256R1())
        now = dt.datetime.now(dt.timezone.utc)
        subject = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "localhost")])
        cert = (
            x509.CertificateBuilder()
            .subject_name(subject)
            .issuer_name(subject)
            .public_key(key.public_key())
            .serial_number(x509.random_serial_number())
            .not_valid_before(now - dt.timedelta(hours=1))
            .not_valid_after(now + dt.timedelta(days=1))
            .add_extension(
                x509.SubjectAlternativeName([x509.IPAddress(ipaddress.ip_address("127.0.0.1"))]), critical=False
            )
            .sign(key, hashes.SHA256())
        )
        cls.cert = cert.public_bytes(Encoding.PEM)
        cls.key = key.private_bytes(Encoding.PEM, PrivateFormat.PKCS8, NoEncryption())

    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        path = Path(root.name)
        self.token = secrets.token_hex(32)
        (path / "server.crt").write_bytes(self.cert)
        (path / "server.key").write_bytes(self.key)
        (path / "token.txt").write_text(self.token, encoding="ascii")
        args = cache.settings(["--root", str(path)])
        args.port = 0
        args.bind = "127.0.0.1"  # In-process only, never accepted by the CLI.
        self.server = cache.start_server(args)
        self.server.store.reserve = 0
        self.server.store.rate = 10**10
        self.server.store.fetch = Source(Response(DATA), Response(VOD), Response(TS), Response(TS))
        self.tls = ssl.create_default_context(cadata=self.cert.decode("ascii"))
        self.thread = threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        self.thread.start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(3)

    def request(self, path, method="GET", body=None, headers=None):
        client = http.client.HTTPSConnection("127.0.0.1", self.server.server_port, timeout=4, context=self.tls)
        try:
            obj = cache.encode(body) if isinstance(body, dict) else body
            client.request(method, path, obj, {"Authorization": "Bearer " + self.token, **(headers or {})})
            response = client.getresponse()
            return response.status, dict(response.headers.items()), response.read()
        finally:
            client.close()

    def window(self, kind="file"):
        st = self.server.store
        st.post(video(work=OTHER))
        job = st.jobs[ID]
        job.kind,job.state,job.validator = kind,"downloading",'"abc"'
        if kind == "hls":
            job.target, job.mime = 10, cache.TS
            st.window(job, [("10","https://media.example.org/%d.ts" % x) for x in range(7)])
        else:
            job.total,job.mime = len(DATA), "video/mp4"
            st.window(job)
        key = st.page(dict(cursor=0,revision=0))["jobs"][0]["window"]
        st.hold(dict(work=OTHER,session="c"*64,seconds=80))
        return "/v1/window/"+ID, {"X-Ghosten-Session":"c"*64,"X-Ghosten-Window":key}

    def test_window_hls_middle_before_head_and_revocation(self):
        path,headers = self.window("hls")
        store = self.server.store
        store.fetch = Source(Response(TS))
        self.assertEqual(self.request("/v1/media/"+ID+"/index.m3u8")[0],404)
        status,_,manifest = self.request(path+"/index.m3u8",headers=headers)
        self.assertEqual(status,200)
        self.assertNotIn(b"https",manifest)
        self.assertIn(b"000006.ts",manifest)
        self.assertEqual(self.request(path+"/000006.ts",headers=headers)[2],TS)
        self.assertTrue(store.fetch.calls[0][0].endswith("/6.ts"))
        self.assertEqual(self.request(path+"/000006.ts",headers=headers)[2],TS)
        self.assertEqual(len(store.fetch.calls),1)
        self.assertEqual(store.jobs[ID].written,0)
        store.hold(dict(work=OTHER,session="c"*64,seconds=0))
        self.assertFalse(store.hot)
        self.assertEqual(self.request(path+"/000006.ts",headers=headers)[0],404)

    def test_window_mp4_valid_range_and_mismatched_identity(self):
        path,headers = self.window()
        st = self.server.store
        calls = []
        @contextmanager
        def fetch(url,pos,validator,end):
            calls.append((pos,validator,end))
            yield Response(DATA,206,**{"Content-Range":f"bytes {pos}-{end}/{len(DATA)}"}),url
        st.fetch=fetch
        self.assertEqual(self.request(path,headers={})[0],403)
        self.assertEqual(self.request(path,headers={**headers,"X-Ghosten-Window":"x"})[0],404)
        self.assertEqual(self.request(path,headers={**headers,"Range":"bytes=1000-5000"})[2],DATA[1000:5001])
        self.assertEqual(calls,[(0,'"abc"',len(DATA)-1)])
        self.assertEqual(self.request(path,headers={**headers,"Range":"bytes=-110"})[2],DATA[-110:])
        self.assertEqual(len(calls),1)
        self.assertEqual(self.request(path,headers={**headers,"Range":"bytes=1-2,4-5"})[0],416)
        st.jobs[ID].validator = '"changed"'
        self.assertEqual(self.request(path,headers=headers)[0],404)
        self.assertFalse(st.lookup(ready=True)["jobs"])

    def test_window_refuses_ignored_range_bad_etag_and_wrong_member(self):
        path,headers = self.window()
        st = self.server.store
        st.hold(dict(session="d"*64,work="b"*64,seconds=90))
        self.assertEqual(self.request(path,headers={**headers,"X-Ghosten-Session":"d"*64})[0],404)
        for status,tag in ((200,'"abc"'),(206,'"other"')):
            @contextmanager
            def fetch(url,pos,validator,end):
                yield Response(DATA,status,**{"ETag":tag,"Content-Range":f"bytes {pos}-{end}/{len(DATA)}"}),url
            st.fetch = fetch
            self.assertEqual(self.request(path,headers=headers)[0],409)
            self.assertFalse(st.hot)

    def test_window_partial_disk_witness_and_atomic_completion(self):
        path, headers = self.window()
        st=self.server.store
        job=st.jobs[ID]
        st.data(job).write_bytes(DATA)
        st.windows[ID].marks[0]=(0,len(DATA),cache.digest(DATA))
        self.assertEqual(self.request(path,headers=headers)[2],DATA)
        self.assertEqual(self.request("/v1/media/"+ID)[0],404)
        st.hot.clear()
        st.data(job).write_bytes(DATA[:-1]+b"Z")
        self.assertEqual(self.request(path,headers=headers)[0],409)
        st.data(job).write_bytes(DATA)
        st.hasher=hashlib.sha256(DATA)
        st.hashed=job.written=len(DATA)
        st.publish(job)
        self.assertEqual(self.request(path,headers=headers)[2],DATA)
        self.assertEqual(self.request("/v1/media/"+ID)[2],DATA)
        self.assertNotIn("window",st.page(dict(cursor=0,revision=0))["jobs"][0])

    def test_rolling_contract_holds_but_does_not_disclose_work_or_address(self):
        self.assertEqual(json.loads(self.request("/v1/health")[2])["rolling"], 1)
        hold = dict(work=OTHER, session="d" * 64, seconds=90)
        self.assertEqual(self.request("/v1/hold", "POST", hold)[0], 200)
        self.assertEqual(self.request("/v1/jobs", "POST", video(work=OTHER, priority=True))[0], 200)
        self.assertTrue(self.server.store.step())
        code, _, payload = self.request("/v1/page", "POST", dict(cursor=0, revision=0))
        self.assertEqual(code, 200)
        page = json.loads(payload)
        self.assertEqual([j["id"] for j in page["jobs"]], [ID])
        self.assertEqual(page["next"], 0)
        for field in (self.token, URL, OTHER, hold["session"]):
            self.assertNotIn(field.encode(), payload)
        self.assertEqual(self.request("/v1/hold", "POST", dict(hold, seconds=0))[0], 200)
        self.assertEqual(self.request("/v1/hold", "POST", dict(hold, seconds=100))[0], 400)
        self.assertEqual(self.request("/v1/page", "POST", dict(cursor=64, revision=-1))[0], 409)
        self.assertEqual(self.request("/v1/page", "POST", dict(cursor=0, revision=0),
                                      headers={"Authorization": "Bearer bad"})[0], 403)

    def test_trial_delivery_and_private_log_routes(self):
        spec = importlib.util.spec_from_file_location("trial_fixture", Path(__file__).resolve().parents[1] / "trial_log.py")
        trial = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(trial)
        folder = self.server.store.folder.parent / "trial"
        trace = "0123456789abcdef"
        with patch.object(cache, "_trial", trial):
            trial.start("nas", folder)
            try:
                self.assertEqual(self.request("/v1/jobs", "POST", video(), {"X-Trial-Trace": trace})[0], 200)
                self.assertTrue(self.server.store.step())
                self.assertEqual(self.request("/v1/media/" + ID, headers={"Range": "bytes=0-1023"})[0], 206)
                self.assertEqual(self.request("/trial/private.jsonl")[0], 404)
                self.assertEqual(self.request("/v1/media/../../trial/private.jsonl")[0], 404)
            finally:
                trial.stop()
        raw = "".join(p.read_text("utf8") for p in folder.glob("*.jsonl"))
        for value in (URL, self.token, ID, "private.jsonl"):
            self.assertNotIn(value, raw)
        events = [json.loads(line) for line in raw.splitlines()]
        self.assertEqual({e["event"] for e in events if e.get("trace")==trace}, {"download","submit"})
        self.assertTrue(any(e["event"]=="stream" and e["metrics"]["bytes"]==1024 for e in events))

    def test_https_route_contract_and_single_range(self):
        logs = io.StringIO()
        with redirect_stderr(logs):
            status, _, data = self.request("/v1/health", headers={"Authorization": "Bearer wrong"})
            self.assertEqual(status, 403)
            self.assertNotIn(self.token.encode(), data)
            self.assertEqual(self.request("/v1/health")[0], 200)
            self.assertEqual(self.request("/v1/jobs", "POST", b'{"id":"x","id":"y"}')[0], 400)
            self.assertEqual(self.request("/v1/jobs", "POST", video())[0], 200)
            self.assertEqual(self.request("/v1/play", "POST", {"seconds": 0, "id": ""})[0], 200)
            self.assertTrue(self.server.store.step())
            for route in ("/v1/ready", "/v1/jobs"):
                rows = json.loads(self.request(route)[2])
                self.assertEqual(len(rows["jobs"]), 1)
                self.assertEqual(rows["jobs"][0]["state"], "ready")
                self.assertNotIn("url", rows["jobs"][0])
            file = "/v1/media/" + ID
            self.assertEqual(self.request(file, headers={"Authorization": ""})[0], 403)
            self.assertEqual(self.request(file + "?auth=x")[0], 404)
            self.assertEqual(self.request(file + "/../../server.key")[0], 404)
            self.assertEqual(self.request(file + "/000000.ts")[0], 404)
            status, headers, body = self.request(file, method="HEAD")
            self.assertEqual((status, int(headers["Content-Length"]), body), (200, len(DATA), b""))
            status, headers, body = self.request(file, headers={"Range": "bytes=50-255"})
            self.assertEqual(status, 206)
            self.assertEqual(headers["Content-Range"], "bytes 50-255/%d" % len(DATA))
            self.assertEqual(body, DATA[50:256])
            self.assertEqual(self.request(file, headers={"Range": "bytes=999999-"})[0], 416)
            self.assertEqual(self.request(file)[2], DATA)
            self.assertEqual(self.request("/v1/jobs/" + ID, "DELETE")[0], 200)
            self.assertEqual(self.request("/v1/jobs/" + ID)[0], 404)
            self.assertEqual(self.request("/v1/jobs", "POST", video(kind="hls", url=URL + ".m3u8"))[0], 200)
            self.server.store.step()
            status, headers, body = self.request(file + "/index.m3u8")
            self.assertEqual(status, 200)
            self.assertEqual(headers["Content-Type"], cache.M3U8)
            self.assertIn(b"000001.ts", body)
            self.assertNotIn(b"https://", body)
            self.assertEqual(self.request(file + "/000001.ts", headers={"Range": "bytes=188-"})[2], TS[188:])
            self.assertEqual(self.request(file + "/000001.ts", headers={"Authorization": ""})[0], 403)
        self.assertEqual(logs.getvalue(), "")


if __name__ == "__main__":
    unittest.main()
