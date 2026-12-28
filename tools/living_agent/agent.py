"""Ghosten 1.5.4 companion: pinned TV mTLS, independent loopback admin and CLI."""
from __future__ import annotations

import argparse
import hashlib
import hmac
import http.client
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import os
from pathlib import Path
import socket
import sys
import threading
import time
from urllib.parse import urlsplit, parse_qs

from engine import Engine
from trial_pc import classify, log as trial
from operations import Fault, READS, WRITES, ensure
from pairing import DEFAULT_ROOT, DEFAULT_PORT, SWITCHES, adb_pair, pair, tls, load, save, encode, interface_for
from provider import Codex, contract


def local_call(root, body):
    """PC-only API. Never expose this raw method to MCP."""
    cfg = load(Path(root))
    client = http.client.HTTPSConnection('127.0.0.1', cfg['port'] + 1, timeout=6, context=tls(Path(root), 'admin'))
    try:
        client.request('POST', '/local', body=encode(body), headers={'Content-Type': 'application/json'})
        resp = client.getresponse()
        obj = json.loads(resp.read())
        if resp.status != 200:
            raise Fault(resp.status, obj.get('error', 'request-failed'))
        return obj
    finally:
        client.close()


def wait_result(root, cid, seconds):
    deadline = time.monotonic() + seconds
    while True:
        result = local_call(root, {'action': 'result', 'commandId': cid})
        if result['status'] != 'queued' or time.monotonic() >= deadline:
            return result
        time.sleep(.5)


class Handler(BaseHTTPRequestHandler):
    server_version = 'Ghosten'
    sys_version = ''

    def log_message(self, *_):
        pass

    def handle_one_request(self):
        self.close_connection = True
        try:
            super().handle_one_request()
        except OSError:
            pass

    def _respond(self, code, obj):
        data = obj if isinstance(obj,bytes) else encode(obj)
        self.send_response(code)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Type', 'application/octet-stream' if isinstance(obj, bytes) else 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Connection', 'close')
        if code == 429:
            delay = 900
            if obj.get('error') == 'identify-busy':
                with self.server.engine.lock:
                    delay = max(1, self.server.engine.capabilities()['retryAfterSeconds'])
            self.send_header('Retry-After', str(delay))
        self.end_headers()
        self.wfile.write(data)

    def _dispatch(self):
        engine = self.server.engine
        local = self.server.local
        if not local:
            grant = self.headers.get('X-Grant-Ref', '')
            if not (len(self.headers.get_all('X-Grant-Ref') or []) == 1 and
                    grant.isascii() and hmac.compare_digest(engine.grant, grant)):
                # The pinned client can send its POST body in a second TLS record.
                # Closing Windows TCP with unread input can truncate the 403 body.
                # Discard only a bounded, unambiguous body. Never parse or dispatch it.
                lengths = self.headers.get_all('Content-Length') or []
                if (len(lengths) == 1 and lengths[0].isascii() and lengths[0].isdigit()
                        and len(lengths[0]) <= 6 and 0 < int(lengths[0]) <= 256 * 1024
                        and not self.headers.get('Transfer-Encoding') and not self.headers.get('Expect')):
                    timeout = self.connection.gettimeout()
                    try:
                        self.connection.settimeout(.25)
                        self.rfile.read(int(lengths[0]))
                    except OSError:
                        pass
                    finally:
                        self.connection.settimeout(timeout)
                raise Fault(403, 'wrong-grant')
        uri = urlsplit(self.path)
        ensure(not uri.netloc and not uri.scheme and len(self.path) <= 256)
        size = int(self.headers.get('Content-Length', '0'))
        ensure(0 <= size <= 256 * 1024, 413, 'body-too-large')
        ensure(not self.headers.get('Transfer-Encoding') and not self.headers.get('Content-Encoding'))
        ensure(len(self.headers.get_all('Content-Length') or []) <= 1)
        data = json.loads(self.rfile.read(size), object_pairs_hook=contract.unique_keys) if size else {}
        ensure(type(data) is dict)
        if local:
            ensure(uri.path == '/local' and self.command == 'POST', 404, 'not-found')
            return 200, engine.local(data)
        if uri.path.startswith(('/v1/cache/', '/v1/rescue/')):
            ensure(not uri.query and not uri.fragment and (self.command != 'GET' or size == 0))
        if uri.path.startswith('/v1/media/'):
            from public_edition import KEY, deliver
            ensure(self.command in ('GET', 'HEAD') and self.path == '/v1/media/' + KEY and size == 0,
                   404, 'not-found')
            try:
                deliver(self, engine)
            except OSError:
                self.close_connection = True
            return None
        if uri.path == '/v1/video/config':
            from youtube_gateway import client_setup
            ensure(self.path == uri.path and self.command == 'GET' and size == 0)
            ensure(engine.settings.get('metadata'), 403, 'not-authorized')
            return 200, client_setup(engine.root)
        if uri.path == '/v1/video/youtube':
            from youtube_gateway import upgrade
            ensure(size == 0 and not uri.query)
            upgrade(self, engine)
            return None
        if uri.path == '/v1/voice':
            from voice_channel import upgrade
            ensure(size == 0 and not uri.query)
            upgrade(self)
            return None
        if self.command == 'GET' and uri.path.startswith('/v1/visuals/'):
            from follow_store import visual_file
            ensure(engine.settings['metadata'],403,'not-authorized')
            raw = visual_file(engine.root,uri.path.removeprefix('/v1/visuals/'))
            ensure(engine.settings['metadata'],403,'not-authorized')
            category = 'index' if uri.path.endswith('/index.json') else ('metadata' if uri.path.endswith('.json') else 'image')
            with engine.lock:
                engine.maintain()
                ensure(engine.settings['metadata'],403,'not-authorized')
                engine.visual_reads[category] += 1
            return 200,raw
        delay = 0
        if self.command == 'GET' and uri.path == '/v1/commands':
            delay = min(20, int(parse_qs(uri.query).get('wait', ['0'])[0]))
        deadline = time.monotonic() + delay
        while True:
            response = engine.tv(self.command, uri.path, data, self.headers.get('Idempotency-Key'))
            if response.get('commands') != [] or time.monotonic() >= deadline:
                break
            time.sleep(.25)
        return (202 if self.command == 'POST' and uri.path == '/v1/jobs' else 200), response

    def do_GET(self):
        started = time.monotonic()
        module, event = classify(self.path, self.server.local)
        self.video_scene = self.video_reason = 0
        result = None
        code = 503
        try:
            with trial.bound(trial.header(self.headers)):
                result = self._dispatch()
        except Fault as err:
            result = err.http, {'error': err.code}
        except (ValueError, TypeError, RecursionError, KeyError, OverflowError):
            result = 422, {'error': 'invalid-request'}
        except Exception:
            result = 503, {'error': 'not-available'}
        # Voice has separate connection and session measurements after upgrade.
        if result is not None:
            try:
                self._respond(*result)
                code = result[0]
            except OSError:
                code = 499
                raise
            finally:
                video = dict(scene=self.video_scene, reason=self.video_reason) if module == 'video' else {}
                trial.http(module, event, code, started, self.headers, **video)

    def do_HEAD(self):
        if not self.path.startswith('/v1/media/'):
            return self.send_error(404)
        return self.do_GET()

    do_POST = do_DELETE = do_GET


class Listener(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, engine, address, network, local=False):
        self.engine = engine
        self.network = ipaddress.ip_network(network)
        self.local = local
        self.ctx = tls(engine.root, 'server')
        self.pin = engine.settings[('admin' if local else 'tv') + 'Fingerprint']
        from youtube_gateway import TV_TUNNELS
        self.limit = threading.BoundedSemaphore(12 if local else TV_TUNNELS + 6)
        super().__init__(address, Handler)
        self.thread = threading.Thread(target=self.serve_forever, daemon=True)
        self.thread.start()

    def verify_request(self, request, address):
        return ipaddress.ip_address(address[0]) in self.network and self.limit.acquire(blocking=False)

    def process_request_thread(self, request, client_address):
        try:
            request.settimeout(7)
            with self.ctx.wrap_socket(request, server_side=True) as conn:
                peer = hashlib.sha256(conn.getpeercert(binary_form=True)).hexdigest()
                if hmac.compare_digest(self.pin, peer):
                    self.finish_request(conn, client_address)
        except OSError:
            pass
        finally:
            self.limit.release()
            request.close()

    def handle_error(self, *_):
        pass  # Never log remote request bodies or traceback details.

    def close(self):
        self.shutdown()
        self.server_close()


def advertise(cfg, ip):
    if ipaddress.ip_address(ip).is_loopback:
        return None
    try:
        from zeroconf import ServiceInfo, Zeroconf, IPVersion
    except ImportError:
        return None
    kind = '_ghosten._tcp.local.'
    name = cfg['serverName']
    svc = ServiceInfo(kind, name.split('.')[0] + '.' + kind, addresses=[socket.inet_aton(ip)],
                      port=cfg['port'], properties={'v': '1'}, server=name + '.')
    server = Zeroconf(interfaces=[ip], ip_version=IPVersion.V4Only)
    try:
        server.register_service(svc)
    except Exception:
        server.close()
        return None
    return server


def serve(root, model=None):
    cfg = load(root)
    ensure(not cfg.get('revoked'), 403, 'unpaired')
    engine = Engine(root, model or Codex())
    if model is None:
        from daily import IncrementalReview
        engine.follow_wakeup = IncrementalReview(root, engine.grant)
    from voice_history import start_history, stop_history
    tv = admin = mdns = route = None
    try:
        admin = Listener(engine, ('127.0.0.1', cfg['port'] + 1), '127.0.0.1/32', True)
        if model is None:
            start_history(root)
            from discovery import schedule
            schedule(engine)
            from catalogue_mirror import start as start_mirror
            start_mirror(engine)
            def prepare_public():
                try:
                    engine.catalog.resolver.index.refresh()
                except Exception:
                    trial.record('ai','film_index','error')
            threading.Thread(target=prepare_public,daemon=True,name='public-search-index').start()
        while not engine.stopping.is_set():
            with engine.lock:
                try:
                    engine.maintain()
                except Fault:
                    break
            # Reap durable rescue work outside the interactive request lock.
            engine.rescue.maintain(engine.settings, engine.stopping.is_set())
            try:
                current = interface_for(name=cfg['nic'])
            except ValueError:
                current = None
            if current != route:
                if mdns:
                    mdns.close()
                    mdns = None
                if tv:
                    tv.close()
                    tv = None
                route = current
                if current:
                    _, ip, network = current
                    # Follow DHCP changes only on the enrolled adapter and home subnet.
                    if network == cfg['network']:
                        tv = Listener(engine, (ip, cfg['port']), network)
                        mdns = advertise(cfg, ip)
            engine.stopping.wait(1)
    finally:
        if mdns:
            mdns.close()
        if tv:
            tv.close()
        if admin:
            admin.close()
        if model is None:
            stop_history()
        engine.close()


def print_result(result):
    print(json.dumps(result, indent=2, ensure_ascii=False))


def main():
    parser = argparse.ArgumentParser(description='Ghosten TV PC Agent')
    parser.add_argument('--state', type=Path, default=DEFAULT_ROOT)
    sub = parser.add_subparsers(dest='action', required=True)
    init = sub.add_parser('init')
    init.add_argument('--host', required=True)
    init.add_argument('--owner', default='家庭')
    init.add_argument('--port', type=int, default=DEFAULT_PORT)
    destination = init.add_mutually_exclusive_group(required=True)
    destination.add_argument('--adb')
    destination.add_argument('--out', type=Path)
    revoke = sub.add_parser('revoke')
    revoke.add_argument('--adb')
    for cmd in (init, revoke):
        cmd.add_argument('--adb-bin', default='adb')
    allow = sub.add_parser('allow', help='Replace all permissions, omitted switches turn off.')
    allow.add_argument('--management', action='store_true')
    allow.add_argument('--titles', action='store_true')
    allow.add_argument('--identify', action='store_true')
    allow.add_argument('--metadata', action='store_true', help='Allow TV to look up normalized work titles')
    allow.add_argument('--auto-apply', action='store_true', dest='autoApply')
    allow.add_argument('--import-shares', action='store_true', dest='importShares')
    for action in ('serve', 'status', 'stop', 'mcp'):
        sub.add_parser(action)
    for action in ('approve', 'reject', 'preview', 'result'):
        sub.add_parser(action).add_argument('commandId')
    movies=sub.add_parser('movie',help='Read one JSON movie tool call on stdin.')
    movies.add_argument('tool')
    request = sub.add_parser('request')
    request.add_argument('op', choices=sorted(READS | WRITES))
    request.add_argument('--target')
    request.add_argument('--rev')
    request.add_argument('--args', default='{}')
    request.add_argument('--wait', type=int, default=15)
    args = parser.parse_args()
    root, action = args.state.resolve(), args.action
    if action == 'init':
        ensure(0 < len(args.owner) <= 64)
        tv = pair(root, args.host, args.port, args.owner)
        try:
            if args.adb:
                adb_pair(args.adb_bin, args.adb, tv)
            else:
                with args.out.open('xb') as stream:
                    if os.name != 'nt':
                        os.chmod(args.out, 0o600)
                    stream.write(encode(tv))
        except Exception:
            save(root, {**load(root), 'revoked': True})
            raise
        return print_result({'paired': bool(args.adb), 'host': tv['host'], 'port': tv['port']})
    if action == 'allow':
        cfg = load(root)
        ensure(not cfg.get('revoked'), 403, 'unpaired')
        ensure(not args.autoApply or args.identify, 422, 'auto-apply-requires-identify')
        ensure(not args.titles or args.management, 422, 'titles-require-management')
        permissions = {key: getattr(args, key) for key in SWITCHES}
        if any(cfg[k] != permissions[k] for k in SWITCHES):
            cfg['queueEpoch'] = os.urandom(12).hex()
        save(root, {**cfg, **permissions})
        if not all(permissions[k] for k in ('identify','titles','metadata')):
            from voice_history import clear_history
            clear_history(root)
        from follow_store import enabled, forget_private
        if not enabled(permissions) or not permissions['importShares']:
            forget_private(root)
        elif not permissions['identify'] and (root / 'follow25.sqlite').is_file():
            from follow_store import store, clear_rescue
            with store(root) as (db, _):
                clear_rescue(db)
        return print_result(permissions)
    if action == 'revoke':
        save(root, {**load(root), **dict.fromkeys(SWITCHES, False), 'revoked': True})
        (root/'approved-v36.bin').unlink(missing_ok=True)
        from follow_store import forget_private
        from voice_history import clear_history
        clear_history(root)
        forget_private(root)
        if args.adb:
            adb_pair(args.adb_bin, args.adb)
        return print_result({'revoked': True})
    if action == 'serve':
        trial.start('pc')
        try:
            return serve(root)
        except Exception:
            trial.record('trial', 'service', 'error')
            raise
        finally:
            trial.stop()
    if action == 'mcp':
        from agent_mcp import run
        return run(root, local_call, wait_result)
    if action=='movie':
        from agent_mcp import Bridge, MOVIES
        ensure(args.tool in MOVIES)
        data=json.loads(sys.stdin.buffer.read(4097),object_pairs_hook=contract.unique_keys)
        print_result(Bridge(root,local_call,wait_result).call(args.tool,data))
        return
    body = {'action': action}
    if action == 'request':
        body.update(op=args.op, targetRef=args.target, expectedRev=args.rev,
                    args=json.loads(args.args, object_pairs_hook=contract.unique_keys))
    if hasattr(args, 'commandId'):
        body.update(commandId=args.commandId)
    if action == 'approve':
        ensure(sys.stdin.isatty(), 403, 'terminal-confirmation-required')
        print_result(local_call(root, {**body, 'action': 'preview'}))
        ensure(input('确认在电视上应用这次更改？输入 YES 同意  ').strip() == 'YES', 403, 'cancelled')
    result = local_call(root, body)
    if action == 'request' and result.get('status') == 'queued':
        result = wait_result(root, result['commandId'], min(args.wait, 60))
    print_result(result)


if __name__ == '__main__':
    if sys.stdout and hasattr(sys.stdout, 'reconfigure'):
        sys.stdout.reconfigure(encoding='utf-8')
    try:
        main()
    except KeyboardInterrupt:
        pass
    except Fault as err:
        raise SystemExit(err.code) from None
    except Exception as err:
        # Do not echo raw requests, serials, paths or credential-bearing text.
        code = str(err) if isinstance(err, ValueError) and str(err).replace('-', '').isascii() and str(err).replace('-', '').isalpha() else type(err).__name__
        raise SystemExit('Ghosten: ' + code[:80]) from None
