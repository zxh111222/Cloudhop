"""Release transport resilience and content checks, without an external request."""

import hashlib
import subprocess
from pathlib import Path

import pytest

from scripts import dmg_brain


@pytest.fixture
def pinned(monkeypatch):
    contents = b"synthetic runtime"
    monkeypatch.setitem(dmg_brain.RUNTIME, "sha256", hashlib.sha256(contents).hexdigest())
    return contents


def test_fetch_recovers_on_an_asset_path_failure_and_reuses_verified_bytes(tmp_path, monkeypatch, pinned):
    calls = []

    def get(args, *, check):
        assert check and args[0] == "curl"
        assert args[args.index("--proto") + 1] == "=https"
        assert args[args.index("--proto-redir") + 1] == "=https"
        target = Path(args[args.index("-o") + 1])
        assert not target.exists()
        calls.append(args[-1])
        if len(calls) == 1:
            target.write_bytes(b"incomplete")
            raise subprocess.CalledProcessError(56, args)
        target.write_bytes(pinned)

    monkeypatch.setattr(subprocess, "run", get)
    result = dmg_brain.fetch(tmp_path)
    assert result.read_bytes() == pinned
    assert dmg_brain.fetch(tmp_path) == result
    assert calls == [dmg_brain.RUNTIME_URL, dmg_brain.RUNTIME_URL.replace("%2B", "+")]
    assert len(set(calls)) == 2 and list(tmp_path.iterdir()) == [result]


def test_download_checksum_failure_never_tries_an_alternative(tmp_path, monkeypatch, pinned):
    calls = []

    def get(args, *, check):
        calls.append(args[-1])
        Path(args[args.index("-o") + 1]).write_bytes(pinned + b"changed")

    monkeypatch.setattr(subprocess, "run", get)
    with pytest.raises(SystemExit, match="SHA-256"):
        dmg_brain.fetch(tmp_path)
    assert len(calls) == 1 and not list(tmp_path.iterdir())


def test_two_transport_failures_leave_no_partial_file(tmp_path, monkeypatch, pinned):
    def interrupted(args, *, check):
        Path(args[args.index("-o") + 1]).write_bytes(pinned[:4])
        raise subprocess.CalledProcessError(28, args)

    monkeypatch.setattr(subprocess, "run", interrupted)
    with pytest.raises(subprocess.CalledProcessError):
        dmg_brain.fetch(tmp_path)
    assert not list(tmp_path.iterdir())
