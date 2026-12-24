"""Instant commands: a local multilingual grammar matched before any model call.

    open <app or folder>       -> open "<name>"
    scroll up|down [N]         -> scroll X Y 0 DY   (N notches of 3 lines, default 3)
    scroll down a [full] page | page down | scroll up 2 pages | half a page
                               -> scroll X Y 0 DY   (a page is 85% of the frame height)
    next tab | previous tab    -> press control+tab | press control+shift+tab
    zoom in | zoom out         -> press cmd+= | press cmd+-   (ctrl on Windows and Linux)
    find | open the find bar | go back | go forward | reload | new tab | undo
    (and Spanish: buscar en esta página, atrás, adelante, recargar, nueva pestaña, deshacer)
                               -> press cmd+f | cmd+[ | cmd+] | cmd+r | cmd+t | cmd+z
                                  (ctrl+f, alt+left, alt+right, ctrl+r, ctrl+t, ctrl+z off macOS)
                                  all but undo only in a known browser (is_browser)
    press <key chord>          -> press <chord>
    click | double click | right click   -> at the pointer
    type <text>                -> type "<text>"
    again | a little more      -> within 15 s of a scroll: the same scroll
                                  (a little more: half of it)
    another page | one more page -> the same scroll again within 15 s, else one page down

A match becomes ordinary command lines. The session runs them through the
safety gate and its mode (dry-run, background, drive) exactly like lines a
model wrote. Anything else, including a phrase that only looks like one of
these ("open the settings and turn on dark mode", "type a reply to Anna"),
returns None and goes to the model as before. No model, network or key is
needed for a match.
"""

from __future__ import annotations

import math
import re
import unicodedata
from dataclasses import dataclass

from .act.keys import parse_combo
from .platforms import resolve_platform
from .commands import MAX_TYPE_CHARS, quote
from .commands import MAX_OPEN_CHARS as MAX_LINK_CHARS
from .open_links import instant_link, link_error

REPEAT_WINDOW_S = 15.0
NOTCH_PX = 120  # one scroll notch: 3 lines of 40 px in screenshot space
DEFAULT_NOTCHES = 3
MAX_NOTCHES = 30
MAX_OPEN_CHARS = 60
PAGE_FRACTION = 0.85  # a page: this much of the frame height, so a little context stays
MAX_PAGES = 10

# Words that make a phrase a task for the model rather than an instant command.
_TASKY = re.compile(
    r"\b(and|then|in|into|on|onto|to|with|for|from|at|about|after|before|until|so|that|which|if)\b|[,;:!?]", re.I
)
_ARTICLE = re.compile(r"^(a|an|the|my|some|this|that|new)\b", re.I)
_OPEN_NAME = re.compile(r"^[\w .'&+~/-]+$")
_POLITE = re.compile(r"^(?:please\s+|hey\s+skydive[,\s]+|skydive[,\s]+|can you\s+|could you\s+)+", re.I)
# For trailing words (also app, folder and key below), match only the last
# separator and strip the rest. On a miss, \s+ retries at every space in a run.
_PLEASE_SUFFIX = re.compile(r"\splease[.!]*$", re.I)
_SCROLL = re.compile(
    r"^scroll\s+(up|down)(?:\s+(?:by\s+)?(\d{1,3})(?:\s+(?:times|notches|steps|lines))?|\s+(a\s+(?:little\s+)?bit|a\s+little|a\s+lot|more))?$",
    re.I,
)
_NUM = {"a": 1, "one": 1, "1": 1, "two": 2, "three": 3, "four": 4, "five": 5}
_PAGE_SCROLL = re.compile(
    r"^(?:scroll|go|move)\s+(up|down)\s+(?:by\s+)?"
    r"(?:(half)\s+(?:a\s+|of\s+a\s+)?|(a|one|two|three|four|five|\d{1,2})\s+(?:full\s+|whole\s+|entire\s+)?)"
    r"(?:page|screen)s?$",
    re.I,
)
_PAGE_KEY = re.compile(r"^page\s+(up|down)$", re.I)
_ANOTHER_PAGE = re.compile(r"^(?:another|one\s+more|next)\s+(?:full\s+)?(?:page|screen)$|^another(?:\s+one)?$", re.I)
_TAB = re.compile(r"^(?:(?:go|switch)\s+to\s+)?(?:the\s+)?(next|previous|prev)\s+tab$", re.I)
_ZOOM = re.compile(r"^zoom\s+(in|out)$", re.I)
_CLICK = re.compile(r"^(?:(double|right)[\s-]+)?click(?:\s+(?:here|there|it|that))?$", re.I)
# Common app shortcuts, English and Spanish, by exact phrasing only: anything
# longer ("find Jev on this page", "go back to the inbox") goes to the model.
# Each is one key chord, so nothing is typed and no text field is involved.
_SHORTCUT_PHRASES = {
    "find": (
        r"find|find\s+(?:on|in)\s+(?:this\s+|the\s+)?page|(?:open|show)\s+(?:the\s+)?find(?:\s+bar)?"
        r"|search\s+(?:on\s+)?(?:this|the)\s+page"
        r"|abr[ea]\s+(?:la\s+)?barra\s+de\s+b[uú]squeda|buscar\s+en\s+(?:la|esta)\s+p[aá]gina"
    ),
    "back": r"(?:go\s+)?back|go\s+back\s+a\s+page|(?:ir\s+)?atr[aá]s|vuelve\s+atr[aá]s|volver(?:\s+atr[aá]s)?|regresar",
    "forward": r"go\s+forward|(?:ir\s+)?adelante|avanzar",  # a bare "forward" could mean an email
    "reload": (
        r"(?:reload|refresh)(?:\s+(?:the|this)\s+page)?"
        r"|(?:recarga|recargar|actualiza|actualizar)(?:\s+(?:la|esta)\s+p[aá]gina)?"
    ),
    "new_tab": r"(?:open\s+)?(?:a\s+)?new\s+tab|(?:abr[ea]\s+)?(?:una\s+)?nueva\s+pesta[nñ]a",
    "undo": r"undo(?:\s+(?:that|it|this))?|deshac(?:er|e)(?:\s+eso)?",
}
_SHORTCUT = re.compile("^(?:" + "|".join(f"(?P<{name}>{rx})" for name, rx in _SHORTCUT_PHRASES.items()) + ")$", re.I)
# These keys mean something else outside a browser: cmd+r is Run in Xcode and
# Reply in Mail, cmd+[ outdents in code editors, cmd+t opens the Fonts panel
# in Mail, cmd+f finds in the source, not on a page. They run locally only
# when the app input goes to is a known browser; anywhere else (or when the
# brain does not know the app) the phrase goes to the model. Undo is global.
BROWSER_ONLY = frozenset({"find", "back", "forward", "reload", "new_tab"})
# Browser app names as the clients report them (macOS localizedName, the
# Windows and Linux target's name), lowercased, without ".exe".
_BROWSER_NAMES = frozenset(
    {
        "chrome",
        "msedge",
        "edge",
        "arc",
        "orion",
        "zen",
        "zen browser",
        "duckduckgo",
        "librewolf",
        "tor browser",
        "mullvad browser",
        "waterfox",
        "floorp",
        "vivaldi",
        "sigmaos",
        "dia",
        "comet",
        "thorium",
        "yandex",
        "whale",
        "naver whale",
        "epiphany",
        "gnome web",
        "konqueror",
    }
)
# Families with channels and editions: "Google Chrome Canary", "Firefox
# Developer Edition", "Safari Technology Preview", "Microsoft Edge Beta".
_BROWSER_FAMILY = re.compile(
    r"^(?:google\s+chrome|chromium|microsoft\s+edge|mozilla\s+firefox|firefox|safari|brave(?:\s+browser)?|opera)"
    r"(?:\s.*)?$"
)


def is_browser(app: str | None) -> bool:
    """True when `app` (a reported or target app name) is a known web browser."""
    if not isinstance(app, str):
        return False
    name = re.sub(r"\.exe$", "", app.strip().lower()).strip()
    return name in _BROWSER_NAMES or bool(_BROWSER_FAMILY.match(name))


def _shortcut_keys(name: str, platform: str | None) -> tuple[str, ...]:
    mac = resolve_platform(platform) == "macos"
    if name == "back":
        return ("cmd", "[") if mac else ("alt", "left")
    if name == "forward":
        return ("cmd", "]") if mac else ("alt", "right")
    key = {"find": "f", "reload": "r", "new_tab": "t", "undo": "z"}[name]
    return ("cmd" if mac else "control", key)


_REPEAT = re.compile(
    r"^(?:(again|once\s+more|one\s+more\s+time|keep\s+going|keep\s+scrolling|scroll\s+more|more)"
    r"|((?:a\s+)?(?:little|tiny|bit|wee)(?:\s+bit)?\s+more))$",
    re.I,
)


class InstantError(ValueError):
    """A matched command that cannot run here; the message is for the user."""


@dataclass(frozen=True)
class Intent:
    kind: str  # open | scroll | press | click | type | repeat | buttons
    text: str = ""  # open: the name; type: the text
    keys: tuple[str, ...] = ()
    dx: int = 0
    dy: int = 0
    button: str = "left"
    count: int = 1
    scale: float = 1.0  # repeat: 1 = again, 0.5 = a little more
    project_id: str | None = None  # opaque paired Mac window binding, never a title or path
    labels: tuple[str, ...] = ()  # explicit ordered buttons, verified locally, one frame at a time
    pages: float = 0.0  # scroll: signed pages (down > 0); plan() turns it into pixels of the frame


# No target for this path is ever learned from a screen, a previous task
# or a model. Keep the grammar small enough for a user to audit at a glance.
_BUTTON_START = re.compile(
    r"(?:请|請)?(?:帮我|幫我)?(?:快速)?(?:依次|依序|逐个|按顺序|按順序)(?:点击|點擊|点|點|单击|單擊)\s*"
    r"|(?:please\s+)?click\s+(?:in order|in sequence)\s+",
    re.I,
)
_BUTTON = re.compile(r'「([^「」]{1,48})」|“([^“”]{1,48})”|"([^"]{1,48})"')
_SEP = re.compile(r"\s*(?:、|,|，|→|->)\s*")


def ordered_buttons(text: str) -> Intent | None:
    """Only a complete, quoted list qualifies. Never execute its prefix."""
    if not 1 <= len(text) <= 384 or not text.isprintable():
        return None
    text = text.strip()
    if not (start := _BUTTON_START.match(text)):
        return None
    labels: list[str] = []
    pos = start.end()
    while len(labels) < 6:
        match = _BUTTON.match(text, pos)
        if not match:
            return None
        label = next(value for value in match.groups() if value)
        if not label.strip() or label != label.strip() or any(ch in label for ch in '「」“”"'):
            return None
        if label.casefold() in {prior.casefold() for prior in labels}:
            return None
        labels.append(label)
        if text[match.end() :] in ("", ".", "。", "!", "！"):
            return Intent("buttons", labels=tuple(labels)) if len(labels) >= 2 else None
        sep = _SEP.match(text, match.end())
        if not sep:
            return None
        pos = sep.end()
    return None


# Match whole phrases, not substrings. No prefix of a longer instruction may
# cause an action. Only immutable, context-free intents are shared.
_EXACT = {}


def _register(intent: Intent, *phrases: str) -> None:
    for phrase in phrases:
        _EXACT[phrase] = intent


_register(
    Intent("scroll", dy=360),
    "scroll down",
    "向下滚动",
    "往下滚动",
    "往下滚",
    "向下滚",
    "下滚",
    "向下滑",
    "下滑",
    "向下捲動",
)
_register(
    Intent("scroll", dy=-360),
    "scroll up",
    "向上滚动",
    "往上滚动",
    "往上滚",
    "向上滚",
    "上滚",
    "向上滑",
    "上滑",
    "向上捲動",
)
_register(Intent("scroll", pages=1), "page down", "下一页", "下翻一页", "往下翻", "向下翻", "翻到下一页", "下一頁")
_register(Intent("scroll", pages=-1), "page up", "上一页", "上翻一页", "往上翻", "向上翻", "翻到上一页", "上一頁")
_register(
    Intent("press", keys=("control", "tab")),
    "next tab",
    "下一个标签页",
    "切到下一个标签页",
    "切换到下一个标签页",
    "下个标签页",
    "下一个标签",
    "下一個分頁",
)
_register(
    Intent("press", keys=("control", "shift", "tab")),
    "previous tab",
    "上一个标签页",
    "切到上一个标签页",
    "切换到上一个标签页",
    "上个标签页",
    "上一个标签",
    "上一個分頁",
)
_register(Intent("click"), "click", "点击", "单击", "点这里", "点击这里", "點擊")
_register(Intent("click", count=2), "double click", "双击", "双击这里", "雙擊")
_register(Intent("click", button="right"), "right click", "右键", "右击", "点击右键", "右鍵")
_register(Intent("press", keys=("escape",)), "按下退出键", "按退出键", "按下esc", "按esc")
_register(Intent("press", keys=("space",)), "按空格键", "按下空格", "按空格", "按下空格键")
_register(Intent("press", keys=("return",)), "按回车", "按下回车", "按回车键", "按下回车键")
_ZH_SHORTCUTS = {
    "刷新": "reload",
    "刷新页面": "reload",
    "重新加载页面": "reload",
    "重新整理頁面": "reload",
    "新建标签页": "new_tab",
    "打开新标签页": "new_tab",
    "新建标签": "new_tab",
    "新增分頁": "new_tab",
    "返回上一页": "back",
    "后退": "back",
    "前进": "forward",
    "返回上一頁": "back",
    "页内查找": "find",
    "查找页面": "find",
    "在页面中查找": "find",
    "打开查找栏": "find",
    "撤销": "undo",
    "撤回上一步": "undo",
    "撤銷": "undo",
}
_ZH_ZOOM = {"放大": "=", "放大页面": "=", "缩小": "-", "缩小页面": "-", "縮小": "-"}
_ZH_APPS = {
    x.lower(): x
    for x in (
        "Safari",
        "Finder",
        "Notes",
        "Downloads",
        "Calendar",
        "Mail",
        "Photos",
        "Calculator",
        "System Settings",
        "Music",
        "Messages",
        "TextEdit",
        "Preview",
        "Google Chrome",
        "Firefox",
        "Arc",
        "WeChat",
        "Pages",
        "Numbers",
        "Keynote",
        "Claude",
        "ChatGPT",
        "Codex",
        "Visual Studio Code",
        "Slack",
        "Figma",
        "Xcode",
    )
}
_ZH_APPS.update(
    {
        "访达": "Finder",
        "备忘录": "Notes",
        "行事历": "Calendar",
        "日历": "Calendar",
        "邮件": "Mail",
        "照片": "Photos",
        "计算器": "Calculator",
        "系统设置": "System Settings",
        "下载文件夹": "Downloads",
        "微信": "WeChat",
        "音乐": "Music",
        "信息": "Messages",
        "文本编辑": "TextEdit",
        "预览": "Preview",
        "谷歌浏览器": "Google Chrome",
        "chrome": "Google Chrome",
        "火狐浏览器": "Firefox",
        "浏览器": "Safari",
    }
)
_ZH_NUMBER = {
    "一": 1,
    "两": 2,
    "二": 2,
    "三": 3,
    "四": 4,
    "五": 5,
    "六": 6,
    "七": 7,
    "八": 8,
    "九": 9,
    "十": 10,
    "半": 0.5,
}
_ZH_SCROLL = re.compile(
    r"(?:向|往)?(上|下)(?:滚动|滚|滑动|滑|翻)(?:了)?([一两二三四五六七八九十半]|[1-9][0-9]?)(页|屏|格|次|下)"
)
_ZH_POLITE = re.compile(r"^(?:请帮我|请你|帮我|请|請幫我|請你|幫我|請)\s*")
# Whisper's Chinese output can switch scripts between phrases. Only map
# characters from the exact command vocabulary, after extracting literals.
_ZH_TRAD = str.maketrans(
    "頁滾捲動兩個標籤換開啟備錄訪達曆郵計機設載軟訊電腦音樂編輯預覽瀏器縮鍵復繼續點擊單雙來進裡這欄",
    "页滚滚动两个标签换开启备录访达历邮计机设载软讯电脑音乐编辑预览浏器缩键复继续点击单双来进里这栏",
)
_ZH_TEXT = re.compile(r'(?:输入|键入|輸入)\s*(?:“([^“”]+)”|"([^"]+)"|「([^「」]+)」)')
_ZH_CHORD = re.compile(
    r"(?:按下|按|按键)\s*((?:(?:cmd|command|ctrl|control|alt|option|shift|fn)\s*\+\s*){0,4}(?:[a-z0-9]|f\d{1,2}|tab|space|enter|return|escape|left|right|up|down|esc))"
)


def _chinese(text, last_scroll, now, platform, app):
    request = _ZH_POLITE.sub("", text).rstrip("。！! ").strip()
    # Typed text is literal, including its punctuation and inner whitespace.
    if m := _ZH_TEXT.fullmatch(request):
        literal = next(group for group in m.groups() if group is not None)
        if literal.isprintable() and literal.strip() and len(literal) <= MAX_TYPE_CHARS:
            return Intent("type", text=literal)
        return None
    if len(request) > 120:
        return None
    original = request.lower()
    s = original.translate(_ZH_TRAD)
    if fast := _EXACT.get(s) or _EXACT.get(original):
        return fast
    if name := _ZH_SHORTCUTS.get(s) or _ZH_SHORTCUTS.get(original):
        if name in BROWSER_ONLY and not is_browser(app):
            return None
        return Intent("press", keys=_shortcut_keys(name, platform))
    if key := _ZH_ZOOM.get(s):
        return Intent("press", keys=("cmd" if resolve_platform(platform) == "macos" else "control", key))
    if s.startswith(("打开", "开启", "启动", "切到", "切换到")):
        if target := _ZH_APPS.get(s[3 if s.startswith("切换到") else 2 :].strip()):
            return Intent("open", text=target)
        return None
    if m := _ZH_SCROLL.fullmatch(s):
        direction, count, unit = m.groups()
        n = _ZH_NUMBER.get(count) or int(count)
        sign = 1 if direction == "下" else -1
        if unit in ("页", "屏"):
            return Intent("scroll", pages=sign * n) if n <= MAX_PAGES else None
        if 1 <= n <= MAX_NOTCHES:
            return Intent("scroll", dy=sign * int(n) * NOTCH_PX)
        return None
    if (
        s in {"再来一次", "再来一遍", "再滚一次", "继续滚动", "再来一点", "再滚一点"}
        and last_scroll
        and now is not None
    ):
        at, dx, dy = last_scroll
        if 0 <= now - at <= REPEAT_WINDOW_S and (dx or dy):
            return Intent("repeat", dx=dx, dy=dy, scale=0.5 if s.endswith("一点") else 1)
    if m := _ZH_CHORD.fullmatch(s):
        if keys := parse_combo(m[1].replace(" ", "")):
            return Intent("press", keys=tuple(keys))
    return None


def _quoted(s: str) -> str | None:
    s = s.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in "\"'“":
        return s[1:-1]
    if len(s) >= 2 and s[0] == "“" and s[-1] == "”":
        return s[1:-1]
    return None


def match(
    text: str,
    *,
    last_scroll: tuple[float, int, int] | None = None,
    now: float | None = None,
    platform: str | None = None,
    app: str | None = None,
) -> Intent | None:
    """The instant command `text` asks for, or None (send it to the model).

    `last_scroll` is (time, dx, dy) of the last scroll that ran in this
    session; "again" and "a little more" match only within 15 s of it.
    `platform` (session.create; None: the brain's own OS): zoom uses ctrl off macOS.
    `app` is the app input goes to (the target app, else the frontmost app
    the client reports; None: unknown). Find, back, forward, reload and new
    tab match only when it is a known browser (BROWSER_ONLY).
    """
    if not isinstance(text, str) or "\n" in text.strip() or len(text) > MAX_TYPE_CHARS + 16:
        return None
    stripped = text.strip()
    if fast := _EXACT.get(stripped):
        return fast
    if stripped and "\u3400" <= stripped[0] <= "\u9fff":
        return _chinese(stripped, last_scroll, now, platform, app)
    # Do this before stripping sentence punctuation: a final dot or ! may
    # belong to the address. Keep multi-part requests on the planner path.
    request = _POLITE.sub("", text.strip())
    if please := _PLEASE_SUFFIX.search(request):
        request = request[: please.start()].rstrip().removesuffix(",")
    if match_open := re.fullmatch(r"open\s+(.+)", request, re.I):
        rest = match_open[1]
        quoted = _quoted(rest)
        if quoted is not None or not any(c.isspace() for c in rest):
            link = instant_link(quoted or rest)
            # A dictated sentence ends in a full stop: "Open Amazon.com."
            # Retry an unquoted bare name without one trailing period, and
            # keep the result only when it is an https link to a host with a
            # real TLD. Quoted addresses and anything with a path, query or
            # fragment keep the period, which may belong to the address.
            # App names win: "Notes." and "Safari.app." are no host, so they
            # stay app names below. The retry runs before accepting a
            # scheme-like reading ("example.org:8443." reads as a scheme).
            if (
                quoted is None
                and rest.endswith(".")
                and not any(c in rest for c in "/#?")
                and (link is None or not link.startswith("https://"))
            ):
                retry = instant_link(rest[:-1])
                if retry is not None and retry.startswith("https://"):
                    link = retry
            if link:
                return Intent("open", text=link)
    s = request.replace("’", "'").rstrip(" .!").strip()
    if not s:
        return None
    low = s.lower()
    # Split the verb on any whitespace run, not just a literal space: pasted
    # or dictated text may carry a tab or nonbreaking space after the verb
    # ("press\tcmd+t"), which must not send the command to the model (#422).
    verb_match = re.match(r"^(\S+)(?:\s+(.*))?$", s, re.S)
    if verb_match is None:
        return None
    verb = verb_match.group(1).lower()
    rest = (verb_match.group(2) or "").strip()

    # Quoted words are text to act on, never a shortcut ("search 'undo'").
    if not any(q in s for q in "\"'“”‘«»"):
        # Dictation and some keyboards send decomposed accents ("atra" plus a
        # combining acute), which the phrases below never match. Normalise
        # only this copy: the text that gets typed must stay as it was sent.
        m = _SHORTCUT.match(unicodedata.normalize("NFC", low).lstrip("¡¿").strip())
        if m and m.lastgroup:
            if m.lastgroup in BROWSER_ONLY and not is_browser(app):
                # Not here, and not as anything else either: "open the find
                # bar" must not become `open "find bar"`.
                return None
            return Intent("press", keys=_shortcut_keys(m.lastgroup, platform))

    if verb == "type" and rest:
        q = _quoted(rest)
        if q is not None:
            body = q
        else:
            # Unquoted: literal text only when it does not read like a task
            # ("type a reply to Anna" goes to the model; quote it to type it).
            body = rest
            if _ARTICLE.match(body) or _TASKY.search(body):
                return None
        if not body or len(body) > MAX_TYPE_CHARS or "\n" in body or not body.isprintable():
            return None
        return Intent("type", text=body)

    if verb == "open" and rest:
        name = re.sub(r"^(the|my)\s+", "", rest, flags=re.I).strip()
        name = re.sub(r"\s(app|application)$", "", name, flags=re.I).strip()
        name = re.sub(r"\sfolder$", "", name, flags=re.I).strip()
        if (
            not name
            or len(name) > MAX_OPEN_CHARS
            or len(name.split()) > 4
            or not _OPEN_NAME.match(name)
            or _ARTICLE.match(name)
            or _TASKY.search(name)
            or name.lower() in {"tab", "window", "it", "this", "that", "up", "a new tab", "new tab"}
        ):
            return None
        return Intent("open", text=name)

    m = _SCROLL.match(low)
    if m:
        sign = 1 if m.group(1) == "down" else -1
        notches = DEFAULT_NOTCHES
        if m.group(2):
            notches = int(m.group(2))
            if not 1 <= notches <= MAX_NOTCHES:
                return None
        elif m.group(3):
            word = m.group(3)
            notches = 8 if "lot" in word else DEFAULT_NOTCHES if word == "more" else 1
        return Intent("scroll", dy=sign * notches * NOTCH_PX)

    m = _PAGE_SCROLL.match(low)
    if m:
        sign = 1 if m.group(1) == "down" else -1
        if m.group(2):
            return Intent("scroll", pages=sign * 0.5)
        n = _NUM.get(m.group(3)) or int(m.group(3))
        if not 1 <= n <= MAX_PAGES:
            return None
        return Intent("scroll", pages=float(sign * n))

    m = _PAGE_KEY.match(low)
    if m:
        return Intent("scroll", pages=1.0 if m.group(1) == "down" else -1.0)

    if _ANOTHER_PAGE.match(low):
        if last_scroll is not None and now is not None:
            t, dx, dy = last_scroll
            if 0 <= now - t <= REPEAT_WINDOW_S and (dx or dy):
                return Intent("repeat", dx=dx, dy=dy)
        if low.startswith("another") and "page" not in low and "screen" not in low:
            return None  # a bare "another" means nothing without a scroll just before
        return Intent("scroll", pages=1.0)

    m = _TAB.match(low)
    if m:
        keys = ("control", "tab") if m.group(1) == "next" else ("control", "shift", "tab")
        return Intent("press", keys=keys)

    m = _ZOOM.match(low)
    if m:
        shortcut = "cmd" if resolve_platform(platform) == "macos" else "control"  # ctrl on Windows and Linux
        return Intent("press", keys=(shortcut, "=") if m.group(1) == "in" else (shortcut, "-"))

    if verb == "press" and rest:
        chord = re.sub(r"^(the\s+)", "", rest, flags=re.I)
        chord = re.sub(r"\s(key|keys)$", "", chord, flags=re.I).strip()
        words = chord.replace("+", " ").split()
        if not words or len(words) > 5:
            return None
        keys = parse_combo("+".join(words))
        if keys is None:
            return None
        return Intent("press", keys=tuple(keys))

    m = _CLICK.match(low)
    if m:
        modifier = m.group(1)
        if modifier == "double":
            return Intent("click", count=2)
        if modifier == "right":
            return Intent("click", button="right")
        return Intent("click")

    m = _REPEAT.match(low)
    if m and last_scroll is not None and now is not None:
        t, dx, dy = last_scroll
        if 0 <= now - t <= REPEAT_WINDOW_S and (dx or dy):
            return Intent("repeat", dx=dx, dy=dy, scale=0.5 if m.group(2) else 1.0)
    return None


def _scaled(v: int, k: float) -> int:
    """`v` times `k`, at least one 40 px line, same direction."""
    if not v:
        return 0
    return int(math.copysign(max(40, round(abs(v) * k)), v))


def plan(intent: Intent, width: int, height: int, pointer: tuple[int, int] | None = None) -> list[str]:
    """Command lines for `intent` on a frame of `width` x `height` pixels.

    `pointer` is the user's pointer in that frame's pixels, or None when it
    is unknown or outside the frame. Scrolls land at the pointer when known
    (the pointer then does not jump), else at the frame centre. A click
    needs the pointer.
    """
    if width <= 0 or height <= 0:
        raise InstantError("no screen frame yet")
    if pointer is not None and not (0 <= pointer[0] < width and 0 <= pointer[1] < height):
        pointer = None
    x, y = pointer if pointer is not None else (width // 2, height // 2)
    k = intent.kind
    if k == "scroll":
        dy = intent.dy
        if intent.pages:
            dy = int(math.copysign(max(NOTCH_PX, round(abs(intent.pages) * height * PAGE_FRACTION)), intent.pages))
        return [f"scroll {x} {y} {intent.dx} {dy}"]
    if k == "repeat":
        return [f"scroll {x} {y} {_scaled(intent.dx, intent.scale)} {_scaled(intent.dy, intent.scale)}"]
    if k == "press":
        n = intent.count if intent.project_id and intent.keys in (("left",), ("right",)) else 1
        if not 1 <= n <= 12:
            raise InstantError("一次最多移动 12 帧。")
        return ["press " + "+".join(intent.keys)] * n
    if k == "type":
        return ["type " + quote(intent.text)]
    if k == "open":
        if error := link_error(intent.text):
            raise InstantError(error)
        if len(intent.text) > MAX_LINK_CHARS:
            raise InstantError(f"open address exceeds {MAX_LINK_CHARS} characters")
        return ["open " + quote(intent.text)]
    if k == "click":
        if pointer is None:
            raise InstantError(
                "Point at what to click, then hold the talk keys and say “click”: "
                "the pointer is not over the screen Skydive sees."
            )
        if intent.count == 2:
            return [f"double {x} {y}"]
        return [f"click {x} {y}" + (" right" if intent.button == "right" else "")]
    raise InstantError(f"unknown instant command {k!r}")


def pointer_in_frame(gx: float, gy: float, frame, displays: dict) -> tuple[int, int] | None:
    """Global Quartz point -> pixels of `frame`, or None when outside it.

    A cropped frame (target-app capture) carries `region` [x, y, w, h] in
    global points; a whole-display frame maps through its display's origin
    and size from `session.create`.
    """
    if not (isinstance(gx, (int, float)) and isinstance(gy, (int, float)) and math.isfinite(gx) and math.isfinite(gy)):
        return None
    region = frame.meta.get("region")
    if isinstance(region, list) and len(region) == 4 and all(isinstance(v, (int, float)) for v in region):
        ox, oy, w_pt, h_pt = region
    else:
        d = displays.get(frame.meta.get("display"))
        if not d:
            return None
        try:
            ox, oy = float(d["origin"][0]), float(d["origin"][1])
            w_pt, h_pt = float(d["width_pt"]), float(d["height_pt"])
        except (KeyError, IndexError, TypeError, ValueError):
            return None
    if not (w_pt > 0 and h_pt > 0):
        return None
    lx, ly = gx - ox, gy - oy
    if not (0 <= lx < w_pt and 0 <= ly < h_pt):
        return None
    return int(lx * frame.width / w_pt), int(ly * frame.height / h_pt)
