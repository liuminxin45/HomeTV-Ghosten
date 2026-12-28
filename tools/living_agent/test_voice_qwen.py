"""Simulate the Beijing realtime protocol without any external credentials or microphone."""

import asyncio
import base64
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import AsyncMock, patch

import voice_config as config
import voice_budget
import voice_cloud
import voice_stream
from test_voice_cloud import Socket
from voice_channel import TOOLS
from voice_qwen import endpoint

TEST = config.Credential("qwen", "in-memory-not-a-key", "ws-test")
BEGIN = dict(type="input_audio_buffer.speech_started", item_id="first")
HEARD = dict(
    type=voice_stream.TRANSCRIPTION + "completed",
    item_id="first",
    transcript="搜甄嬛传",
)
STOP = dict(type="input_audio_buffer.speech_stopped", item_id="first")
START = dict(type="response.created", response={"id": "r1"})
SEARCH = dict(
    type="function_call", call_id="call1", name="search", arguments='{"title":"甄嬛传"}'
)
USAGE = dict(
    input_tokens_details=dict(audio_tokens=14, text_tokens=100),
    output_tokens_details=dict(audio_tokens=25, text_tokens=10),
)


def finish(rid, *items, status="completed"):
    return dict(
        type="response.done",
        response=dict(id=rid, output=items, status=status, usage=USAGE),
    )


class QwenSession(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.socket = Socket()
        self.received = []
        self.q = asyncio.Queue()
        self.tool = AsyncMock(return_value={"status": "ok"})
        self.connect = self.enterContext(
            patch.object(voice_stream, "_DirectConnection", return_value=self.socket)
        )

    def ready(self, **config):
        self.socket.feed(
            dict(type="session.created"), dict(type="session.updated", session=config)
        )

    async def emit(self, value):
        self.received.append(value)
        if value["type"] == "done":
            self.q.put_nowait(None)

    async def run_model(self, **options):
        async with asyncio.timeout(3):
            await voice_cloud.run_voice(
                credential=options.pop("credential", TEST),
                receive=self.q.get,
                emit=self.emit,
                tools=TOOLS,
                instructions="测试",
                on_tool=self.tool,
                data_dir=self.root,
                **options,
            )

    async def test_qwen_default_socket_turn_audio_and_meter(self):
        self.ready(model="qwen3.8-omni-flash-realtime")
        self.q.put_nowait(bytes(640))
        self.socket.feed(
            BEGIN,
            BEGIN,
            dict(
                type=voice_stream.TRANSCRIPTION + "delta",
                item_id="first",
                text="搜甄",
                stash="嬛",
            ),
            HEARD,
            HEARD,
            START,
            dict(
                type="response.audio_transcript.delta", response_id="r1", delta="请看"
            ),
            dict(
                type="response.audio_transcript.delta", response_id="r1", delta="屏幕"
            ),
            dict(type="response.audio.delta", response_id="r1", delta="AAAAAA=="),
            dict(type="response.audio.done", response_id="r1"),
            finish("r1"),
        )
        await self.run_model()
        self.assertEqual(
            self.connect.call_args.args[0],
            "wss://ws-test.cn-beijing.maas.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime",
        )
        self.assertEqual(
            self.connect.call_args.kwargs["additional_headers"],
            {"Authorization": "Bearer " + TEST.api_key},
        )
        self.assertEqual(self.socket.sent[0]["type"], "session.update")
        cfg = self.socket.sent[0]["session"]
        self.assertEqual(cfg["tools"][0]["function"]["name"], "search")
        self.assertEqual(cfg["audio"]["input"]["format"]["sample_rate"], 16000)
        self.assertEqual(
            cfg["input_audio_transcription"]["model"], "qwen3-asr-flash-realtime"
        )
        self.assertEqual(cfg["turn_detection"]["type"], "server_vad")
        self.assertNotIn("enable_search", cfg)
        self.assertEqual(self.socket.sent[1]["type"], "input_audio_buffer.append")
        self.assertEqual(base64.b64decode(self.socket.sent[1]["audio"]), bytes(640))
        self.assertEqual(
            self.received[0], dict(type="ready", mode="duplex", provider="qwen")
        )
        self.assertEqual(
            [x["type"] for x in self.received],
            [
                "ready",
                "interrupt",
                "partial",
                "final",
                "reply",
                "reply",
                "audio",
                "audio_done",
                "done",
            ],
        )
        self.assertEqual(self.received[2]["text"], "搜甄嬛")
        self.assertEqual(self.received[5]["text"], "请看屏幕")
        self.assertEqual(self.received[6]["pcm"], bytes(4))
        self.assertEqual(voice_budget.summary(self.root)["qwen"]["measured_turns"], 1)
        self.assertNotIn(
            "甄嬛".encode(), (self.root / "voice_usage.sqlite3").read_bytes()
        )

    async def test_arguments_can_arrive_before_transcript_and_duplicate_in_output(self):
        self.ready()
        other = dict(SEARCH, call_id="c2", name="play")
        self.socket.feed(
            BEGIN,
            STOP,
            START,
            dict(
                SEARCH, type="response.function_call_arguments.done", response_id="r1"
            ),
            finish("r1", SEARCH, other),
        )

        async def late_asr():
            while not any(x["type"] == "interrupt" for x in self.received):
                await asyncio.sleep(0.01)
            await asyncio.sleep(0.05)
            self.tool.assert_not_called()
            self.socket.feed(HEARD)
            while self.socket.sent[-1]["type"] != "response.create":
                await asyncio.sleep(0.01)
            self.socket.feed(
                dict(type="response.created", response={"id": "r2"}), finish("r2")
            )

        await asyncio.gather(self.run_model(), late_asr())
        self.tool.assert_awaited_once_with("search", {"title": "甄嬛传"})
        results = [
            x["item"]
            for x in self.socket.sent
            if x["type"] == "conversation.item.create"
        ]
        self.assertEqual([x["call_id"] for x in results], ["call1", "c2"])
        self.assertEqual(json.loads(results[1]["output"]), {"status": "denied"})
        self.assertEqual(sum(x["type"] == "done" for x in self.received), 1)
        self.assertEqual(voice_budget.summary(self.root)["qwen"]["measured_turns"], 2)

    async def test_barge_in_blocks_prior_transcript_reply_and_tools_but_counts_usage(
        self,
    ):
        self.ready()
        self.socket.feed(
            BEGIN,
            STOP,
            START,
            dict(BEGIN, item_id="second"),
            HEARD,
            dict(type="response.audio.delta", response_id="r1", delta="AAAAAA=="),
            finish("r1", SEARCH),
            dict(HEARD, item_id="second", transcript="等等"),
            dict(type="response.created", response={"id": "r2"}),
            finish("r2"),
        )
        await self.run_model()
        self.tool.assert_not_called()
        self.assertEqual([x["text"] for x in self.received if "text" in x], ["等等"])
        self.assertFalse(any(x["type"] == "audio" for x in self.received))
        self.assertEqual(voice_budget.summary(self.root)["qwen"]["measured_turns"], 2)

    async def test_barge_in_cancels_blocked_worker(self):
        self.ready()
        self.socket.feed(BEGIN, HEARD, START, finish("r1", SEARCH))
        cancelled = asyncio.Event()

        async def block(*args):
            self.socket.feed(dict(BEGIN, item_id="second"))
            try:
                await asyncio.Event().wait()
            finally:
                cancelled.set()
                self.q.put_nowait(None)

        self.tool.side_effect = block
        await self.run_model()
        self.assertTrue(cancelled.is_set())
        self.assertFalse(
            any(m["type"] == "conversation.item.create" for m in self.socket.sent)
        )

    async def test_readout_cannot_invoke_a_tool(self):
        self.ready()
        self.q.put_nowait(dict(type="speak", text="公开结果"))
        self.socket.feed(START, finish("r1", SEARCH))
        await self.run_model()
        self.tool.assert_not_called()
        self.assertEqual(
            self.socket.sent[1]["item"]["content"][0]["type"], "input_text"
        )
        self.assertEqual(self.socket.sent[2]["type"], "response.create")

    async def test_handshake_failure_does_not_switch_or_read_frames(self):
        self.socket.feed(
            dict(type="session.created"),
            dict(type="error", error={"code": "user-secret"}),
        )
        self.q.put_nowait(bytes(640))
        await self.run_model()
        self.assertEqual(self.received, [{"type": "error", "code": "qwen-rejected"}])
        self.assertEqual(self.q.qsize(), 1)
        self.assertEqual(self.connect.call_count, 1)

    async def test_reject_mismatched_output_before_audio(self):
        self.ready(audio=dict(output=dict(format=dict(type="wav", sample_rate=8000))))
        await self.run_model()
        self.assertEqual(self.received, [{"type": "error", "code": "qwen-format"}])

    async def test_key_is_not_reusable_across_backends_and_zero_budget(self):
        await self.run_model(credential=config.Credential("doubao", "test"))
        await self.run_model(credential=None)
        await self.run_model(provider="asr")
        await self.run_model(budget_yuan=0)
        self.connect.assert_not_called()
        self.assertEqual(
            [x["code"] for x in self.received],
            ["missing-key", "missing-key", "unknown-provider", "qwen-budget"],
        )

    async def test_delayed_readout_cannot_become_the_next_voice_command(self):
        self.ready()
        self.q.put_nowait(dict(type="speak", text="查证完成"))
        self.socket.feed(
            BEGIN,
            START,
            dict(type="response.audio.delta", response_id="r1", delta="AAAAAA=="),
            HEARD,
            finish("r1", dict(SEARCH, name="play")),
            dict(type="response.created", response={"id": "r2"}),
            finish("r2"),
        )
        await self.run_model()
        self.assertEqual(
            [x["type"] for x in self.received], ["ready", "interrupt", "final", "done"]
        )
        self.tool.assert_not_called()

    async def test_uncertain_response_owner_stops_before_dispatch(self):
        self.ready()
        self.q.put_nowait(dict(type="speak", text="查证完成"))
        self.socket.feed(BEGIN, STOP, START, HEARD, finish("r1", SEARCH))
        await self.run_model()
        self.assertEqual(self.received[-1]["code"], "qwen-ambiguous-turn")
        self.tool.assert_not_called()

    async def test_cancelled_call_is_removed_despite_complete_arguments(self):
        self.ready()
        self.socket.feed(
            BEGIN,
            HEARD,
            START,
            dict(
                SEARCH, type="response.function_call_arguments.done", response_id="r1"
            ),
            finish("r1", dict(SEARCH, status="cancelled")),
        )
        await self.run_model()
        self.tool.assert_not_called()
        self.assertEqual(self.received[-1]["type"], "done")

    async def test_setup_handshake_has_no_audio_or_tool_output(self):
        from setup_qwen import check

        self.ready()
        self.assertEqual(await check(TEST, self.root), "ready")
        self.assertEqual([m["type"] for m in self.socket.sent], ["session.update"])

    async def test_explicit_public_endpoint_rejects_unidentified_model(self):
        self.ready()
        await self.run_model(
            credential=config.Credential("qwen", TEST.api_key, config.BEIJING_PUBLIC)
        )
        self.assertEqual(self.connect.call_count, 1)
        self.assertEqual(
            self.connect.call_args.args[0],
            "wss://dashscope.aliyuncs.com/api-ws/v1/realtime?model=qwen3.8-omni-flash-realtime",
        )
        self.assertEqual(self.received, [dict(type="error", code="qwen-model")])
        self.assertFalse(self.socket.sent)

    async def test_explicit_public_endpoint_accepts_verified_model(self):
        self.socket.feed(
            dict(type="session.created", session=dict(model=config.MODELS["qwen"])),
            dict(type="session.updated", session={}),
        )
        self.q.put_nowait(None)
        await self.run_model(
            credential=config.Credential("qwen", TEST.api_key, config.BEIJING_PUBLIC)
        )
        self.assertEqual(self.connect.call_count, 1)
        self.assertEqual(
            self.socket.sent[0]["session"]["turn_detection"]["silence_duration_ms"], 950
        )
        self.assertEqual(
            self.received[0], dict(type="ready", mode="duplex", provider="qwen")
        )

    async def test_reject_model_mismatch_on_first_event(self):
        self.socket.feed(dict(type="session.created", session=dict(model="other")))
        await self.run_model()
        self.assertEqual(self.received, [dict(type="error", code="qwen-model")])
        self.assertFalse(self.socket.sent)


class Selection(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))

    def test_bad_setup_cannot_replace_an_existing_key(self):
        import setup_qwen

        with (
            patch("sys.stdin.isatty", return_value=True),
            patch("builtins.input", return_value=TEST.workspace),
            patch("getpass.getpass", return_value=TEST.api_key),
            patch.object(setup_qwen, "check", return_value="qwen-401"),
            patch.object(setup_qwen, "write_key") as store,
        ):
            with self.assertRaises(SystemExit) as error:
                setup_qwen.main(self.root)
            self.assertNotIn(TEST.api_key, str(error.exception))
            store.assert_not_called()

    def test_windows_rename_contention_preserves_last_selection(self):
        config.configure(self.root, provider="qwen")
        denied = PermissionError()
        denied.winerror = 5
        real = os.replace

        def retry(src, dst):
            self.assertEqual(config.preferences(self.root)["provider"], "qwen")
            return real(src, dst)

        results = iter([False, True])

        def transient(src, dst):
            if not next(results):
                raise denied
            return retry(src, dst)

        with patch.object(os, "replace", side_effect=transient):
            config.configure(self.root, provider="doubao")
        self.assertEqual(config.preferences(self.root)["provider"], "doubao")
        with (
            patch.object(os, "replace", side_effect=denied),
            patch("voice_config.time.sleep"),
        ):
            with self.assertRaises(PermissionError):
                config.configure(self.root, provider="qwen")
        self.assertEqual(config.preferences(self.root)["provider"], "doubao")
        self.assertEqual(len(list(self.root.iterdir())), 1)

    def test_legacy_migration_and_explicit_switch(self):
        (self.root / "voice.json").write_text('{"budget_yuan":12,"asr_only":true}')
        (self.root / "doubao.dpapi").touch()
        self.assertEqual(
            config.preferences(self.root), dict(provider="qwen", budget_yuan=12)
        )
        self.assertFalse(config.capabilities(self.root)["voice275"])
        config.configure(self.root, provider="doubao")
        self.assertTrue(config.capabilities(self.root)["voice275"])
        self.assertEqual(config.configure(self.root, budget=9)["provider"], "doubao")
        self.assertEqual(config.configure(self.root, provider="qwen")["budget_yuan"], 9)
        with self.assertRaises(ValueError):
            config.configure(self.root, provider="asr")
        self.assertNotIn("asr", (self.root / "voice.json").read_text())

    def test_invalid_host_and_config_fail_closed(self):
        for invalid in ("a.com", "ws/path", "id@", "wss://ws", " ", "-id", "a" * 64):
            with self.assertRaises(ValueError):
                endpoint(invalid)
        (self.root / "voice.json").write_text('{"provider":"other"}')
        self.assertFalse(config.capabilities(self.root)["voice275"])

    @unittest.skipUnless(os.name == "nt", "Windows DPAPI")
    def test_windows_credentials_stay_separate_and_redacted(self):
        config.write_key(
            TEST.api_key, self.root, provider="qwen", workspace=TEST.workspace
        )
        config.write_key("a-different-test-key", self.root, provider="doubao")
        self.assertEqual(config.key(self.root, "qwen"), TEST)
        self.assertEqual(
            config.key(self.root, "doubao").api_key, "a-different-test-key"
        )
        self.assertNotIn(TEST.api_key, repr(TEST))
        for p in self.root.iterdir():
            self.assertNotIn(TEST.api_key.encode(), p.read_bytes())
            self.assertNotIn(TEST.workspace.encode(), p.read_bytes())
