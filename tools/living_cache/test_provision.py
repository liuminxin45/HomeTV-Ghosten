"""Offline PC setup regression. Always use throwaway credentials and grants."""

import json
import os
from pathlib import Path
import socket
import ssl
import tempfile
import threading
import unittest

try:
    if __package__:
        from . import provision as pc
    else:
        import provision as pc
except ImportError as e:
    if e.name != "cryptography":
        raise
    raise unittest.SkipTest("Use the Living Agent venv")


class Provision(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.agent = Path(temp.name) / "config"
        self.root = Path(temp.name) / "server"
        self.config = self.agent / "config.json"
        self.profile = self.agent / "cache-profile.json"
        self.agent.mkdir()
        self.grant = "g_" + "a" * 32
        self.config.write_text(json.dumps(dict(grantRef=self.grant)), encoding="utf8")
        self.files = [self.root / name for name in pc.MATERIAL]

    def call(self, **kwargs):
        return pc.provision(self.root, self.agent, **kwargs).split()[0]

    def test_idempotent_and_tls_exact_ip(self):
        self.assertEqual(self.call(), "created")
        material = [p.read_bytes() for p in self.files]
        timestamps = [p.stat().st_mtime_ns for p in self.files + [self.profile]]
        self.assertEqual(self.call(), "unchanged")
        self.assertEqual(timestamps, [p.stat().st_mtime_ns for p in self.files + [self.profile]])
        p = json.loads(self.profile.read_bytes())
        self.assertEqual(set(p), {"grantRef", "host", "port", "token", "pem"})
        self.assertEqual((p["grantRef"], p["port"], p["host"]), (self.grant, 18766, "192.168.0.250"))
        self.assertEqual((p["token"].encode(), p["pem"].encode()), (material[2], material[1]))
        self.assertEqual(len(p["token"]), 64)
        self.assertNotIn("PRIVATE", p["pem"])
        if os.name == "posix":
            self.assertTrue(all(p.stat().st_mode & 0o077 == 0 for p in self.files + [self.profile]))
        tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        tls.load_cert_chain(str(self.files[1]), str(self.files[0]))
        # Real TLS exchange over a socket pair. Neither host nor test calls DSM.
        client = ssl.create_default_context(cadata=p["pem"])
        a, b = self.socket_pair()

        def serve():
            with tls.wrap_socket(a, server_side=True) as connection:
                connection.sendall(b"ok")

        thread = threading.Thread(target=serve, daemon=True)
        thread.start()
        with client.wrap_socket(b, server_hostname=p["host"]) as connection:
            self.assertEqual(connection.recv(2), b"ok")
        thread.join(5)
        self.assertFalse(thread.is_alive())

    def socket_pair(self):
        from contextlib import ExitStack

        stack = ExitStack()
        self.addCleanup(stack.close)
        a, b = socket.socketpair()
        a.settimeout(5)
        b.settimeout(5)
        return stack.enter_context(a), stack.enter_context(b)

    def test_fails_closed_on_mismatch(self):
        self.call()
        profile = self.profile.read_bytes()
        self.files[2].write_text("e" * 64, encoding="ascii")
        for rebind in (False, True):
            with self.assertRaises(pc.Refused):
                self.call(rebind=rebind)
        self.assertEqual(self.profile.read_bytes(), profile)
        self.assertEqual(self.files[2].read_bytes(), b"e" * 64)
        self.files[2].unlink()
        with self.assertRaises(pc.Refused):
            self.call()
        self.assertFalse(self.files[2].exists())
        self.files[2].write_text(json.loads(profile)["token"], encoding="ascii")
        self.files[0].write_bytes(pc.credentials(pc.ipaddress.IPv4Address("192.168.0.250"))[0])
        with self.assertRaises(pc.Refused):
            self.call(rebind=True)
        self.assertEqual(self.profile.read_bytes(), profile)

    def test_explicit_grant_change_and_disabled(self):
        self.call()
        new_grant = "g_" + "f" * 32
        self.config.write_text(json.dumps(dict(grantRef=new_grant)), encoding="utf8")
        with self.assertRaises(pc.Refused):
            self.call()
        self.assertEqual(json.loads(self.profile.read_bytes())["grantRef"], self.grant)
        self.assertEqual(self.call(rebind=True), "paired")
        self.assertEqual(json.loads(self.profile.read_bytes())["grantRef"], new_grant)
        self.config.write_text(json.dumps(dict(grantRef=new_grant, revoked=True)), encoding="utf8")
        with self.assertRaises(pc.Refused):
            self.call(rebind=True)

    def test_refuses_unexpected_destination(self):
        for kwargs in (dict(host="8.8.8.8"), dict(host="192.168.1.1"), dict(port=443)):
            with self.assertRaises(pc.Refused):
                self.call(**kwargs)
        self.assertFalse(self.root.exists())
        self.profile.write_text("{}", encoding="utf8")
        with self.assertRaises(pc.Refused):
            self.call()
        self.assertFalse(any(p.exists() for p in self.files))
