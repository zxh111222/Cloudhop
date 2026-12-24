"""A paired Mac, simulated frames and a recording client. Never posts keys."""

import asyncio
import pytest
from brain_host import as_brain_host
from test_instant import NoNetwork, ack
from test_server import client, send, until

from skydive import instant
from skydive.server import project
from skydive.commands import parse_line

BL = "blender." + "a" * 32
JY = "jianying." + "b" * 32


@pytest.mark.parametrize(
    "target,words,commands",
    [
        (BL, "Blender 切换到顶视图", ["press numpad7"]),
        (BL, "前视图", ["press numpad1"]),
        (BL, "左视图", ["press control+numpad3"]),
        (BL, "聚焦选中物体", ["press numpaddecimal"]),
        (BL, "给选中物体添加二级细分", ["press control+2"]),
        (BL, "切换编辑模式", ["press tab"]),
        (JY, "在剪映专业版里分割选中片段。", ["press cmd+b"]),
        (JY, "剪映，切一刀", ["press cmd+b"]),
        (JY, "时间线后退两帧", ["press left"] * 2),
        (JY, "请帮我前进 12 帧", ["press right"] * 12),
        (JY, "下一幀", ["press right"]),
        (BL, "后退十一帧", ["press left"] * 11),
        (BL, "請幫我在 Blender 裡切換到頂視圖。", ["press numpad7"]),
        (BL, "Blender，聚焦選中物體。", ["press numpaddecimal"]),
        (BL, "切換編輯模式。", ["press tab"]),
        (BL, "給選中物體添加二級細分。", ["press control+2"]),
        (BL, "添加 1 级细分", ["press control+1"]),
        (BL, "添加 ２ 級細分修改器", ["press control+2"]),
        (BL, "上一關鍵幀", ["press up"]),
        (BL, "後退兩幀", ["press left"] * 2),
        (JY, "剪映專業版，請幫我分割選中片段。", ["press cmd+b"]),
        (JY, "在剪映裡下一幀。", ["press right"]),
        (JY, "前進　３ 幀。", ["press right"] * 3),
        (JY, "時間線　向右移動 １２ 幀", ["press right"] * 12),
        (JY, "播放或暫停", ["press space"]),
    ],
)
def test_exact_editor_action(target, words, commands):
    hit = project.match(words, target)
    assert hit and hit.project_id == target and instant.plan(hit, 1280, 640) == commands
    assert all(parse_line(line, width=1280, height=640).verb == "press" for line in commands)


@pytest.mark.parametrize(
    "target,words",
    [
        (BL, "分割片段"),
        (BL, "在剪映里下一帧"),
        (JY, "切换到顶视图"),
        (JY, "Blender 下一帧"),
        (JY, "不要分割片段"),
        (JY, "如何切一刀？"),
        (JY, "切一刀？"),
        (JY, "下一帧然后分割片段"),
        (BL, "前视图\n删除"),
        (JY, "前进零帧"),
        (BL, "后退13帧"),
        (BL, "切换编辑模式吗"),
        (BL, "請不要切換編輯模式。"),
        (BL, "添加 2 级细分吗？"),
        (BL, "添加 3 级细分"),
        (BL, "添加²级细分"),
        (BL, "添加 2 级细分，再保存。"),
        (BL, "前進1 2幀"),
        (BL, "前进1 2帧"),
        (JY, "前進１３幀"),
        (JY, "請在 Blender 裡後退兩幀。"),
        (JY, "剪映，請勿切一刀。"),
        (JY, "切一刀\u2028"),
        (JY, "剪映專業版，下一幀。然後分割。"),
        (JY, "輸入「前進三幀」"),
        ("other." + "a" * 32, "下一帧"),
        ("blender.a", "下一帧"),
        (JY + "/title", "下一帧"),
        (None, "下一帧"),
    ],
)
def test_never_guess_an_editor_or_part_of_an_instruction(target, words):
    assert project.match(words, target) is None


def test_dialect_and_digit_variants_must_still_be_one_request_for_the_bound_editor():
    numerals = "一 二 三 四 五 六 七 八 九 十 十一 十二".split()
    full_width = str.maketrans("0123456789", "０１２３４５６７８９")
    motions = {
        "前進": "right",
        "向前移動": "right",
        "向右移動": "right",
        "後退": "left",
        "向後移動": "left",
        "向左移動": "left",
    }
    for editor, binding, other in [("Blender", BL, JY), ("剪映專業版", JY, BL)]:
        for n, chinese in enumerate(numerals, 1):
            for number in (chinese, str(n), str(n).translate(full_width)):
                for direction, key in motions.items():
                    for focus in ("", "播放頭", "時間線 "):
                        phrase = f"在 {editor} 裡，請幫我{focus}{direction} {number} 幀。"
                        hit = project.match(phrase, binding)
                        assert hit and hit.keys == (key,) and hit.count == n and hit.project_id == binding
                        assert project.explicitly_targets_editor(phrase)
                        assert project.match(phrase, other) is None
                        for unsafe in ("不要" + phrase, phrase + "？", f"輸入「{phrase}」", phrase + "然後存檔"):
                            assert project.match(unsafe, binding) is None


@pytest.mark.parametrize(
    "target,phrase,key,n",
    [
        (JY, "分割片段", "cmd+b", 1),
        (JY, "前进三帧", "right", 3),
        (JY, "剪映專業版，前進 ３ 幀。", "right", 3),
        (BL, "給選中物體添加 2 級細分。", "control+2", 1),
        (BL, "后退十二帧", "left", 12),
        (BL, "聚焦选中物体", "numpaddecimal", 1),
        (BL, "切到左视图", "control+numpad3", 1),
        (BL, "给选中物体添加二级细分", "control+2", 1),
    ],
)
def test_editor_input_stays_on_the_normal_gate_with_no_planner(monkeypatch, target, phrase, key, n):
    as_brain_host(monkeypatch, "macos")
    network = NoNetwork(monkeypatch)

    async def run():
        async with client(
            "drive", platform="macos", drive_consent=True, capabilities=["project.keys", "instant.only"]
        ) as (ws, s):
            assert s.supports_project
            s.cfg.provider = "openrouter:test/local"
            await send(ws, "input.text.append", text=phrase, instant_only=True, project_id=target)
            for _ in range(n):
                cmd = (await until(ws, "computer.commands"))["cmds"][0]
                assert cmd["line"] == "press " + key and cmd["project_id"] == target and cmd["mode"] == "drive"
                await ack(ws, cmd)
            await until(ws, "task.updated", state="done")
            assert len(s.acted) == n

    asyncio.run(run())
    assert not network.calls


def test_window_change_after_ack_stops_immediately(monkeypatch):
    as_brain_host(monkeypatch, "macos")

    async def run():
        async with client("background", platform="macos", capabilities=["project.keys"]) as (ws, s):
            s.cfg.provider = "openrouter:test/local"
            await send(ws, "input.text.append", text="前进五帧", project_id=JY)
            first = (await until(ws, "computer.commands"))["cmds"][0]
            await ack(ws, first)
            second = (await until(ws, "computer.commands"))["cmds"][0]
            await ack(ws, second, False, "project_changed")
            assert "已发送 1 步" in (await until(ws, "error", code="instant"))["message"]
            await until(ws, "task.updated", state="stopped")
            assert len(s.acted) == 1

    asyncio.run(run())


@pytest.mark.parametrize(
    "spoken,reviewed",
    [
        ("切换编辑模式", "分割片段"),
        ("云跃，請幫我切換編輯模式。", "剪映專業版，分割選中片段。"),
    ],
)
def test_spoken_and_reviewed_commands_keep_the_snapshot(monkeypatch, spoken, reviewed):
    from test_chat_only import PCM
    from test_instant import HEADER

    as_brain_host(monkeypatch, "macos")
    net = NoNetwork(monkeypatch)

    async def run():
        async with client(
            "background", platform="macos", capabilities=["voice.turns", "project.keys", "instant.only"]
        ) as (ws, s):
            s.cfg.provider = "openrouter:test/local"
            s.cfg.stt = "fake:" + spoken
            await ws.send(HEADER.pack(2, 0, 1) + PCM)
            await send(ws, "input.audio.end", project_id=BL)
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["project_id"] == BL and c["line"] == "press tab"
            await ack(ws, c)
            await until(ws, "task.updated", state="done")
        async with client(
            "background", platform="macos", capabilities=["voice.review", "project.keys", "instant.only"]
        ) as (ws, s):
            s.cfg.provider = "openrouter:test/local"
            s.cfg.stt = "fake:" + reviewed
            await ws.send(HEADER.pack(2, 0, 1) + PCM)
            await send(ws, "input.audio.end", project_id=JY)
            review = await until(ws, "live.transcript", review=True)
            assert review["text"] == reviewed and not s.acted
            await send(
                ws, "input.text.append", text=reviewed, spoken=True, reviewed=True, instant_only=True, project_id=JY
            )
            c = (await until(ws, "computer.commands"))["cmds"][0]
            assert c["project_id"] == JY and c["line"] == "press cmd+b"
            await ack(ws, c)
            await until(ws, "task.updated", state="done")

    asyncio.run(run())
    assert not net.calls


@pytest.mark.parametrize("phrase", ["剪映分割片段", "請幫我在剪映專業版裡前進兩幀。"])
def test_unavailable_or_different_editor_never_receives_the_shortcut(monkeypatch, phrase):
    as_brain_host(monkeypatch, "macos")
    net = NoNetwork(monkeypatch)

    async def run():
        async with client("background", platform="macos", capabilities=["project.keys"]) as (ws, s):
            s.cfg.provider = "openrouter:test/local"
            for extra in [{}, {"project_id": BL}]:
                await send(ws, "input.text.append", text=phrase, **extra)
                assert "未定位到指定的项目" in (await until(ws, "error", code="instant"))["message"]
            assert not s.acted and not s.current

    asyncio.run(run())
    assert not net.calls


def test_never_accept_project_ids_from_an_unpaired_client(monkeypatch):
    as_brain_host(monkeypatch, "macos")

    async def run():
        async with client("dry-run", platform="macos", owner_token=None, capabilities=["project.keys"]) as (ws, s):
            assert not s.supports_project
            with pytest.raises(ValueError, match="invalid project target"):
                s.project_input({"project_id": BL})
            assert not s.acted

    asyncio.run(run())


def test_interjections_history_and_invalid_references_are_not_project_commands(monkeypatch):
    as_brain_host(monkeypatch, "macos")

    async def run():
        async with client("background", platform="macos", capabilities=["project.keys"]) as (ws, s):
            for forbidden in (
                {"replay": True},
                {"answer_only": True},
                {"routine_only": True},
                {"project_id": "../wrong"},
            ):
                with pytest.raises(ValueError, match="invalid project target"):
                    s.project_input({"project_id": JY, **forbidden})

    asyncio.run(run())
