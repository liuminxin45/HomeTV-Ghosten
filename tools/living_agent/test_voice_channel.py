"""Paired loopback TLS upgrade with a fake voice cloud, no microphone or external calls."""

import asyncio
import base64
import json
from pathlib import Path
import socket
import tempfile
import time
import threading
import unittest
from unittest.mock import patch

import agent
from engine import Engine
from operations import Fault
from pairing import pair, save, load, tls, encode
from test_agent import Fake
import voice_channel as channel
import voice_cloud
from voice_config import Credential, configure


HOST = "127.0.0.1"
KEY = "mock-key-only-in-memory"
TITLE = "样片名称"
PCM = b"\x11\x22" * 320
FRAME = base64.b64encode(PCM).decode()


class ChannelTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())) / "state"
        boot = pair(self.root, HOST)
        self.grant = boot["grantRef"]
        (self.root / "tv.pem").write_text(boot["certPem"] + boot["keyPem"], "ascii")
        self.set_permissions(identify=True, titles=True, metadata=True)
        self.engine = Engine(self.root, Fake())
        self.addCleanup(self.engine.close)
        self.key = self.enterContext(
            patch.object(
                channel, "key", return_value=Credential("qwen", KEY, "ws-test")
            )
        )
        self.actual_voice = voice_cloud.run_voice
        self.cloud = self.enterContext(patch.object(voice_cloud, "run_voice"))
        self.listener = agent.Listener(self.engine, (HOST, 0), HOST + "/32")
        self.addCleanup(self.listener.close)

    def set_permissions(self, **cfg):
        save(self.root, dict(load(self.root), **cfg))

    def request(
        self,
        *,
        role="tv",
        grant=None,
        upgrade=channel.PROTO,
        path="/v1/voice",
        method="GET",
        body=b"",
        providers="qwen,doubao",
        context=(),
    ):
        sock = self.enterContext(
            socket.create_connection(self.listener.server_address, timeout=4)
        )
        secure = self.enterContext(
            tls(self.root, role).wrap_socket(sock, server_hostname=HOST)
        )
        stream = self.enterContext(secure.makefile("rwb"))
        head = (
            f"{method} {path} HTTP/1.1\r\nHost: {HOST}\r\n"
            + (f"X-Voice-Providers: {providers}\r\n" if providers else "")
            + "".join(f"X-Voice-Context: {v}\r\n" for v in context)
            + f"X-Grant-Ref: {self.grant if grant is None else grant}\r\n"
            f"Upgrade: {upgrade}\r\nConnection: Upgrade\r\nContent-Length: {len(body)}\r\n\r\n"
        )
        secure.sendall(head.encode() + body)
        line = stream.readline()
        if not line:
            return 0, None
        code = int(line.split()[1])
        headers = {}
        while (line := stream.readline()) not in (b"\r\n", b""):
            name, value = line.decode().split(":", 1)
            headers[name.lower()] = value.strip()
        if code == 101:
            self.assertEqual(headers["upgrade"], channel.PROTO)
            self.assertEqual(headers["connection"].lower(), "upgrade")
            self.assertEqual(
                headers.get("x-voice-context"), "1" if context == ("1",) else None
            )
            return code, stream
        return code, json.loads(stream.read(int(headers["content-length"])))

    def connect(self, **kwargs):
        code, stream = self.request(**kwargs)
        self.assertEqual(code, 101)
        self.assertEqual(
            json.loads(stream.readline()), dict(type="ready", mode="duplex")
        )
        return stream

    def send(self, stream, **msg):
        stream.write(encode(msg) + b"\n")
        stream.flush()

    def wait_idle(self):
        deadline = time.monotonic() + 4
        while channel._slot.locked() and time.monotonic() < deadline:
            time.sleep(0.02)
        self.assertFalse(channel._slot.locked(), "voice slot not released")

    def test_grant_pin_path_upgrade_and_each_permission(self):
        try:
            self.assertEqual(self.request(role="admin")[0], 0)
        except OSError:
            pass  # TLS can close immediately on a wrong client pin.
        for kwargs, code in (
            (dict(grant="wrong"), 403),
            (dict(path="/v1/voice?key=blocked"), 422),
            (dict(upgrade="websocket"), 422),
            (dict(method="POST"), 422),
            (dict(body=b"{}"), 422),
        ):
            self.assertEqual(self.request(**kwargs)[0], code)
        for name in ("identify", "metadata", "titles"):
            self.set_permissions(**{name: False})
            self.assertEqual(self.request()[0], 403)
            self.assertEqual(
                self.request(
                    path="/v1/research/start",
                    method="POST",
                    body=encode(dict(question=TITLE)),
                )[0],
                403,
            )
            self.set_permissions(**{name: True})
        self.key.assert_not_called()
        self.cloud.assert_not_called()
        self.key.side_effect = OSError(KEY)
        code, data = self.request()
        self.assertEqual(code, 503)
        self.assertNotIn(KEY, repr(data))
        self.wait_idle()

    def test_screen_requires_single_explicit_opt_in_on_each_connection(self):
        got = []

        async def model(*, emit, on_tool, instructions, tools, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            await emit(dict(type="final", text="这部剧讲什么"))
            got.append((tools, instructions, await on_tool("screen", {})))

        self.cloud.side_effect = model
        for context in (("1",), (), ("0",), ("1", "1"), ("1,0",)):
            with self.subTest(header=context):
                stream = self.connect(context=context)
                self.assertEqual(json.loads(stream.readline())["type"], "final")
                if context == ("1",):
                    call = json.loads(stream.readline())
                    self.assertEqual((call["name"], call["args"]), ("screen", {}))
                    self.send(
                        stream, type="result", id=call["id"], result=dict(status="ok")
                    )
                self.assertEqual(stream.readline(), b"")
                self.wait_idle()
                tools, prompt, result = got[-1]
                if context == ("1",):
                    self.assertEqual(tools, [*channel.TOOLS, channel.SCREEN])
                    self.assertIn("screen", prompt)
                    self.assertEqual(result, {"status": "ok"})
                else:
                    self.assertEqual(tools, channel.TOOLS)
                    self.assertNotIn("screen", prompt)
                    self.assertEqual(result, {"status": "denied"})

    def test_screen_requires_final_no_arguments_and_only_one_tool_per_turn(self):
        got = []

        async def model(*, emit, on_tool, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            await emit(dict(type="partial", text="播放"))
            got.append(await on_tool("screen", {}))
            await emit(dict(type="final", text="播放第二个"))
            got.append(await on_tool("screen", {"index": 2}))
            got.append(await on_tool("screen", {"action": "play"}))
            got.extend(
                await asyncio.gather(on_tool("screen", {}), on_tool("history", {}))
            )
            await emit(dict(type="done"))
            got.append(await on_tool("screen", {}))
            await emit(dict(type="final", text="查完了吗"))
            got.append(await on_tool("status", {}))

        self.cloud.side_effect = model
        stream = self.connect(context=("1",))
        for kind in ("partial", "final", "tool", "done", "final", "tool"):
            msg = json.loads(stream.readline())
            self.assertEqual(msg["type"], kind)
            if kind == "tool":
                self.send(
                    stream,
                    type="result",
                    id=msg["id"],
                    result=dict(status="done", count=True, answer=TITLE),
                )
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        self.assertEqual(
            got,
            [
                {"status": "stale"},
                {"status": "denied"},
                {"status": "denied"},
                {"status": "done"},
                {"status": "stale"},
                {"status": "stale"},
                {"status": "done", "answer": TITLE},
            ],
        )

    def test_never_narrate_before_final_or_replay_an_interrupted_guess(self):
        async def model(*, emit, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            await emit(dict(type="interrupt"))
            await emit(dict(type="reply", text="旧猜测"))
            await emit(dict(type="audio", pcm=PCM))
            await emit(dict(type="interrupt"))
            await emit(dict(type="partial", text="搜"))
            await emit(dict(type="reply", text="新回复"))
            await emit(dict(type="audio", pcm=PCM))
            await emit(dict(type="audio_done"))
            await emit(dict(type="done"))
            await emit(dict(type="final", text="搜现在就出发"))

        self.cloud.side_effect = model
        stream = self.connect(context=("1",))
        for kind in ("interrupt", "interrupt", "partial", "final", "reply", "audio", "audio_done", "done"):
            msg = json.loads(stream.readline())
            self.assertEqual(msg["type"], kind)
            self.assertNotEqual(msg.get("text"), "旧猜测")
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()

    def test_missing_play_numbers_are_unspecified_extra_data_rejected(self):
        got = []

        async def model(*, emit, on_tool, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            await emit(dict(type="final", text="播聪明镇"))
            got.append(await on_tool("play", {"title":"聪明镇", "unsafe":1}))
            got.append(await on_tool("play", {"title":"聪明镇"}))

        self.cloud.side_effect = model
        stream = self.connect(context=("1",))
        self.assertEqual(json.loads(stream.readline())["type"], "final")
        msg = json.loads(stream.readline())
        self.assertEqual(msg["args"], dict(title="聪明镇", season=0, episode=0, index=0))
        self.send(stream, type="result", id=msg["id"], result=dict(status="pending"))
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        self.assertEqual(got, [{"status":"denied"}, {"status":"pending"}])

    def test_barge_in_discards_pending_screen_reply_and_rejects_late_tool(self):
        got = []

        async def model(*, emit, receive, on_tool, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            await emit(dict(type="final", text="打开中文字幕"))
            old = asyncio.create_task(on_tool("screen", {}))
            await receive()
            await emit(dict(type="interrupt"))
            got.append(await old)
            got.append(await on_tool("screen", {}))
            await emit(dict(type="final", text="刚才没听清"))
            got.append(await on_tool("screen", {}))

        self.cloud.side_effect = model
        stream = self.connect(context=("1",))
        self.assertEqual(json.loads(stream.readline())["type"], "final")
        first = json.loads(stream.readline())
        self.assertEqual(first["turn"], 1)
        self.send(stream, type="audio", pcm=FRAME)
        self.assertEqual(json.loads(stream.readline())["type"], "interrupt")
        self.assertEqual(json.loads(stream.readline())["type"], "final")
        second = json.loads(stream.readline())
        self.assertEqual(second["turn"], 2)
        self.send(
            stream, type="result", id=first["id"], result=dict(status="ok", count=99)
        )
        self.send(
            stream,
            type="result",
            id=second["id"],
            result=dict(status="ambiguous", count=-4),
        )
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        self.assertEqual(
            got,
            [
                {"status": "stale"},
                {"status": "stale"},
                {"status": "ambiguous", "count": 0},
            ],
        )

    def test_revoke_interrupts_pending_screen_and_prevents_further_dispatch(self):
        got = []

        async def model(*, emit, on_tool, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            await emit(dict(type="final", text="快进两分钟"))
            got.append(await on_tool("screen", {}))
            got.append(await on_tool("screen", {}))

        self.cloud.side_effect = model
        stream = self.connect(context=("1",))
        self.assertEqual(json.loads(stream.readline())["type"], "final")
        self.assertEqual(json.loads(stream.readline())["name"], "screen")
        self.set_permissions(titles=False)
        with self.engine.lock:
            self.engine.maintain()
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        self.assertEqual(got, [{"status": "stale"}, {"status": "stale"}])

    def test_real_bridge_and_qwen_adapter_with_simulated_cloud(self):
        self.check_qwen_round_trip(context=False)

    def test_qwen_screen_round_trip_strips_answer_and_private_context(self):
        self.check_qwen_round_trip(context=True)

    def check_qwen_round_trip(self, *, context):
        # Only the upstream socket is substituted. Use real client TLS, framed
        # audio, the selected adapter, TV tool reply and budget reconciliation.
        from test_voice_cloud import Socket
        import voice_stream
        import voice_budget

        transcript = "我看到哪了" if context else TITLE
        name = "screen" if context else "search"
        args = {} if context else dict(title=TITLE)

        class Upstream(Socket):
            async def send(self, packet):
                await super().send(packet)
                event = self.sent[-1]
                if event["type"] == "session.update":
                    self.feed(dict(type="session.updated", session=event["session"]))
                elif event["type"] == "input_audio_buffer.append":
                    self.feed(
                        dict(type="input_audio_buffer.speech_started", item_id="i1"),
                        dict(
                            type=voice_stream.TRANSCRIPTION + "completed",
                            item_id="i1",
                            transcript=transcript,
                        ),
                        dict(type="response.created", response=dict(id="r1")),
                        dict(
                            type="response.done",
                            response=dict(
                                id="r1",
                                status="completed",
                                output=[
                                    dict(
                                        type="function_call",
                                        call_id="c1",
                                        name=name,
                                        arguments=json.dumps(args),
                                    )
                                ],
                                usage=dict(input_tokens_details=dict(audio_tokens=3)),
                            ),
                        ),
                    )
                elif event["type"] == "response.create":
                    self.feed(
                        dict(type="response.created", response=dict(id="r2")),
                        dict(
                            type="response.audio.delta", response_id="r2", delta=FRAME
                        ),
                        dict(type="response.audio.done", response_id="r2"),
                        dict(
                            type="response.done",
                            response=dict(
                                id="r2",
                                status="completed",
                                usage=dict(output_tokens_details=dict(audio_tokens=4)),
                            ),
                        ),
                    )

        self.cloud.side_effect = self.actual_voice
        upstream = Upstream()
        upstream.feed(dict(type="session.created"))
        self.enterContext(
            patch.object(voice_stream, "_DirectConnection", return_value=upstream)
        )
        code, stream = self.request(context=("1",) if context else ())
        self.assertEqual(code, 101)
        self.assertEqual(json.loads(stream.readline())["provider"], "qwen")
        functions = [t["function"] for t in upstream.sent[0]["session"]["tools"]]
        if context:
            self.assertEqual(functions[-1]["name"], "screen")
            self.assertEqual(
                functions[-1]["parameters"],
                dict(type="object", properties={}, required=[]),
            )
        else:
            self.assertNotIn("screen", [f["name"] for f in functions])
        self.send(stream, type="audio", pcm=FRAME)
        self.assertEqual(json.loads(stream.readline())["type"], "interrupt")
        self.assertEqual(json.loads(stream.readline())["text"], transcript)
        call = json.loads(stream.readline())
        self.assertEqual((call["name"], call["turn"], call["args"]), (name, 1, args))
        self.send(
            stream,
            type="result",
            id=call["id"],
            result=dict(status="done", answer=TITLE, context=TITLE, count=999)
            if context
            else dict(status="ok", secret=KEY),
        )
        self.assertEqual(json.loads(stream.readline())["pcm"], FRAME)
        self.assertEqual(json.loads(stream.readline())["type"], "audio_done")
        self.assertEqual(json.loads(stream.readline())["type"], "done")
        self.send(stream, type="stop")
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        self.assertEqual(
            json.loads(upstream.sent[-2]["item"]["output"]),
            {"status": "done", "count": 100} if context else {"status": "ok"},
        )
        self.assertEqual(voice_budget.summary(self.root)["qwen"]["measured_turns"], 2)
        stats = (self.root / "voice-last.json").read_text()
        self.assertEqual(json.loads(stats)["provider"], "qwen")
        self.assertNotIn(TITLE, stats)
        self.assertNotIn(transcript, stats)
        self.assertNotIn(KEY, stats)

    def test_doubao_screen_round_trip_rejects_extra_args_and_parallel_calls(self):
        from test_voice_cloud import Socket
        import voice_stream

        class Upstream(Socket):
            async def send(self, packet):
                await super().send(packet)
                event = self.sent[-1]
                if event["type"] == "input_audio_buffer.append":
                    self.feed(
                        dict(type=voice_stream.TRANSCRIPTION + "started"),
                        dict(
                            type=voice_stream.TRANSCRIPTION + "completed",
                            text="这个源太卡了",
                        ),
                        dict(
                            type="response.function_call_arguments.done",
                            items=[
                                dict(
                                    call_id="a",
                                    name="screen",
                                    arguments='{"source":"other"}',
                                ),
                                dict(call_id="b", name="screen", arguments="{}"),
                                dict(call_id="c", name="screen", arguments="{}"),
                            ],
                        ),
                    )
                elif event["type"] == "conversation.item.create":
                    self.feed(
                        dict(type="response.done", usage=dict(input_audio_tokens=4))
                    )

        configure(self.root, provider="doubao")
        self.key.return_value = Credential("doubao", KEY)
        self.cloud.side_effect = self.actual_voice
        upstream = Upstream()
        upstream.feed(dict(type="session.created"))
        self.enterContext(
            patch.object(voice_stream, "_DirectConnection", return_value=upstream)
        )
        code, stream = self.request(context=("1",))
        self.assertEqual(code, 101)
        self.assertEqual(json.loads(stream.readline())["provider"], "doubao")
        self.assertEqual(upstream.sent[0]["session"]["tools"][-1], channel.SCREEN)
        self.send(stream, type="audio", pcm=FRAME)
        self.assertEqual(json.loads(stream.readline())["type"], "interrupt")
        self.assertEqual(json.loads(stream.readline())["type"], "final")
        call = json.loads(stream.readline())
        self.assertEqual((call["name"], call["turn"], call["args"]), ("screen", 1, {}))
        self.send(
            stream,
            type="result",
            id=call["id"],
            result=dict(status="unavailable", account=TITLE),
        )
        self.assertEqual(json.loads(stream.readline())["type"], "done")
        self.send(stream, type="stop")
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        output = [
            json.loads(item["content"][0]["text"])
            for item in upstream.sent[-2]["items"]
        ]
        self.assertEqual(
            output,
            [{"status": "denied"}, {"status": "unavailable"}, {"status": "stale"}],
        )
        self.assertNotIn(TITLE, repr(upstream.sent))

    def test_old_tv_and_provider_header_never_change_provider(self):
        self.assertEqual(self.request(providers="")[0], 409)
        self.assertEqual(self.request(providers="doubao")[0], 409)
        self.key.assert_not_called()
        self.cloud.assert_not_called()
        self.key.side_effect = OSError(KEY)
        self.assertEqual(self.request()[0], 503)
        self.key.assert_called_once_with(self.root, "qwen")
        configure(self.root, provider="doubao")
        self.assertEqual(self.request(providers="qwen")[0], 409)
        self.assertEqual(self.request(providers="")[0], 503)
        self.key.assert_called_with(self.root, "doubao")

    def test_duplex_audio_controls_tool_roundtrip_and_private_diagnostics(self):
        got = []

        async def model(*, receive, emit, on_tool, **params):
            got.append(params["credential"].api_key == KEY)
            await emit(dict(type="ready", mode="duplex"))
            got.append(await receive())
            await emit(dict(type="partial", text=TITLE[:1]))
            await emit(dict(type="final", text=TITLE))
            got.append(await on_tool("arbitrary_command", {}))
            got.append(await on_tool("search", {"title": "x" * 1500}))
            got.append(await on_tool("search", {"title": TITLE, "extra": "bad"}))
            got.append(await on_tool("search", {"title": 42}))
            got.append(await on_tool("search", {"title": TITLE}))
            await emit(dict(type="audio", pcm=PCM))
            got.extend([await receive(), await receive(), await receive()])
            await emit(dict(type="done"))

        self.cloud.side_effect = model
        stream = self.connect()
        self.assertEqual(self.request()[0], 409)
        stream.write(b'{"type":"ping",')
        stream.flush()
        time.sleep(
            0.65
        )  # Split over several SSL recv attempts, coalesce the next frame.
        stream.write(b'"aec":true}\n' + encode(dict(type="audio", pcm=FRAME)) + b"\n")
        stream.flush()
        self.assertEqual(json.loads(stream.readline())["type"], "partial")
        self.assertEqual(json.loads(stream.readline()), dict(type="final", text=TITLE))
        tool = json.loads(stream.readline())
        self.assertEqual(
            tool,
            dict(
                type="tool", name="search", id=tool["id"], turn=1, args={"title": TITLE}
            ),
        )
        self.send(stream, type="result", id=99, result=dict(status="wrong"))
        self.send(
            stream, type="result", id=float(tool["id"]), result=dict(status="failed")
        )
        self.send(
            stream,
            type="result",
            id=tool["id"],
            result=dict(
                status="ok",
                token=KEY,
                private=TITLE,
                answer="https://example.org/private",
            ),
        )
        self.assertEqual(json.loads(stream.readline()), dict(type="audio", pcm=FRAME))
        self.send(stream, type="speak", text="https://example.org/private")
        self.send(stream, type="speak", text=TITLE)
        self.send(stream, type="cancel")
        self.send(stream, type="finish")
        self.assertEqual(json.loads(stream.readline())["type"], "done")
        self.assertEqual(stream.readline(), b"")
        self.wait_idle()
        self.assertEqual(
            got,
            [
                True,
                PCM,
                {"status": "denied"},
                {"status": "denied"},
                {"status": "denied"},
                {"status": "denied"},
                {"status": "ok"},
                {"type": "speak", "text": TITLE},
                {"type": "cancel"},
                {"type": "finish"},
            ],
        )
        stats = (self.root / "voice-last.json").read_text(encoding="utf8")
        for value in (KEY, TITLE, FRAME[:40], HOST, self.grant):
            self.assertNotIn(value, stats)
        info = json.loads(stats)
        self.assertEqual(info["tools"], 1)
        self.assertEqual(info["frames"], 1)
        self.assertTrue(info["aec"])

    def test_stop_revoke_and_invalid_audio_release_slot_without_forwarding(self):
        stopped = threading.Event()
        received = []

        async def model(*, receive, emit, **kwargs):
            await emit(dict(type="ready", mode="duplex"))
            received.append(await receive())
            stopped.set()

        self.cloud.side_effect = model
        for message in (
            b"bad json\n",
            b"x" * 4097,
            encode(dict(type="audio", pcm="====")) + b"\n",
            encode(dict(type="audio", pcm="YQ==")) + b"\n",
            None,
            "stop",
        ):
            with self.subTest(message=repr(message)[:40]):
                stopped.clear()
                stream = self.connect()
                if message is None:
                    self.set_permissions(titles=False)
                    with self.engine.lock:
                        self.engine.maintain()
                elif message == "stop":
                    self.engine.local(dict(action="stop"))
                else:
                    stream.write(message)
                    stream.flush()
                self.assertTrue(stopped.wait(3))
                self.assertIsNone(received[-1])
                self.assertEqual(stream.readline(), b"")
                self.wait_idle()
                if message is None:
                    self.set_permissions(titles=True)

    def test_research_requires_grant_revoke_discards_running_task(self):
        cancelled = threading.Event()

        def slow(model, query, cancel):
            if cancel.wait(3):
                cancelled.set()
            return TITLE

        req = dict(
            path="/v1/research/start", method="POST", body=encode(dict(question=TITLE))
        )
        with patch("voice_research.research", side_effect=slow) as run:
            self.assertEqual(self.request(grant="other", **req)[0], 403)
            self.engine.model.ready = False
            self.assertEqual(self.request(**req)[0], 503)
            run.assert_not_called()
            self.engine.model.ready = True
            code, pending = self.request(**req)
            self.assertEqual((code, pending["status"]), (200, "pending"))
            self.set_permissions(revoked=True)
            with self.assertRaises(Fault), self.engine.lock:
                self.engine.maintain()
            self.assertTrue(self.engine.stopping.is_set())
            self.assertTrue(cancelled.wait(2))
            self.assertIsNone(self.engine.research.job)
            self.assertFalse(self.engine.commands)
