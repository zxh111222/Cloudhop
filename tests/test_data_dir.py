"""~/.skydive holds the brain's control socket, so it must stay private (0700)."""

import ntpath
import os
import sys

import pytest

from skydive.server import control_address, socket_path
from skydive.tasks import TaskStore


def mode(path):
    return path.stat().st_mode & 0o777


@pytest.fixture
def home(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    monkeypatch.setenv("USERPROFILE", str(tmp_path))
    return tmp_path


def test_task_store_creates_a_private_data_dir(home):
    TaskStore(home / ".skydive" / "tasks.sqlite").close()
    assert mode(home / ".skydive") == 0o700


def test_cli_then_brain_works_on_a_fresh_home(home):
    # Check Windows home resolution even on POSIX runners.
    assert ntpath.expanduser("~") == str(home)
    TaskStore(home / ".skydive" / "tasks.sqlite").close()
    endpoint = "control-8765.json" if sys.platform == "win32" else "control-8765.sock"
    assert socket_path(8765) == home / ".skydive" / endpoint


def test_brain_tightens_a_dir_others_could_only_read(home):
    (home / ".skydive").mkdir(mode=0o755)
    (home / ".skydive").chmod(0o755)
    socket_path(8765)
    assert mode(home / ".skydive") == 0o700


@pytest.mark.parametrize("unsafe", [0o775, 0o777, 0o757])
def test_brain_still_refuses_a_dir_others_could_write(home, unsafe):
    (home / ".skydive").mkdir()
    (home / ".skydive").chmod(unsafe)
    with pytest.raises(PermissionError):
        socket_path(8765)
    assert mode(home / ".skydive") == unsafe


@pytest.mark.skipif(sys.platform == "win32", reason="Unix control socket only")
def test_long_homes_have_distinct_short_private_control_paths(tmp_path):
    a, b = [tmp_path / ("用户" * 21) / name for name in ("one", "two")]
    for folder in (a, b):
        folder.mkdir(mode=0o700, parents=True)
    first = a / "control-9999.sock"
    second = b / "control-9999.sock"
    location = control_address(first, short_root=tmp_path)
    assert location != first and location.name.endswith("-control-9999.sock")
    assert location == control_address(first, short_root=tmp_path)
    assert location != control_address(second, short_root=tmp_path)
    assert mode(location.parent) == 0o700
    location.parent.chmod(0o755)
    with pytest.raises(PermissionError):
        control_address(first, short_root=tmp_path)
    location.parent.rmdir()
    (tmp_path / f"skydive-{os.getuid()}").symlink_to(a, target_is_directory=True)
    with pytest.raises(PermissionError):
        control_address(first, short_root=tmp_path)
