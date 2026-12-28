"""Small durable outbox for explicitly approved mutations only. No query history."""

import json
import os
import secrets
from pathlib import Path

from operations import IMPORT, WRITES, Fault, command_args, ensure
from pairing import SWITCHES
from voice_config import _atomic, _dpapi

LIFETIME = 24 * 3600
DONE = {"indexed", "saved", "duplicate", "ambiguous", "unavailable"}


class Outbox:
    def __init__(self, root, cfg):
        self.path = Path(root) / "approved-v36.bin"
        self.scope = self.identity(cfg)
        self.broken = False

    @staticmethod
    def identity(cfg):
        return [
            cfg["grantRef"],
            cfg.get("queueEpoch", ""),
            *[bool(cfg[k]) for k in SWITCHES],
        ]

    def protect(self, data, write):
        if os.name == "nt":
            return _dpapi(data, write)
        # Non-Windows development hosts. The agent state directory is private.
        from cryptography.fernet import Fernet

        key = self.path.with_suffix(".key")
        if write and not key.exists():
            with os.fdopen(
                os.open(key, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "wb"
            ) as f:
                f.write(Fernet.generate_key())
        cipher = Fernet(key.read_bytes())
        return (cipher.encrypt if write else cipher.decrypt)(data)

    def restore(self, cfg, now):
        try:
            if not self.path.exists():
                return {}
            if self.path.stat().st_size > 1024 * 1024:
                raise ValueError()
            data = json.loads(self.protect(self.path.read_bytes(), False))
            if cfg.get("revoked") or data["scope"] != self.scope:
                self.reset(cfg)
                return {}
            items = {}
            for row in data["rows"]:
                op = row["op"]
                if row["expiresAt"] <= now:
                    continue
                ensure(
                    op in WRITES | {IMPORT}
                    and row["approved"] is True
                    and row["grantRef"] == cfg["grantRef"]
                )
                if row["status"] == "queued":
                    command_args(
                        op,
                        next(iter(row["targetRefs"]), None),
                        row["expectedRev"],
                        row["args"],
                    )
                items[row["commandId"]] = row
            if len(items) != len(data["rows"]):
                self.commit(items)
            return items
        except Exception:
            # Do not lose an uncertain write or take down the rest of the agent.
            self.broken = True
            return {}

    def reset(self, cfg):
        self.scope = self.identity(cfg)
        try:
            self.path.unlink(missing_ok=True)
            self.broken = False
        except OSError:
            self.broken = True

    def commit(self, items):
        ensure(not self.broken, 503, "queue-unavailable")
        rows = [
            i for i in items.values() if i["op"] in WRITES | {IMPORT} and i["approved"]
        ]
        try:
            if not rows:
                self.path.unlink(missing_ok=True)
                return
            data = json.dumps(
                dict(scope=self.scope, rows=rows),
                ensure_ascii=False,
                separators=(",", ":"),
            ).encode()
            payload = self.protect(data, True)
            ensure(len(payload) <= 1024 * 1024, 429, "queue-full")
            _atomic(self.path, payload)
        except OSError as e:
            raise Fault(503, "queue-write-failed") from e


def import_batch(engine, body):
    """One authorized PC request, one atomic commit. Only the head goes on the wire."""
    ensure(
        engine.settings["importShares"] and body.get("confirmed") is True,
        403,
        "approval-required",
    )
    batch = body.get("items")
    ensure(type(batch) is list and 1 <= len(batch) <= 80)
    seen = set()
    for args in batch:
        command_args(IMPORT, None, None, args)
        k = (args.get("account", 0), args["code"])
        ensure(k not in seen)
        seen.add(k)
    pending = [
        r
        for r in engine.commands.values()
        if r["op"] == IMPORT and r["status"] == "queued"
    ]
    if pending:
        ensure([r["args"] for r in pending] == batch, 409, "import-busy")
        return dict(ids=[i["commandId"] for i in pending])
    engine.make_room(len(batch))
    staged = engine.commands.copy()
    ids = []
    for args in batch:
        cid = "c_" + secrets.token_hex(16)
        ids.append(cid)
        staged[cid] = dict(
            commandId=cid,
            op=IMPORT,
            grantRef=engine.grant,
            args=args,
            targetRefs=[],
            expectedRev=None,
            approved=True,
            expiresAt=int(engine.clock()) + LIFETIME,
            status="queued",
        )
    engine.outbox.commit(staged)
    engine.commands = staged
    return dict(ids=ids)


def deliver(commands):
    sent_import = False
    rows = []
    for item in commands.values():
        if item["status"] != "queued":
            continue
        if item["op"] == IMPORT:
            if sent_import:
                continue
            sent_import = True
        rows.append({k: v for k, v in item.items() if k not in ("result", "status")})
        if len(rows) >= 5:
            break
    return dict(commands=rows)
