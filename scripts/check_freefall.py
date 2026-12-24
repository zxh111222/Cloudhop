"""Check the retained Freefall sources and protocol without executing or extracting the archive."""

from __future__ import annotations

import argparse
import ast
import json
import tarfile
from pathlib import Path, PurePosixPath

BASE = "9c4912dd4ae3ff9a6736c58af90fafb826fee931"
VERIFIED = (BASE, "88520b21c6afdb85ad616d3486ca6cf988a40eeb")
ROOT = Path(__file__).resolve().parents[1]
GROUPS = (
    "app/Sources/",
    "app/Tests/",
    "app/scripts/",
    "app/Resources/",
    "src/freefall/",
    "clients/",
    "protocol/",
    "packaging/",
    "tests/",
)
WEBSITE_TESTS = {"tests/test_site_facts.py", "tests/test_official_downloads.py"}


def renamed(source: str) -> str:
    dest = source.replace("Freefall", "Skydive").replace("freefall", "skydive")
    if dest.startswith("app/Resources/Skydive"):
        return dest.replace("Skydive", "Cloudhop")
    return dest


def events(schema: dict) -> set[tuple[str, str]]:
    return {
        (definition["x-direction"], event)
        for definition in schema["$defs"].values()
        for event in definition.get("x-events", ())
    }


def commands(source: bytes) -> set[str]:
    return {
        node.args[0].value
        for node in ast.walk(ast.parse(source))
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "add_parser"
        and node.args
        and isinstance(node.args[0], ast.Constant)
        and isinstance(node.args[0].value, str)
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tarball", type=Path, help="GitHub tar.gz for Freefall " + " or ".join(r[:7] for r in VERIFIED))
    args = parser.parse_args()
    missing = []
    with tarfile.open(args.tarball, "r:gz") as tar:
        sources = {}
        root = None
        for item in tar:
            if not item.isfile():
                continue
            parts = PurePosixPath(item.name).parts
            if root is None and parts and parts[0] in {f"freefall-{revision}" for revision in VERIFIED}:
                root = parts[0]
            if len(parts) < 2 or parts[0] != root or ".." in parts:
                parser.error("Unexpected path or revision. Supply a single pinned Freefall archive.")
            name = "/".join(parts[1:])
            if name in sources:
                parser.error("Duplicate file in reference archive.")
            sources[name] = item
        if not root:
            parser.error("Empty reference archive.")
        print("Freefall", root.removeprefix("freefall-"))

        def read(name: str) -> bytes:
            member = sources[name]
            if member.size > 4 << 20:
                parser.error("Reference file exceeds size limit")
            return tar.extractfile(member).read()

        for prefix in GROUPS:
            rows = [n for n in sources if n.startswith(prefix) and n not in WEBSITE_TESTS]
            absent = [n for n in rows if not (ROOT / renamed(n)).is_file()]
            print(f"{prefix:20} {len(rows) - len(absent)}/{len(rows)}")
            if not rows:
                missing.append(prefix)
            missing.extend(absent)
        for label, old, local in [
            (
                "events",
                events(json.loads(read("protocol/freefall-protocol.v1.json"))),
                events(json.loads((ROOT / "protocol/skydive-protocol.v1.json").read_bytes())),
            ),
            (
                "CLI commands",
                commands(read("src/freefall/cli.py")),
                commands((ROOT / "src/skydive/cli.py").read_bytes()),
            ),
        ]:
            if not old:
                parser.error(f"Empty baseline for {label}")
            print(f"{label:20} {len(old & local)}/{len(old)}, added {len(local - old)}")
            missing.extend(str(x) for x in sorted(old - local))
    for entry in missing:
        print("Missing", entry)
    return int(bool(missing))


if __name__ == "__main__":
    raise SystemExit(main())
