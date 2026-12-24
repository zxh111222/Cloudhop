"""A warm, offline WebSocket round trip, from typed request to final task update.

Use --reference with a trusted Freefall 88520b2 checkout. No service keys,
real desktop events, or model calls. Simulated backend acknowledgements.
"""

import argparse
import asyncio
import contextlib
import statistics
import sys
import time
from pathlib import Path


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", type=Path, required=True)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    if not (args.reference / "src/freefall/server/session.py").is_file():
        parser.error("Missing reference checkout")
    sys.path[:0] = [str(args.reference.resolve() / "src"), str(root / "src"), str(root / "tests")]

    from freefall.config import Config as RefConfig
    from freefall.server import Hub as RefHub
    from pytest import MonkeyPatch
    from test_instant import NoNetwork, ack, frame, send, until
    from ws_test_server import APP_OWNER_TOKEN, owner_fields, socket_dir, ws_connection

    from skydive.config import Config
    from skydive.server import Hub

    @contextlib.asynccontextmanager
    async def connected(factory, settings, count):
        hub = factory(settings(provider="fake:demo", decider="local", stt="off"), owner_token=APP_OWNER_TOKEN)
        with socket_dir() as tmp:
            async with ws_connection(hub.websocket, tmp + "/ws") as ws:
                await send(
                    ws,
                    "session.create",
                    mode="dry-run",
                    modes=["dry-run"],
                    platform="macos",
                    **owner_fields(),
                    **({"assistant_name": "云跃"} if factory is Hub else {}),
                    displays=[dict(id=7, width_pt=64, height_pt=48, scale=2, origin=[100, 50])],
                )
                await until(ws, "computer.label.updated", label="Listening")
                session = next(iter(hub.sessions))
                for i in range(count):
                    task = session.tasks.add(f"prior {i}", activate=True)
                    session.user_tasks.add(task.id)
                    session.tasks.done(task.id)
                if count:
                    # Deliver the initial history before measuring new requests.
                    async def drain():
                        for _ in range(count):
                            await until(ws, "task.updated", state="done")

                    await asyncio.gather(drain(), session.publish_tasks())
                await ws.send(frame())
                await send(ws, "media.frame.meta", seq=17, display=7)
                assert await session.ring.wait_first()
                yield ws, session

    async def run(item, text):
        ws, session = item
        start = time.perf_counter_ns()
        await send(ws, "input.text.append", text=text)
        command = (await until(ws, "computer.commands"))["cmds"][0]
        await ack(ws, command)
        done = await until(ws, "task.updated", state="done")
        us = (time.perf_counter_ns() - start) / 1000
        assert done["title"] == text and command["mode"] == "dry-run"
        assert command["line"] == ("press control+tab" if text == "next tab" else "press control+shift+tab")
        await asyncio.wait_for(session.job, 2)
        return us

    with MonkeyPatch.context() as patch:
        guard = NoNetwork(patch)

        def reject(*args, **kwargs):
            raise AssertionError("unexpected model")

        patch.setattr("freefall.server.session.get_provider", reject)
        for count in [0, 100, 1000]:
            async with connected(RefHub, RefConfig, count) as old, connected(Hub, Config, count) as new:
                a, b = [], []
                for i in range(110):
                    pair = [(old, a), (new, b)]
                    for client, times in pair if i % 2 else reversed(pair):
                        us = await run(client, "next tab" if i % 4 < 2 else "previous tab")
                        if i >= 10:
                            times.append(us)
                x, y = statistics.median(a), statistics.median(b)
                print(
                    f"seed {count:4d} median {x:.2f} -> {y:.2f} µs ({x / y:.2f}x), "
                    f"p95 {sorted(a)[94]:.2f} -> {sorted(b)[94]:.2f} µs"
                )
        assert not guard.calls


if __name__ == "__main__":
    asyncio.run(main())
