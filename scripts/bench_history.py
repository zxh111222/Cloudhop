"""Compare two real in-memory session implementations with a local event sink.

The task lifecycle includes new, active, one note, done, and two update
publications. No websocket, AI, rendering, capture or disk I/O is timed.
"""

from __future__ import annotations

import argparse
import asyncio
import statistics
import sys
import time
from pathlib import Path


class Sink:
    def __init__(self, factory, config):
        self.session = factory(config(provider="fake", decider="fake"), ws=object())
        self.session.emit = self.emit
        self.events = []

    async def emit(self, kind, **fields):
        assert kind == "task.updated"
        self.events.append((fields["title"], fields["state"], fields["notes"], fields["origin"]))

    async def seed(self, count):
        s = self.session
        for idx in range(count):
            t = s.tasks.add(f"prior {idx}", activate=True)
            s.user_tasks.add(t.id)
            s.tasks.done(t.id)
        await s.publish_tasks()
        assert len(self.events) == count
        self.events.clear()

    async def measure(self, name):
        s = self.session
        start = time.perf_counter_ns()
        t = s.tasks.add(name, activate=True)
        s.user_tasks.add(t.id)
        await s.publish_tasks()
        s.tasks.note("confirmed", t.id)
        s.tasks.done(t.id)
        await s.publish_tasks(t.id)
        elapsed = time.perf_counter_ns() - start
        assert self.events == [(name, "active", [], "user"), (name, "done", ["confirmed"], "user")]
        self.events.clear()
        return elapsed / 1000


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", type=Path, required=True)
    args = parser.parse_args()
    for root in (Path(__file__).resolve().parents[1], args.reference.resolve()):
        sys.path.insert(0, str(root / "src"))
    if not (args.reference / "src/freefall/server/session.py").is_file():
        parser.error("Missing Freefall reference source")
    from freefall.config import Config as ReferenceConfig
    from freefall.server.session import Session as Reference
    from skydive.config import Config
    from skydive.server.session import Session

    for count in (0, 100, 1000, 5000):
        old, new = Sink(Reference, ReferenceConfig), Sink(Session, Config)
        try:
            await old.seed(count)
            await new.seed(count)
            before, after = [], []
            for i in range(105):
                pair = [(old, before), (new, after)]
                for s, samples in pair if i % 2 else reversed(pair):
                    us = await s.measure(f"task {i}")
                    if i >= 5:
                        samples.append(us)
            x, y = statistics.median(before), statistics.median(after)
            print(f"seed {count:4d}  median before={x:8.2f} µs  after={y:7.2f} µs  speedup={x / y:.2f}x")
        finally:
            await old.session.close()
            await new.session.close()


if __name__ == "__main__":
    asyncio.run(main())
