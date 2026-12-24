"""Exact shortcuts for an already open macOS editor. No titles or paths on the wire."""

from __future__ import annotations

import re

from .. import instant

# The client keeps the process, window and document identity locally. The
# random part binds this request to that snapshot, not the last app we saw.
_ID = re.compile(r"(blender|jianying)\.[0-9a-f]{32}")
_PREFIX = re.compile(r"^(?:在|用)?(blender|剪映专业版|剪映)(?:里|中)?[，, ]*")
_FRAME = re.compile(
    r"(?:时间线|播放头)?(前进|后退|向前移动|向后移动|向右移动|向左移动)([1-9]|1[0-2]|[一二两三四五六七八九十]|十一|十二)帧"
)
_NUMBERS = {n: i for i, n in enumerate("零一二三四五六七八九十")}
_NUMBERS.update({"十一": 11, "十二": 12, "两": 2})
_TIMELINE = {
    "下一帧": "right",
    "上一帧": "left",
    "向右一帧": "right",
    "向左一帧": "left",
    "切换播放暂停": "space",
    "播放或暂停": "space",
    "next frame": "right",
    "previous frame": "left",
    "toggle playback": "space",
}
_JIANYING = {
    "分割片段": "cmd+b",
    "分割选中片段": "cmd+b",
    "切开选中片段": "cmd+b",
    "在播放头处分割": "cmd+b",
    "在播放头处分割片段": "cmd+b",
    "在当前位置分割": "cmd+b",
    "切一刀": "cmd+b",
    "split clip": "cmd+b",
    "split at playhead": "cmd+b",
}
_BLENDER = {
    "前视图": "numpad1",
    "正视图": "numpad1",
    "右视图": "numpad3",
    "顶视图": "numpad7",
    "俯视图": "numpad7",
    "后视图": "control+numpad1",
    "左视图": "control+numpad3",
    "底视图": "control+numpad7",
    "相机视图": "numpad0",
    "摄像机视图": "numpad0",
    "切换透视和正交": "numpad5",
    "切换透视正交": "numpad5",
    "聚焦选中物体": "numpaddecimal",
    "聚焦选中对象": "numpaddecimal",
    "聚焦所选": "numpaddecimal",
    "框选显示全部": "home",
    "显示所有物体": "home",
    "切换编辑模式": "tab",
    "切换物体和编辑模式": "tab",
    "打开添加菜单": "shift+a",
    "打开应用变换菜单": "control+a",
    "打开操作搜索": "f3",
    "切换侧栏": "n",
    "切换工具栏": "t",
    "切换x光显示": "option+z",
    "切换线框显示": "shift+z",
    "切换叠加层": "shift+option+z",
    "添加一级细分": "control+1",
    "添加二级细分": "control+2",
    "给选中物体添加二级细分": "control+2",
    "给选中物体添加一级细分": "control+1",
    "跳到起始帧": "shift+left",
    "跳到结束帧": "shift+right",
    "上一关键帧": "up",
    "下一关键帧": "down",
    "front view": "numpad1",
    "top view": "numpad7",
    "right view": "numpad3",
    "frame selected": "numpaddecimal",
    "toggle edit mode": "tab",
}
_VIEWS = re.compile(r"(?:切到|切换到|切换为|转到)(.{1,5}视图)")


def profile(value: object) -> str | None:
    if isinstance(value, str) and (m := _ID.fullmatch(value)):
        return m[1]
    return None


def match(text: str, project: str) -> instant.Intent | None:
    """One complete imperative only. No fall-through from one editor to another."""
    kind = profile(project)
    if not kind or len(text) > 64 or "\n" in text or "\r" in text:
        return None
    words = text.strip().casefold().rstrip("。！!.").strip()
    words = words.removeprefix("请").removeprefix("帮我").strip()
    if prefix := _PREFIX.match(words):
        if (prefix[1] == "blender") != (kind == "blender"):
            return None
        words = words[prefix.end() :]
    words = words.replace("幀", "帧").replace("視圖", "视图").replace("選中", "选中")
    times = 1
    if f := _FRAME.fullmatch(words.replace(" ", "")):
        times = int(f[2]) if f[2].isdigit() else _NUMBERS[f[2]]
        chord = "right" if f[1] in ("前进", "向前移动", "向右移动") else "left"
    else:
        if kind == "blender" and (view := _VIEWS.fullmatch(words)):
            words = view[1]
        chord = _TIMELINE.get(words) or (_BLENDER if kind == "blender" else _JIANYING).get(words)
    if not chord:
        return None
    return instant.Intent("press", keys=tuple(chord.split("+")), count=times, project_id=project)


def explicitly_targets_editor(text: str) -> bool:
    """Never pass a known editor shortcut to an unrelated focused app."""
    if not isinstance(text, str) or len(text) > 64:
        return False
    words = text.strip().casefold().removeprefix("请").removeprefix("帮我").strip()
    prefix = _PREFIX.match(words)
    if not prefix:
        return False
    name = "blender" if prefix[1] == "blender" else "jianying"
    return match(text, name + "." + "0" * 32) is not None


def guidance(project: str) -> str:
    """Only attached to an actual planning request for this particular editor."""
    if profile(project) == "blender":
        return (
            "Blender: stay in the open project. Check Object/Edit mode and the editor under the pointer before keys. "
            "Move into an unobstructed 3D viewport first. Use numpad1/3/7 for front/right/top, numpaddecimal for selected. "
            "Batch deterministic transform keys, check the result on the next frame. No console, scripts or file replacement."
        )
    if profile(project) == "jianying":
        return (
            "Jianying on Mac: use the current draft. Verify timeline focus, clip selection, track and playhead first. "
            "Prefer frame-step arrows and the visible split shortcut over small drag targets. "
            "Check the cut on the next frame before another change. Never discard the original or publish without instruction."
        )
    return ""
