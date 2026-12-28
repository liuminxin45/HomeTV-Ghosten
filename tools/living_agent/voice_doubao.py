"""Doubao Seeduplex 3.0. Only the full-duplex protocol is supported."""

import asyncio
from contextlib import suppress
import json
import re

from voice_config import MODELS
from voice_stream import RealtimeSession, TRANSCRIPTION, _decode, _Fault, _event, _open

DUPLEX = "wss://openspeech.bytedance.com/api/v3/duplex/realtime/dialogue"


class _EndOfSearch:
    """Only shorten a *recognized* short title lookup. Leave free speech to the model."""

    _lookup = re.compile(
        r"(?:(?:请)?(?:帮我|给我)?(?:搜一下|找一下|查一下|搜索|搜搜|查找|搜|找)[《]?"
        r"[\w·]{2,12}》?|《[\w·]{2,12}》)[。！]?"
    )

    def __init__(self):
        self.reset()

    def reset(self):
        self.query = ""
        self.stable = self.quiet = 0
        self.sent = False

    def partial(self, text):
        if self.query != text:
            self.query = text
            self.stable = 0

    def frame(self, pcm):
        # 20 ms PCM. Require 680 ms below -45 dBFS and a stable hypothesis.
        # A single non-quiet frame resets the silence window.
        if self.sent or not self.query:
            return False
        self.stable += 1
        samples = memoryview(pcm).cast("h")
        quiet = sum(x * x for x in samples) < len(samples) * 184**2
        self.quiet = self.quiet + 1 if quiet else 0
        if self.quiet < 34 or self.stable < 15:
            return False
        query = self.query.replace(" ", "")
        if not self._lookup.fullmatch(query) or re.search(
            r"类似|推荐|什么|有没有|一下子|好看|哪部|最近|[的和或在]|一部|几部|那个|这个",
            query,
        ):
            return False
        self.sent = True
        return True


class Doubao(RealtimeSession):
    async def run(self, credential, instructions):
        self.end = _EndOfSearch()
        async with _open(DUPLEX, **{"X-Api-Key": credential.api_key}) as self.ws:
            session = dict(
                model=MODELS["doubao"],
                instructions=instructions,
                tools=self.tools,
                audio=dict(
                    input=dict(format=dict(type="pcm", rate=16000)),
                    output=dict(
                        format=dict(type="pcm_s16le", rate=24000),
                        voice="zh_female_xiaohe_jupiter_bigtts",
                    ),
                ),
            )
            await self.ws.send(_event("session.create", session=session))
            async with asyncio.timeout(4):
                while _decode(await self.ws.recv())["type"] != "session.created":
                    pass
            try:
                await self._stream("doubao")
            finally:
                # Release upstream and consume any late usage. Never execute late calls.
                with suppress(Exception):
                    async with asyncio.timeout(1.5):
                        await self.ws.send(_event("session.close"))
                        while True:
                            e = json.loads(await self.ws.recv())
                            if e["type"] == "session.closed":
                                break
                            if e["type"] == "response.done":
                                self.meter.reconcile(e)

    async def _mute(self, muted):
        await self.ws.send(
            _event("input_audio_mute.commit" if muted else "input_audio_unmute.commit")
        )

    async def _frame(self, frame):
        if self.end.frame(frame):
            await self.ws.send(_event("input_audio_buffer.commit"))

    async def _control(self, value):
        command = value.get("type")
        if command == "cancel":
            self._invalidate()
            self.suppress_output = True
            await self.emit(dict(type="interrupt"))
            await self.ws.send(_event("response.cancel"))
        elif command == "finish":
            await self.ws.send(_event("input_audio_buffer.commit"))
        elif command == "speak" and value.get("text"):
            self.suppress_output = False
            await self.ws.send(
                _event("speech_text_buffer.commit", text=value["text"][:512])
            )

    async def _tools(self, turn, items):
        # One event in, one grouped event out. Never dispatch a replay twice.
        if not isinstance(items, list) or not 1 <= len(items) <= 16:
            raise _Fault("tools")
        replies = []
        for item in items:
            if turn.is_set():
                return
            result = await self._call(item)
            replies.append(
                dict(
                    call_id=item["call_id"],
                    role="tool",
                    content=[dict(type="input_text", text=result)],
                )
            )
        if not turn.is_set():
            await self.ws.send(_event("conversation.item.create", items=replies))

    async def _read(self):
        question = answer = ""
        while True:
            e = _decode(await self.ws.recv())
            kind = e["type"]
            text = (
                e.get("text")
                or e.get("transcript")
                or e.get("delta")
                or e.get("content")
                or ""
            )
            if kind == TRANSCRIPTION + "started":
                question = answer = ""
                self.end.reset()
                self._invalidate()
                self.suppress_output = False
                await self.emit(dict(type="interrupt"))
            elif kind == TRANSCRIPTION + "delta":
                # Official demo replaces ASR but appends generated text.
                question = text
                self.end.partial(question)
                await self.emit(dict(type="partial", text=question))
            elif kind == TRANSCRIPTION + "completed":
                self.end.reset()
                question = text or question
                if question:
                    self.meter.missing += 1
                    await self.emit(dict(type="final", text=question))
            elif kind == TRANSCRIPTION + "failed":
                raise _Fault("empty")
            elif kind == "response.done":
                self.meter.reconcile(e)
                await asyncio.to_thread(self.meter.save)
                if self.meter.exhausted:
                    raise _Fault("budget")
                answer = ""
                await self.emit(dict(type="done"))
            elif kind == "session.closed":
                return
            elif self.suppress_output:
                continue
            elif kind == "response.function_call_arguments.done":
                self.batches.put_nowait((self.turn, e.get("items")))
            elif kind == "response.output_text.delta":
                answer += text
                await self.emit(dict(type="reply", text=answer))
            elif kind == "response.output_text.done":
                if text and text != answer:
                    await self.emit(dict(type="reply", text=text))
            elif kind == "response.output_audio.delta":
                await self._audio(e.get("audio") or e.get("delta"))
            elif kind == "response.output_audio.done":
                await self.emit(dict(type="audio_done"))
