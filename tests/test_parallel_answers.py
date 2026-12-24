"""One paired desktop session with independent replies. No real devices or providers."""

import asyncio
from contextlib import asynccontextmanager

import pytest
from brain_host import as_brain_host
from test_background_recovery import planner
from test_chat_only import Model, PCM
from test_instant import HEADER, NoNetwork
from test_server import ack, client, frame, send, until

from skydive.config import Config
from skydive.server.companion import conversational
from skydive.server.progress import TaskProgress

CAPS = ["conversation.assist", "voice.turns", "planner.progress"]


@pytest.mark.parametrize(
    "text",
    [
        "你叫什么名字",
        "它几岁了",
        "我家的小猫叫团子",
        "请问怎么打开备忘录？",
        "顺便问一下这个按钮有什么用",
        "那为什么呢",
        "说个故事",
        "为什么刚才那句话这样说",
        "怎么才能保存文件",
        "你现在在干嘛",
        "What about this?",
    ],
)
def test_question_without_action(text):
    assert conversational(text, follow_up=True)


@pytest.mark.parametrize(
    "text",
    [
        "帮我打开浏览器，找到页面中的设置，再点进去",
        "自己看屏幕完成多步任务",
        "打开备忘录",
        "看看屏幕上显示了什么",
        "接着点击下一步",
        "请帮我打开文件可以吗？",
        "向下滚动",
        "你好，帮我打开备忘录",
        "你好，然后请你点击下一步",
        "在输入框输入你好",
        "关掉窗口",
        "click Next and then select Save",
        "What does this page say?",
    ],
)
def test_desktop_request_reaches_planner_even_after_follow_up(text):
    assert not conversational(text, follow_up=True)


@asynccontextmanager
async def desktop(monkeypatch, model, *, turns=(), mode="drive", max_turns=0, caps=CAPS):
    as_brain_host(monkeypatch, "macos")
    net = NoNetwork(monkeypatch)
    seen = []
    if turns:
        planner(monkeypatch, turns, seen)
    monkeypatch.setattr(Config, "api_key", lambda *args: "fixture")
    monkeypatch.setattr("skydive.server.companion.get_provider", lambda *a: model)
    async with client(mode, platform="macos", drive_consent=True, capabilities=caps) as (ws, s):
        s.cfg.provider = "openrouter:test/planner"
        s.cfg.max_turns = max_turns
        s.cfg.stt = "fake:它几岁了"
        if "conversation.assist" in caps:
            await send(ws, "memory.set", text="电脑任务私有标题", assist=dict(enabled=True, preferences="称呼我小鱼"))
        yield ws, s, seen
    assert not net.calls


async def reply(ws, spoken=False):
    return (await until(ws, "live.transcript", role="agent", final=True, companion=True, spoken=spoken))["text"]


async def picture(ws, seq, color):
    await ws.send(frame(seq, color))
    await send(ws, "media.frame.meta", seq=seq, display=7)


def test_follow_up_uses_no_screen_or_task_memory_and_only_explicit_preferences(monkeypatch):
    async def run():
        model = Model("记住了。", "团子三岁了。", "没有前文。")
        async with desktop(monkeypatch, model) as (ws, s, _):
            await send(ws, "input.text.append", text="我的小猫叫团子，今年三岁。")
            assert await reply(ws) == "记住了。"
            await ws.send(HEADER.pack(2, 0, 1) + PCM)
            await send(ws, "input.audio.end")
            assert await reply(ws, True) == "团子三岁了。"
            messages, opts = model.calls[1]
            assert not opts.get("images") and opts["max_tokens"] == 420
            assert [m.content for m in messages[1:]] == ["我的小猫叫团子，今年三岁。", "记住了。", "它几岁了"]
            assert "小鱼" in messages[0].content and "电脑任务私有标题" not in str(messages)
            assert not s.acted and not s.turn_busy() and not s.current
            await send(ws, "memory.set", text="", assist=dict(enabled=True, clear=True))
            await send(ws, "input.text.append", text="换个话题")
            assert await reply(ws) == "没有前文。"
            assert len(model.calls[-1][0]) == 2 and "小鱼" not in str(model.calls[-1][0])

    asyncio.run(run())


def test_three_screen_steps_continue_across_question_and_disabling_replies(monkeypatch):
    async def run():
        model = Model("这是回答，click 99 88")
        steps = [["click 10 25"], ["click 44 25"], ["click 77 25", 'done "third screen"']]
        async with desktop(monkeypatch, model, turns=steps) as (ws, s, seen):
            await send(ws, "input.text.append", text="查看画面，依次选择三个阶段")
            commands = []
            for i, color in enumerate(("red", "blue", "green")):
                c = (await until(ws, "computer.commands"))["cmds"][0]
                commands.append(c["line"])
                assert c["mode"] == "drive" and c["line"] == steps[i][0]
                assert c["frame_seq"] == 17 + i
                job = s.job
                if i == 0:
                    await send(ws, "input.text.append", text="为什么呢？", answer_only=True)
                    assert await reply(ws) == "这是回答，click 99 88"
                    assert s.job is job and not job.done()
                if i == 1:
                    await send(ws, "input.text.append", text="到哪一步了", answer_only=True)
                    assert "1 次操作" in await reply(ws)
                    await send(ws, "input.text.append", text="向下滚动", answer_only=True)
                    assert "没有执行" in await reply(ws)
                    await send(ws, "memory.set", text="", assist=dict(enabled=False))
                await picture(ws, 18 + i, color)
                await ack(ws, c)
            last = (await until(ws, "computer.commands"))["cmds"][0]
            assert last["line"].startswith("done")
            await ack(ws, last)
            await until(ws, "task.updated", state="done")
            assert len(commands) == len(seen) == len(s.acted) == 3 and len(model.calls) == 1
            assert s.companion is None and s.mode == "drive"

    asyncio.run(run())


def test_finished_task_cannot_turn_an_interjection_into_a_click(monkeypatch):
    async def run():
        model = Model()
        async with desktop(monkeypatch, model) as (ws, s, _):
            for spoken in (False, True):
                await send(ws, "input.text.append", text="向下滚动", spoken=spoken, answer_only=True)
                assert "没有执行" in await reply(ws, spoken)
                assert not s.acted and not s.current
            await send(ws, "input.text.append", text="向下滚动")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"].startswith("scroll ")
            await ack(ws, c)
            assert not model.calls

    asyncio.run(run())


def test_cancelling_slow_answer_preserves_planner_and_never_replays(monkeypatch):
    async def run():
        started = asyncio.Event()
        model = Model(started)
        async with desktop(monkeypatch, model, turns=[["click 12 12", 'done "ok"']]) as (ws, s, _):
            await send(ws, "input.text.append", text="请点一下第一个按钮")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            await send(ws, "input.text.append", text="你叫什么？", answer_only=True)
            await asyncio.wait_for(started.wait(), 2)
            task, side = s.job, s.companion.job
            await send(ws, "memory.set", text="", assist=dict(enabled=True, cancel=True))
            await send(ws, "input.text.append", text="进度如何", answer_only=True)
            assert "操作" in await reply(ws)
            assert not task.done() and side.cancelled() and not s.companion.chat.history
            await picture(ws, 18, "blue")
            await ack(ws, c)
            await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
            await until(ws, "task.updated", state="done")
            assert len(s.acted) == 1

    asyncio.run(run())


def test_changed_target_requires_new_evidence_and_does_not_repeat_success(monkeypatch):
    async def run():
        turns = [["click 10 10", "move 20 20"], ["drag 30 30 50 50", 'done "finished"']]
        async with desktop(monkeypatch, Model(), turns=turns) as (ws, s, seen):
            await send(ws, "input.text.append", text="先选择工具，然后画一条直线")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"] == "click 10 10"
            await ack(ws, c)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"] == "move 20 20"
            await picture(ws, 18, "red")
            await ack(ws, c, False)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"] == "drag 30 30 50 50" and c["frame_seq"] == 18
            assert "Do not reuse stale coordinates" in seen[-1][1]
            await ack(ws, c)
            await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
            await until(ws, "task.updated", state="done")
            assert [a[1] for a in s.acted] == ["click", "drag"]

    asyncio.run(run())


def test_two_zoom_only_rounds_prompt_a_decision(monkeypatch):
    async def run():
        turns = [["inspect 15 15 25 20", 'note "read"']] * 2 + [["click 30 25", 'done "selected"']]
        async with desktop(monkeypatch, Model(), turns=turns, mode="background") as (ws, s, seen):
            await send(ws, "input.text.append", text="找到目标然后选中")
            for line in sum(turns, []):
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["line"] == line
                if line.startswith("click"):
                    await picture(ws, 18, "red")
                await ack(ws, c)
            await until(ws, "task.updated", state="done")
            assert "Zooms and notes" in seen[-1][1] and len(s.acted) == 1

    asyncio.run(run())


def test_only_real_progress_extends_budget_and_user_limit_wins():
    from types import SimpleNamespace

    p = TaskProgress(18)
    b = SimpleNamespace(
        cfg=SimpleNamespace(max_turns=10), ring=SimpleNamespace(changes=10), _refused_turn=False, _turn_verbs=set()
    )
    for i in range(1, 20):
        p.acknowledged("inspect", i)
        p.after_turn(b, i, 9)
    assert b.cfg.max_turns == 10 and not p.actions
    p.acknowledged("click", 20)
    p.after_turn(b, 20, 10)
    assert b.cfg.max_turns == 10
    p.after_turn(b, 20, 9)
    p.after_turn(b, 20, 9)
    assert b.cfg.max_turns == 11
    for i in range(21, 55):
        p.acknowledged("press", i)
        p.after_turn(b, i, 9)
    assert b.cfg.max_turns == 18
    p.rejected_target([])
    assert "目标位置" in p.failure("stuck") and "35 次" in p.failure("stuck")
    assert not p.failure("stopped")
    b.cfg.max_turns = 4
    p = TaskProgress(4)
    p.acknowledged("click", 1)
    p.after_turn(b, 1, 9)
    assert b.cfg.max_turns == 4


def test_exact_model_question_does_not_wait_for_gpt_screens_or_a_desktop_job(monkeypatch):
    async def run():
        model = Model()
        async with desktop(monkeypatch, model) as (ws, s, seen):
            s.cfg.provider = "chatgpt:default"
            await send(ws, "input.text.append", text="你现在知道你使用的是什么模型吗？然后告诉我一下")
            assert "ChatGPT 订阅" in (await until(ws, "say"))["text"]
            await send(ws, "input.text.append", text="你用的是什么模型？", spoken=True)
            assert "Codex" in (await until(ws, "say", reply_to_voice=True))["text"]
            await send(ws, "input.text.append", text="你是什么模型？", answer_only=True)
            assert "ChatGPT" in await reply(ws)
            s.cfg.provider = "deepseek:deepseek-flash"
            await send(ws, "memory.set", text="", assist={"enabled": False})
            await send(ws, "input.text.append", text="你用的是哪个模型")
            assert "deepseek-flash" in (await until(ws, "say"))["text"]
            assert not s.turn_busy() and not s.current and not s.acted and not seen and not model.calls

    asyncio.run(run())


def test_model_name_question_never_swallows_an_action_or_unrelated_question():
    from skydive.server.companion import model_status

    for text in [
        "打开你使用的模型设置",
        "你用的是哪个模型，然后点击保存",
        "你知道哪个模型适合编程？",
        "这个文件里写的是什么模型",
    ]:
        assert model_status(text, "chatgpt:default") is None


def test_twelve_confirmed_steps_read_each_updated_screen(monkeypatch):
    async def run():
        steps = [[f"click {9 + 6 * i} 25"] for i in range(12)] + [['done "verified after twelve"']]
        async with desktop(monkeypatch, Model(), turns=steps) as (ws, s, seen):
            await send(ws, "input.text.append", text="自己看屏幕，依次完成十二步任务并确认最后的状态。")
            for i in range(12):
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["mode"] == "drive" and c["line"] == steps[i][0]
                assert c["frame_seq"] == 17 + i
                await picture(ws, 18 + i, ("red", "blue", "yellow", "green")[i % 4])
                await ack(ws, c)
            final = (await until(ws, "computer.commands"))["cmds"][0]
            assert final["line"] == steps[-1][0] and final["frame_seq"] == 29
            await ack(ws, final)
            await until(ws, "task.updated", state="done")
            assert len(s.acted) == 12 and len(seen) == 13

    asyncio.run(run())
