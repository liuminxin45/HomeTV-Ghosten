"""Opt-in, Windows-user-only conversation history, never part of telemetry or a network API."""

import argparse
import atexit
import base64
from collections import deque
import hashlib
import json
from pathlib import Path
import queue
import re
import secrets
import threading
import time
import unicodedata

from pairing import DEFAULT_ROOT, encode, load, private_dir
from trial_pc import log as volumes
from voice_config import _atomic, _dpapi

# Reuse the volume/locking rules in a completely separate directory. Only opaque
# records are ever passed to Volumes. No Trial Recorder, trace or event export.
_DIR = "voice-history-v1"
_PERMISSION = "enabled.dpapi"
_MAGIC = b"ghosten-voice-history-v1\0"
_redacted = "[已隐去]"
_sensitive = re.compile(
    r"[/\\@]|(?:\d{1,3}\.){3}\d{1,3}|(?:[a-f\d]{0,4}:){3}|[a-z\d-]{1,63}\.[a-z]{2,}|"
    r"提取码|访问码|口令|密钥|密码|验证码|账号|帐号|手机号|身份证|银行卡|住址|家庭地址|"
    r"sk-|cookie|__puus|bearer|token|authorization|api.?key|password|secret|"
    r"(?:\d[\s-]*){7}|[a-z0-9_-]{20,}|(?:^|[?&])\w+=",
    re.I,
)
_tools = {
    "search": ("title",),
    "find_movie": ("mode",),
    "research": ("question",),
    "play": ("title", "index", "season", "episode"),
    "history": (),
    "screen": (),
    "status": (),
    "cancel": (),
    "local_play": (),
    "local_screen": (),
    "local_search": (),
}
_states = set(
    "ok pending done empty failed cancelled stale denied ambiguous unavailable timeout error".split()
)
_errors = re.compile(
    r"unknown-provider|missing-key|(?:duplex|qwen)-(?:[345]\d\d|bad-pcm|tools|budget|network|"
    r"rejected|protocol|meter|timeout|ambiguous-turn|empty|incomplete|response|model|format|transcription)"
)
_reasons = set(
    """
searching matched selected no_match multiple episode connection uncertain invalid invalid_args
schema validation args arguments unknown_tool too_many unauthorized disabled permission revoked
turn stale stale_turn interrupted no_turn expired cancelled timeout failed error no_reply
denied unavailable empty ambiguous invalid_title mismatch title season index not_found
local handled duplicate closed screen search play unsupported incomplete pending ok tv interrupt control suggestion rejected
""".split()
)


def _text(value):
    if type(value) is not str:
        return ""
    # Do not retain a fragment of an unusually long string, e.g. a data URI.
    if len(value) > 2048:
        return _redacted
    clean = "".join(c for c in value if c.isprintable()).strip()
    if _sensitive.search(unicodedata.normalize("NFKC", clean)):
        return _redacted
    return clean


def _grant(root):
    cfg = load(root)
    if cfg.get("revoked") or not all(
        cfg.get(k) is True for k in ("identify", "titles", "metadata")
    ):
        return None
    if not cfg.get("grantRef"):
        return None
    # Pair changes must invalidate both opt-in and access to earlier records.
    return hashlib.sha256(_MAGIC + cfg["grantRef"].encode()).hexdigest()


def _safe_dir(path):
    return volumes._safe(path, True) is not None


def _consent(root):
    path = root / _DIR / _PERMISSION
    info = volumes._safe(path)
    if not info or info.st_size > 4096:
        return 0
    data = json.loads(_dpapi(path.read_bytes(), False))
    if data["owner"] == _grant(root) and data["owner"] and type(data["since"]) is int:
        return data["since"]
    return 0


def _owned(folder):
    if not _safe_dir(folder):
        return
    for path in sorted(folder.iterdir()):
        if volumes.FILE.fullmatch(path.name):
            try:
                info = volumes._safe(path)
            except ValueError:
                continue
            if info:
                yield path


def _erase(folder):
    for path in _owned(folder / "records"):
        path.unlink()


def configure(root, action):
    """CLI only. Re-enabling cannot recover the contents of a cleared session."""
    root = Path(root)
    folder = root / _DIR
    if not _safe_dir(root):
        raise ValueError("unpaired")
    if not _safe_dir(folder):
        if action != "enable":
            return False
        private_dir(folder)
    with volumes._locked(folder):
        path = folder / _PERMISSION
        if action == "disable":
            if volumes._safe(path):
                path.unlink()
            _erase(folder)
            return False
        if action not in ("clear", "enable"):
            raise ValueError("unknown action")
        since = _consent(root)
        if action == "enable" and since:
            return True
        _erase(folder)
        if action == "clear" and not since:
            return False
        grant = _grant(root)
        if not grant:
            raise ValueError("missing authorization")
        _atomic(path, _dpapi(encode(dict(owner=grant, since=time.time_ns())), True))
        return True


def clear_history(root):
    """Revoke access on unpair or loss of a required grant. Never block revocation."""
    try:
        configure(root, "disable")
    except Exception:
        pass


class _Writer:
    def __init__(self, root, *, sweep=600, size=512):
        self.root = Path(root)
        self.folder = self.root / _DIR
        self.files = volumes.Volumes(self.folder / "records")
        self.queue = queue.Queue(maxsize=size)
        self.lost = 0
        self.lock = threading.Lock()
        self.sweep = sweep
        self.closed = threading.Event()
        self.worker = threading.Thread(
            target=self.run, daemon=True, name="voice-history"
        )
        self.worker.start()

    def push(self, started, item):
        if not self.closed.is_set():
            try:
                self.queue.put_nowait((started, item))
            except queue.Full:
                with self.lock:
                    self.lost += 1

    def save(self, rows):
        size = len(rows)
        with self.lock:
            lost, self.lost = self.lost, 0
        try:
            if not _safe_dir(self.root) or not _safe_dir(self.folder):
                return
            with volumes._locked(self.folder):
                try:
                    since = _consent(self.root)
                except Exception:
                    # An unreadable opt-in must not extend the retention window.
                    self.files.write(time.time(), [])
                    raise
                if not since:
                    _erase(self.folder)
                    return
                lines = []
                if lost:
                    rows = [
                        *rows,
                        (
                            since,
                            dict(
                                ts=time.time_ns() // 1000000, kind="dropped", count=lost
                            ),
                        ),
                    ]
                for started, row in rows:
                    if started >= since:
                        blob = _dpapi(_MAGIC + encode(row), True)
                        lines.append(
                            encode(
                                {"encrypted": base64.b64encode(blob).decode("ascii")}
                            )
                            + b"\n"
                        )
                # Empty batches are deliberate: expire volumes during startup and idle time.
                self.files.write(time.time(), lines)
        except Exception:
            # No plaintext fallback, and never emit error strings containing private data.
            with self.lock:
                self.lost += lost + size

    def run(self):
        self.save([])
        while not self.closed.is_set() or not self.queue.empty():
            try:
                first = self.queue.get(timeout=self.sweep)
            except queue.Empty:
                self.save([])
                continue
            if first is None:
                continue
            rows = [first]
            self.closed.wait(0.05)
            while len(rows) < 96:
                try:
                    row = self.queue.get_nowait()
                except queue.Empty:
                    break
                if row is not None:
                    rows.append(row)
            self.save(rows)

    def stop(self):
        self.closed.set()
        try:
            self.queue.put_nowait(None)
        except queue.Full:
            pass
        self.worker.join(timeout=3)


_writer = None


def start_history(root):
    global _writer
    stop_history()
    try:
        _writer = _Writer(root)
    except Exception:
        pass


def stop_history():
    global _writer
    writer, _writer = _writer, None
    if writer:
        writer.stop()


atexit.register(stop_history)


class VoiceHistory:
    """One instance on the channel event loop. No I/O or awaits in its callbacks."""

    def __init__(self, root, provider):
        self.writer = _writer
        if self.writer and self.writer.root != Path(root):
            self.writer = None
        self.provider = provider if provider in ("qwen", "doubao") else "unknown"
        self.session = secrets.token_hex(8)
        self.started = time.time_ns()
        self.reply = None

    def _emit(self, turn, kind, **data):
        if self.writer:
            self.writer.push(
                self.started,
                dict(
                    ts=time.time_ns() // 1000000,
                    session=self.session,
                    provider=self.provider,
                    turn=turn,
                    kind=kind,
                    **data,
                ),
            )

    def _flush(self):
        if self.reply:
            turn, text = self.reply
            self.reply = None
            self._emit(turn, "cloud_reply", text=_text(text))

    def event(self, turn, item):
        if not self.writer:
            return
        kind = item.get("type")
        text = item.get("text")
        if kind == "reply" and type(text) is str:
            # Both providers send cumulative text. Store only the last version.
            self.reply = (turn, text if len(text) <= 2048 else _redacted)
        elif kind == "final":
            self._flush()
            self._emit(turn, "final", text=_text(text))
        elif kind in ("done", "interrupt", "error"):
            self._flush()
            if kind == "error":
                code = item.get("code")
                self._emit(
                    turn,
                    kind,
                    reason=code
                    if type(code) is str and _errors.fullmatch(code)
                    else "other",
                )
            elif turn and kind == "interrupt":
                self._emit(turn, kind)

    def tool(self, turn, name, arguments, result, *, reason="", ms=None):
        if not self.writer:
            return
        if type(name) is not str or name not in _tools:
            name = "unknown"
        args = {}
        if type(arguments) is dict:
            for key in _tools.get(name, ()):
                val = arguments.get(key)
                if key in ("title", "titles", "question") and type(val) is str:
                    args[key] = _text(val)
                elif type(val) is int and 0 <= val <= 10000:
                    args[key] = val
        result = result if type(result) is dict else {}
        status = result.get("status")
        status = status if type(status) is str and status in _states else "unknown"
        fields = dict(name=name, args=args, status=status)
        count = result.get("count")
        if type(count) is int and 0 <= count <= 100000:
            fields["count"] = count
        if type(ms) is int and 0 <= ms <= 604800000:
            fields["ms"] = ms
        if not reason:
            reason = result.get("reason")
        if reason:
            fields["reason"] = (
                reason if type(reason) is str and reason in _reasons else "other"
            )
        self._emit(turn, "tool", **fields)

    def close(self):
        self._flush()
        self.writer = None


def recent(root, *, hours=1, limit=50, session=None):
    """Snapshot ciphertext under the writer lock. Decrypt locally after releasing it."""
    root = Path(root)
    folder = root / _DIR
    if not _safe_dir(root) or not _safe_dir(folder):
        return dict(enabled=False, events=[])
    now = time.time()
    chunks = []
    with volumes._locked(folder):
        if not _consent(root):
            return dict(enabled=False, events=[])
        files = volumes.Volumes(folder / "records")
        files.write(now, [])
        for path in _owned(files.directory):
            chunks.append(path.read_bytes())
    cutoff = (now - hours * 3600) * 1000
    found, unreadable = deque(maxlen=limit), 0
    for chunk in chunks:
        for line in chunk.splitlines(keepends=True):
            try:
                if len(line) > 32768 or not line.endswith(b"\n"):
                    raise ValueError("invalid line")
                blob = base64.b64decode(json.loads(line)["encrypted"], validate=True)
                raw = _dpapi(blob, False)
                if not raw.startswith(_MAGIC):
                    raise ValueError("wrong payload")
                row = json.loads(raw[len(_MAGIC) :])
                if row["ts"] >= cutoff and (
                    session is None or row.get("session") == session
                ):
                    row["local_time"] = time.strftime(
                        "%Y-%m-%d %H:%M:%S", time.localtime(row["ts"] / 1000)
                    )
                    found.append(row)
            except Exception:
                unreadable += 1
    return dict(enabled=True, unreadable=unreadable, events=list(found))


def main(root=DEFAULT_ROOT):
    parser = argparse.ArgumentParser(
        description="本机电视语音文字记录，仅限当前 Windows 用户"
    )
    mode = parser.add_mutually_exclusive_group()
    for action in ("enable", "disable", "clear"):
        mode.add_argument(
            "--" + action, dest="action", action="store_const", const=action
        )
    parser.add_argument("--hours", type=float, default=1)
    parser.add_argument("--limit", type=int, default=50)
    parser.add_argument("--session")
    args = parser.parse_args()
    if not (0 < args.hours <= 168 and 1 <= args.limit <= 1000):
        parser.error("hours 需大于 0 且不超过 168，limit 需在 1 到 1000 之间")
    try:
        if args.action:
            result = dict(enabled=configure(root, args.action))
        else:
            result = recent(
                root, hours=args.hours, limit=args.limit, session=args.session
            )
    except Exception:
        parser.exit(
            1, "记录不可用，请检查配对、语音授权、当前 Windows 用户和目录权限。\n"
        )
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
