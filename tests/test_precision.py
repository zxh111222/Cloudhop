"""Target verification runs before assessment. No model calls, screen grabs or HID input."""

import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from test_instant import HEADER, NoNetwork, ack, client, send, until

from skydive.brain import aim
from skydive.commands import LineParser, Rejected, parse_line
from skydive.server.dispatch import stale


@pytest.mark.parametrize(
    "task,expected",
    [
        ("点击「保存」按钮", "保存"),
        ("请点击一下“导出为 PDF”", "导出为 PDF"),
        ("帮我点一下取消", "取消"),
        ("點擊『上一頁』", "上一頁"),
        ("Please click on the Save button", "Save"),
        ('click "Save As"', "Save As"),
        ("点击一下", ""),
        ("点击这里", ""),
        ("点击右上角", ""),
        ("点击保存然后关闭", ""),
        ("输入「点击保存」", ""),
        ("拖动到按钮", ""),
    ],
)
def test_direct_name_only_for_a_single_request(task, expected):
    assert aim.direct_label(task) == expected


def test_labeled_coordinates_require_a_negotiated_planner_and_preserve_units():
    old = LineParser(width=1280, height=720)
    assert isinstance(old.feed('click 50 40 "save"\n')[0], Rejected)
    p = LineParser(width=1280, height=720, space="norm1000", click_aim=True)
    assert not p.feed("click 500 2")
    result = p.feed('50 "Save As"\n')[0]
    assert result.raw == "click 640 180 left"
    assert result.args["aim_label"] == "Save As"
    for bad in ['click 1001 999 "保存"', 'click 10 10 ""', 'click 5 5 "send" press enter', 'click 3 4 "a\\nb"']:
        assert isinstance(p.feed(bad + "\n")[0], Rejected)
    assert "aim_label" not in p.feed("click 10 10 right\n")[0].args


@pytest.mark.parametrize("status", ["ambiguous", "stale", "mismatch", "unavailable", "bad", None])
def test_no_fallback_to_neighbor(status):
    async def run():
        async def request(key, kind, timeout, **kwargs):
            return {"aim_status": status, "query_id": key} if status else None

        s = SimpleNamespace(request=request)
        result = await aim.resolve(s, parse_line("click 33 15"), SimpleNamespace(seq=3), "点击删除", False)
        assert isinstance(result, Rejected)

    asyncio.run(run())


@pytest.mark.parametrize(
    "updates", [dict(x=True), dict(y=-4), dict(x=600), dict(x=210), dict(role="AXSecureTextField"), dict(role=[])]
)
def test_bad_reply_is_not_treated_as_coordinates(updates):
    async def run():
        async def request(key, kind, timeout, **kwargs):
            node = {"x": 21, "y": 13, "role": "AXButton", **updates}
            return {"aim_status": "matched", "query_id": key, "elements": [node]}

        s = SimpleNamespace(request=request)
        result = await aim.resolve(
            s, parse_line("click 33 15"), SimpleNamespace(seq=3, width=512, height=400), "点击保存", False
        )
        assert isinstance(result, Rejected)

    asyncio.run(run())


def test_dont_change_double_clicks_or_drawings_or_override_user():
    async def run():
        s = SimpleNamespace(request=AsyncMock())
        for raw in ("click 9 9 right", "click 9 9 x2", "double 9 9", "drag 9 9 19 23", "move 9 9", "scroll 5 5 0 800"):
            c = parse_line(raw)
            assert await aim.resolve(s, c, None, "点击保存", False) is c
        c = parse_line("click 9 9")
        assert await aim.resolve(s, c, None, "点击保存", True) is c
        assert await aim.resolve(s, c, None, "画一张画", False) is c
        c.args["aim_label"] = "不保存"
        assert isinstance(await aim.resolve(s, c, None, "点击保存", False), Rejected)
        assert isinstance(await aim.resolve(s, c, None, "点击不保存", True), Rejected)
        s.request.assert_not_awaited()

    asyncio.run(run())


def test_frame_changes_are_stale_even_after_one_millisecond():
    def frame(**fields):
        return SimpleNamespace(
            width=1280, height=720, meta={"display": 1, "region": [0, 0, 500, 340]}, t=0, jpeg=b"", **fields
        )

    old = frame()
    c = parse_line("click 102 8")
    for change in [dict(display=2), dict(region=[50, 0, 500, 340]), dict(scale=2)]:
        new = frame()
        new.meta.update(change)
        assert stale(c, old, new, 0.001)
        assert not stale(parse_line("inspect 1 2 10 10"), old, new, 0.001)
    assert not stale(c, old, frame(), 20)
    new = frame()
    new.height = 721
    assert stale(c, old, new, 0.001)


def test_spoken_point_keeps_fractional_coordinates_and_never_carries_over(monkeypatch):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("dry-run", stt="fake:click") as (ws, s):
            s.capabilities.add("pointer.exact")
            await ws.send(HEADER.pack(2, 0, 1) + b"\x00\x10\x00\xf0" * 1200)
            await send(ws, "input.audio.end", pointer={"x": 132.75, "y": 74.25}, pointer_id="utterance-1")
            cmd = (await until(ws, "computer.commands"))["cmds"][0]
            assert cmd["line"] == "click 65 48" and cmd.get("pointer_id") == "utterance-1"
            await ack(ws, cmd)
            await until(ws, "task.updated", title="click", state="done")
            await asyncio.wait_for(s.job, 3)
            await send(ws, "input.text.append", text="下一页")
            next_cmd = (await until(ws, "computer.commands"))["cmds"][0]
            assert next_cmd["line"].startswith("scroll 64 48 ") and "pointer_id" not in next_cmd
            await ack(ws, next_cmd)

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize("probe", ["matched", "ambiguous", "mismatch"])
def test_full_stream_to_safety_and_client_ack(monkeypatch, probe):
    net = NoNetwork(monkeypatch)

    class Planner:
        name = "fake:fixture"
        timing = None
        n = 0

        async def stream(self, messages, **kwargs):
            assert aim.INSTRUCTION in messages[0].content
            self.n += 1
            if self.n == 1:
                yield "click 30 50 "
                yield '"保存"\n'
                if probe != "matched":
                    yield 'press return\ndone "unreachable"\n'
                    return
            yield 'done "ok"\n'

    monkeypatch.setattr("skydive.server.session.get_provider", lambda *a, **kw: Planner())
    monkeypatch.setenv("OPENAI_API_KEY", "fixture-only")
    captured = []

    from skydive.server.dispatch import WireGate

    assess = WireGate.assess

    async def spy(self, c, *args, **kwargs):
        if c.verb == "click":
            captured.append((c.raw, kwargs.get("targets", [])))
        return await assess(self, c, *args, **kwargs)

    monkeypatch.setattr(WireGate, "assess", spy)

    async def run():
        async with client("dry-run", decider="fake") as (ws, s):
            s.capabilities.update(("click.aim", "ax.query"))
            await send(ws, "input.text.append", text="点击保存")
            q = await until(ws, "ax.query")
            assert q["aim"] == dict(label="保存", x=30, y=50, frame_seq=17)
            assert not captured
            hit = dict(x=24, y=48, w=1, h=1, role="AXButton")
            await send(
                ws, "ax.result", query_id=q["query_id"], aim_status=probe, elements=[hit] if probe == "matched" else []
            )
            if probe == "matched":
                preview = await until(ws, "computer.safety.started")
                assert preview["target"] == {"x": 24, "y": 48, "display": 7}
                c = (await until(ws, "computer.commands"))["cmds"][0]
                assert c["aim_id"] == q["query_id"] and c["line"] == "click 24 48 left"
                assert c["target"] == preview["target"]
                assert captured[0][0] == c["line"] and captured[0][1][0]["title"] == "保存"
                await ack(ws, c)
            else:
                assert not captured
            last = (await until(ws, "computer.commands"))["cmds"][0]
            assert last["line"] == 'done "ok"'
            await ack(ws, last)
            await asyncio.wait_for(s.job, 3)

    asyncio.run(run())
    assert not net.calls
