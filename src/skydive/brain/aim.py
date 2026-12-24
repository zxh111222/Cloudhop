"""Ground a named left-click locally before assessment, never after approval."""

from __future__ import annotations

import math
import re
import unicodedata
import uuid

from ..commands import Command, Rejected, format_command

# Plain click X Y is unchanged for canvases, icons without text and older clients.
INSTRUCTION = (
    'For a labeled button use click X Y "exact visible label". '
    "Aim at its center. For unclear neighbors inspect first. Never guess."
)
_ROLES = {"AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXTab"}
# Only a single explicit click request can supply a missing label. Don't extract
# arbitrary quoted phrases from complex tasks or turn typed text into a click.
_DIRECT = re.compile(
    r"^(?:(?:请|請)?(?:帮我|幫我)?(?:点击|點擊|单击|單擊|点|點)(?:一下)?\s*|(?:please\s+)?click(?:\s+on)?\s+(?:the\s+)?)"
    r"(?:[「『“\"‘']([^」』”\"’']{1,64})[」』”\"’']|([\w\-]{1,20}?))"
    r"(?:\s*(?:按钮|按鈕|button))?[。.!！]?$",
    re.I,
)
_GENERIC = re.compile(
    r"这里|這裡|那个|那個|这个|這個|它|此处|右键|一下|按钮|按鈕|鼠标|鼠標|here|there|it|that|this|button|mouse|"
    r".*(?:然后|然後|之后|之後|并且|接着|接著|右上|左上|右下|左下|屏幕|荧幕|螢幕|里的|中的|菜单栏|工具栏|图标|圖標|旁边|旁邊|第[一二三四五六七八九0-9]).*",
    re.I,
)


def direct_label(task: str) -> str:
    if len(task) > 120 or not (m := _DIRECT.fullmatch(task.strip())):
        return ""
    name = (m[1] or m[2]).strip()
    return "" if _GENERIC.fullmatch(name) else name


def _key(text: str) -> str:
    return " ".join(unicodedata.normalize("NFKC", text).casefold().split())


def _refuse(cmd: Command, reason: str) -> Rejected:
    return Rejected(
        cmd.raw, f"Nothing clicked ({reason}). Inspect the target or use its verified #N. Never guess.", cmd.index
    )


async def resolve(session, cmd: Command, frame, task: str, held: bool) -> Command | Rejected:
    """Use only the final target for the safety gate, preview and delivery.
    The client retains the real hit node; this reply carries no AX strings.
    """
    a = cmd.args
    if cmd.verb != "click" or a.get("button") != "left" or a.get("count") != 1:
        return cmd
    hint = a.get("aim_label", "")
    if held:
        return _refuse(cmd, "modifier held") if hint else cmd
    wanted = direct_label(task)
    if wanted and hint and _key(hint) != _key(wanted):
        return _refuse(cmd, "different button requested")
    label = wanted or hint
    if not label:
        return cmd
    if not 0 < len(label) <= 64 or not label.isprintable():
        return _refuse(cmd, "invalid label")
    key = "aim_" + uuid.uuid4().hex
    query = dict(label=label, x=a["x"], y=a["y"], frame_seq=frame.seq)
    response = await session.request(key, "ax.query", 0.65, query_id=key, aim=query)
    if not isinstance(response, dict) or response.get("query_id") != key:
        return _refuse(cmd, "target check timed out")
    status = response.get("aim_status")
    if status != "matched":
        return _refuse(cmd, status if status in ("ambiguous", "mismatch", "unavailable", "stale") else "unverified")
    entries = response.get("elements")
    if not isinstance(entries, list) or len(entries) != 1 or not isinstance(entries[0], dict):
        return _refuse(cmd, "no single match")
    hit = entries[0]
    x, y, role = hit.get("x"), hit.get("y"), hit.get("role")
    if (
        type(x) is not int
        or type(y) is not int
        or not (0 <= x < frame.width and 0 <= y < frame.height)
        or not isinstance(role, str)
        or role not in _ROLES
        or math.hypot(x - a["x"], y - a["y"]) > 112
    ):
        return _refuse(cmd, "out of bounds")
    # 54 Quartz points at up to 2x backing scale, plus pixel rounding.
    args = dict(a, x=x, y=y, aim_id=key, aim_target=dict(role=role, title=label, x=x, y=y, w=1, h=1))
    args.pop("aim_label", None)
    verified = Command("click", args, cmd.raw, cmd.index, source=cmd.as_written)
    verified.raw = format_command(verified)
    return verified
