"""Paired, feedback-capable speech turns. Local WebSocket and synthetic audio only."""

import asyncio

import pytest
from test_instant import HEADER, NoNetwork, client, send, until

PCM = b"\x00\x10\x00\xf0" * 4800


@pytest.mark.parametrize("utterance", ["语音测试。", "你能听到我说话吗？", "云跃，语音测试！"])
def test_pairing_can_request_a_local_microphone_check(monkeypatch, utterance):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("dry-run", stt="fake:" + utterance) as (ws, s):
            s.capabilities.add("voice.turns")
            s.assistant_name = "云跃"
            assert s.voice_turns
            await ws.send(HEADER.pack(2, 0, 1) + PCM)
            await send(ws, "input.audio.end")
            t = await until(ws, "live.transcript", role="user", final=True)
            assert "语音测试" in t["text"] or "听到我说话" in t["text"]
            reply = await until(ws, "say", reply_to_voice=True)
            assert "听得到" in reply["text"]
            assert s.current is None and not s.tasks.list()
            assert s.request_pointer is None and s.pointer_id is None

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize("fallback", [False, True])
def test_restricted_voice_never_calls_the_planner_on_a_miss(monkeypatch, fallback):
    net = NoNetwork(monkeypatch)

    async def run():
        utterance = "你能听到我说话吗？然后帮我打开备忘录。"
        async with client("dry-run", stt="fake:" + utterance) as (ws, s):
            s.capabilities.add("voice.turns")
            if fallback:
                await send(ws, "input.text.append", text=utterance, spoken=True, instant_only=True)
            else:
                await ws.send(HEADER.pack(2, 0, 1) + PCM)
                await send(ws, "input.audio.end", instant_only=True)
            await until(ws, "live.transcript", role="user", final=True)
            await until(ws, "error", code="instant_required")
            assert not s.tasks.list()

    asyncio.run(run())
    assert not net.calls


def test_hands_free_stop_and_review_preserve_privacy(monkeypatch):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("dry-run") as (ws, s):
            s.capabilities.update(("voice.turns", "voice.review"))
            await send(ws, "input.text.append", text="语音测试", spoken=True)
            await until(ws, "live.transcript", review=True)
            assert not s.tasks.list()
            await send(ws, "input.text.append", text="stop", spoken=True)
            await until(ws, "live.transcript", stopped=True)
            assert not s.tasks.list()
            s.owner = False
            assert not s.voice_turns

    asyncio.run(run())
    assert not net.calls
