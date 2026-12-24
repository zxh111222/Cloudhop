"""Inspect a local command without capturing the screen or contacting any provider."""

from __future__ import annotations

import json

from . import identity, instant
from .typed_text import scrub


def preview(text: str, *, app: str | None = None, platform: str | None = None, assistant_name: str = "") -> dict:
    # Match the typed session path without reading the Mac app's preferences.
    try:
        name = identity.assistant_name(assistant_name)
    except ValueError as exc:
        raise instant.InstantError("invalid assistant name") from exc
    text = identity.request_body(text, name)
    # A simulated frame. This tool classifies requests, never grants permission
    # or posts events. Deliberately omit typed values even in the JSON form.
    intent = instant.match(text, app=app, platform=platform)
    result = {"executed": False, "network": False, "captured": False}
    if intent is None:
        return {**result, "route": "planner", "commands": []}
    lines = instant.plan(intent, 1280, 800, pointer=(640, 400))
    return {
        **result,
        "route": "instant",
        "kind": intent.kind,
        "planner_tokens": 0,
        "commands": [scrub(s) for s in lines],
    }


def cmd_preview(args) -> int:
    try:
        result = preview(args.text, app=args.app, platform=args.platform, assistant_name=args.assistant_name)
    except instant.InstantError as exc:
        print(json.dumps({"error": str(exc), "executed": False}, ensure_ascii=False))
        return 2
    if args.json:
        print(json.dumps(result, ensure_ascii=False))
    elif result["route"] == "instant":
        print("本地指令 · 规划用量 0 token · 模拟屏幕 1280 × 800")
        print(*result["commands"], sep="\n")
    else:
        print("需要规划模型或更多上下文。本次只做识别，未请求模型。")
    if not args.json:
        print("未截屏，未联网，未执行。实际运行时仍须通过安全检查。")
    return 0
