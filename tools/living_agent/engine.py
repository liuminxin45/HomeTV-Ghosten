"""One paired owner. Queries stay in memory. Approved writes use an encrypted outbox."""
from __future__ import annotations

from dataclasses import dataclass, field
import hashlib
import json
import math
import queue
import secrets
import sqlite3
import threading
import time

from operations import READS, WRITES, IMPORT, Fault, ID, command_args, clean_result, ensure
from pairing import SWITCHES, load, encode
from provider import check_output, model_input
from trial_pc import log as trial
from catalog_search import CatalogSearch
from command_store import Outbox, LIFETIME, DONE, import_batch, deliver
from rescue import Rescue, cache_profile, authorized


# Rate-limit starts. Accepted job IDs
# remain in the separate replay ledger even after the model slot reopens.
START_INTERVAL = 20
FAILURE_DELAYS = (60, 120, 240, 480, 900)


@dataclass
class Job:
    payload: dict
    expires: int
    status: str = 'queued'
    result: dict | None = None
    cancel: threading.Event = field(default_factory=threading.Event)
    trace: str | None = field(default_factory=trial.current)

    def clear(self):
        self.cancel.set()
        self.result = self.payload = None


class Engine:
    def __init__(self, root, model, *, clock=time.time):
        self.root = root
        self.model = model
        self.catalog = CatalogSearch(model, clock, root)
        self.movie_tools = CatalogSearch(model,clock,resolver=self.catalog.resolver)
        from voice_research import Research
        self.research = Research(model, clock, self.catalog.resolver)
        self.follow_wakeup = None
        self.clock = clock
        self.running = False
        self.settings = load(root)
        self.grant = self.settings['grantRef']
        self.rescue = Rescue(root, self.grant, model, clock)
        self.jobs = {}
        self.outbox = Outbox(root, self.settings)
        self.commands = self.outbox.restore(self.settings, self.clock())
        self.stopping = threading.Event()
        self.lock = threading.RLock()
        self.follow_gate = threading.Lock()
        self.work = queue.Queue()
        self.last_seen = 0
        self.visual_reads = dict(index=0, metadata=0, image=0)
        self.db = sqlite3.connect(root / 'budget.sqlite', check_same_thread=False)
        with self.db:
            self.db.execute('CREATE TABLE IF NOT EXISTS attempts (id TEXT PRIMARY KEY, digest TEXT, created INTEGER)')
            self.db.execute('CREATE TABLE IF NOT EXISTS pacing (id INTEGER PRIMARY KEY CHECK(id=1), '
                            'failures INTEGER NOT NULL, resume REAL NOT NULL)')
            # Upgrade old ledgers without erasing their idempotency records.
            self.db.execute('INSERT OR IGNORE INTO pacing SELECT 1,0,COALESCE(MAX(created)+?,0) FROM attempts',
                            (START_INTERVAL,))
            self.failures, resume = self.db.execute('SELECT failures,resume FROM pacing WHERE id=1').fetchone()
            self.resume = min(resume, self.clock() + FAILURE_DELAYS[-1])
        self.thread = threading.Thread(target=self._worker, daemon=True, name='ghost-agent')
        self.thread.start()

    def close(self):
        self.stopping.set()
        with self.lock:
            for job in self.jobs.values():
                job.clear()
            self.commands.clear()
            self.catalog.clear()
            self._clear_public()
            self.movie_tools.clear()
            self.research.clear()
            if self.follow_wakeup is not None:
                self.follow_wakeup.clear()
        self.rescue.close()
        self.work.put(None)
        self.thread.join(timeout=6)
        self.db.close()

    def _clear_public(self):
        resolver=self.catalog.resolver
        with resolver.lock:
            resolver.details.clear()
            resolver.recent.clear()

    def maintain(self):
        """Caller holds lock. Revoke even in-flight tasks before commit."""
        cfg = load(self.root)
        if cfg.get('revoked') or cfg.get('grantRef') != self.grant:
            self.stopping.set()
        changed = cfg.get('revoked') or self.outbox.identity(cfg) != self.outbox.scope
        if changed:
            self.outbox.reset(cfg)
        if self.stopping.is_set() or changed:
            for job in self.jobs.values():
                job.clear()
            self.jobs.clear()
            self.commands.clear()
            self.catalog.clear()
            self._clear_public()
            self.movie_tools.clear()
            self.research.clear()
            if self.follow_wakeup is not None:
                self.follow_wakeup.clear()
        self.catalog.maintain()
        self.movie_tools.maintain()
        self.research.maintain()
        if changed:
            self.rescue.maintain(cfg, self.stopping.is_set())
        self.settings = cfg
        if self.stopping.is_set():
            raise Fault(403, 'unpaired')
        now = self.clock()
        for jid in list(self.jobs):
            if self.jobs[jid].expires <= now:
                self.jobs.pop(jid).clear()
        expired = [k for k, v in self.commands.items() if v['expiresAt'] <= now]
        dirty = False
        for cid in expired:
            row = self.commands.pop(cid)
            dirty |= row['approved']
        if dirty and not self.outbox.broken:
            try:
                self.outbox.commit(self.commands)
            except Fault:
                pass  # expired rows are filtered again during recovery

    def make_room(self, count):
        # Leave room for status reads and approvals even with a full import batch.
        for key, row in list(self.commands.items()):
            if len(self.commands) + count <= 100:
                return
            if row['approved'] and row['status'] not in ('queued','pending_review'):
                del self.commands[key]
        ensure(len(self.commands) + count <= 100,429,'queue-full')

    def _replace(self, item):
        staged = self.commands.copy()
        staged[item['commandId']] = item
        if item['approved']:
            self.outbox.commit(staged)
        self.commands = staged

    def _worker(self):
        while True:
            jid = self.work.get()
            if jid is None:
                break
            with self.lock:
                job = self.jobs.get(jid)
                if not job or job.status != 'queued' or job.expires <= self.clock():
                    continue
                self.running = True
                job.status = 'running'
                payload = job.payload
            started = time.monotonic()
            try:
                with trial.bound(job.trace):
                    reply = self.model(payload, job.cancel)
                    check_output(payload, reply)
            except Exception:
                reply = None  # Never propagate model text, stderr or filenames.
            with self.lock:
                self.running = False
                if self.jobs.get(jid) is job and not job.cancel.is_set() and job.expires > self.clock():
                    job.payload = None
                    job.result = reply
                    job.status = 'succeeded' if reply else 'failed'
                    job.expires = int(self.clock()) + 600
                    self._record_outcome(bool(reply))
            trial.record('index', 'identify', 'cancel' if job.cancel.is_set() else 'ok' if reply else 'error',
                         started=started, trace=job.trace)
            del job, payload, reply

    def _record_outcome(self, success):
        if success and not self.failures:
            return
        if success:
            self.failures = 0
        else:
            self.failures = min(self.failures + 1, len(FAILURE_DELAYS))
            self.resume = self.clock() + FAILURE_DELAYS[self.failures - 1]
        try:
            with self.db:
                self.db.execute('UPDATE pacing SET failures=?,resume=? WHERE id=1', (self.failures, self.resume))
        except sqlite3.Error:
            # Keep the worker alive and the in-memory backoff in force. New
            # admissions still require a successful durable ledger commit.
            pass

    def _retry_after(self):
        busy = self.running or any(job.status == 'queued' for job in self.jobs.values())
        return max(1 if busy else 0, math.ceil(self.resume - self.clock()))

    def capabilities(self):
        caps = {k: self.settings[k] for k in SWITCHES}
        caps['identify'] &= self.model.ready
        delay = self._retry_after() if caps['identify'] else 0
        caps.update(v=1, version=1, grantRef=self.grant, provider='cloud', maxBatch=32, timeout=90,
                    available=self.model.ready, remaining=int(caps['identify'] and delay == 0),
                    retryAfterSeconds=delay,
                    tasks=['media.identify.v1'] if caps['identify'] else [],
                    operations=sorted(READS | WRITES) if caps['management'] else [])
        from follow_store import enabled, policy
        caps['explore34'] = caps['metadata']
        caps['visuals'] = caps['metadata']
        from voice_config import capabilities as voice_capabilities
        caps['voice275'] = False
        if all(self.settings[k] for k in ('titles', 'metadata', 'identify')):
            caps.update(voice_capabilities(self.root))
        caps['movies35'] = all(self.settings[k] for k in ('identify','metadata','titles')) and not self.stopping.is_set()
        caps['pan30'] = authorized(self.settings, self.grant) and self.rescue.pan.available()
        caps['rescue29'] = caps['pan30'] or (authorized(self.settings, self.grant) and self.model.ready)
        caps['visualReads'] = self.visual_reads.copy()
        if enabled(self.settings):
            caps['follow25'] = policy(self.root)
            caps['follow257'] = True
            caps['gaps311'] = True
        return caps

    def _submit(self, body, key):
        ensure(self.settings['identify'], 403, 'not-authorized')
        ensure(self.model.ready, 503, 'provider-unavailable')
        ensure(set(body) <= {'type', 'grantRef', 'jobId', 'payload', 'expiresAt'})
        ensure(body.get('grantRef') == self.grant, 403, 'wrong-grant')
        ensure(body.get('type') == 'media.identify.v1')
        jid = body.get('jobId')
        ensure(type(jid) is str and ID.fullmatch(jid) and key == jid)
        payload = body.get('payload')
        ensure(len(encode(payload)) <= 65536, 413, 'batch-too-large')
        hints = model_input(payload)
        digest = hashlib.sha256(json.dumps(payload, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
        now = int(self.clock())
        with self.db:
            self.db.execute('DELETE FROM attempts WHERE created < ?', (now - 86400,))
            row = self.db.execute('SELECT digest FROM attempts WHERE id = ?', (jid,)).fetchone()
            if row:
                ensure(row[0] == digest, 409, 'idempotency-conflict')
                return self._job(jid)
            expires = body.get('expiresAt', now + 600)
            ensure(type(expires) is int and now < expires, 409, 'expired')
            ensure(self._retry_after() == 0, 429, 'identify-busy')
            resume = self.clock() + START_INTERVAL
            self.db.execute('INSERT INTO attempts VALUES(?,?,?)', (jid, digest, now))
            self.db.execute('UPDATE pacing SET resume=? WHERE id=1', (resume,))
        self.resume = resume
        self.jobs[jid] = Job(hints, min(expires, now + 600))
        self.work.put(jid)
        return self._job(jid)

    def _job(self, jid, action='get'):
        ensure(self.settings['identify'], 403, 'not-authorized')
        ensure(ID.fullmatch(jid))
        item = self.jobs.get(jid)
        if item and action in ('cancel', 'ack'):
            if action == 'ack':
                ensure(item.status not in ('queued', 'running'), 409, 'job-not-finished')
                self.jobs.pop(jid)
                item.status = 'expired'
            else:
                item.status = 'cancelled'
            item.clear()
        obj = {'jobId': jid, 'status': item.status if item else 'expired'}
        if item and item.result:
            obj['result'] = item.result
        return obj

    def _receipt(self, cid, body):
        item = self.commands.get(cid)
        ensure(item, 410, 'expired')
        if item['status'] in ('applied', 'rejected', 'stale', 'expired'):
            return {'ok': True}
        ensure(item['status'] == 'queued', 409, 'not-approved')
        status = body.get('status')
        ensure(status in ('pending_review', 'applied', 'rejected', 'stale', 'expired'))
        result = clean_result(item['op'], body.get('result') or {}, self.settings['titles'])
        item = dict(item, result=result)
        if status != 'pending_review':
            item['status'] = status
            item['expiresAt'] = int(self.clock()) + (LIFETIME if item['approved'] else 300)
            item['args'] = {}
        if item['op'] == IMPORT and (status != 'applied' or result.get('status') not in DONE):
            # An ambiguous commit, capacity error or stale account stops the whole batch.
            staged = self.commands.copy()
            staged[cid] = item
            for key, other in self.commands.items():
                if key != cid and other['op'] == IMPORT and other['status'] == 'queued':
                    staged[key] = dict(other, args={}, status='rejected')
            self.outbox.commit(staged)
            self.commands = staged
        else:
            self._replace(item)
        return {'ok': True}

    def _background(self, path, data):
        # SQLite and the provider-specific lock must not stall voice admission,
        # capabilities, interactive search, or inbox acknowledgements.
        with self.lock:
            self.maintain()
            self.last_seen = int(self.clock())
            settings = self.settings.copy()
        def current():
            cfg = load(self.root)
            return not self.stopping.is_set() and not cfg.get('revoked') and Outbox.identity(cfg) == Outbox.identity(settings)
        if path=='/v1/follow':
            from follow_store import exchange
            # Coalesce short bursts of household progress and acknowledgement traffic.
            # Do not block the engine lock, and never replay a submitted action.
            ensure(self.follow_gate.acquire(timeout=.35),429,'busy')
            try:
                ensure(current(),403,'not-authorized')
                result = exchange(self.root,settings,data,current=current)
                ensure(current(),403,'not-authorized')
                if self.follow_wakeup is not None and settings['importShares']:
                    self.follow_wakeup.notify(data)
            finally:
                self.follow_gate.release()
        else:
            result = self.rescue.handle(path.split('/')[-1],data)
        ensure(current(),403,'not-authorized')
        return result

    def tv(self, method, path, data, key):
        if method == 'POST' and (path=='/v1/follow' or path.startswith('/v1/rescue/') and len(path.split('/'))==4):
            return self._background(path,data)
        with self.lock:
            self.maintain()
            self.last_seen = int(self.clock())
            parts = path.split('/')
            if path == '/v1/capabilities' and method == 'GET':
                return self.capabilities()
            if path == '/v1/explore' and method == 'GET':
                ensure(not data and self.settings.get('metadata'), 403, 'not-authorized')
                from discovery import read_snapshot
                return read_snapshot(self.root)
            if path == '/v1/explore/open' and method == 'POST':
                ensure(self.settings.get('metadata') and set(data) == {'id'}, 403, 'not-authorized')
                from discovery import OpenJobs
                if not hasattr(self, 'public_editions'):
                    self.public_editions = OpenJobs(self.root)
                return self.public_editions.submit(data['id'])
            if path == '/v1/cache/profile' and method == 'GET':
                ensure(not data)
                return cache_profile(self.root, self.grant)
            if method == 'POST' and path in ('/v1/search', '/v1/search/poll', '/v1/search/cancel'):
                ensure(all(self.settings[k] for k in ('identify', 'titles', 'metadata')),
                       403, 'not-authorized')
                ensure(not self.stopping.is_set(),403,'not-authorized')
                return self.catalog.handle(parts[-1], data)
            if method == 'POST' and path in ('/v1/research/start','/v1/research/poll','/v1/research/cancel'):
                ensure(all(self.settings[k] for k in ('identify','titles','metadata')),403,'not-authorized')
                ensure(not self.stopping.is_set(),403,'not-authorized')
                return self.research.handle(parts[-1], data)
            if path == '/v1/jobs' and method == 'POST':
                return self._submit(data, key)
            if parts[:3] == ['', 'v1', 'jobs']:
                if len(parts) == 4 and method in ('GET', 'DELETE'):
                    return self._job(parts[3], 'get' if method == 'GET' else 'cancel')
                if len(parts) == 5 and parts[4] == 'ack' and method == 'POST':
                    return self._job(parts[3], 'ack')
            if parts[:3] == ['', 'v1', 'commands']:
                ensure(self.settings['management'] or self.settings['importShares'], 403, 'not-authorized')
                if len(parts) == 3 and method == 'GET':
                    return deliver(self.commands)
                if len(parts) == 5 and parts[4] == 'receipt' and method == 'POST':
                    return self._receipt(parts[3], data)
            raise Fault(404, 'not-found')

    def _command(self, op, target, revision, args, confirmed=False):
        command_args(op, target, revision, args)
        ensure(self.settings['importShares' if op == IMPORT else 'management'], 403, 'not-authorized')
        self.make_room(1)
        if op == IMPORT:
            ensure(confirmed is True, 403, 'approval-required')
            ensure(not any(row['op'] == IMPORT and row['status'] == 'queued'
                           for row in self.commands.values()), 409, 'import-busy')
        cid = 'c_' + secrets.token_hex(16)
        self._replace({
            'commandId': cid, 'op': op, 'grantRef': self.grant, 'args': args,
            'targetRefs': [target] if target else [], 'expectedRev': revision,
            'approved': confirmed, 'expiresAt': int(self.clock()) + 300,
            'status': 'queued' if op in READS or confirmed else 'pending_review',
        })
        return self._result(cid)

    def _result(self, cid):
        item = self.commands.get(cid)
        if not item:
            return {'commandId': cid, 'status': 'expired'}
        return {k: v for k, v in item.items() if k in ('commandId', 'status', 'result')}

    def local(self, body):
        with self.lock:
            self.maintain()
            action = body.get('action')
            cid = body.get('commandId')
            if action == 'status':
                caps = self.capabilities()
                del caps['grantRef']
                return dict(caps, lastSeen=self.last_seen, codex=self.model.version, youtube399=True, media311=True, voiceSave3117=True, weekly312=True, video316=True,
                            durable36=not self.outbox.broken, queuedWrites=sum(i['approved'] and i['status']=='queued' for i in self.commands.values()),
                            pending=[i['commandId'] for i in self.commands.values() if i['status'] == 'pending_review'])
            if action=='movies':
                ensure(all(self.settings[k] for k in ('identify','metadata','titles')) and not self.stopping.is_set(),403,'not-authorized')
                ensure(set(body)=={'action','op','payload'} and body['op'] in ('search','poll','cancel'))
                return self.movie_tools.handle(body['op'],body['payload'])
            if action == 'stop':
                self.stopping.set()
                return {'stopping': True}
            if action == 'result':
                return self._result(cid)
            if action == 'importBatch':
                return import_batch(self, body)
            if action == 'import':
                return self._command(IMPORT, None, None, body.get('args'), body.get('confirmed') is True)
            if action == 'request':
                ensure(body.get('op') != IMPORT, 403, 'not-authorized')
                return self._command(body.get('op'), body.get('targetRef'), body.get('expectedRev'), body.get('args', {}))
            if action in ('preview', 'approve', 'reject'):
                item = self.commands.get(cid)
                ensure(item and item['status'] == 'pending_review', 409, 'not-pending')
                if action == 'preview':
                    return {k: v for k, v in item.items() if k != 'grantRef'}
                self._replace(dict(item, approved=action=='approve', status='queued' if action=='approve' else 'rejected'))
                return self._result(cid)
            raise Fault(404, 'unknown-action')
