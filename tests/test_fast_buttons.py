"""Strictly user-authored ordered labels use normal Drive assessment and one-time locks."""

import asyncio

import pytest

from skydive import instant
from skydive.brain import aim
from skydive.commands import Command, Rejected
from skydive.server.dispatch import WireGate
from test_chat_only import Model
from test_parallel_answers import desktop, picture
from test_server import ack, send, until


CAPS = ["ax.query", "click.aim", "click.find", "planner.progress"]
TASK = "依次点击「展开」、「下一步」、「完成」"


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        (TASK, ("展开", "下一步", "完成")),
        ('Click in order "Start", "Continue"', ("Start", "Continue")),
        ("请按顺序点击“甲”→“乙”。", ("甲", "乙")),
        ("請依序點擊「展開」、「下一頁」", ("展開", "下一頁")),
        ("每轮点击当前目标", ()),
        ("不要" + TASK, ()),
        (TASK + "，然后提交", ()),
        (TASK + "吗？", ()),
        (TASK + "、", ()),
        ("依次点击「同名」、「同名」", ()),
        ("依次点击「甲」、乙", ()),
        ("依次点击「甲\n」、「乙」", ()),
        ("依次点击「甲」、「」", ()),
        ("依次点击「甲」", ()),
        ("依次点击「1」、「2」、「3」、「4」、「5」、「6」、「7」", ()),
    ],
)
def test_exact_ordered_list(text, expected):
    intent = instant.ordered_buttons(text)
    assert (intent.labels if intent else ()) == expected


async def respond(ws, query, x, status="matched"):
    await send(
        ws,
        "ax.result",
        query_id=query["query_id"],
        aim_status=status,
        elements=[dict(x=x, y=42, w=1, h=1, role="AXButton")] if status == "matched" else [],
    )


def test_zero_planner_calls_and_new_lock_each_step(monkeypatch):
    assessed = []
    original = WireGate.assess

    async def assess(self, cmd, *a, **kw):
        assessed.append((cmd.args["aim_id"], kw["targets"][0]["title"]))
        return await original(self, cmd, *a, **kw)

    monkeypatch.setattr(WireGate, "assess", assess)

    async def run():
        async with desktop(monkeypatch, Model(), turns=[['done "wrong"']], caps=CAPS) as (ws, s, seen):
            await send(ws, "input.text.append", text=TASK)
            previous = "start"
            for i, name in enumerate(("展开", "下一步", "完成")):
                q = await until(ws, "ax.query")
                assert q["aim"] == dict(x=0, y=0, frame_seq=17 + i, label=name, find=previous)
                assert q["query_id"] != previous
                await respond(ws, q, x=19 + i * 21)
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["frame_seq"] == 17 + i and c["line"] == f"click {19 + i * 21} 42 left"
                assert c["aim_id"] == q["query_id"] and assessed[-1] == (c["aim_id"], name)
                previous = c["aim_id"]
                await ack(ws, c)
                await picture(ws, 18 + i, ("red", "blue", "green")[i])
            await until(ws, "task.updated", state="done")
            assert len(assessed) == len(s.acted) == 3 and not seen

    asyncio.run(run())


@pytest.mark.parametrize("reason", ["ambiguous", "lost", "nochange", "refusal"])
def test_ambiguity_no_screen_change_and_loss_of_target_stop_without_a_replay(monkeypatch, reason):
    async def run():
        async with desktop(monkeypatch, Model(), turns=[['done "wrong"']], caps=CAPS) as (ws, s, seen):
            s.cfg.app_response_timeout_s = 0.05
            await send(ws, "input.text.append", text=TASK)
            q = await until(ws, "ax.query")
            if reason == "ambiguous":
                await respond(ws, q, 20, "ambiguous")
            else:
                await respond(ws, q, 20)
                c = (await until(ws, "computer.commands"))["cmds"][0]
                if reason == "refusal":
                    await picture(ws, 18, "red")
                    await ack(ws, c, False)
                else:
                    await ack(ws, c)
                    if reason == "lost":
                        await picture(ws, 18, "blue")
                        await respond(ws, await until(ws, "ax.query"), 40, "stale")
            problem = await until(ws, "error")
            assert "已停止" in problem["message"]
            await until(ws, "task.updated", state="stopped")
            assert not seen and len(s.acted) <= 1

    asyncio.run(run())


@pytest.mark.parametrize("mode,caps", [("background", CAPS), ("drive", CAPS[:-2]), ("guide", CAPS)])
def test_older_clients_and_other_modes_do_not_get_the_fast_path(monkeypatch, mode, caps):
    async def run():
        async with desktop(
            monkeypatch, Model(), mode="dry-run" if mode == "guide" else mode, turns=[['done "normal"']], caps=caps
        ) as (ws, s, seen):
            if mode == "guide":
                s.modes.add("guide")
                await s.call("set_mode", mode="guide")
            await send(ws, "input.text.append", text=TASK)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"].startswith("done") and "aim_id" not in c and len(seen) == 1
            await ack(ws, c)

    asyncio.run(run())


@pytest.mark.parametrize("x", [True, -1, 601, 12, "13", None])
def test_find_uses_only_real_in_bounds_coordinates(x):
    class Stub:
        width = 600
        height = 240
        seq = 51

        async def request(self, key, *a, **kw):
            return dict(query_id=key, aim_status="matched", elements=[dict(x=x, y=22, role="AXButton")])

    result = asyncio.run(aim.find(Stub(), "A", Stub(), None))
    assert isinstance(result, Command if x == 12 else Rejected)
