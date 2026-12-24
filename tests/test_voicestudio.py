"""No microphone or server required. A local VoiceStudio ASR never accepts a remote backend."""

import asyncio

import httpx
import pytest
from test_instant import client, send, until

from skydive.audio.local_speech import LocalSpeechError
from skydive.audio.stt import LocalURLError, StudioTranscription, make_stt, voice_stays_local
from skydive.cli import _key_vendor, voice_check
from skydive.config import Config
from skydive.safety.egress import stt_is_local
from skydive.server.dispatch import voice_request

INFO = {"protocol": "voicestudio.speech.v1", "service": "VoiceStudio"}
ENGINE = "faster-whisper"


def endpoint(monkeypatch, active=ENGINE, available=True, meta=INFO, post=None):
    calls = []

    def handle(req: httpx.Request):
        calls.append(req)
        assert req.url.host == "127.0.0.1" and req.url.port == 3900
        assert "authorization" not in req.headers
        if req.url.path == "/.well-known/voicestudio-speech":
            assert req.method == "GET"
            return httpx.Response(200, json=meta)
        if req.url.path == "/engines/asr":
            assert req.method == "GET"
            return httpx.Response(200, json={"active": active, "backends": [{"id": active, "available": available}]})
        assert req.url.path == "/v1/audio/transcriptions" and req.method == "POST"
        assert b'name="model"\r\n\r\nfaster-whisper' in req.content
        assert b'name="language"\r\n\r\nzh' in req.content
        assert b"whisper-1" not in req.content
        assert b"RIFF" in req.content and b"audio/wav" in req.content
        return post or httpx.Response(200, json={"text": "  云跃，下一页。 "})

    mock = httpx.MockTransport(handle)
    monkeypatch.setattr(
        StudioTranscription,
        "_client",
        lambda self: httpx.AsyncClient(transport=mock, trust_env=False, follow_redirects=False),
    )
    return calls


def test_studio_engine_is_confirmed_before_microphone_bytes(monkeypatch):
    calls = endpoint(monkeypatch)
    cfg = Config(stt="voicestudio:3900", stt_language="zh")
    engine = make_stt(cfg.stt, cfg)
    assert isinstance(engine, StudioTranscription)
    assert not engine.key_missing and _key_vendor(cfg.stt) is None
    assert voice_stays_local(cfg) and stt_is_local(cfg.stt, cfg)
    assert asyncio.run(engine.transcribe(bytes(24000), 24000)) == "云跃，下一页。"
    assert [req.method for req in calls] == ["GET", "GET", "POST"]
    assert engine.last_request == {"model": ENGINE, "language": "zh", "response_format": "json"}
    line, fix = voice_check(cfg)
    assert fix is None and ENGINE in line
    assert [req.method for req in calls[-2:]] == ["GET", "GET"]


@pytest.mark.parametrize(
    "port", ["0", "-22", "123", "1000000", "０３９００", "3900/voice", "test@example.org", "https://host:1234"]
)
def test_studio_endpoint_is_always_loopback(port):
    with pytest.raises(LocalURLError):
        StudioTranscription(port)


@pytest.mark.parametrize(
    "opts",
    [
        {"active": "openai-compat-asr"},
        {"active": "unknown-asr"},
        {"active": []},
        {"available": False},
        {"meta": {"protocol": "some other service"}},
        {"meta": None},
        {"meta": {"protocol": "voicestudio.speech.v1", "service": "foreign"}},
    ],
)
def test_a_bad_service_receives_no_recording(monkeypatch, opts):
    calls = endpoint(monkeypatch, **opts)
    with pytest.raises(LocalSpeechError):
        asyncio.run(StudioTranscription(language="zh").transcribe(bytes(25000), 24000))
    assert all(req.method == "GET" and not req.content for req in calls)


@pytest.mark.parametrize("code", [302, 401, 403, 409, 500, 200])
def test_studio_http_errors_do_not_echo_server_text_or_follow_redirects(monkeypatch, code):
    response = httpx.Response(code, headers={"Location": "https://example.test"}, json={"error": "private recording"})
    calls = endpoint(monkeypatch, post=response)
    with pytest.raises(LocalSpeechError) as error:
        asyncio.run(StudioTranscription(language="zh").transcribe(bytes(25000), 24000))
    assert "private recording" not in str(error.value)
    assert len(calls) == 3


def test_spoken_origin_is_job_local_and_never_guessed_from_last_input():
    async def run():
        assert not voice_request.get()
        async with client("dry-run", provider="fake:demo", decider="local", stt="voicestudio") as (a, first):
            async with client("dry-run", provider="fake:demo", decider="local") as (b, second):
                await send(a, "input.text.append", spoken=True, text="演示一下任务")
                await send(b, "input.text.append", text="演示一下任务")
                spoken, typed = await asyncio.gather(until(a, "say"), until(b, "say"))
                assert spoken.pop("reply_to_voice") is True
                assert spoken == typed
                assert not voice_request.get()
                await first.stop()
                await second.stop()

    asyncio.run(run())
