"""Per-task updates on one connection, using the real in-memory task store."""

import asyncio
import json
from contextlib import asynccontextmanager
from unittest.mock import AsyncMock, patch

import pytest

from skydive.config import Config
from skydive.live.agent import LiveAgent
from skydive.server.session import Session


def app_fields(mcp):
    """An MCP task record (or list) as the app sees it: MCP adds `outcome`
    (public #1164), task.updated does not."""
    if isinstance(mcp, list):
        return [app_fields(t) for t in mcp]
    return {k: v for k, v in mcp.items() if k != "outcome"}


@asynccontextmanager
async def session():
    s = Session(Config(provider="fake", decider="fake"), ws=object())
    s.emit = AsyncMock()
    try:
        yield s
    finally:
        await s.close()


def take_updates(s):
    rows = [call.kwargs for call in s.emit.await_args_list if call.args == ("task.updated",)]
    s.emit.reset_mock()
    return rows


def test_new_task_does_not_replay_completed_tasks_or_read_their_notes():
    async def run():
        async with session() as s:
            old = s.tasks.add("first")
            s.tasks.done(old.id)
            await s.publish_tasks()
            assert take_updates(s) == app_fields(await s.call("tasks"))

            new = s.tasks.add("second")
            with patch.object(s.tasks, "notes", wraps=s.tasks.notes) as notes:
                await s.publish_tasks()
                await s.publish_tasks()
                notes.assert_called_once_with(new.id)
            first, second = app_fields(await s.call("tasks"))
            assert first["state"] == "done" and second["state"] == "active"
            assert take_updates(s) == [second]

    asyncio.run(run())


def test_updates_include_both_sides_of_a_switch_and_note_and_origin_changes():
    async def run():
        async with session() as s:
            first = s.tasks.add("first")
            second = s.tasks.add("second")
            await s.publish_tasks()
            assert take_updates(s) == app_fields(await s.call("tasks"))
            s.tasks.activate(second.id)
            await s.publish_tasks()
            assert take_updates(s) == app_fields(await s.call("tasks"))

            s.tasks.note_for(first.id, "note on the queued task")
            await s.publish_tasks()
            assert take_updates(s) == [app_fields(await s.call("task_status", id=first.id))]
            s.user_tasks.add(second.id)
            await s.publish_tasks()
            assert take_updates(s) == [app_fields(await s.call("task_status", id=second.id))]

            for op, state in [("task.dismiss", "stopped"), ("task.finish", "done")]:
                await s.receive(json.dumps({"type": op, "data": {"task_id": first.id}}))
                row = app_fields(await s.call("task_status", id=first.id))
                assert row["state"] == state
                assert take_updates(s) == [row]

    asyncio.run(run())


def test_retry_only_the_undelivered_task():
    async def run():
        async with session() as s:
            s.tasks.add("first")
            pending = s.tasks.add("second")
            s.emit.side_effect = [None, ConnectionError]
            with pytest.raises(ConnectionError):
                await s.publish_tasks()
            take_updates(s)
            s.emit.side_effect = None
            await s.publish_tasks()
            assert take_updates(s) == [s.describe(pending)]

    asyncio.run(run())


def test_note_added_during_delivery_survives_cancellation():
    async def run():
        async with session() as s:
            task = s.tasks.add("first")
            await s.publish_tasks()
            take_updates(s)
            s.tasks.note("one")
            entered = asyncio.Event()

            async def blocked(*args, **kwargs):
                entered.set()
                await asyncio.Future()

            s.emit.side_effect = blocked
            async with asyncio.timeout(3):
                sending = asyncio.create_task(s.publish_tasks())
                await entered.wait()
                s.tasks.note("two")
                retry = asyncio.create_task(s.publish_tasks())
                await asyncio.sleep(0)
                assert s.emit.await_count == 1
                s.emit.side_effect = None
                sending.cancel()
                with pytest.raises(asyncio.CancelledError):
                    await sending
                await retry
            assert [row["notes"] for row in take_updates(s)] == [["one"], ["one", "two"]]
            assert s.tasks.notes(task.id) == ["one", "two"]

    asyncio.run(run())


def test_live_status_reads_notes_only_for_the_last_eight_in_task_order():
    async def run():
        async with session() as s:
            agent = LiveAgent(s, None, None, None)
            assert await agent.tool_task() == {"ok": True, "tasks": []}
            for i in range(12):
                t = s.tasks.add(str(i))
                s.tasks.note(str(i), t.id)
            expected = app_fields(await s.call("tasks"))[-8:]
            with patch.object(s.tasks, "notes", wraps=s.tasks.notes) as notes:
                assert await agent.tool_task() == {"ok": True, "tasks": expected}
                assert notes.call_count == len(expected)

    asyncio.run(run())


def test_routine_payload_goes_out_even_after_done_was_sent():
    # Dev keeps a routine candidate on the completed task's update (#539 port):
    # the delta must not swallow it because "done" was already published.
    from types import SimpleNamespace

    async def run():
        async with session() as s:
            t = s.tasks.add("first")
            s.tasks.done(t.id)
            await s.publish_tasks()
            assert "routine" not in take_updates(s)[0]
            candidate = SimpleNamespace(payload=lambda: {"steps": ["click 1 2"]})
            await s.publish_tasks(t.id, candidate)
            (row,) = take_updates(s)
            assert row["task_id"] == t.id and row["routine"] == {"steps": ["click 1 2"]}
            await s.publish_tasks()
            assert take_updates(s) == []

    asyncio.run(run())


def test_only_changed_rows_are_read_after_a_large_history():
    async def run():
        async with session() as s:
            for i in range(1000):
                old = s.tasks.add(str(i))
                s.tasks.done(old.id)
            await s.publish_tasks()
            assert len(take_updates(s)) == 1000
            with (
                patch.object(s.tasks, "list", side_effect=AssertionError("full history scan")),
                patch.object(s.tasks, "get", wraps=s.tasks.get) as get,
            ):
                new = s.tasks.add("next", activate=True)
                await s.publish_tasks()
                await s.publish_tasks()
                get.assert_called_once_with(new.id)
                assert take_updates(s) == [s.describe(new)]

    asyncio.run(run())


def test_session_delta_matches_full_history_oracle():
    import random

    async def run():
        rng = random.Random(1098)
        async with session() as s:
            previous = {}
            tasks = []
            for i in range(300):
                op = rng.randrange(6) if tasks else 0
                if op == 0:
                    tasks.append(s.tasks.add(str(i), activate=bool(i % 2)))
                else:
                    item = rng.choice(tasks)
                    if op == 1:
                        s.tasks.activate(item.id)
                    if op == 2:
                        s.tasks.done(item.id)
                    if op == 3:
                        s.tasks.note_for(item.id, f"note {i}")
                    if op == 4:
                        s.user_tasks.symmetric_difference_update({item.id})
                    if op == 5:
                        s.stopped.symmetric_difference_update({item.id})
                if i % 3 == 2:
                    await s.publish_tasks()
                    current = {t.id: s.describe(t) for t in s.tasks.list()}
                    sent = take_updates(s)
                    for entry in sent:
                        assert entry == current[entry["task_id"]]
                        previous[entry["task_id"]] = entry
                    assert previous == current

    asyncio.run(run())


@pytest.mark.parametrize("fail_first", [False, True])
def test_failed_delivery_retains_usage_and_routine_until_received(fail_first):
    from types import SimpleNamespace

    async def run():
        async with session() as s:
            s.capabilities.add("planner.usage")
            a = s.tasks.add("first")
            b = s.tasks.add("second")
            for t in (a, b):
                s.tasks.done(t.id)
            await s.publish_tasks()
            take_updates(s)
            if fail_first:
                s.tasks.note_for(a.id, "changed")
            s.emit.side_effect = ConnectionError()
            usage = {"route": "instant", "input_tokens": 0, "output_tokens": 0}
            candidate = SimpleNamespace(payload=lambda: {"steps": ["click 1 2"]})
            with pytest.raises(ConnectionError):
                await s.publish_tasks(b.id, candidate=candidate, usage=usage)
            take_updates(s)
            s.emit.side_effect = None
            await s.publish_tasks()
            rows = take_updates(s)
            assert len(rows) == 1 + int(fail_first)
            assert rows[-1] == {**s.describe(s.tasks.get(b.id)), "planner_usage": usage, "routine": candidate.payload()}
            await s.publish_tasks()
            assert take_updates(s) == []
            assert not s._pending_details

    asyncio.run(run())
