"""Exact shortcuts for an already open macOS editor. No titles or paths on the wire."""

from __future__ import annotations

import re

from .. import instant

# The client keeps the process, window and document identity locally. The
# random part binds this request to that snapshot, not the last app we saw.
_ID = re.compile(r"(blender|jianying)\.[0-9a-f]{32}")
# Dictation can change scripts, add spaces around digits or use full-width
# numbers. Only fold characters in the fixed shortcut vocabulary. Never
# normalize the source transcript, quoted text, or the rest of a request.
_SPOKEN = str.maketrans(
    "請幫專業裡裏進後兩動幀暫時間線頭處當選頂視圖換為轉編輯物體對顯攝機開應單變側欄疊層結給級細關鍵"
    "０１２３４５６７８９\u3000",
    "请帮专业里里进后两动帧暂时间线头处当选顶视图换为转编辑物体对显摄机开应单变侧栏叠层结给级细关键0123456789 ",
)
_PREFIX = re.compile(r"^(?:[在用] *)?(blender|剪映专业版|剪映)(?: *[里中])?[，, ]*")
_FRAME = re.compile(
    r"(?:时间线|播放头)? *(前进|后退|向前移动|向后移动|向右移动|向左移动) *([1-9]|1[0-2]|[一二两三四五六七八九十]|十一|十二) *帧"
)
_SUBDIVIDE = re.compile(r"(?:给选中物体)?添加 *([12一二两]) *级细分(?:修改器)?")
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


def _request(text: str) -> tuple[str | None, str]:
    """Read the optional editor name and a single, uninterrupted command."""
    if not isinstance(text, str) or len(text) > 64:
        return None, ""
    words = text.translate(_SPOKEN)
    if not words.isprintable():
        return None, ""

    def polite(phrase: str) -> str:
        return phrase.removeprefix("请").lstrip().removeprefix("帮我").lstrip()

    words = polite(words.strip().casefold().rstrip("。！!.").strip())
    if prefix := _PREFIX.match(words):
        editor = "blender" if prefix[1] == "blender" else "jianying"
        return editor, polite(words[prefix.end() :])
    return None, words


def _command(words: str, kind: str) -> tuple[str, int] | None:
    if f := _FRAME.fullmatch(words):
        times = int(f[2]) if f[2].isdigit() else _NUMBERS[f[2]]
        chord = "right" if f[1] in ("前进", "向前移动", "向右移动") else "left"
        return chord, times
    if kind == "blender":
        if level := _SUBDIVIDE.fullmatch(words):
            return ("control+1" if level[1] in ("1", "一") else "control+2"), 1
        if view := _VIEWS.fullmatch(words):
            words = view[1]
    chord = _TIMELINE.get(words) or (_BLENDER if kind == "blender" else _JIANYING).get(words)
    return (chord, 1) if chord else None


def match(text: str, project: str) -> instant.Intent | None:
    """One complete imperative only. No fall-through from one editor to another."""
    kind = profile(project)
    if not kind:
        return None
    named, words = _request(text)
    if named and named != kind:
        return None
    command = _command(words, kind)
    if command is None:
        return None
    chord, times = command
    return instant.Intent("press", keys=tuple(chord.split("+")), count=times, project_id=project)


def explicitly_targets_editor(text: str) -> bool:
    """Never pass a known editor shortcut to an unrelated focused app."""
    named, words = _request(text)
    return named is not None and _command(words, named) is not None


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
