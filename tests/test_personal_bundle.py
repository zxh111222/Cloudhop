"""Exercise the personal build with an isolated, simulated Mac toolchain."""

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SHELL = shutil.which("sh")
pytestmark = pytest.mark.skipif(not SHELL, reason="needs a POSIX shell")


def fixture_tool(path: Path, body: str):
    path.parent.mkdir(exist_ok=True, parents=True)
    path.write_text("#!/bin/sh\nset -eu\n" + body.strip() + "\n", encoding="utf-8", newline="\n")
    path.chmod(0o755)


def run_build(root: Path, failure: str, sign_id: str = ""):
    # No Apple utilities, network, user keychain or real builds are accessible
    # via PATH. All reads and writes stay under this disposable fixture.
    commands = root / "commands"
    commands.mkdir()
    # POSIX command -p resolves only these utilities on the shell's standard
    # path. In particular, Git Bash exposes .exe tools through /usr/bin
    # rather than the native paths and symlinks returned by Python.
    for name in "dirname basename sed grep tr cp mkdir mv rm mktemp".split():
        fixture_tool(commands / name, f'command -p {name} "$@"')
    app = root / "app"
    (app / "scripts").mkdir(parents=True)
    runner = app / "scripts/bundle.sh"
    runner.write_text((ROOT / "app/scripts/bundle.sh").read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    for path in [
        "LICENSE",
        "NOTICE",
        "src/skydive/model_picks.json",
        "app/Resources/Cloudhop-Info.plist",
        "app/Resources/Cloudhop.entitlements",
        "app/Resources/AppIcon.icns",
        "app/compiled/SkydiveApp",
    ]:
        f = root / path
        f.parent.mkdir(exist_ok=True, parents=True)
        f.touch()
    fixture_tool(commands / "uname", 'if [ "$1" = -s ]; then echo Darwin; else echo arm64; fi')
    fixture_tool(commands / "strip", "exit 0")
    fixture_tool(commands / "plutil", "exit 0")
    fixture_tool(commands / "swift", 'echo "$*" >> "$HOME/swift.log"\necho compiled')
    fixture_tool(app / "scripts/local-identity.sh", 'echo local >> "$HOME/seal.log"\necho fake-test-id')
    fixture_tool(
        commands / "security",
        """
        echo "$*" >> "$HOME/search.log"
        case "$*" in
          "list-keychains -d user") echo '    "/fake/Original Keychain"' ;;
          "list-keychains -d user -s "*) : ;;
          *) exit 36 ;;
        esac
    """,
    )
    fixture_tool(
        commands / "codesign",
        """
        echo "$*" >> "$HOME/seal.log"
        case "$1 $2" in
          "-d -r-")
            if [ "$FAILURE" = adhoc ]; then echo 'designated => cdhash H"mock"'
            else echo 'designated => identifier "local.skydive.assistant" and anchor H"mock"'; fi ;;
          "-dv "*) echo 'Identifier=local.skydive.assistant' ;;
          "--keychain "*) [ "$FAILURE" != signing ] || exit 37 ;;
        esac
    """,
    )
    fixture_tool(
        root / ".venv/bin/python",
        """
        [ "$1" != -c ] || exit 0
        echo "$2" >> "$HOME/seal.log"
        case "$2" in
          stage) mkdir -p "$4/Contents/Resources/brain"; touch_file="$4/Contents/Resources/brain/fixture"; : > "$touch_file" ;;
          sign|leaks) [ -f "$4/Contents/Resources/brain/fixture" ] ;;
          *) exit 38 ;;
        esac
    """,
    )
    return subprocess.run(
        # Use the shell's own absolute path form. Replacing PATH after
        # startup also avoids Git Bash putting the real uname first.
        [SHELL, "-c", 'export HOME="$PWD" PATH="$PWD/commands"; exec /bin/sh app/scripts/bundle.sh --personal'],
        capture_output=True,
        text=True,
        encoding="utf-8",
        env={"HOME": str(root), "PATH": str(commands), "FAILURE": failure, "SKYDIVE_SIGN_ID": sign_id},
        cwd=root,
    )


@pytest.mark.parametrize(("failure", "code"), [("", 0), ("adhoc", 1), ("signing", 37)])
def test_personal_stages_before_signing_and_restores_keychain_list(tmp_path, failure, code):
    done = run_build(tmp_path, failure)
    assert done.returncode == code, done.stdout + done.stderr
    assert not list((tmp_path / "build").glob("personal.*"))
    assert (tmp_path / "search.log").read_text(encoding="utf-8").splitlines()[
        -1
    ] == "list-keychains -d user -s /fake/Original Keychain"
    assert "FixtureApp" not in (tmp_path / "swift.log").read_text(encoding="utf-8")
    steps = (tmp_path / "seal.log").read_text(encoding="utf-8").splitlines()
    assert steps[:3] == ["stage", "local", "sign"]
    assert any("--timestamp=none" in op and "--sign fake-test-id" in op for op in steps)
    if not failure:
        assert "leaks" in steps
        assert "embedded runtime" in done.stdout
    else:
        assert "done:" not in done.stdout


def test_personal_refuses_unexpected_developer_id_before_running_any_tool(tmp_path):
    done = run_build(tmp_path, "", sign_id="Unrelated signing identity")
    assert done.returncode == 2
    assert not (tmp_path / "search.log").exists() and not (tmp_path / "seal.log").exists()
