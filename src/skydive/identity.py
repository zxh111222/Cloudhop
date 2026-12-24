"""Session-local assistant names. A name is never an instruction or a wake word."""

import re
import unicodedata

_SEP = re.compile(r"^[ ,，、:：!！。\t]+")
# A name such as “type” must not turn “type next page” into “next page”.
_COMMAND = frozenset(
    "type write enter press open launch click tap scroll move go close select copy paste stop cancel 输入 輸入 键入 鍵入 打开 打開 关闭 關閉 点击 點擊 按下 按 停止 取消 复制 复制到 粘贴 滚动 滾動".split()
)
_HEY = re.compile(r"^(?:hey[ ,]+|hi[ ,]+|嗨[，, ]*|你好[，, ]*)", re.I)


def assistant_name(value):
    if not isinstance(value, str) or len(value) > 48:
        raise ValueError("invalid assistant name")
    value = unicodedata.normalize("NFC", value).strip(" ")
    if not value:
        return ""
    if (
        len(value) > 24
        or not any(c.isalpha() for c in value)
        or not all(c.isalnum() or c in " -_" or unicodedata.category(c) in ("Mn", "Mc") for c in value)
    ):
        raise ValueError("invalid assistant name")
    return value


def request_body(text: str, name: str) -> str:
    """Strip one vocative, only with a boundary. Never edit a quoted value."""
    if not isinstance(text, str):
        return text
    source = text.lstrip()
    names = (name, "Cloudhop", "云跃") if name else ("Cloudhop", "云跃")
    for candidate in (source, _HEY.sub("", source, count=1)):
        for alias in names:
            if candidate[: len(alias)].casefold() != alias.casefold():
                continue
            rest = candidate[len(alias) :]
            if candidate == source and alias.casefold().split(" ", 1)[0] in _COMMAND:
                continue
            if (separator := _SEP.match(rest)) and rest[separator.end() :].strip():
                return rest[separator.end() :]
    return text


def named_prompt(prompt: str, name: str) -> str:
    # Render after the static template cache. Neither names nor private text
    # enter the shared cache. Only the first occurrence is the identity.
    if not name:
        return prompt
    title = assistant_name(name)
    return prompt.replace("Skydive", f'Cloudhop (your name is "{title}")', 1)
