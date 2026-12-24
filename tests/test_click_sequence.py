"""Drive a changing fixture over the paired wire. Nothing reaches an OS input device."""

import asyncio
from io import BytesIO

import pytest
from PIL import Image

from skydive.brain import aim
from test_chat_only import Model
from test_parallel_answers import desktop, picture
from test_server import HEADER, ack, send, until

CAPS = ["ax.query", "click.aim", "planner.progress", "draw"]


@pytest.mark.parametrize(
    ("task", "expected"),
    [
        ("看屏幕找按钮，连续点击完成任务", True),
        ("每轮看清目标，点击同名按钮，直到完成", True),
        ("請依序點擊這些按鈕", True),
        ("click the blue button in each round", True),
        ("请单击保存", False),
        ("点击，然后按住拖动，直到出现按钮", False),
        ("每次双击这里", False),
        ("hover, then click it", False),
        ("drag each one here", False),
        ("移动鼠标逐个查看按钮", False),
    ],
)
def test_recognize_only_the_stepping_policy(task, expected):
    assert aim.click_sequence(task) is expected


@pytest.mark.parametrize("prompt_mode", ["full", "compact"])
def test_one_click_per_frame_discards_stale_tail_before_even_probing_it(monkeypatch, prompt_mode):
    async def run():
        steps = [
            ['click 14 22 "A"', 'click 90 25 "discard"', 'done "early"'],
            ['click 72 25 "B"', "press return"],
            ['click 43 25 "C"', 'done "early"'],
            ['done "checked"'],
        ]
        async with desktop(monkeypatch, Model(), turns=steps, caps=CAPS) as (ws, s, seen):
            s.cfg.prompt_mode = prompt_mode
            await send(ws, "input.text.append", text="每轮点击指定按钮，直到完成")
            for i, (name, x, color) in enumerate(zip("ABC", (14, 72, 43), ("blue", "red", "green"))):
                query = await until(ws, "ax.query")
                assert query["aim"]["label"] == name and query["aim"]["frame_seq"] == 17 + i
                await send(
                    ws,
                    "ax.result",
                    query_id=query["query_id"],
                    aim_status="matched",
                    elements=[dict(x=x, y=25, w=1, h=1, role="AXButton")],
                )
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["line"] == f"click {x} 25 left" and c["aim_id"] == query["query_id"]
                assert c["frame_seq"] == 17 + i
                assert len(seen) == 1 + i and aim.SEQUENCE_HINT in seen[i][0]
                await ack(ws, c)
                await picture(ws, i + 18, color)
            last = (await until(ws, "computer.commands"))["cmds"][0]
            assert last["line"] == 'done "checked"' and last["frame_seq"] == 20
            await ack(ws, last)
            await until(ws, "task.updated", state="done")
            assert len(s.acted) == 3 and len(seen) == 4

    asyncio.run(run())


def test_regular_typing_keeps_the_same_turn(monkeypatch):
    async def run():
        turns = [["click 55 19", 'type "test"'], ['done "checked"']]
        async with desktop(monkeypatch, Model(), turns=turns, caps=CAPS) as (ws, s, seen):
            await send(ws, "input.text.append", text="点击搜索框，输入 test")
            for line in turns[0]:
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["line"] == line and c["frame_seq"] == 17
                await ack(ws, c)
            await picture(ws, 18, "blue")
            last = (await until(ws, "computer.commands"))["cmds"][0]
            assert last["line"].startswith("done")
            await ack(ws, last)
            await until(ws, "task.updated", state="done")
            assert len(seen) == 2 and aim.SEQUENCE_HINT not in seen[0][0]

    asyncio.run(run())


def test_no_replay_on_a_quiet_screen_after_a_delivered_click(monkeypatch):
    async def run():
        turns = [["click 64 25", 'done "early"'], ["click 64 25"]]
        async with desktop(monkeypatch, Model(), turns=turns, caps=CAPS) as (ws, s, seen):
            s.cfg.app_response_timeout_s = 0.04
            await send(ws, "input.text.append", text="看屏幕找按钮，连续点击完成任务")
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["line"] == turns[0][0]
            await ack(ws, c)
            issue = await until(ws, "error")
            assert "没有观察到画面变化" in issue["message"]
            await until(ws, "task.updated", state="stopped")
            assert len(seen) == len(s.acted) == 1

    asyncio.run(run())


def test_coordinate_only_grid_predictions_stay_on_their_own_picture(monkeypatch):
    """Reproduce three observed 760x514 destinations, using synthetic grid
    inputs and solid frames. No labels were returned in this model sample.
    A future command may never reuse coordinates from the prior picture."""

    async def run():
        turns = [
            ["click 500 460", "click 757 460"],
            ["click 757 460", "click 240 460"],
            ["click 240 460", 'done "unchecked"'],
            ['done "observed"'],
        ]
        async with desktop(monkeypatch, Model(), turns=turns, caps=CAPS) as (ws, s, seen):
            s.cfg.coordinate_space = "norm1000"
            s.cfg.frames_per_turn = 1

            async def show(seq, color):
                buf = BytesIO()
                Image.new("RGB", (760, 514), color).save(buf, "JPEG")
                await ws.send(HEADER.pack(1, 0.5 + (seq - 17) / 4, seq) + buf.getvalue())
                await send(ws, "media.frame.meta", seq=seq, display=7)
                assert await s.ring.wait_for(lambda f: f.seq == seq, 2)

            await show(18, "white")
            await send(ws, "input.text.append", text="每轮看清当前目标，点击同名按钮，直到显示练习完成就停。")
            for i, (px, color) in enumerate(zip((380, 575, 182), ("red", "green", "blue"), strict=True)):
                (c,) = (await until(ws, "computer.commands"))["cmds"]
                assert c["line"] == f"click {px} 236 left" and c["frame_seq"] == 18 + i
                assert "aim_id" not in c and len(seen) == i + 1
                await ack(ws, c)
                await show(19 + i, color)
            (final,) = (await until(ws, "computer.commands"))["cmds"]
            assert final["line"] == 'done "observed"' and final["frame_seq"] == 21
            await ack(ws, final)
            await until(ws, "task.updated", state="done")
            assert len(seen) == 4 and len(s.acted) == 3

    asyncio.run(run())
