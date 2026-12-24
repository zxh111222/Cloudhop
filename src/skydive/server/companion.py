"""Optional question handling alongside one desktop task. No input executor here."""

from __future__ import annotations

import asyncio
import re
from typing import TYPE_CHECKING

from ..config import split_spec
from ..providers import get_provider
from ..providers.chatgpt import CodexUnavailable, last_plan_model
from ..safety import egress
from .chat import MAX_INPUT, Chat

if TYPE_CHECKING:
    from .session import Session

# Route only clear language. A model is never asked to invent a command
# from conversational text. Explicit questions take priority over verbs
# in the example the user is asking about.
_ASK = re.compile(
    r"^(?:问一下|问你|顺便问|顺便聊|聊一下|聊聊|只回答|先别操作|不要操作|只说|请问|"
    r"为什么|为啥|怎么(?:样|做|办|才能|打开|关闭|使用)|如何|什么是|请解释|解释一下|"
    r"你(?:现在)?(?:知道|认为|觉得|是谁|叫|好|在吗|能听|听得|会什么|能做什么)|听得到|请告诉我|"
    r"(?:请|帮我)?记住|以后叫我|请叫我|我叫|我(?:的|家).{1,20}叫|换个话题|我有一?只|我喜欢|我不喜欢|我想聊|今天心情|早上好|谢谢|"
    r"说个|讲个|给我讲|算一下|多少|展开说|再说一遍|继续说|换个说法|那它|它叫|它几|"
    r"(?:what|why|who|where|when|how|tell me|explain|do you|can you hear|i am|i have|hello|hi|thanks|remember|call me)\b)",
    re.I,
)
_UI = re.compile(
    r"(?:屏幕|画面|当前窗口|看一下|看看|页面|网页|这个按钮|这个文件|这张图|这段文字|这里|上面写|"
    r"screen|window|this page|this (?:button|file|document)|screenshot)",
    re.I,
)
_ACTION = re.compile(
    r"(?:打开|开启|关掉|关闭|启动|运行|退出|切换|跳转|找到|查找|帮我找|搜索|搜一下|定位|保存|下载|上传|选择|"
    r"选中|选取|点击|按下|点开|点一下|移动|拖动|拖到|拖拽|放到|调整|填入|填写|输入|打字|打上|敲入|"
    r"删除|移除|清空|发送|发给|提交|复制|粘贴|粘帖|新建|创建|添加|设置|帮我把|帮我将|完成|整理|"
    r"切到|跳到|滚动|向下|向上|翻页|下一页|上一个|下一个|返回|刷新|截屏|画个|画一|操作电脑|控制电脑|"
    r"\b(?:open|start|launch|close|quit|switch|type|click|drag|move|select|scroll|press|search|find|"
    r"create|save|send|delete|rename|set|copy|paste|go to|turn on|turn off|run)\b)",
    re.I,
)
_PROGRESS = re.compile(
    r"(?:做到哪|进行到哪|到哪一步|进度|在做什么|在干嘛|完成了吗|好了没|好了吗|how far|progress|what are you doing)",
    re.I,
)


# A question about this client's selected model is local status. Match the
# whole utterance so a request to change a model still goes to the planner.
_MODEL = re.compile(
    r"(?:(?:请问|请|告诉我一下|告诉我|我想知道|请告诉我|请告诉我一下)?(?:你(?:现在)?知道)?"
    r"(?:你|您|咱们|我们|云跃)?(?:现在|目前|当前)?(?:正在|在)?"
    r"(?:(?:使?用|运行|调用|采用|搭载|选择)(?:的)?(?:是)?|的|是)(?:什么|哪个|哪一?个|哪种|哪款|啥)"
    r"(?:AI|大|语言|GPT|大语言)?模型(?:啊|呢|吗|嘛|呀)?(?:然后)?(?:再)?(?:告诉我(?:一下)?|说一下)?"
    r"|(?:现在|当前|目前)(?:是|的)?(?:什么|哪个|哪种|哪款)模型(?:啊|呢|吗)?"
    r"|你(?:现在)?(?:的)?模型(?:名称|名字)?是什么(?:呢|啊|呀)?"
    r"|(?:which|what)model(?:areyou(?:using|running)?|isthis))",
    re.I,
)
_VENDORS = {
    "chatgpt": "ChatGPT 订阅",
    "openai": "OpenAI",
    "deepseek": "DeepSeek",
    "openrouter": "OpenRouter",
    "anthropic": "Anthropic",
    "gemini": "Gemini",
    "ollama": "Ollama",
    "lmstudio": "LM Studio",
    "vllm": "vLLM",
}


def model_status(text: str, spec: str) -> str | None:
    if len(text) > 96:
        return None
    text = text.translate(str.maketrans("現麼嗎個請訴後說種擇運調語當體", "现么吗个请诉后说种择运调语当体"))
    if not _MODEL.fullmatch(re.sub(r"[\s,，.。!?？！、：:]+", "", text)):
        return None
    vendor, model = split_spec(spec)
    name = _VENDORS.get(vendor, vendor)
    if vendor == "chatgpt" and model in ("", "default"):
        if actual := last_plan_model():
            return f"我用的是 ChatGPT 订阅。最近一次本机 Codex 选择的型号是 {actual}。"
        return "我用的是 ChatGPT 订阅，具体型号由本机 Codex 自动选择。云跃没有指定固定型号。"
    return f"我当前用的是 {name} 的 {model}。" if model else f"我当前用的是 {name} 默认模型。"


def conversational(text: str, *, follow_up: bool) -> bool:
    q = text.strip().lstrip("，,。！？ ").casefold()
    if q.startswith(("问一下", "顺便问", "只回答", "先别操作", "不要操作", "只说", "聊一下", "问你")):
        return True
    if _UI.search(q):
        return False
    if _ACTION.search(q) and re.search(r"(?:帮我|帮忙|替我|请你|然后|接着|并且|再帮|can you|please)", q):
        return False
    if _ASK.search(q) or _PROGRESS.search(q):
        return True
    if _ACTION.search(q):
        return False
    if q.endswith(("?", "？", "吗", "吗。", "呢", "呢。", "多少", "多少。", "几岁", "几岁。", "几岁了", "几岁了。")):
        return True
    return follow_up and q.startswith(
        ("那", "所以", "比如", "可我", "换句话", "然后呢", "再解释", "你刚才", "what about", "and what")
    )


class Companion:
    """One cancellable response, separate from the planner and its safety state."""

    def __init__(self, session: Session):
        self.session = session
        self.chat = Chat()
        self.preferences = ""
        self.job: asyncio.Task | None = None

    async def cancel(self):
        if self.job and not self.job.done():
            self.job.cancel()
            await asyncio.gather(self.job, return_exceptions=True)
        self.job = None

    async def start(self, text: str, *, spoken: bool, during_task: bool) -> None:
        if len(text) > MAX_INPUT or not text.strip():
            await self.session.emit("error", code="companion", message="请把问题分成几句再说。")
            return
        await self.cancel()
        await self.session.emit("live.transcript", role="user", text=text, final=True, companion=True, spoken=spoken)
        self.job = asyncio.create_task(self._answer(text, spoken=spoken, during_task=during_task))

    async def _answer(self, text: str, *, spoken: bool, during_task: bool) -> None:
        s = self.session

        async def emit(answer: str, *, final: bool):
            if s.companion is self and not s.stopping:
                await s.emit("live.transcript", role="agent", text=answer, final=final, companion=True, spoken=spoken)

        async def preview(value: str):
            await emit(value, final=False)

        try:
            if status := model_status(text, s.cfg.provider):
                await emit(status, final=True)
                return
            if _PROGRESS.search(text) and (during_task or not _ACTION.search(text)):
                if s.current and s.turn_busy():
                    progress = getattr(s.planning, "progress", None)
                    msg = progress.status() if progress else "正在执行当前任务。"
                else:
                    msg = "当前没有正在执行的电脑任务。"
                await emit(msg, final=True)
                return
            if during_task and (_ACTION.search(text) or _UI.search(text)) and not conversational(text, follow_up=False):
                await emit("这句没有执行。请先结束当前操作或朗读，再单独发出新的操作指令。", final=True)
                return
            s.require_key(s.cfg.provider)
            model = get_provider(egress.check("provider", s.cfg.provider, s.cfg), s.cfg)
            async with asyncio.timeout(42):
                reply = await self.chat.answer(
                    model,
                    text,
                    name=s.assistant_name,
                    memory=self.preferences,
                    spoken=spoken,
                    preview=preview,
                    alongside=True,
                )
            await emit(reply.text, final=True)
        except CodexUnavailable:
            await s.emit(
                "error", code="companion", message="ChatGPT 暂无响应，请检查网络和本机代理。当前电脑任务不受影响。"
            )
        except TimeoutError:
            await s.emit("error", code="companion", message="回答超时。当前电脑任务不受影响。")
        except Exception:
            await s.emit(
                "error", code="companion", message="暂时无法回答，请检查模型设置和网络。当前电脑任务不受影响。"
            )
