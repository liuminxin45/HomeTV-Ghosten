"""Offline protocol fixtures. No real keys, recordings or network access."""

import asyncio
import base64
import json
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, patch

import voice_budget as budget
import voice_cloud as cloud
import voice_stream
from voice_config import Credential
from voice_doubao import DUPLEX, _EndOfSearch
from voice_stream import TRANSCRIPTION


class Socket:
    def __init__(self, error=None):
        self.inbox = asyncio.Queue()
        self.sent = []
        self.error = error

    def feed(self, *messages):
        for msg in messages:
            self.inbox.put_nowait(msg if isinstance(msg, bytes) else json.dumps(msg))

    async def __aenter__(self):
        if self.error:
            raise self.error
        return self

    async def __aexit__(self, *args):
        return False

    async def recv(self):
        return await self.inbox.get()

    async def send(self, packet):
        packet = packet if isinstance(packet, bytes) else json.loads(packet)
        self.sent.append(packet)
        if isinstance(packet, dict) and packet["type"] == "session.close":
            self.feed(dict(type="session.closed"))


class TestCloud(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.incoming = asyncio.Queue()
        self.out = []
        self.socket = Socket()
        self.tool = AsyncMock(return_value={"status": "pending"})

    async def emit(self, event):
        self.out.append(event)
        if event["type"] == "done":
            self.incoming.put_nowait(None)

    async def voice(self, *sockets, **options):
        with patch.object(
            voice_stream, "_DirectConnection", side_effect=sockets or [self.socket]
        ) as connect:
            async with asyncio.timeout(2):
                await cloud.run_voice(
                    credential=Credential("doubao", "fake"),
                    provider="doubao",
                    data_dir=self.root,
                    receive=self.incoming.get,
                    emit=self.emit,
                    tools=[{"name": "search", "type": "function"}],
                    on_tool=self.tool,
                    instructions="短句",
                    **options,
                )
        return connect

    def queue(self, *items):
        for value in items:
            self.incoming.put_nowait(value)

    async def test_duplex_turn_and_tool_batch(self):
        s = self.socket
        first = dict(
            call_id="101", name="search", arguments=json.dumps({"title": "甄嬛传"})
        )
        second = dict(call_id="102", name="unauthorized", arguments="{}")
        batch = dict(
            type="response.function_call_arguments.done", items=[first, second]
        )
        s.feed(
            dict(type="session.created"),
            dict(type=TRANSCRIPTION + "started"),
            dict(type=TRANSCRIPTION + "delta", text="甄"),
            dict(type=TRANSCRIPTION + "delta", text="甄嬛"),
            dict(type=TRANSCRIPTION + "completed", text="甄嬛传"),
            batch,
            batch,
            dict(type="response.output_text.delta", delta="正"),
            dict(type="response.output_text.delta", delta="在查"),
            dict(type="response.output_audio.delta", audio="AAAAAA=="),
            dict(type="response.output_audio.done"),
            dict(
                type="response.done",
                usage=dict(input_audio_tokens=4, output_audio_tokens=2),
            ),
        )
        self.queue(bytes(640))
        connect = await self.voice()
        self.assertEqual(connect.call_args.args[0], DUPLEX)
        self.assertEqual(
            s.sent[0]["session"]["audio"]["output"]["format"],
            dict(type="pcm_s16le", rate=24000),
        )
        self.assertEqual(s.sent[-1]["type"], "session.close")
        self.assertEqual(
            self.out[0], dict(type="ready", mode="duplex", provider="doubao")
        )
        self.assertIn(dict(type="final", text="甄嬛传"), self.out)
        self.assertIn(dict(type="reply", text="正在查"), self.out)
        self.assertIn(dict(type="audio", pcm=bytes(4)), self.out)
        self.tool.assert_awaited_once_with("search", dict(title="甄嬛传"))
        replies = [
            e["items"] for e in s.sent if e["type"] == "conversation.item.create"
        ]
        self.assertEqual([item["call_id"] for item in replies[0]], ["101", "102"])
        self.assertEqual(
            json.loads(replies[0][1]["content"][0]["text"]), dict(status="unavailable")
        )
        self.assertEqual(budget.summary(self.root)["duplex"]["cost_yuan"], 0.00092)
        self.assertNotIn(
            "甄嬛".encode(), (self.root / "voice_usage.sqlite3").read_bytes()
        )

    async def test_duplex_commands_and_rechunk(self):
        s = self.socket
        s.feed(dict(type="session.created"))
        self.queue(
            bytes(1280),
            dict(type="cancel"),
            dict(type="speak", text="结果"),
            dict(type="finish"),
            None,
        )
        await self.voice()
        self.assertEqual(
            [e["type"] for e in s.sent],
            [
                "session.create",
                "input_audio_buffer.append",
                "input_audio_buffer.append",
                "response.cancel",
                "speech_text_buffer.commit",
                "input_audio_buffer.commit",
                "session.close",
            ],
        )
        self.assertEqual(s.sent[4]["text"], "结果")
        self.assertEqual(base64.b64decode(s.sent[1]["audio"]), bytes(640))
        self.assertIn(dict(type="interrupt"), self.out)
        self.assertEqual(budget.summary(self.root)["duplex"]["estimated_yuan"], 0.00002)

    async def test_failure_never_routes_to_a_second_provider(self):
        self.socket.feed(
            dict(type="error", error=dict(code="55000001", message="private"))
        )
        self.queue(bytes(640))
        connect = await self.voice()
        self.assertEqual(connect.call_count, 1)
        self.assertEqual(self.out, [dict(type="error", code="duplex-55000001")])
        self.assertEqual(self.incoming.qsize(), 1)

    async def test_over_budget_fails_before_opening_any_socket(self):
        connect = await self.voice(budget_yuan=0)
        connect.assert_not_called()
        self.assertEqual(self.out, [dict(type="error", code="duplex-budget")])

    async def test_budget_interrupts_long_turn(self):
        self.socket.feed(dict(type="session.created"))
        self.queue(bytes(640))
        await self.voice(budget_yuan=0.00001)
        self.assertEqual(self.out[-1]["code"], "duplex-budget")
        self.assertEqual(budget.summary(self.root, 0.00001)["remaining_yuan"], 0)

    async def test_no_duplicate_upload_on_midstream_error(self):
        self.socket.feed(
            dict(type="session.created"),
            dict(type="error", message="sensitive", status_code=55000001),
        )
        self.queue(bytes(640))
        connect = await self.voice()
        self.assertEqual(connect.call_count, 1)
        self.assertEqual(self.out[-1], dict(type="error", code="duplex-55000001"))

    async def test_unauthorized_and_untrusted_error_are_sanitized(self):
        exc = Exception("private")
        exc.response = SimpleNamespace(status_code=403)
        self.socket.feed(dict(type="error", code="private"))
        await self.voice()
        self.assertEqual(self.out, [dict(type="error", code="duplex-rejected")])
        self.out.clear()
        await self.voice(Socket(exc))
        self.assertEqual(self.out, [dict(type="error", code="duplex-403")])

    def test_usage_prices_cached_input_and_date_boundary(self):
        m = budget.Meter(self.root, "duplex", 1)
        m.in_bytes = 32000
        m.out_bytes = 48000
        m.reconcile(
            dict(
                response=dict(
                    usage=dict(
                        input_token_details=dict(
                            audio_tokens=10,
                            text_tokens=20,
                            cached_tokens_details=dict(audio_tokens=3, text_tokens=8),
                        ),
                        output_token_details=dict(audio_tokens=30, text_tokens=10),
                    )
                )
            )
        )
        m.save()
        m.save()
        report = budget.summary(self.root, 1)
        self.assertEqual(
            report["duplex"]["cost_yuan"],
            (10 * 80 + 20 * 10 + 11 * 5 + 30 * 300 + 10 * 80) / 1e6,
        )
        self.assertEqual(report["duplex"]["measured_turns"], 1)
        self.assertEqual(
            budget.summary(self.root, 1, month="2000-01")["duplex"]["sessions"], 0
        )

    def test_real_response_done_cache_is_separate_from_input(self):
        usage = dict(
            total_tokens=9759,
            input_tokens=3323,
            output_tokens=292,
            input_token_details=dict(
                text_tokens=3193,
                audio_tokens=130,
                image_tokens=0,
                cached_tokens=6144,
                cached_tokens_details=dict(
                    text_tokens=6144, audio_tokens=0, image_tokens=0
                ),
            ),
            output_token_details=dict(text_tokens=102, audio_tokens=190),
        )
        m = budget.Meter(self.root, "duplex", 1)
        m.in_bytes = 32000
        m.missing = 1
        self.assertEqual(m.estimate, 63500)
        m.reconcile(dict(response=dict(usage=usage)))
        self.assertEqual(m.estimate, 0)
        self.assertEqual(sum(m.values.values()), 9759)
        self.assertEqual(m.total, 138210)

    def test_only_commit_short_search_once_at_sustained_quiet(self):
        vad = _EndOfSearch()
        quiet = bytes(640)
        loud = b"\x55\x05" * 320
        for text in [
            "",
            "帮我找一部好看的",
            "搜一下类似甄嬛传的",
            "甄嬛传是谁导演的",
            "查一下那个",
        ]:
            vad.reset()
            vad.partial(text)
            self.assertFalse(any(vad.frame(quiet) for _ in range(80)))
        for text in ["搜一下甄嬛传", "帮我找《甄嬛传》", "《甄嬛传》"]:
            vad.reset()
            vad.partial(text)
            self.assertFalse(any(vad.frame(quiet) for _ in range(33)))
            self.assertFalse(vad.frame(loud))
            self.assertFalse(any(vad.frame(quiet) for _ in range(33)))
            self.assertTrue(vad.frame(quiet))
            self.assertFalse(any(vad.frame(quiet) for _ in range(40)))

    async def test_late_usage_after_user_disconnect_is_counted(self):
        class Late(Socket):
            async def send(self, packet):
                if json.loads(packet)["type"] == "session.close":
                    self.feed(
                        dict(type="response.done", usage=dict(input_audio_tokens=22))
                    )
                await super().send(packet)

        sock = Late()
        sock.feed(dict(type="session.created"))
        self.queue(bytes(640), None)
        await self.voice(sock)
        report = budget.summary(self.root)["duplex"]
        self.assertEqual(report["estimated_yuan"], 0)
        self.assertEqual(report["audio_in"], 22)

    async def test_barge_in_cancels_stale_batch_before_next_action(self):
        s = self.socket
        cancelled = asyncio.Event()

        async def blocked(name, args):
            s.feed(
                dict(type=TRANSCRIPTION + "started"),
                dict(type=TRANSCRIPTION + "delta", text="等等"),
            )
            try:
                await asyncio.Event().wait()
            finally:
                cancelled.set()
                self.queue(None)

        self.tool.side_effect = blocked
        s.feed(
            dict(type="session.created"),
            dict(
                type="response.function_call_arguments.done",
                items=[
                    dict(call_id=key, name="search", arguments="{}")
                    for key in ("a", "b")
                ],
            ),
        )
        await self.voice()
        self.assertTrue(cancelled.is_set())
        self.assertIn(dict(type="interrupt"), self.out)
        self.assertEqual(self.tool.await_count, 1)
        self.assertFalse(any(e["type"] == "conversation.item.create" for e in s.sent))
