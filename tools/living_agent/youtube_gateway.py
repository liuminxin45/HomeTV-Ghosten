"""Authenticated TV to Clash transport. The platform TLS session stays end-to-end."""
from __future__ import annotations

import contextlib
import http.client
import json
import os
from pathlib import Path
import re
import select
import socket
import ssl
import threading
import time

# No wildcard google.com or googleapis.com. Hosts are never supplied as URLs.
EXACT = frozenset("""
youtube.com www.youtube.com www.youtube-nocookie.com youtube.googleapis.com
youtubei.googleapis.com jnn-pa.googleapis.com oauth2.googleapis.com
accounts.google.com www.googleapis.com www.gstatic.com www.google.com
fonts.gstatic.com fonts.googleapis.com s.youtube.com static.doubleclick.net
googleads.g.doubleclick.net pagead2.googlesyndication.com tpc.googlesyndication.com
""".split())
SUFFIXES = ('.googlevideo.com', '.ytimg.com', '.ggpht.com', '.googleusercontent.com')
EGRESS = {'Shadowsocks', 'ShadowsocksR', 'Vmess', 'Vless', 'Trojan', 'Snell', 'Hysteria2', 'WireGuard'}
# Match the TV's loopback socket limit. The listener separately reserves
# capacity for voice/catalogue requests even while a WebView is playing.
TV_TUNNELS = 16
SLOTS = threading.BoundedSemaphore(TV_TUNNELS)


class Unavailable(Exception):
    def __init__(self, stage=0):
        self.stage = stage
        super().__init__('not-available')


def scene(host):
    if host in ('youtube.googleapis.com', 'oauth2.googleapis.com', 'www.googleapis.com'):
        return 1
    if host.endswith('.googlevideo.com'):
        return 2
    if host.endswith('.ytimg.com'):
        return 3
    return 4


def require(value):
    if not value:
        raise Unavailable()


def allowed(host):
    return (isinstance(host, str) and 0 < len(host) <= 240 and
            all(re.fullmatch('[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?', label) for label in host.split('.')) and
            (host in EXACT or host.endswith(SUFFIXES)))


def route(host, state, rules, groups, no_resolve):
    """Only manual selectors with a current concrete proxy. No auto fallback."""
    require(allowed(host) and state.get('mode', '').lower() == 'rule' and
            state.get('mixed-port') == 7890 and state.get('allow-lan') is False)
    for item in rules:
        op = item['type']
        v = item['payload'].lower()
        if op in ('IPCIDR', 'IPCIDR6'):
            # Only FQDN CONNECT is permitted. A resolving IP rule could choose DIRECT.
            require(v in no_resolve)
            continue
        if op == 'DstPort':
            require(v.isdecimal())
            matches = int(v) == 443
        elif op == 'Domain':
            matches = host == v
        elif op == 'DomainKeyword':
            matches = v in host
        elif op == 'DomainSuffix':
            matches = host == v or host.endswith('.' + v)
        else:
            raise Unavailable()
        if matches:
            key = item['proxy']
            path = []
            for _ in range(5):
                require(key not in path and key.upper() not in ('DIRECT','PASS','REJECT'))
                path.append(key)
                entry = groups[key]
                if entry['type'] in EGRESS:
                    return tuple(reversed(path))
                require(entry['type'] == 'Selector')
                key = entry['now']
            raise Unavailable()
    raise Unavailable()


class Clash:
    """Read the loopback controller of the already running Windows app. No writes."""
    def __init__(self):
        self.lock = threading.Lock()
        self.at = self.discovered = 0.
        self.session = None

    def _locate(self):
        import psutil
        import yaml
        procs = [p for p in psutil.process_iter(['name']) if p.info['name'] == 'clash-win64.exe']
        require(len(procs) == 1)
        proc = procs[0]
        args = proc.cmdline()
        folder = Path(args[args.index('-d') + 1]).resolve(strict=True)
        require(folder.is_dir())
        info = yaml.safe_load((folder / 'config.yaml').read_text(encoding='utf-8-sig'))
        ctrl = info.get('external-controller', '')
        require(re.fullmatch(r'(?:127\.0\.0\.1|localhost):[1-9][0-9]{1,4}', ctrl))
        port = int(ctrl.split(':')[1])
        bindings = {(c.laddr.ip, c.laddr.port) for c in proc.net_connections(kind='tcp') if c.status == 'LISTEN'}
        require({('127.0.0.1', port), ('127.0.0.1', 7890)} <= bindings)
        root = (folder / 'profiles').resolve(strict=True)
        cfg = yaml.safe_load((root / 'list.yml').read_text(encoding='utf-8-sig'))
        name = cfg['files'][cfg['index']]['time']
        require(re.fullmatch(r'[0-9]+\.ya?ml', name))
        profile = (root / name).resolve(strict=True)
        require(profile.parent == root)
        # Retain only no-resolve rule addresses, never proxy definitions or subscriptions.
        lines = profile.read_text(encoding='utf-8-sig').splitlines()
        self.no_resolve = {m[1].lower() for line in lines if
                           (m := re.fullmatch(r"""\s*-\s*['"]?IP-CIDR6?,([^,]+),[^,\r\n]+,no-resolve['"]?\s*""", line))}
        self.port, self.secret = port, info.get('secret') or ''
        self.process = proc
        self.discovered = time.monotonic()

    def _query(self, path):
        conn = http.client.HTTPConnection('127.0.0.1', self.port, timeout=1.8)
        try:
            h = {'Authorization': 'Bearer ' + self.secret} if self.secret else {}
            conn.request('GET', path, headers=h)
            result = conn.getresponse()
            require(result.status == 200)
            data = result.read(4_000_001)
            require(len(data) <= 4_000_000)
            return json.loads(data)
        finally:
            conn.close()

    def check(self, host, *, fresh=False):
        require(allowed(host))
        with self.lock:
            if time.monotonic() - self.discovered > 12 or not self.discovered:
                self._locate()
            require(self.process.is_running())
            if fresh or not self.at or time.monotonic() - self.at > .65:
                self.session = self._query('/configs'), self._query('/rules')['rules'], self._query('/proxies')['proxies']
                self.at = time.monotonic()
            return route(host, *self.session, self.no_resolve)

    def confirm(self, host, port, expected):
        # Clash may acknowledge CONNECT before registering the upstream socket.
        deadline = time.monotonic() + 5
        while True:
            with self.lock:
                rows = self._query('/connections')['connections']
            match = next((item for item in rows if
                          str(item['metadata']['sourcePort']) == str(port)
                          and item['metadata']['sourceIP'] == '127.0.0.1'
                          and item['metadata']['host'] == host and
                          str(item['metadata']['destinationPort']) == '443'), None)
            if match:
                require(tuple(match['chains']) == expected)
                return
            require(time.monotonic() < deadline)
            time.sleep(.075)

    @contextlib.contextmanager
    def connect(self, host):
        # Let a closing connection finish before rejecting its replacement.
        if not SLOTS.acquire(timeout=.45):
            raise Unavailable(1)
        client = None
        try:
            stage = 2
            try:
                chain = self.check(host, fresh=True)
                stage = 3
                client = http.client.HTTPConnection('127.0.0.1', 7890, timeout=7)
                client.set_tunnel(host, 443, headers={'Host': host + ':443'})
                client.connect()
                stage = 4
                self.confirm(host, client.sock.getsockname()[1], chain)
                stage = 5
                require(self.check(host) == chain)
            except Exception:
                # No exception text, destination or account is part of telemetry.
                raise Unavailable(stage) from None
            yield client.sock, chain
        finally:
            try:
                if client is not None:
                    client.close()
            finally:
                SLOTS.release()


clash = Clash()


def bridge(left, right, host, chain, valid, timeout=1800):
    """Two bounded directions, no TLS interception, no replay, cancel on revocation."""
    sockets = (left, right)
    pending = [bytearray(), bytearray()]
    for s in sockets:
        s.setblocking(False)
    stop = time.monotonic() + timeout
    last = time.monotonic()
    inspect = last
    while True:
        now = time.monotonic()
        if now >= stop or now - last > 60:
            return
        if now >= inspect:
            require(valid() and clash.check(host) == chain)
            inspect = now + 1
        reads = [s for i, s in enumerate(sockets) if len(pending[1-i]) < 131072]
        writes = [s for i, s in enumerate(sockets) if pending[i]]
        inner = [s for s in reads if isinstance(s, ssl.SSLSocket) and s.pending()]
        ready, writable, _ = select.select(reads, writes, [], 0 if inner else .65)
        for i,s in enumerate(sockets):
            if s in writable:
                try:
                    count = s.send(pending[i])
                    if count == 0:
                        return
                    del pending[i][:count]
                except (BlockingIOError, ssl.SSLWantWriteError, ssl.SSLWantReadError):
                    pass
            if s in ready or s in inner:
                try:
                    block = s.recv(65536)
                except (BlockingIOError, ssl.SSLWantWriteError, ssl.SSLWantReadError):
                    continue
                if not block:
                    if pending[1-i]:
                        sockets[1-i].settimeout(2)
                        sockets[1-i].sendall(pending[1-i])
                    return
                pending[1-i].extend(block)
                last = time.monotonic()


def upgrade(handler, engine):
    from operations import ensure
    import hmac
    from trial_pc import log as trial
    started = time.monotonic()
    fields = handler.headers
    host = fields.get('X-Video-Host', '')
    token = fields.get('X-Grant-Ref', '')
    ensure(handler.command == 'GET' and handler.path == '/v1/video/youtube' and
           len(fields.get_all('X-Video-Host', [])) == 1 and allowed(host)
           and fields.get('Upgrade', '').lower() == 'ghosten-youtube/1'
           and fields.get('Connection', '').lower() == 'upgrade', 400, 'invalid-request')

    def active():
        return engine.settings.get('metadata') and hmac.compare_digest(engine.grant, token)
    ensure(active(), 403, 'not-authorized')
    handler.video_scene = scene(host)
    switched = False
    try:
        with clash.connect(host) as (remote, chain):
            require(active())
            handler.close_connection = True
            handler.protocol_version = "HTTP/1.1"
            handler.send_response(101)
            handler.send_header('Connection', 'Upgrade')
            handler.send_header('Upgrade', 'ghosten-youtube/1')
            handler.end_headers()
            handler.wfile.flush()
            switched = True
            # Measure acceptance, not playback duration. An upgraded connection
            # never passes through the regular JSON response logger.
            with contextlib.suppress(Exception):
                trial.http('video', 'tunnel', 101, started, fields, scene=handler.video_scene)
            bridge(handler.connection, remote, host, chain, active)
    except Exception as exc:
        if not switched:
            handler.video_reason = exc.stage if isinstance(exc, Unavailable) and exc.stage else 6
            ensure(False, 503, 'not-available')
    finally:
        handler.close_connection = True



def validate_client(data):
    '''Accept an installed Google OAuth client's download, never a web or service account.'''
    require(isinstance(data, dict) and isinstance(data.get('installed'), dict))
    row = data['installed']
    cid, secret = row.get('client_id'), row.get('client_secret')
    require(isinstance(cid, str) and isinstance(secret, str))
    require(re.fullmatch(r'[a-zA-Z0-9-]{6,160}\.apps\.googleusercontent\.com', cid)
            and re.fullmatch(r'[\w-]{8,180}', secret, re.ASCII))
    key = data.get('api_key', '')
    require(isinstance(key, str) and (not key or re.fullmatch(r'AIza[\w-]{35}', key, re.ASCII)))
    return {'configured': True, 'clientId': cid, 'clientSecret': secret, 'apiKey': key}


def import_client(source, root):
    from voice_config import _atomic, _dpapi
    path = Path(source)
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 16384)
    data = json.loads(path.read_text(encoding='utf-8-sig'))
    conf = validate_client(data)
    clean = {'installed': {'client_id': conf['clientId'], 'client_secret': conf['clientSecret']},
             'api_key': conf['apiKey']}
    protected = _dpapi(json.dumps(clean).encode('utf-8'), True)
    require(validate_client(json.loads(_dpapi(protected, False))) == conf)
    _atomic(Path(root) / 'youtube-client.dpapi', protected)


def client_setup(root):
    '''Read on demand so that importing a credential never needs a service restart.'''
    try:
        path = Path(root) / 'youtube-client.dpapi'
        require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 16384)
        from voice_config import _dpapi
        return validate_client(json.loads(_dpapi(path.read_bytes(), False)))
    except Exception:
        return {'configured': False}


if __name__ == '__main__':
    import argparse
    from pairing import DEFAULT_ROOT
    parser = argparse.ArgumentParser(description='YouTube television client setup')
    parser.add_argument('--import-client', metavar='GOOGLE_JSON', type=Path)
    args = parser.parse_args()
    if args.import_client:
        try:
            import_client(args.import_client, DEFAULT_ROOT)
        except Exception:
            print('import rejected, check downloaded TV client JSON and Windows user')
            raise SystemExit(1) from None
    cfg = client_setup(DEFAULT_ROOT)
    print(json.dumps({'configured': cfg['configured'], 'guest': bool(cfg.get('apiKey'))}))
