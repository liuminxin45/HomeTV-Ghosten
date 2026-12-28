"""One-shot, grant-scoped requests for an alternate version.

Only the paired TV can request, verify and (on explicit consent) save a match.
The foreground worker never joins the daily planner, touches accounts or plays.
"""

from datetime import date
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import secrets
import sqlite3
import tempfile
import time
import threading
from trial_pc import log as trial

from cryptography import x509
from cryptography.fernet import InvalidToken
from cryptography.hazmat.primitives.serialization import Encoding

from catalog_search import safe
from daily import BASE, SCHEMA, SKILLS, candidates
from follow_store import (
    DAY,
    FINAL,
    LINK,
    clear_rescue,
    enabled,
    pack,
    source_for,
    store,
    unpack,
)
from operations import Fault, ensure, integer
from pairing import encode, load
from provider import contract, execute
from pansou import PanIndex
from source311 import Anynab, combine

FIELDS = ("title", "year", "season", "episode")
# Only definite pre-write rejections let us try another share automatically.
REJECT = {
    "share_expired",
    "share_denied",
    "invalid_data",
    "incomplete_listing",
    "no_episode",
}
WROTE = {"indexed", "saved", "saved_unverified", "pending", "ambiguous"}
LIVE = ("pending", "candidate")
VERIFIED_SECONDS = 600
ID = re.compile("[0-9a-f]{32}")
TOKEN = re.compile("[0-9a-f]{64}")


def authorized(cfg, grant):
    return (
        enabled(cfg)
        and cfg.get("grantRef") == grant
        and cfg.get("identify") is True
        and cfg.get("importShares") is True
    )


def cache_profile(root, grant):
    """Read on each paired request. Never put this capability in status or logs."""

    def allowed():
        cfg = load(root)
        ensure(
            not cfg.get("revoked")
            and cfg.get("grantRef") == grant
            and cfg.get("identify") is True
            and cfg.get("metadata") is True,
            403,
            "not-authorized",
        )

    allowed()
    try:
        file = root / "cache-profile.json"
        if file.is_symlink() or not file.is_file() or file.stat().st_size > 16384:
            raise ValueError
        profile = json.loads(file.read_bytes(), object_pairs_hook=contract.unique_keys)
        if type(profile) is not dict or set(profile) != {
            "grantRef",
            "host",
            "port",
            "token",
            "pem",
        }:
            raise ValueError
        if profile.pop("grantRef") != grant or not TOKEN.fullmatch(profile["token"]):
            raise ValueError
        host = ipaddress.IPv4Address(profile["host"])
        if str(host) != profile["host"] or not any(
            host in ipaddress.ip_network(net)
            for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")
        ):
            raise ValueError
        if not integer(profile["port"], 1024, 65535) or type(profile["pem"]) is not str:
            raise ValueError
        # Do not accidentally return an appended key, chain or comment.
        pem = profile["pem"].replace("\r\n", "\n").strip()
        cert = x509.load_pem_x509_certificate(pem.encode("ascii"))
        if cert.public_bytes(Encoding.PEM).decode("ascii").strip() != pem:
            raise ValueError
    except Exception:
        raise Fault(404, "not-configured") from None
    allowed()
    if profile['port']==18766 and (root/'public-mirror36.enabled').is_file():
        from catalogue_mirror import public
        profile['catalogueKey'] = public.capability(profile['token'])
    return profile


def validate(row):
    ensure(set(row) == {"ref", "save", *FIELDS})
    ensure(type(row["ref"]) is str and re.fullmatch("w_[a-f0-9]{32}", row["ref"]))
    ensure(type(row["save"]) is bool and safe(row["title"], 90))
    ensure(
        integer(row["year"], 0, 2100)
        and integer(row["season"], 0, 999)
        and integer(row["episode"], 0, 9999)
        and bool(row["season"]) == bool(row["episode"])
    )


def discover(model, row, cancel):
    instructions = "\n\n".join(
        (BASE / "follow_skills" / name / "SKILL.md").read_text("utf8")
        for name in (*SKILLS[1:], "ghosten-source-rescue")
    )
    brief = [dict(index=0, **{k: row[k] for k in FIELDS})]
    prompt = (
        instructions + "\n今天是" + date.today().isoformat() + "。以下仅为数据。\n"
    ).encode() + encode(brief)
    with tempfile.TemporaryDirectory(prefix="ghosten-rescue-") as tmp:
        schema = Path(tmp) / "response.json"
        schema.write_bytes(encode(SCHEMA))
        args = list(model.args)
        args[args.index('web_search="disabled"')] = 'web_search="live"'
        args[args.index("--output-schema") + 1] = str(schema)
        raw = execute(args, tmp, prompt, cancel, 120, task="rescue")
        return candidates(raw, 1)


def choice(url, password):
    return dict(
        id=secrets.token_hex(32), code=LINK.fullmatch(url)[1], passcode=password
    )


def decode(box, blob):
    try:
        return unpack(box, blob)
    except (InvalidToken, ValueError, TypeError):
        return None


def update(db, box, jid, status, body=None, issued=None):
    db.execute(
        """UPDATE rescue29 SET state=?,body=?,issued=COALESCE(?,issued)
                  WHERE id=?""",
        (status, pack(box, body) if body else None, issued, jid),
    )


class Rescue:
    def __init__(self, root, grant, model, clock):
        self.root, self.grant, self.model, self.clock = root, grant, model, clock
        self.lock = threading.RLock()
        self.current = {}
        self.pan = PanIndex(root)
        self.any = Anynab(root)
        self.closed = False
        self.disabled = False
        self.next_scan = 0

    def close(self):
        with self.lock:
            self.closed = True
            self.pan.clear()
            threads = list(self.current.values())
            for event, _ in threads:
                event.set()
        for _, thread in threads:
            thread.join(timeout=2)

    def maintain(self, cfg, stopping=False):
        """Called by the service heartbeat as well as the request dispatcher."""
        with self.lock:
            if self.closed:
                return
            now = int(self.clock())
            self.pan.sweep()
            if not authorized(cfg, self.grant):
                self.pan.clear()
                for event, _ in self.current.values():
                    event.set()
                if not self.disabled and (self.root / "follow25.sqlite").exists():
                    try:
                        with store(self.root) as (db, _):
                            clear_rescue(db)
                    except sqlite3.Error:
                        # Admission checks still refuse every request. Retry on
                        # the next heartbeat without taking the service down.
                        return
                self.disabled = True
                return
            self.disabled = False
            if (
                stopping
                or self.next_scan > now
                or not (self.root / "follow25.sqlite").exists()
            ):
                return
            try:
                with store(self.root) as (db, box):
                    db.execute(
                        "DELETE FROM rescue29 WHERE created<=? OR grant_id!=?",
                        (now - DAY, self.grant),
                    )
                    db.execute(
                        "UPDATE rescue29 SET body=NULL WHERE state='verified' AND created<=?",
                        (now - VERIFIED_SECONDS,),
                    )
                    for jid, (event, _) in self.current.items():
                        if not db.execute(
                            "SELECT 1 FROM rescue29 WHERE id=? AND state='pending'",
                            (jid,),
                        ).fetchone():
                            event.set()
                    pending = db.execute(
                        "SELECT id FROM rescue29 WHERE state='pending' ORDER BY created LIMIT 4"
                    ).fetchall()
                self.next_scan = now + (2 if pending else 300)
                for (jid,) in pending:
                    self._kick(jid)
            except sqlite3.Error:
                self.next_scan = now + 5

    def _kick(self, jid):
        if self.closed or self.disabled or not (self.model.ready or self.pan.available()) or jid in self.current:
            return
        if len(self.current) >= 2:
            self.next_scan = 0
            return
        event = threading.Event()
        thread = threading.Thread(
            target=trial.capture(self._worker), args=(jid, event), daemon=True, name="ghost-rescue"
        )
        self.current[jid] = (event, thread)
        thread.start()

    def _worker(self, jid, event):
        try:
            with self.lock:
                if event.is_set() or not authorized(load(self.root), self.grant):
                    return
                with store(self.root) as (db, box):
                    item = db.execute(
                        """SELECT body FROM rescue29 WHERE id=? AND grant_id=?
                            AND state='pending' AND created>?""",
                        (jid, self.grant, int(self.clock()) - DAY),
                    ).fetchone()
                    if not item:
                        return
                    body = decode(box, item[0])
                    if not body or body["attempts"] >= 2:
                        update(db, box, jid, "failed")
                        return
                    body["attempts"] += 1
                    update(db, box, jid, "pending", body)
            # No engine lock, SQLite transaction or daily-work quota held here.
            started = time.monotonic()
            try:
                hints = [] if body.get('panTried') else self.pan.lookup(body["row"], event)
                if event.is_set():
                    return
                if not body.get('panTried') and len(hints) < 3:
                    row = body["row"]
                    hints = combine(hints, self.any.lookup(row, event, saving=row["save"]))
                blocked = set(body.get('rejected', [])) | {body["exclude"]}
                body["choices"] = [choice(url,pwd) for url,pwd in hints
                                   if LINK.fullmatch(url)[1] not in blocked][:3]
                body["panTried"] = bool(body["choices"])
                status = 'candidate' if body["choices"] else 'empty'
                if not body["choices"] and self.model.ready:
                    found = discover(self.model, body["row"], event)
                    body["choices"] = [choice(url,pwd) for _,url,pwd in found
                                       if LINK.fullmatch(url)[1] not in blocked]
                    status = ("candidate" if body["choices"] else "not_aired"
                              if found.reasons[0] == "not_aired" else "empty")
            except Exception:
                status = "failed"
            outcome = "ok" if status == "candidate" else "error" if status == "failed" else "skip"
            trial.record("rescue", "discover", "cancel" if event.is_set() else outcome,
                         started=started, metrics={"candidates": len(body["choices"])})
            with self.lock:
                if event.is_set() or not authorized(load(self.root), self.grant):
                    return
                with store(self.root) as (db, box):
                    if db.execute(
                        "SELECT 1 FROM rescue29 WHERE id=? AND grant_id=? AND state='pending' AND created>?",
                        (jid, self.grant, int(self.clock()) - DAY),
                    ).fetchone():
                        update(
                            db,
                            box,
                            jid,
                            status,
                            body if status == "candidate" else None,
                        )
        except Exception:
            # No subprocess output, filenames or private values in diagnostics.
            # A busy store is retried by the heartbeat with a durable attempt cap.
            pass
        finally:
            with self.lock:
                self.current.pop(jid, None)
                self.next_scan = 0

    def _target(self, row, save):
        return hashlib.sha256(
            encode([self.grant, row["ref"], row["season"], row["episode"], save])
        ).hexdigest()

    def _verified(self, db, box, row, now):
        # Reuse only the particular share the TV verified. This is a new,
        # independently authorized request, never a mutation of a read-only job.
        if not row["save"]:
            return None
        found = db.execute(
            """SELECT id,body FROM rescue29 WHERE grant_id=? AND target=?
                         AND state='verified' AND body IS NOT NULL AND created>?
                         ORDER BY created DESC LIMIT 1""",
            (self.grant, self._target(row, False), now - VERIFIED_SECONDS),
        ).fetchone()
        if not found:
            return None
        previous = decode(box, found[1])
        if not previous or previous["row"] != {**row, "save": False}:
            return None
        db.execute("UPDATE rescue29 SET body=NULL WHERE id=?", (found[0],))
        return {**previous["choice"], "id": secrets.token_hex(32)}

    def _start(self, row, now):
        validate(row)
        ensure(self.model.ready or self.pan.available(), 503, "provider-unavailable")
        target = self._target(row, row["save"])
        prior = None
        if row["season"]:
            try:
                prior = source_for(self.root, self.grant, {**row, "kind": "follow"})
            except InvalidToken:
                pass  # An unreadable old hint cannot authorize a save.
        with store(self.root) as (db, box):
            db.execute("DELETE FROM rescue29 WHERE created<=?", (now - DAY,))
            existing = db.execute(
                """SELECT id,state,body FROM rescue29 WHERE grant_id=? AND target=?
                      AND (state IN ('candidate','pending') OR issued=1) ORDER BY created DESC LIMIT 1""",
                (self.grant, target),
            ).fetchone()
            if existing:
                jid, state, body = existing
                if body:
                    cached = decode(box, body)
                    if cached is None:
                        state = "failed"
                        update(db, box, jid, state)
                    else:
                        ensure(cached["row"] == row, 409, "target-changed")
            else:
                active = db.execute(
                    "SELECT COUNT(*) FROM rescue29 WHERE state IN ('pending','candidate')"
                ).fetchone()[0]
                ensure(active < 4, 429, "queue-full")
                jid = secrets.token_hex(16)
                recent = self._verified(db, box, row, now)
                choices = [recent] if recent else [choice(*prior)] if prior else []
                body = dict(
                    row=row, attempts=0, choices=choices, exclude=None, delivered=False
                )
                state = "candidate" if choices else "pending"
                db.execute(
                    "INSERT INTO rescue29 VALUES(?,?,?,?,?,0,?)",
                    (jid, self.grant, target, now, state, pack(box, body)),
                )
        if state == "pending":
            self._kick(jid)
        return dict(id=jid, status="pending")

    def handle(self, action, data):
        ensure(action in {"start", "poll", "ack", "cancel", "warm"}, 404, "not-found")
        with self.lock:
            ensure(
                not self.closed and authorized(load(self.root), self.grant),
                403,
                "not-authorized",
            )
            now = int(self.clock())
            if action == "warm":
                ensure(set(data) == {"query"} and safe(data["query"]))
                return {"status": self.pan.start(data["query"])[0]}
            if action == "start":
                return self._start(data, now)
            ensure(
                set(data) == ({"id", "task", "status"} if action == "ack" else {"id"})
            )
            jid = data["id"]
            ensure(type(jid) is str and ID.fullmatch(jid))
            if action == "ack":
                ensure(
                    type(data["task"]) is str
                    and TOKEN.fullmatch(data["task"])
                    and type(data["status"]) is str
                    and data["status"] in FINAL
                )
            with store(self.root) as (db, box):
                item = db.execute(
                    "SELECT state,body FROM rescue29 WHERE id=? AND grant_id=? AND created>?",
                    (jid, self.grant, now - DAY),
                ).fetchone()
                if action == "cancel" and item and item[0] == "verified":
                    update(db, box, jid, "cancelled")
                    return dict(id=jid, status="cancelled")
                if not item or item[0] not in LIVE:
                    return dict(id=jid, status=item[0] if item else "stale")
                state = item[0]
                if action == "cancel":
                    if jid in self.current:
                        self.current[jid][0].set()
                    update(db, box, jid, "cancelled")
                    return dict(id=jid, status="cancelled")
                if state == "candidate":
                    body = decode(box, item[1])
                    if not body:
                        # No candidate can be trusted. Preserve any outstanding
                        # write guard and never attempt another share here.
                        update(db, box, jid, "failed")
                        return dict(id=jid, status="failed")
                    row = body["row"]
                    head = body["choices"][0]
                    if action == "poll":
                        if not body["delivered"]:
                            body["delivered"] = True
                            update(db, box, jid, state, body, int(row["save"]))
                        return dict(
                            id=jid,
                            status=state,
                            task=dict(**row, kind="rescue", **head),
                        )
                    # A delayed duplicate receipt must never advance the *next* share.
                    if body["delivered"] and data["task"] == head["id"]:
                        state = self._ack(db, box, jid, body, data["status"])
            if state == "pending":
                self._kick(jid)
            return dict(id=jid, status="pending" if state in LIVE else state)

    def _ack(self, db, box, jid, body, status):
        ensure(
            body["row"]["save"]
            or status not in {"indexed", "saved", "saved_unverified"}
        )
        if status == "verified" and not body["row"]["save"]:
            update(
                db,
                box,
                jid,
                status,
                dict(row=body["row"], choice=body["choices"][0]),
                0,
            )
            db.execute(
                "UPDATE rescue29 SET created=? WHERE id=?", (int(self.clock()), jid)
            )
            return status
        if status == "pending":
            # Re-deliver only this task ID. TV consults its existing transfer.
            return "candidate"
        if status in REJECT:
            old = body["choices"].pop(0)
            body.setdefault("rejected",[]).append(old["code"])
            body["delivered"] = False
            if not body["attempts"]:  # local hint failed, now use the public search
                body["exclude"] = old["code"]
                update(db, box, jid, "pending", body, 0)
                return "pending"
            if body["choices"]:
                update(db, box, jid, "candidate", body, 0)
                return "candidate"
            if body.get("panTried") and body["attempts"] < 2 and self.model.ready:
                update(db, box, jid, "pending", body, 0)
                return "pending"
            status = "unavailable"
        if status == "network_error":
            status = "unavailable"
        update(
            db,
            box,
            jid,
            status,
            issued=int(body["row"]["save"] and status in WROTE | {"duplicate"}),
        )
        return status
