"""The personal fork is independently installable. No request to an upstream feed."""

import json
import os
import plistlib
import re
import runpy
import subprocess
import sys
from pathlib import Path

import pytest

from skydive import __version__, update

ROOT = Path(__file__).resolve().parents[1]


def test_mac_app_is_a_separate_install():
    info = plistlib.loads((ROOT / "app/Resources/Cloudhop-Info.plist").read_bytes())
    assert info["CFBundleIdentifier"] == "local.skydive.assistant"
    assert info["CFBundleShortVersionString"] == __version__
    assert info["CFBundleExecutable"] == "Cloudhop"
    assert (ROOT / "app/Resources/AppIcon.icns").read_bytes()[:4] == b"icns"
    assert all(
        k in info
        for k in ("NSScreenCaptureUsageDescription", "NSAccessibilityUsageDescription", "NSMicrophoneUsageDescription")
    )
    assert "Freefall contributors" in (ROOT / "LICENSE").read_text(encoding="utf-8")
    revision = runpy.run_path(str(ROOT / "scripts/check_freefall.py"))["BASE"]
    assert re.fullmatch(r"[0-9a-f]{40}", revision)
    for file in ("NOTICE", "README.md", "docs/PARITY.md"):
        assert f"https://github.com/walidboulanouar/freefall/tree/{revision}" in (ROOT / file).read_text(
            encoding="utf-8"
        ), file
    assert (ROOT / "NOTICE").read_text(encoding="utf-8").splitlines()[0] == f"Cloudhop {__version__}"
    assert "../LICENSE ../NOTICE" in (ROOT / "app/scripts/bundle.sh").read_text(encoding="utf-8")


def test_personal_build_has_no_upstream_phone_home(monkeypatch):
    monkeypatch.setattr(update, "fetch", lambda *a, **kw: pytest.fail("unexpected update network request"))
    result = update.check(__version__, platform="macos-arm64", feed=update.Feed())
    assert result["status"] == "no_key"
    assert "releases_url" not in result
    assert "walidboulanouar" not in json.dumps(result)


def test_homebrew_release_urls_require_actual_owner(tmp_path):
    template = ROOT / "packaging/homebrew/skydive.rb"
    out = tmp_path / "skydive.rb"
    argv = [sys.executable, ROOT / "scripts/ci/fill_cask.py", template, "0.3.1", "ab" * 32, out]
    for bad in ["", "bad/../path", "a/b#fragment", 'a/b"app']:
        assert subprocess.run(argv, env={**os.environ, "GITHUB_REPOSITORY": bad}, capture_output=True).returncode != 0
        assert not out.exists()
    subprocess.run(argv, env={**os.environ, "GITHUB_REPOSITORY": "example/skydive"}, check=True)
    filled = out.read_text(encoding="utf-8")
    assert "{{REPO}}" not in filled and "github.com/example/skydive/releases/download/" in filled
