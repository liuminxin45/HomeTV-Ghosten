"""Provider-neutral audio, cancellation and tool boundaries for a single paired stream."""

from __future__ import annotations

import asyncio
import base64
import json
import logging
import re
import sqlite3
import uuid
from abc import ABC, abstractmethod

from websockets.asyncio.client import connect
from voice_config import Credential

TRANSCRIPTION = "conversation.item.input_audio_transcription."
# Even with application DEBUG enabled, never emit API headers or audio frames.
_SILENT = logging.Logger("voice.websocket", level=logging.CRITICAL + 1)


class _Fault(Exception):
    """Known, sanitized status code."""


def _status(exc):
    if isinstance(exc, _Fault):
        return str(exc)
    if isinstance(exc, TimeoutError):
        return "timeout"
    if isinstance(exc, sqlite3.Error):
        return "meter"
    code = getattr(getattr(exc, "response", None), "status_code", None)
    if isinstance(code, int) and 300 <= code <= 599:
        return str(code)
    return "protocol" if isinstance(exc, (ValueError, TypeError)) else "network"


def _raise(code):
    raise _Fault(str(code) if re.fullmatch(r"[0-9]{3,10}", str(code)) else "rejected")


class _DirectConnection(connect):
    # Never resend authentication headers on a redirect.
    def process_redirect(self, exc):
        return exc


def _open(url, **headers):
    return _DirectConnection(
        url,
        additional_headers=headers,
        compression=None,
        logger=_SILENT,
        open_timeout=4,
        close_timeout=1,
        max_size=2**20,
    )


def _json(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def _event(kind, **data):
    return _json(dict(type=kind, event_id=uuid.uuid4().hex, **data))


def _decode(packet):
    e = json.loads(packet)
    if e.get("type") == "error":
        err = e.get("error")
        if not isinstance(err, dict):
            err = e
        _raise(err.get("code") or err.get("status_code") or e.get("status_code"))
    return e


async def _race(*coros):
    tasks = [asyncio.create_task(coro) for coro in coros]
    try:
        done, _ = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in done:
            task.result()
    finally:
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)


def _check(data):
    if not isinstance(data, bytes) or not 0 < len(data) <= 32000 or len(data) % 2:
        raise _Fault("bad-pcm")


class RealtimeSession(ABC):
    """Implement provider wire events here. TV permissions and policy stay upstream."""

    @abstractmethod
    async def run(self, credential: Credential, instructions: str):
        """Emit ready only after provider negotiation, then stream until a side ends."""

    def __init__(self, meter, receive, emit, tools, on_tool):
        self.receive, self.emit, self.meter = receive, emit, meter
        self.names = {tool["name"] for tool in tools}
        self.on_tool = on_tool
        self.suppress_output = False
        self.tools = tools
        self.calls = {}
        self.batches = asyncio.Queue(maxsize=4)
        self.turn = asyncio.Event()

    def _invalidate(self):
        self.turn.set()
        self.turn = asyncio.Event()

    async def _stream(self, provider):
        await self.emit(dict(type="ready", mode="duplex", provider=provider))
        await _race(self._send(), self._read(), self._tool_worker())

    def _budget(self):
        if self.meter.exhausted:
            raise _Fault("budget")

    async def _audio(self, data):
        pcm = base64.b64decode(data, validate=True)
        if not pcm:
            return
        if len(pcm) % 2:
            raise _Fault("bad-pcm")
        self.meter.out_bytes += len(pcm)
        self._budget()
        # Keep each TV packet below its NDJSON line and playback buffer limits.
        for offset in range(0, len(pcm), 12000):
            await self.emit(dict(type="audio", pcm=pcm[offset : offset + 12000]))

    async def _send(self):
        loop = asyncio.get_running_loop()
        due = loop.time()
        chunks = bytearray()
        muted = False
        while True:
            try:
                async with asyncio.timeout(3 if muted else 0.45):
                    value = await self.receive()
            except TimeoutError:
                if muted:
                    raise
                await self._mute(True)
                muted = True
                continue
            if value is None:
                return
            if isinstance(value, dict):
                await self._control(value)
                continue
            _check(value)
            if muted:
                await self._mute(False)
                muted = False
            chunks.extend(value)
            while len(chunks) >= 640:
                if due > loop.time():
                    await asyncio.sleep(due - loop.time())
                due = max(due + 0.02, loop.time() + 0.01)
                frame = chunks[:640]
                audio = base64.b64encode(frame).decode("ascii")
                del chunks[:640]
                self._budget()
                await self.ws.send(_event("input_audio_buffer.append", audio=audio))
                self.meter.in_bytes += 640
                self._budget()
                await self._frame(frame)

    async def _mute(self, muted):
        pass

    async def _frame(self, frame):
        pass

    @abstractmethod
    async def _read(self):
        """Translate provider events into TV events."""

    @abstractmethod
    async def _control(self, value):
        """Process local control messages, never forward untrusted JSON."""

    @abstractmethod
    async def _tools(self, turn, items):
        """Respond with the provider-specific tool result envelope."""

    async def _tool_worker(self):
        # The network reader keeps handling speech even if the TV is slow.
        while True:
            turn, items = await self.batches.get()
            if not turn.is_set():
                await _race(self._tools(turn, items), turn.wait())

    async def _call(self, item):
        cid = item.get("call_id")
        if not isinstance(cid, str) or not cid or len(cid) > 256:
            raise _Fault("tools")
        if cid in self.calls:
            owner, result = self.calls[cid]
            return result if owner is self.turn else '{"status":"stale"}'
        owner = self.turn
        if len(self.calls) >= 64:
            raise _Fault("tools")
        try:
            name = item["name"]
            args = json.loads(item["arguments"])
            if name not in self.names or not isinstance(args, dict):
                raise ValueError()
            async with asyncio.timeout(3):
                result = _json(await self.on_tool(name, args))
            if len(result) > 4096:
                raise ValueError()
        except Exception:
            result = '{"status":"unavailable"}'
        self.calls[cid] = (owner, result)
        return result
