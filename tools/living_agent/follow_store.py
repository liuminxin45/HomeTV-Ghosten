"""Bounded private queue shared by the Codex runner and the paired TV.

Only a follow already on this TV can become a write. Changing the grant,
removing a show or filling a gap invalidates the corresponding suggestion.
"""

from datetime import date
import hashlib
import json
import re
import secrets
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path

from cryptography.fernet import Fernet
from operations import ensure, integer, text
from provider import MODEL_PII, MEDIA_EXT
import unicodedata

LINK = re.compile(r"https://pan\.quark\.cn/s/([0-9A-Za-z]{12})")
FINAL = {
    "indexed",
    "verified",
    "saved",
    "duplicate",
    "ambiguous",
    "failed",
    "unavailable",
    "account_unavailable",
    "no_space",
    "pending",
    "saved_unverified",
    "stale",
    "share_expired",
    "share_denied",
    "network_error",
    "invalid_data",
    "incomplete_listing",
    "no_episode",
}
MAX_AGE = 7 * 86400
RETRY_NEXT_DAY = {
    "unavailable",
    "account_unavailable",
    "no_space",
    "share_denied",
    "network_error",
    "invalid_data",
    "incomplete_listing",
    "no_episode",
}
PROTECTED = (
    "played",
    "indexed",
    "saved",
    "saved_unverified",
    "ambiguous",
    "duplicate",
    "pending",
)
DAY = 86400
SCOPES = ("follow", "recent", "library")


def enabled(cfg):
    return all(
        cfg.get(k) is True for k in ("titles", "management", "metadata")
    ) and not cfg.get("revoked")


def policy(root):
    path = Path(root) / "daily-scope"
    scope = path.read_text("utf8").strip() if path.is_file() else "follow"
    ensure(scope in SCOPES)
    return scope


def check(row):
    ensure(
        isinstance(row, dict)
        and set(row) == {"ref", "title", "year", "kind", "season", "episode"}
    )
    ensure(isinstance(row["ref"], str) and re.fullmatch("w_[a-f0-9]{32}", row["ref"]))
    text(row["title"], 90)
    name = unicodedata.normalize("NFKC", row["title"])
    ensure(not MODEL_PII.search(name) and not MEDIA_EXT.search(name))
    ensure(row["kind"] in SCOPES and integer(row["year"], 0, 2100))
    ensure(integer(row["season"], 1, 999) and integer(row["episode"], 1, 9999))


def slot(row):
    return f"{row['ref']}.{row['season']}.{row['episode']}"


@contextmanager
def store(root):
    db = sqlite3.connect(Path(root) / "follow25.sqlite", timeout=5)
    try:
        with db:
            db.execute("CREATE TABLE IF NOT EXISTS settings(k TEXT PRIMARY KEY,v BLOB)")
            db.execute(
                "CREATE TABLE IF NOT EXISTS queue(id TEXT PRIMARY KEY,grant_id TEXT,slot TEXT,created INTEGER,state TEXT,body BLOB)"
            )
            db.execute(
                "CREATE TABLE IF NOT EXISTS runs(day TEXT PRIMARY KEY,at INTEGER,status TEXT,n INTEGER,hits INTEGER)"
            )
            db.execute("""
                CREATE TABLE IF NOT EXISTS sources(
                    grant_id TEXT, ref TEXT, expires INTEGER, payload BLOB,
                    PRIMARY KEY(grant_id,ref))
            """)
            db.execute("""
                CREATE TABLE IF NOT EXISTS checks(
                    day TEXT, grant_id TEXT, target TEXT, stamp INTEGER,
                    state TEXT, hits INTEGER, episode BLOB,
                    PRIMARY KEY(day,grant_id,target))
            """)
            # A separate request/receipt ledger, never included in daily sync.
            db.execute("""
                CREATE TABLE IF NOT EXISTS rescue29(
                    id TEXT PRIMARY KEY, grant_id TEXT, target TEXT, created INTEGER,
                    state TEXT, issued INTEGER, body BLOB)
            """)
            db.execute("BEGIN IMMEDIATE")
            now = int(time.time())
            db.execute("DELETE FROM sources WHERE expires<=?", (now,))
            db.execute("DELETE FROM checks WHERE stamp<?", (now - 30 * DAY,))
            # Legacy IDs were stable hashes of the share and target. Keep them
            # usable by TVs with outstanding receipts. New deliveries have a
            # separate random ID, so a delayed ack can never close a retry.
            if "candidate" not in {
                c[1] for c in db.execute("PRAGMA table_info(queue)")
            }:
                db.execute("ALTER TABLE queue ADD COLUMN candidate TEXT")
                db.execute("UPDATE queue SET candidate=id")
            db.execute(
                "INSERT OR IGNORE INTO settings VALUES('key',?)",
                (Fernet.generate_key(),),
            )
            yield (
                db,
                Fernet(
                    db.execute("SELECT v FROM settings WHERE k='key'").fetchone()[0]
                ),
            )
    finally:
        db.close()


def pack(box, obj):
    return box.encrypt(json.dumps(obj, ensure_ascii=False).encode())


def unpack(box, data):
    return json.loads(box.decrypt(data))


def snapshot(root, grant):
    with store(root) as (db, box):
        found = db.execute("SELECT v FROM settings WHERE k='latest'").fetchone()
        if found:
            snap = unpack(box, found[0])
            if snap["grant"] == grant and 0 <= time.time() - snap["at"] < MAX_AGE:
                return snap
    return None


def enqueue(root, grant, row, url, password, now=None):
    check(row)
    link = LINK.fullmatch(url)
    ensure(
        link
        and isinstance(password, str)
        and (not password or re.fullmatch("[0-9a-zA-Z]{4,8}", password))
    )
    now = int(time.time()) if now is None else now
    key = slot(row)
    candidate = hashlib.sha256(
        (grant + key + link[1] + row["kind"] + policy(root)).encode()
    ).hexdigest()
    with store(root) as (db, box):
        latest = db.execute("SELECT v FROM settings WHERE k='latest'").fetchone()
        if not latest:
            return False
        snap = unpack(box, latest[0])
        if (
            snap["grant"] != grant
            or row not in snap["items"]
            or not 0 <= now - snap["at"] < MAX_AGE
        ):
            return False
        if db.execute(
            "SELECT 1 FROM queue WHERE grant_id=? AND slot=? AND state IN ('played','indexed','saved','saved_unverified','ambiguous','duplicate','pending')",
            (grant, key),
        ).fetchone():
            return False
        live = 0
        for created, state, prior, data in db.execute(
            "SELECT created,state,candidate,body FROM queue WHERE grant_id=? AND slot=?",
            (grant, key),
        ):
            # An offline TV may still have yesterday's task. A scope change
            # also must not create a second copy of the same live candidate.
            if state == "queued":
                live += 1
                if live >= 2 or unpack(box, data)["code"] == link[1]:
                    return False
            if prior == candidate and (
                state not in RETRY_NEXT_DAY
                or date.fromtimestamp(created) >= date.fromtimestamp(now)
            ):
                return False
        args = {**row, "code": link[1], "passcode": password}
        return (
            db.execute(
                "INSERT OR IGNORE INTO queue(id,grant_id,slot,created,state,body,candidate) VALUES(?,?,?,?,?,?,?)",
                (
                    secrets.token_hex(32),
                    grant,
                    key,
                    now,
                    "queued",
                    pack(box, args),
                    candidate,
                ),
            ).rowcount
            == 1
        )


def clear_rescue(db):
    # Outstanding writes might have completed on the TV. Forget the link and
    # title immediately. Keep a receipt-only guard against duplicate transfers.
    db.execute("DELETE FROM rescue29 WHERE issued=0")
    db.execute("UPDATE rescue29 SET state='ambiguous', body=NULL WHERE body IS NOT NULL")


def forget_private(root):
    # Revoke decryption material too. Keep possible-write tombstones for the
    # same grant, so restoring permissions cannot cause a second transfer.
    if not (Path(root) / "follow25.sqlite").is_file():
        return
    with store(root) as (db, _):
        clear_rescue(db)
        db.execute("DELETE FROM sources")
        db.execute("DELETE FROM checks")
        db.execute("DELETE FROM runs")
        db.execute("DELETE FROM settings")
        db.execute("DELETE FROM queue WHERE state='queued'")
        db.execute("UPDATE queue SET state='ambiguous',body=NULL WHERE state='pending'")


def source_for(root, grant, row):
    """Access a successfully probed source locally. Never include it in a prompt."""
    if row["kind"] != "follow":
        return None
    with store(root) as (db, box):
        found = db.execute(
            "SELECT payload FROM sources WHERE grant_id=? AND ref=?",
            (grant, row["ref"]),
        ).fetchone()
        if not found:
            return None
        prior = unpack(box, found[0])
        if any(prior[k] != row[k] for k in ("ref", "title", "year", "season")):
            return None
        return "https://pan.quark.cn/s/" + prior["code"], prior["passcode"]


def remember(db, box, grant, v, state, following, now):
    if v["kind"] != "follow" or v["ref"] not in following:
        return
    if state == "indexed":
        data = {k: v[k] for k in ("ref", "title", "year", "season", "code", "passcode")}
        db.execute(
            "INSERT OR REPLACE INTO sources VALUES(?,?,?,?)",
            (grant, v["ref"], now + 30 * DAY, pack(box, data)),
        )
    elif state == "share_expired":
        found = db.execute(
            "SELECT payload FROM sources WHERE grant_id=? AND ref=?", (grant, v["ref"])
        ).fetchone()
        if found and unpack(box, found[0])["code"] == v["code"]:
            db.execute(
                "DELETE FROM sources WHERE grant_id=? AND ref=?", (grant, v["ref"])
            )


def exchange(root, cfg, body, *, current=None):
    ensure(enabled(cfg), 403, "not-authorized")
    ensure(
        set(body) <= {"items", "ack", "following", "played"}
        and isinstance(body.get("items"), list)
        and len(body["items"]) <= 120
    )
    items = body["items"]
    now = int(time.time())
    grant = cfg["grantRef"]
    policy(root)  # Search scope remains configurable. Only follows allow writes.
    for row in items:
        check(row)
    valid = {slot(r): r for r in items}
    ensure(len(valid) == len(items))
    refs = body.get("following", [r["ref"] for r in items if r["kind"] == "follow"])
    ensure(
        isinstance(refs, list)
        and len(refs) <= 120
        and all(isinstance(v, str) and re.fullmatch("w_[a-f0-9]{32}", v) for v in refs)
    )
    played = body.get("played", [])
    ensure(
        isinstance(played, list)
        and len(played) <= 120
        and all(isinstance(k, str) and re.fullmatch("[0-9a-f]{64}", k) for k in played)
    )
    following = set(refs) if cfg.get("importShares") is True else set()
    with store(root) as (db, box):
        db.execute("DELETE FROM checks WHERE grant_id<>?", (grant,))
        db.execute("DELETE FROM sources WHERE grant_id<>?", (grant,))
        for (ref,) in db.execute("SELECT ref FROM sources").fetchall():
            if ref not in following:
                db.execute("DELETE FROM sources WHERE ref=?", (ref,))
        ack = body.get("ack")
        if ack is not None:
            ensure(
                isinstance(ack, dict)
                and set(ack) == {"id", "status"}
                and ack["status"] in FINAL
                and isinstance(ack["id"], str)
                and re.fullmatch("[0-9a-f]{64}", ack["id"])
            )
            state = ack["status"]
            old = db.execute(
                "SELECT body FROM queue WHERE grant_id=? AND id=? AND state IN ('queued','pending')",
                (grant, ack["id"]),
            ).fetchone()
            if old:
                remember(db, box, grant, unpack(box, old[0]), state, following, now)
            updated = db.execute(
                "UPDATE queue SET state=?,body=CASE WHEN ?='pending' THEN body ELSE NULL END,"
                "created=CASE WHEN ? THEN ? ELSE created END "
                "WHERE grant_id=? AND id=? AND state IN ('queued','pending')",
                (state, state, state in RETRY_NEXT_DAY, now, grant, ack["id"]),
            )
            if updated.rowcount and state in (
                "indexed",
                "saved",
                "saved_unverified",
                "verified",
                "duplicate",
                "ambiguous",
                "pending",
            ):
                db.execute(
                    "DELETE FROM queue WHERE grant_id=? AND slot=(SELECT slot FROM queue WHERE id=?) AND state='queued' AND id<>?",
                    (grant, ack["id"], ack["id"]),
                )
            if updated.rowcount and state in ("no_space", "account_unavailable"):
                db.execute(
                    "UPDATE queue SET state=?,body=NULL,created=? WHERE grant_id=? AND state='queued'",
                    (state, now, grant),
                )
        for ident in played:
            # Only promote an indexed task from this grant while its work
            # is still followed. An unknown or stale nonce confers no access.
            found = db.execute(
                "SELECT slot FROM queue WHERE id=? AND grant_id=? AND state='indexed'",
                (ident, grant),
            ).fetchone()
            if found and found[0].split(".", 1)[0] in following:
                db.execute("UPDATE queue SET state='played' WHERE id=?", (ident,))
        db.execute(
            "DELETE FROM queue WHERE grant_id<>? OR created<?",
            (grant, now - 30 * 86400),
        )
        # Expiring a share must not erase evidence of a possible transfer.
        db.execute(
            "UPDATE queue SET state='ambiguous',body=NULL WHERE state='pending' AND created<?",
            (now - 2 * 86400,),
        )
        db.execute(
            "DELETE FROM queue WHERE body IS NOT NULL AND created<?", (now - 2 * 86400,)
        )
        db.execute(
            "INSERT OR REPLACE INTO settings VALUES('latest',?)",
            (pack(box, dict(at=now, grant=grant, items=items)),),
        )
        task = None
        rows = db.execute(
            "SELECT id,slot,body FROM queue WHERE body IS NOT NULL ORDER BY created,rowid"
        ).fetchall()
        for ident, key, data in rows:
            v = unpack(box, data)
            if key not in valid or any(
                v[k] != value for k, value in valid[key].items()
            ):
                db.execute(
                    "UPDATE queue SET state='ambiguous',body=NULL WHERE id=? AND state='pending'",
                    (ident,),
                )
                db.execute("DELETE FROM queue WHERE id=? AND state='queued'", (ident,))
                continue
            if not task and cfg.get("importShares") is True and ack is None:
                task = dict(
                    v, id=ident, save=v["kind"] == "follow" and v["ref"] in following
                )
        if current is not None:
            ensure(current(),403,"not-authorized")
        return {"task": task}


def visual_file(root, filename):
    ensure(
        re.fullmatch(r"index\.json|[0-9a-f]{64}\.(?:json|jpg|webp|png)", filename),
        404,
        "unknown-asset",
    )
    limit = 262144 if filename.endswith(".json") else 4000000
    for directory in (
        Path(root).parent / "visuals-stage",
        Path(r"\\nas\home\GhostenVisuals"),
    ):
        path = directory / filename
        try:
            if not path.is_file() or path.is_symlink():
                continue
            with path.open("rb") as f:
                raw = f.read(limit + 1)
            if 0 < len(raw) <= limit and (
                filename == "index.json"
                or hashlib.sha256(raw).hexdigest() == filename[:64]
            ):
                return raw
        except OSError:
            continue
    ensure(False, 404, "unavailable")
