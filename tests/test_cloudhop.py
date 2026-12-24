"""An assistant name affects requests, never a typed literal or another session."""

import asyncio
import json
from unittest.mock import AsyncMock

import pytest
from test_instant import NoNetwork, ack, client, send, until

from skydive.config import Config
from skydive.identity import assistant_name, named_prompt, request_body
from skydive.server.session import Session


@pytest.mark.parametrize("name", ["星野", "小满", "Cloud Hop", "Zoë", "风-3", "سارة"])
def test_display_name_is_a_vocative(name):
    assert assistant_name(name) == name
    assert request_body(f"你好，{name}，下一页", name) == "下一页"
    assert request_body(f"Hey {name}: next tab", name) == "next tab"
    for plain in [name, f"{name}是我的名字", f"输入「{name}，下一页」", f"打开{name}"]:
        assert request_body(plain, name) == plain
    assert name in named_prompt("You are Skydive, a guide.", name)


@pytest.mark.parametrize(
    "bad", [1, True, None, dict(), "x" * 25, "a\nrun", 'Sky" run', "先，发", "A\u202e", "----", "123", "x\0"]
)
def test_reject_invalid_name_on_wire(bad):
    async def run():
        session = Session(Config(provider="fake", decider="local"))
        try:
            with pytest.raises(ValueError, match="assistant name"):
                await session.create({"assistant_name": bad})
        finally:
            await session.close()

    asyncio.run(run())


def test_name_in_speech_does_not_break_stop():
    async def run():
        s = Session(Config(provider="fake", decider="local"))
        s.assistant_name = "飞鱼"
        s.stop = AsyncMock()
        s.start = AsyncMock()
        try:
            await s.heard("飞鱼，停止")
            s.stop.assert_awaited_once()
            s.start.assert_not_awaited()
            await s.heard("飞鱼，向下滚动")
            s.start.assert_awaited_once_with("向下滚动", user=True)
        finally:
            await s.close()

    asyncio.run(run())


def test_name_stays_local_on_a_shortcut_and_out_of_other_sessions(monkeypatch):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("dry-run", decider="local") as (ws, s):
            s.assistant_name = "团子"
            await send(ws, "input.text.append", text="团子，下一页", instant_only=True)
            cmd = (await until(ws, "computer.commands"))["cmds"][0]
            assert cmd["line"].startswith("scroll ")
            await ack(ws, cmd)
            assert (await until(ws, "task.updated", state="done"))["title"] == "下一页"
        async with client("dry-run", decider="local") as (ws, s):
            await send(ws, "input.text.append", text="团子，下一页", instant_only=True)
            await until(ws, "error", code="instant_required")
            assert not s.tasks.list()

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize(
    "name, literal",
    [("输入", "输入 下一页"), ("type", "type Next page"), ("Open", "Open Safari"), ("停止", "停止 操作")],
)
def test_name_is_never_an_unmarked_command(name, literal):
    assert request_body(literal, name) == literal
    assert request_body(f"Hey {name}, next page", name) == "next page"


def test_push_to_talk_review_holds_asr_but_not_stop_and_drops_stale_pointer():
    async def run():
        s = Session(Config(provider="fake", decider="local", stt="voicestudio:3900"))
        s.emit = AsyncMock()
        s.start = AsyncMock()
        s.stop = AsyncMock()
        try:
            await s.create({"assistant_name": "团子", "capabilities": ["voice.review", "instant.only"]})
            assert s.emit.await_args_list[0].kwargs["voice_review"] is True
            s.request_pointer = (345, 238)
            s.emit.reset_mock()
            # Both ordinary and on-device fallback transcripts use this gate.
            early = AsyncMock()
            early.take.return_value = "团子，下一页"
            await s.listen(b"", early)
            s.emit.assert_awaited_once_with(
                "live.transcript", role="user", text="团子，下一页", final=True, review=True
            )
            assert s.request_pointer is None
            await s.heard("团子，停止")
            s.stop.assert_awaited_once()
            s.emit.reset_mock()
            await s.heard("阿姨")
            s.emit.assert_awaited_once_with("live.transcript", role="user", text="阿姨", final=True, review=True)
            s.start.assert_not_awaited()
            s.emit.reset_mock()
            await s.receive(
                json.dumps(
                    {
                        "type": "input.text.append",
                        "data": {"text": "团子，向上翻页", "spoken": True, "reviewed": True, "instant_only": True},
                    }
                )
            )
            s.start.assert_awaited_once_with("向上翻页", user=True, instant_only=True)
            s.emit.assert_not_awaited()
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize(
    "fields", [{"reviewed": True}, {"reviewed": "yes", "spoken": True}, {"reviewed": True, "spoken": True}]
)
def test_review_requires_capability_and_spoken_input(fields):
    async def run():
        s = Session(Config(provider="fake", decider="local"))
        s.start = AsyncMock()
        try:
            with pytest.raises(ValueError):
                await s.receive(json.dumps({"type": "input.text.append", "data": {"text": "停止", **fields}}))
            s.start.assert_not_awaited()
        finally:
            await s.close()

    asyncio.run(run())


@pytest.mark.parametrize(
    "variant, simplified",
    [
        ("請翻到下一頁。", "下一页"),
        ("請你打開備忘錄。", "打开备忘录"),
        ("開啟計算器", "打开计算器"),
        ("往下滾動", "向下滚动"),
        ("向上捲動兩頁", "向上翻两页"),
        ("下個標籤頁", "下个标签页"),
        ("上一個分頁", "上一个标签页"),
        ("新增分頁", "新建标签页"),
    ],
)
def test_traditional_asr_only_matches_complete_phrases(variant, simplified):
    from skydive.instant import match

    expected = match(simplified, platform="macos", app="Safari")
    assert expected is not None and match(variant, platform="macos", app="Safari") == expected
    assert match(variant + "再多做一步") is None
    assert match("輸入「" + variant + "」").text == variant
    for mistake in ("下一译", "阿姨", "你翻刀下一眼", "先上滾動"):
        assert match(mistake) is None
