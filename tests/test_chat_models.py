"""Exercise the real model adapters with a fake transport, no credentials or external I/O."""

import asyncio
import json

import httpx
import pytest
from test_chatgpt_provider import note, run_memory
from test_instant import send, until
from ws_test_server import APP_OWNER_TOKEN, owner_fields, socket_dir, ws_connection

from skydive.config import Config
from skydive.providers import _http, chatgpt
from skydive.providers.base import ProviderError
from skydive.server import Hub
from skydive.server.chat import Chat

FIRST = "我有只猫，叫团子。"
ANSWER = "我记住团子的名字了。"
FOLLOW_UP = "它叫什么"
REPLY = "它叫团子。"


def response(vendor, body, answer):
    if vendor == "gemini":
        items = [(m["role"], m["parts"][0]["text"]) for m in body["contents"]]
        events = [{"candidates": [{"content": {"parts": [{"text": answer}]}, "finishReason": "STOP"}]}]
    elif vendor == "anthropic":
        items = [(m["role"], m["content"][0]["text"]) for m in body["messages"]]
        events = [
            {"type": "content_block_delta", "delta": {"type": "text_delta", "text": answer}},
            {"type": "message_stop"},
        ]
    elif vendor == "openai":
        assert not body["store"]
        items = [(m["role"], m["content"]) for m in body["input"][1:]]
        events = [
            {"type": "response.output_text.delta", "delta": answer},
            {"type": "response.completed", "response": {}},
        ]
    else:
        items = [(m["role"], m["content"]) for m in body["messages"][1:]]
        events = [{"choices": [{"delta": {"content": answer}, "finish_reason": "stop"}]}]
    return items, httpx.Response(
        200,
        headers={"Content-Type": "text/event-stream"},
        text="".join("data: " + json.dumps(event) + "\n\n" for event in events) + "data: [DONE]\n\n",
    )


@pytest.mark.parametrize(
    "vendor",
    [
        "openai",
        "anthropic",
        "gemini",
        "deepseek",
        "openrouter",
        "ollama",
        "lmstudio",
        "vllm",
        "openai-compatible",
        "vercel",
    ],
)
def test_provider_accepts_screen_free_typed_then_spoken_follow_up(vendor, monkeypatch):
    calls = []

    def respond(request):
        assert request.url.host == "127.0.0.1"
        body = json.loads(request.content)
        rendered = json.dumps(body, ensure_ascii=False)
        assert "小云" in rendered and "聊天" in rendered
        assert not any(
            k in rendered for k in ["input_image", "image_url", "inline_data", "skydive_commands", '"tools"']
        )
        items, resp = response(vendor, body, ANSWER if not calls else REPLY)
        calls.append(items)
        return resp

    original = httpx.AsyncClient

    def client(*args, **kwargs):
        return original(*args, **kwargs, transport=httpx.MockTransport(respond))

    monkeypatch.setattr(httpx, "AsyncClient", client)
    monkeypatch.setattr(Config, "base_url", lambda self, vendor: "http://127.0.0.1:1/v1")
    monkeypatch.setattr(Config, "api_key", lambda self, vendor: "fixture")

    async def run():
        cfg = Config(provider=f"{vendor}:test-model", decider="local", stt="off")
        hub = Hub(cfg, owner_token=APP_OWNER_TOKEN)
        try:
            with socket_dir() as tmp:
                async with ws_connection(hub.websocket, tmp + "/ws") as ws:
                    await send(
                        ws,
                        "session.create",
                        mode="dry-run",
                        modes=["dry-run"],
                        displays=[],
                        capabilities=["voice.turns", "chat.only"],
                        assistant_name="小云",
                        **owner_fields(),
                    )
                    await until(ws, "session.created", chat_only=True)
                    await send(ws, "input.text.append", text=FIRST)
                    await until(ws, "say", text=ANSWER, reply_to_voice=False)
                    await send(ws, "input.text.append", text=FOLLOW_UP, spoken=True)
                    await until(ws, "say", text=REPLY, reply_to_voice=True)
                    assert not next(iter(hub.sessions)).tasks.list()
        finally:
            await _http.aclose_all()

    asyncio.run(run())
    role = "model" if vendor == "gemini" else "assistant"
    assert calls == [[("user", FIRST)], [("user", FIRST), (role, ANSWER), ("user", FOLLOW_UP)]]


async def ignore_preview(text):
    pass


def test_chatgpt_conversation_does_not_register_or_instruct_command_tools():
    async def turn(t):
        await t.from_codex.put(note("item/agentMessage/delta", itemId="a", delta=REPLY))
        await t.from_codex.put(note("turn/completed", turn={"id": "U", "status": "completed"}))

    async def consume(p):
        chat = Chat()
        chat.history.append((chat.now(), FIRST, ANSWER))
        return await chat.answer(p, FOLLOW_UP, name="小云", memory="", spoken=True, preview=ignore_preview)

    reply, t = run_memory(turn, consume)
    assert reply.text == REPLY and not reply.handoff
    start = next(m["params"] for m in t.sent if m.get("method") == "thread/start")
    assert start["dynamicTools"] == [] and start["ephemeral"] and start["sandbox"] == "read-only"
    assert "小云" in start["baseInstructions"] and chatgpt.TOOL_PREAMBLE not in start["baseInstructions"]
    inputs = next(m["params"]["input"] for m in t.sent if m.get("method") == "turn/start")
    assert len(inputs) == 1 and inputs[0]["type"] == "text"
    assert all(line in inputs[0]["text"] for line in [FIRST, ANSWER, FOLLOW_UP])


def test_chatgpt_unexpected_command_is_rejected_even_if_cli_sends_it():
    async def turn(t):
        await t.from_codex.put(
            {
                "id": 7,
                **note("item/tool/call", callId="c", tool="skydive_commands", arguments={"lines": ["press cmd+t"]}),
            }
        )

    async def consume(p):
        with pytest.raises(ProviderError):
            await Chat().answer(p, FIRST, name="云跃", memory="", spoken=False, preview=ignore_preview)

    _, t = run_memory(turn, consume)
    answer = next(m for m in t.sent if m.get("id") == 7)
    assert not answer.get("result", {}).get("success")


def test_chatgpt_text_preview_arrives_while_turn_is_still_running_once_only():
    import asyncio

    ready = asyncio.Event()
    previews = []

    async def turn(t):
        await t.from_codex.put(note("item/agentMessage/delta", itemId="a", delta="已经开始回答了"))
        await asyncio.wait_for(ready.wait(), 2)
        await t.from_codex.put(note("item/agentMessage/delta", itemId="a", delta="。"))
        await t.from_codex.put(note("turn/completed", turn={"id": "U", "status": "completed"}))

    async def consume(p):
        async def preview(text):
            previews.append(text)
            ready.set()

        return await Chat().answer(p, FIRST, name="小云", memory="", spoken=False, preview=preview, alongside=True)

    reply, _ = run_memory(turn, consume)
    assert previews[0] == "已经开始回答了" and reply.text == "已经开始回答了。"
