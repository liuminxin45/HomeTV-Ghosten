"""Offline HTTP tests. No NAS, TV, Android SDK or external network required."""
import errno
import io
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stderr
from http.client import HTTPConnection
from pathlib import Path
from unittest.mock import Mock, patch
from zipfile import ZIP_DEFLATED, ZipFile

if __package__:
    from . import nas_feed as feed
else:
    import nas_feed as feed


class NetworkTest(unittest.TestCase):
    def test_boot_waits_for_interface_but_never_rebinds_an_occupied_port(self):
        options = feed.parse_args([])
        with patch.object(feed, 'Server', side_effect=[OSError(errno.EADDRNOTAVAIL, 'starting'), 'ready']), \
                patch.object(feed.time, 'sleep') as delay:
            self.assertEqual(feed.start_server(options), 'ready')
            delay.assert_called_once_with(3)
        with patch.object(feed, 'Server', side_effect=OSError(errno.EADDRINUSE, 'busy')), \
                patch.object(feed.time, 'sleep') as delay:
            with self.assertRaises(OSError):
                feed.start_server(options)
            delay.assert_not_called()

    def test_cli(self):
        args = feed.parse_args([])
        self.assertEqual((args.bind, args.port, args.root), ("192.168.0.250", 18765, feed.HOME))
        args = feed.parse_args(["--bind", "192.168.0.110", "--port", "18888", "--root", "build"])
        self.assertEqual((args.bind, args.port, args.root), ("192.168.0.110", 18888, Path("build")))
        invalid = ["0.0.0.0", "127.0.0.1", "192.168.0.0", "192.168.0.255", "192.168.1.1",
                   "192.168.0.010", "10.0.0.1", "localhost", "::", "::ffff:192.168.0.2"]
        with redirect_stderr(io.StringIO()):
            for host in invalid:
                with self.subTest(host=host), self.assertRaises(SystemExit):
                    feed.parse_args(["--bind", host])
            for port in ("-1", "0", "80", "65536"):
                with self.subTest(port=port), self.assertRaises(SystemExit):
                    feed.parse_args(["--port", port])

    def test_peer_filter_and_timeout(self):
        server = Mock(loopback=False)
        request = Mock()
        for host in ("192.168.0.1", "192.168.0.114", "192.168.0.254"):
            self.assertTrue(feed.Server.verify_request(server, request, (host, 10000)))
        request.settimeout.assert_called_with(15)
        for host in ("192.168.1.114", "127.0.0.1", "192.168.0.255", "203.0.113.10", "::1"):
            self.assertFalse(feed.Server.verify_request(server, request, (host, 10000)))


class FeedTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.snapshot = self.root / "lan-release.zip"
        self.files = {"latest.json": b'{"package":"local.hometv"}', "HomeTV.apk": b"helper",
                      "player.json": b'{"package":"com.ghosten.player"}',
                      "player.apk": b"player" * 50000}
        self.publish()
        self.server = feed.Server(("127.0.0.1", 0), self.root)
        self.addCleanup(self.server.server_close)
        thread = threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(thread.join, 2)
        self.addCleanup(self.server.shutdown)

    def publish(self, **options):
        staging = self.root / "next.zip"
        with ZipFile(staging, "w", **options) as archive:
            for name, data in self.files.items():
                archive.writestr(name, data)
        # On Windows a response can reach the client just before the worker
        # closes the previous ZIP. Retry only that short-lived file lock.
        for attempt in range(6):
            try:
                staging.replace(self.snapshot)
                return
            except PermissionError as error:
                if getattr(error, "winerror", None) not in (5, 32) or attempt == 5:
                    raise
                time.sleep(0.01 * (2 ** attempt))

    def request(self, path, method="GET"):
        conn = HTTPConnection(*self.server.server_address, timeout=3)
        try:
            conn.request(method, path)
            response = conn.getresponse()
            body = response.read()
            self.assertEqual(response.getheader("Cache-Control"), "no-store")
            self.assertIsNone(response.getheader("Location"))
            self.assertIsNone(response.getheader("Server"))
            return response, body
        finally:
            conn.close()

    def test_get_and_head_stream_exact_entries(self):
        original = self.snapshot.read_bytes()
        for name, data in self.files.items():
            mime = "application/json" if name.endswith(".json") else "application/vnd.android.package-archive"
            for method in ("GET", "HEAD"):
                with self.subTest(name=name, method=method):
                    response, body = self.request("/" + name, method)
                    self.assertEqual(response.status, 200)
                    self.assertEqual(response.getheader("Content-Length"), str(len(data)))
                    self.assertEqual(response.getheader("Content-Type"), mime)
                    self.assertEqual(body, data if method == "GET" else b"")
        self.assertEqual(self.snapshot.read_bytes(), original)

    def test_only_exact_routes_and_read_methods(self):
        for path in ("/", "/lan-release.zip", "/nas_feed.py", "/player.json?token=secret",
                     "/../player.apk", "//player.apk", "/%70layer.apk", "/hometv.apk",
                     "/player.apk/", "/%2e%2e/secret", "http://localhost/player.apk"):
            with self.subTest(path=path):
                response, body = self.request(path)
                self.assertEqual((response.status, body), (404, b""))
        for method in ("POST", "PUT", "DELETE", "OPTIONS"):
            response, body = self.request("/player.json", method)
            self.assertEqual((response.status, body), (501, b""))

    def test_invalid_release_returns_empty_503(self):
        def unavailable():
            response, body = self.request("/latest.json")
            self.assertEqual((response.status, body), (503, b""))

        self.snapshot.unlink()
        unavailable()
        self.snapshot.write_bytes(b"broken")
        unavailable()
        self.publish(compression=ZIP_DEFLATED)
        unavailable()
        self.publish()
        with patch.object(feed, "ZIP_LIMIT", self.snapshot.stat().st_size - 1):
            unavailable()
        self.files["secret"] = b"private"
        self.publish()
        unavailable()
        del self.files["secret"]
        self.files["player.json"] = b"x" * 4097
        self.publish()
        unavailable()
        del self.files["player.json"]
        self.publish()
        unavailable()

    def test_reload_on_next_request(self):
        original = self.files["player.apk"]
        with patch.object(feed, "Snapshot", wraps=feed.Snapshot) as opened:
            self.assertEqual(self.request("/player.apk")[1], original)
            opened.assert_called_once_with(self.snapshot, "rb")
        self.files["player.apk"] = b"new"
        self.publish()
        self.assertEqual(self.request("/player.apk")[1], b"new")

    def test_busy_server_drops_connection_and_recovers(self):
        for _ in range(feed.MAX_CLIENTS):
            self.assertTrue(self.server.slots.acquire(blocking=False))
        # Windows can report either an abort or a reset when a busy peer closes.
        with self.assertRaises(ConnectionError):
            self.request("/latest.json")
        self.server.slots.release()
        self.assertEqual(self.request("/latest.json")[0].status, 200)


if __name__ == "__main__":
    unittest.main()
