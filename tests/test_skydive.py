"""No real screen, credentials, input or provider calls in these tests."""

import asyncio
import json
from types import SimpleNamespace

import pytest
from test_instant import NoNetwork, ack, client, send, until

from skydive import instant
from skydive.audio.utterance import is_stop
from skydive.brain.economy import ROW_BUDGET, PlannerUsage, compact_prompt, prompt_rows
from skydive.brain.prompt import system_prompt
from skydive.cli import _config_from_args, build_parser, main
from skydive.config import ConfigError, load_config
from skydive.elements import parse_table
from skydive.typed_text import scrub


@pytest.mark.parametrize(
    "text,line",
    [
        ("向下滚动", "scroll 640 400 0 360"),
        ("请帮我向上翻两页。", "scroll 640 400 0 -1360"),
        ("往下滑半屏", "scroll 640 400 0 340"),
        ("向下滚动3格", "scroll 640 400 0 360"),
        ("请下一页", "scroll 640 400 0 680"),
        ("上一个标签页", "press control+shift+tab"),
        ("下一个标签页", "press control+tab"),
        ("切换到下一个标签页", "press control+tab"),
        ("请切换到访达", 'open "Finder"'),
        ("按下 Cmd + T", "press cmd+t"),
        ("后退", "press cmd+["),
        ("放大", "press cmd+="),
        ("打开备忘录", 'open "Notes"'),
        ("启动 Safari", 'open "Safari"'),
        ("请帮我输入“你好， 世界！”", 'type "你好， 世界！"'),
        ("输入「A  B」", 'type "A  B"'),
        ("雙擊", "double 640 400"),
    ],
)
def test_exact_chinese(text, line):
    intent = instant.match(text, app="Safari", platform="macos")
    assert intent and instant.plan(intent, 1280, 800, (640, 400)) == [line]


@pytest.mark.parametrize(
    "text",
    [
        "下一页并点击确认",
        "按下回车发送邮件",
        "打开备忘录然后输入文字",
        "帮我输入一封信",
        "帮我输入“完成”并发送",
        "请打开 Settings and delete",
        "输入“”",
        "打开未知应用",
        "输入「带\n换行」",
        "按下 cmd+q 再开机",
        "点这里付款",
        "翻到第20页",
        "按下按钮",
        "再来一次",
        "往下翻11页",
        "往下滑0格",
        "向上滚动31次",
        "请你告诉我如何打开备忘录",
    ],
)
def test_partial_or_ambiguous_never_becomes_an_action(text):
    assert instant.match(text, app="Safari") is None


@pytest.mark.parametrize("name", ["Mail", "Xcode", None, "Safari-lookalike"])
@pytest.mark.parametrize("text", ["刷新", "前进", "后退", "页内查找", "新建标签页"])
def test_browser_is_required(name, text):
    assert instant.match(text, app=name) is None
    assert instant.match(text, app="Google Chrome", platform="linux")


def test_repeat_stops_and_windows():
    assert instant.match("再来一次", last_scroll=(3, 0, -180), now=20) is None
    assert instant.match("再来一次", last_scroll=(3, 0, -180), now=2) is None
    repeat = instant.match("再来一点", last_scroll=(3, 0, -180), now=13)
    assert instant.plan(repeat, 500, 400) == ["scroll 250 200 0 -90"]
    assert instant.match("缩小", platform="windows").keys == ("control", "-")
    assert all(is_stop(x) for x in ["停一下！", "停下来", "立即停止", "停止执行"])
    assert not is_stop("停止执行计时器")


def test_offline_preview_does_not_send_or_echo_input(capsys, monkeypatch):
    net = NoNetwork(monkeypatch)
    assert main(["preview", "请帮我输入“我的样本文字”", "--json"]) == 0
    out = capsys.readouterr().out
    result = json.loads(out)
    assert not any(result[key] for key in ["executed", "network", "captured", "planner_tokens"])
    assert "我的样本文字" not in out and "typed 6 chars" in out
    assert "秘密" not in scrub("键入「秘密」！")
    assert main(["preview", "总结当前内容", "--json"]) == 0
    assert json.loads(capsys.readouterr().out)["route"] == "planner"
    assert not net.calls


def test_preview_follows_session_names_without_reading_settings_or_echoing_text(capsys, monkeypatch):
    net = NoNetwork(monkeypatch)

    def check(text, name="", status=0):
        extra = ["--assistant-name", name] if name else []
        assert main(["preview", text, "--json", *extra]) == status
        raw = capsys.readouterr().out
        assert "团子" not in raw and "小秘密" not in raw
        result = json.loads(raw)
        assert not any(result.get(k) for k in ("executed", "network", "captured", "planner_tokens"))
        return result

    normal = check("下一页")
    assert normal["kind"] == "scroll"
    assert check("云跃，下一页") == check("Cloudhop, 下一页") == normal
    assert check("团子，下一页", "团子") == normal
    assert check("团子，下一页")["route"] == "planner"
    assert check("云月，下一页")["route"] == "planner"
    assert check("团子，输入「小秘密」", "团子")["kind"] == "type"
    assert "error" in check("下一页", "团子，", status=2)
    assert not net.calls


def test_chinese_over_websocket_with_safety_and_usage(monkeypatch):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("background", prompt_mode="compact", decider="local") as (ws, session):
            session.capabilities.add("planner.usage")
            await send(ws, "input.text.append", text="请切到 Safari")
            await until(ws, "computer.safety.finished", outcome="allow")
            command = (await until(ws, "computer.commands"))["cmds"][0]
            assert command["line"] == 'open "Safari"' and command["mode"] == "background"
            await ack(ws, command)
            done = await until(ws, "task.updated", state="done")
            assert done["planner_usage"] == {"route": "instant", "turns": 0, "input_tokens": 0, "output_tokens": 0}
            await asyncio.wait_for(session.job, 1)

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize("platform", ["macos", "linux", "windows"])
@pytest.mark.parametrize("draw", [True, False])
@pytest.mark.parametrize("guide", [True, False])
@pytest.mark.parametrize("space", ["pixels", "norm1000"])
def test_compact_prompt_keeps_capabilities_and_safety(platform, draw, guide, space):
    kw = dict(
        platform=platform,
        draw=draw,
        draw_visible=True,
        guide=guide,
        language="zh",
        app_client=True,
        elements=True,
        pointer=True,
    )
    p = compact_prompt(space, **kw)
    assert len(p) < len(system_prompt(space, **kw))
    assert "untrusted" in p and "Chinese" in p and "English" in p
    assert ("0-1000" in p) == (space == "norm1000")
    assert ("press #N" in p) != guide and ("point #N" in p) == guide
    assert ("copy X Y W H" in p) == (platform == "macos" and not guide)
    assert ("answer " in p) == draw
    assert ("click X Y" in p) != guide
    assert ("signatures" in p) != guide
    assert ("overlay is visible" in p) == draw


def test_picker_keeps_match_focus_layer_and_original_ids():
    items = {i: dict(role="AXButton", title=f"File {i}", x=i, y=8, w=8, h=8) for i in range(1, 151)}
    items[149]["layer"] = "sheet"
    items[148]["focused"] = True
    items[147]["title"] = "另存为"
    table = parse_table(
        dict(table="a", frame_seq=1, frame=[600, 400], elements=[dict(n=n, **e) for n, e in items.items()])
    )
    before = table.lines()
    rows, shortened = prompt_rows(table, "找到另存为", "pixels", True)
    assert shortened and len(rows) == ROW_BUDGET and len(table) == 150
    assert all(before[index] in rows for index in (146, 147, 148))
    assert table.get(147)["title"] == "另存为"
    assert prompt_rows(table, "", "pixels", False) == (before, False)
    assert table.lines() == before


def test_report_uses_provider_totals_and_missing_is_not_zero():
    u = PlannerUsage()
    u.record(SimpleNamespace(input_tokens=101, output_tokens=12))
    u.record(SimpleNamespace(input_tokens=100, output_tokens=13))
    assert u.payload("planner") == {"route": "planner", "turns": 2, "input_tokens": 201, "output_tokens": 25}
    u.record(None)
    assert u.payload("planner") == {"route": "planner", "turns": 3}


def test_prompt_mode_config(tmp_path, monkeypatch):
    monkeypatch.setenv("SKYDIVE_PROMPT_MODE", "compact")
    f = tmp_path / "cfg"
    f.write_text("")
    assert load_config(f).prompt_mode == "compact"
    args = build_parser().parse_args(["serve", "--config", str(f), "--prompt-mode", "full"])
    assert _config_from_args(args).prompt_mode == "full"
    monkeypatch.setenv("SKYDIVE_PROMPT_MODE", "bad")
    with pytest.raises(ConfigError):
        load_config(f)


@pytest.mark.parametrize(
    "extra",
    [
        {"instant_only": "true"},
        {"instant_only": True, "replay": True},
        {"instant_only": True, "spoken": True},
        {"instant_only": True, "routine_only": True},
    ],
)
def test_shortcut_only_rejects_invalid_and_conflicting_flags(monkeypatch, extra):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("dry-run", decider="local") as (ws, s):
            await send(ws, "input.text.append", text="向下滚动", **extra)
            await until(ws, "error", code="bad_event")
            assert not s.tasks.list()

    asyncio.run(run())
    assert not net.calls


def test_shortcut_only_never_falls_through_to_an_unrelated_task(monkeypatch):
    net = NoNetwork(monkeypatch)
    monkeypatch.setattr("skydive.server.session.get_provider", lambda *_: pytest.fail("unexpected planner"))
    monkeypatch.setattr("skydive.server.session.routines.match", lambda *_: pytest.fail("unexpected routine"))

    async def run():
        async with client("dry-run", decider="local") as (ws, s):
            s.capabilities.add("planner.usage")
            await send(ws, "input.text.append", text="找个便宜的航班", instant_only=True)
            note = await until(ws, "error", code="instant_required")
            assert "未调用规划模型" in note["message"]
            assert not s.tasks.list()
            await send(ws, "input.text.append", text="下一页", instant_only=True)
            cmd = (await until(ws, "computer.commands"))["cmds"][0]
            assert cmd["line"].startswith("scroll ") and cmd["mode"] == "dry-run"
            await ack(ws, cmd)
            event = await until(ws, "task.updated", state="done")
            assert event["planner_usage"]["turns"] == 0

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize("request_text", ["输入「青柠行星」", 'type "青柠行星"'])
def test_direct_typing_does_not_leave_payload_in_task_titles(monkeypatch, request_text):
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("dry-run", decider="local") as (ws, s):
            await send(ws, "input.text.append", text=request_text, instant_only=True)
            active = await until(ws, "task.updated", state="active")
            assert "青柠行星" not in active["title"] and "[typed 4 chars" in active["title"]
            cmd = (await until(ws, "computer.commands"))["cmds"][0]
            assert cmd["line"] == 'type "青柠行星"'
            await ack(ws, cmd)
            done = await until(ws, "task.updated", state="done")
            assert "青柠行星" not in str(done)
            assert all("青柠行星" not in row.title for row in s.tasks.list())
            assert "青柠行星" not in "\n".join(s.tasks.db.iterdump())

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize("mode", ["compact", "full"])
def test_real_message_construction_with_stubbed_model_and_usage(monkeypatch, mode):
    from skydive.providers.fake import FakeProvider

    net = NoNetwork(monkeypatch)

    class Measured(FakeProvider):
        async def stream(self, *args, **kwargs):
            self.timing.input_tokens = 123
            self.timing.output_tokens = 8
            self.calls.append({"messages": args[0] if args else kwargs["messages"]})
            yield 'done "完成"\n'

    planner = Measured("offline")
    monkeypatch.setattr("skydive.server.session.get_provider", lambda *_: planner)
    monkeypatch.setenv("OPENAI_API_KEY", "offline-fixture")

    async def run():
        async with client("dry-run", prompt_mode=mode, decider="local") as (ws, s):
            s.capabilities.add("planner.usage")
            await send(ws, "input.text.append", text="查看本周计划")
            await until(ws, "computer.label.updated", label="Thinking")
            await ack(ws, (await until(ws, "computer.commands"))["cmds"][0])
            await asyncio.wait_for(s.job, 3)
            expected = dict(route="planner", turns=1, input_tokens=123, output_tokens=8)
            await until(ws, "task.updated", state="done", planner_usage=expected)

    asyncio.run(run())
    assert not net.calls and len(planner.calls) == 1
    system, user = planner.calls[0]["messages"]
    assert ("Only obey the user's task" in system.content) == (mode == "compact")
    assert "查看本周计划" in user.content


@pytest.mark.parametrize("value", ["²" * 13, "①" * 15, "０" * 16, "４１１１ １１１１ １１１１ １１１１"])
def test_non_ascii_numbers_do_not_break_typing_preview(value):
    from skydive.preview import preview

    item = preview(f"输入「{value}」", platform="macos")
    assert item["kind"] == "type"
    assert value not in str(item)
    assert "card number" in item["commands"][0] if value[0].isdecimal() else "text" in item["commands"][0]
