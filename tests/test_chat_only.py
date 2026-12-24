"""Paired, screen-free chat with a recording provider. No desktop access or cloud calls."""

import asyncio
from contextlib import asynccontextmanager

import pytest
from test_instant import HEADER, NoNetwork, send, until
from ws_test_server import APP_OWNER_TOKEN, owner_fields, socket_dir, ws_connection

from skydive.config import Config
from skydive.providers.base import Delta
from skydive.server import Hub
from skydive.server.chat import MAX_TURNS, Chat, split_reply
from skydive.server.session import Session

PCM = b"\x00\x10\x00\xf0" * 4800


class Model:
    def __init__(self, *answers):
        self.answers = list(answers)
        self.calls = []

    async def stream(self, messages, **kw):
        self.calls.append((messages, kw))
        text = self.answers.pop(0)
        if isinstance(text, BaseException):
            raise text
        if isinstance(text, asyncio.Event):
            text.set()
            await asyncio.sleep(3600)
            return
        yield Delta(text[:6], 0)
        yield Delta(text[:6], 0)
        if len(text) > 6:
            yield Delta(text[6:], 6)


@asynccontextmanager
async def chat(monkeypatch, model, *, speech="你能听到我说话吗？"):
    net = NoNetwork(monkeypatch)
    monkeypatch.setattr(Config, "api_key", lambda self, vendor: "fixture")
    monkeypatch.setattr("skydive.server.session.get_provider", lambda *args: model)
    config = Config(provider="deepseek:deepseek-flash", decider="local", stt="fake:" + speech)
    hub = Hub(config, owner_token=APP_OWNER_TOKEN)
    with socket_dir() as tmp:
        async with ws_connection(hub.websocket, tmp + "/ws") as ws:
            await send(
                ws,
                "session.create",
                mode="dry-run",
                modes=["dry-run"],
                drive_consent=False,
                capabilities=["voice.turns", "chat.only"],
                displays=[],
                assistant_name="小云",
                **owner_fields(),
            )
            await until(ws, "session.created", chat_only=True, voice_turns=True)
            await until(ws, "computer.label.updated", label="Listening")
            yield ws, next(iter(hub.sessions))
    assert not net.calls


def test_chat_understands_a_follow_up_without_a_frame_or_a_planner(monkeypatch):
    async def run():
        model = Model("好，把小猫叫作团子。", "团子今年三岁。", "请确认这条任务。\n[[电脑]]打开备忘录，搜索团子的记录")
        async with chat(monkeypatch, model) as (ws, s):
            await send(ws, "memory.set", text="我叫云朵，回答简短一些。")
            await send(ws, "input.text.append", text="我有只三岁的小猫，叫团子。")
            await until(ws, "live.transcript", final=False, role="agent")
            await until(ws, "say", text="好，把小猫叫作团子。", reply_to_voice=False)
            await send(ws, "input.text.append", text="它几岁？")
            await until(ws, "say", text="团子今年三岁。")
            await send(ws, "input.text.append", text="打开备忘录")
            await until(ws, "say", text="请确认这条任务。", handoff="打开备忘录，搜索团子的记录")
            assert len(model.calls) == 3
            second = model.calls[1][0]
            assert "小云" in second[0].content and "云朵" in second[0].content
            assert [m.role for m in second] == ["system", "user", "assistant", "user"]
            assert [m.content for m in second[1:]] == ["我有只三岁的小猫，叫团子。", "好，把小猫叫作团子。", "它几岁？"]
            assert all(args["images"] == () and args["tools"] == () for _, args in model.calls)
            assert not s.current and not s.tasks.list() and not s.ring.latest(1)
            assert not s.acted and not s.state and s.request_pointer is None
            assert len(s.chat.history) == 3
            await send(ws, "memory.set", text="")
            await send(ws, "input.text.append", text="语音测试。", spoken=True)
            await until(ws, "say", text="听得到，我收到了你的语音。")
            assert not s.chat.history

    asyncio.run(run())


def test_spoken_conversation_uses_model_and_ignores_its_own_playback(monkeypatch):
    async def run():
        model = Model("能听清，你刚刚问我能不能听到你。", "我们接着聊。")
        async with chat(monkeypatch, model) as (ws, s):
            await ws.send(HEADER.pack(2, 0, 1) + PCM)
            await send(ws, "input.audio.end")
            await until(ws, "live.transcript", role="user", text="你能听到我说话吗？")
            await until(ws, "say", text="能听清，你刚刚问我能不能听到你。", reply_to_voice=True)
            assert model.calls[0][1]["max_tokens"] == 420
            s.cfg.stt = "fake:你刚刚问我能不能听到你"
            await ws.send(HEADER.pack(2, 0, 2) + PCM)
            await send(ws, "input.audio.end", interjected=True)
            await until(ws, "error", code="chat_echo")
            assert len(model.calls) == 1
            await send(ws, "input.text.append", text="继续说", spoken=True)
            await until(ws, "say", text="我们接着聊。", reply_to_voice=True)
            await send(ws, "input.text.append", text="停止", spoken=True)
            await until(ws, "live.transcript", stopped=True)
            assert len(model.calls) == 2

    asyncio.run(run())


def test_chat_cannot_ask_for_desktop_actions_or_accept_an_image(monkeypatch):
    async def run():
        model = Model("click 100 200")
        async with chat(monkeypatch, model) as (ws, s):
            for kind in ("task.activate", "answer.insert", "ax.query", "live.start", "client.state", "draw.event"):
                await send(ws, kind, text="test")
                await until(ws, "error", code="bad_event")
            await ws.send(HEADER.pack(1, 0, 1) + b"not a frame")
            await until(ws, "error", code="bad_event")
            await send(ws, "input.text.append", text="向下滚动", instant_only=True)
            await until(ws, "error", code="bad_event")
            with pytest.raises(ValueError):
                await s.call("act", lines=["click 1 2"])
            await send(ws, "input.text.append", text="向下滚动")
            await until(ws, "say", text="click 100 200")
            assert not s.tasks.list() and not s.current and not s.acted

    asyncio.run(run())


def test_chat_requires_pairing_and_empty_display_list():
    async def run():
        for owner, extra in [
            (False, {}),
            (True, {"target_app": "Notes"}),
            (True, {"displays": [{"id": 1}]}),
            (True, {"mode": "drive", "modes": ["drive"], "drive_consent": True}),
        ]:
            s = Session(Config())
            s.owner = owner
            with pytest.raises(ValueError):
                await s.create({"capabilities": ["chat.only"], **extra})
            await s.close()

    asyncio.run(run())


def test_cancel_and_provider_error_do_not_repeat_or_pollute_later_turns(monkeypatch):
    async def run():
        start = asyncio.Event()
        model = Model(start, RuntimeError("private prompt"), "重新来。")
        async with chat(monkeypatch, model) as (ws, s):
            await send(ws, "input.text.append", text="等")
            await asyncio.wait_for(start.wait(), timeout=3)
            await send(ws, "computer.input.nack", scope="escape", cmd_ids=[], released=[])
            await until(ws, "computer.label.updated", label="Paused")
            await send(ws, "input.text.append", text="出错")
            msg = await until(ws, "error", code="chat")
            assert "private" not in msg["message"]
            await send(ws, "input.text.append", text="重来")
            await until(ws, "say", text="重新来。")
            assert len(model.calls[-1][0]) == 2 and len(s.chat.history) == 1

    asyncio.run(run())


def test_chat_context_budget_expiry_and_task_drafts():
    chat_state = Chat(now=lambda: 10000)
    chat_state.history.append((1, "过期", "过期"))
    assert len(chat_state.messages("新问题", name="", memory="", spoken=False)) == 2
    for i in range(16):
        chat_state.history.append((9999, str(i) * 200, "答" * 600))
    assert len(chat_state.history) == MAX_TURNS
    messages = chat_state.messages("新的", name="小云", memory="", spoken=True)
    assert sum(len(m.content) for m in messages[1:-1]) <= 4600
    assert not split_reply("[[电脑]]第一行\n第二行").handoff
    assert not split_reply("请解释[[电脑]]符号").handoff
    assert not split_reply("[[电脑]]" + "x" * 420).handoff
    assert split_reply("先预览\n[[电脑]]打开备忘录").handoff == "打开备忘录"
