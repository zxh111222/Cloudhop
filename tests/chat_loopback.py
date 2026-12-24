"""Offline SSE, fake transcription and silent VoiceStudio endpoints for SmartChatTests."""

import asyncio
import json
import secrets
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

from websockets.asyncio.server import serve

from skydive.config import Config
from skydive.providers.deepseek import DeepSeekProvider
from skydive.server import Hub, companion, session

PROFILE = "personal-fixture"
ENGINE = "mlx-audio"
INTRO = "我的小猫叫团子，今年三岁。"
FOLLOW_UP = "它几岁了"
ANSWER = "团子三岁了。"


class Fixture(BaseHTTPRequestHandler):
    def reply(self, body: bytes, mime: str) -> None:
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        assert "Authorization" not in self.headers
        catalogs = {
            "/.well-known/voicestudio-speech": {"service": "VoiceStudio", "protocol": "voicestudio.speech.v1"},
            "/engines/tts": {
                "active": ENGINE,
                "backends": [{"id": ENGINE, "available": True, "supports_cloning": True}],
            },
            "/v1/audio/voices": {"voices": [{"id": PROFILE, "name": "隔离测试音色", "type": "profile"}]},
        }
        self.reply(json.dumps(catalogs[self.path]).encode(), "application/json")

    def do_POST(self) -> None:
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if self.path == "/v1/audio/speech":
            assert "Authorization" not in self.headers
            assert body["model"] == ENGINE and body["voice"] == PROFILE
            assert body["input"] == ANSWER and body["response_format"] == "pcm"
            self.reply(bytes(4800), "audio/pcm")  # silence into a counting sink
            return
        assert self.path == "/v1/chat/completions"
        assert self.headers["Authorization"] == "Bearer fixture"
        assert body["stream"] and body["thinking"]["type"] == "disabled"
        assert "tools" not in body
        messages = body["messages"]
        assert all(isinstance(m["content"], str) for m in messages)
        lines = [m["content"] for m in messages[1:]]
        if lines[-1] == INTRO:
            assert lines == [INTRO]
            response = "我记得团子了。"
        elif lines[-1] == FOLLOW_UP:
            assert lines == [INTRO, "我记得团子了。", FOLLOW_UP]
            assert [m["role"] for m in messages] == ["system", "user", "assistant", "user"]
            response = ANSWER
        elif lines[-1] == "换个话题":
            assert lines == ["换个话题"]
            response = "好，你想聊什么？"
        else:
            assert lines[-1] == "打开备忘录"
            response = "先确认这份预演。\n[[电脑]]打开备忘录"
        parts = [json.dumps({"choices": [{"delta": {"content": p}}]}) for p in (response[:2], response[2:])]
        self.reply("".join(f"data: {p}\n\n" for p in [*parts, "[DONE]"]).encode(), "text/event-stream")


async def run(directory: Path) -> None:
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as http:
        Thread(target=http.serve_forever, daemon=True).start()
        try:
            url = f"http://127.0.0.1:{http.server_port}/v1"
            session.get_provider = lambda *args, **kwargs: DeepSeekProvider("deepseek-flash", "fixture", url)
            companion.get_provider = session.get_provider
            config = Config(provider="deepseek:deepseek-flash", decider="local", stt="fake:" + FOLLOW_UP)
            token = secrets.token_hex(32)
            hub = Hub(config, owner_token=token)
            async with serve(hub.websocket, "127.0.0.1", 0) as ws:
                info = {"ws": ws.sockets[0].getsockname()[1], "http": http.server_port, "token": token}
                tmp = directory / "fixture.tmp"
                tmp.write_text(json.dumps(info))
                tmp.replace(directory / "ready.json")
                await asyncio.sleep(90)  # bounded lifetime even if the test process dies
        finally:
            http.shutdown()


if __name__ == "__main__":
    asyncio.run(run(Path(sys.argv[1])))
