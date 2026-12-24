"""Exercise Cloudhop's shortcuts in a separate factory Blender, without opening a .blend.

Usage: .venv/bin/python scripts/check_blender.py /path/to/Blender
This development test runs only Blender's own bundled keymap and a fixed set
of operators on its startup cube. No GUI events, user scene, network or save.
"""

from __future__ import annotations

import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile


def driver(binary: str):
    from skydive.server.project import match

    phrases = [
        "前视图",
        "右视图",
        "顶视图",
        "后视图",
        "左视图",
        "底视图",
        "相机视图",
        "聚焦选中物体",
        "切换透视和正交",
        "打开添加菜单",
        "切换编辑模式",
        "打开操作搜索",
        "切换线框显示",
        "切换叠加层",
        "切换X光显示",
        "上一帧",
        "下一帧",
        "跳到起始帧",
        "跳到结束帧",
        "上一关键帧",
        "下一关键帧",
        "切换播放暂停",
        "给选中物体添加二级细分",
        "添加一级细分",
    ]
    source = "blender." + "a" * 32
    chords = ["+".join(match(p, source).keys) for p in phrases]
    with tempfile.TemporaryDirectory(prefix="cloudhop-keymap-") as tmp:
        subprocess.run(
            [
                str(Path(binary).resolve()),
                "--background",
                "--factory-startup",
                "--disable-autoexec",
                "--python-exit-code",
                "1",
                "--python",
                str(Path(__file__).resolve()),
                "--",
                json.dumps(chords),
            ],
            check=True,
            timeout=55,
            cwd=tmp,
            env={"HOME": tmp, "TMPDIR": tmp, "PATH": "/usr/bin:/bin"},
        )


def check(chords: list[str]):
    import bpy

    if not bpy.app.background or bpy.data.filepath or "--factory-startup" not in sys.argv:
        raise RuntimeError("This test needs a clean background process.")
    path = Path(bpy.utils.resource_path("LOCAL")) / "scripts/presets/keyconfig/keymap_data/blender_default.py"
    data = runpy.run_path(str(path))
    tables = dict(
        (name, table["items"]) for name, _, table in data["generate_keymaps"](data["Params"](spacebar_action="PLAY"))
    )
    symbols = {
        "left": "LEFT_ARROW",
        "right": "RIGHT_ARROW",
        "up": "UP_ARROW",
        "down": "DOWN_ARROW",
        "1": "ONE",
        "2": "TWO",
        "numpaddecimal": "NUMPAD_PERIOD",
    }
    expected = [
        ("3D View", "view3d.view_axis", {"type": axis}) for axis in ("FRONT", "RIGHT", "TOP", "BACK", "LEFT", "BOTTOM")
    ] + [
        ("3D View", "view3d.view_camera", {}),
        ("3D View", "view3d.view_selected", {}),
        ("3D View", "view3d.view_persportho", {}),
        ("Object Mode", "wm.call_menu", {"name": "VIEW3D_MT_add"}),
        ("Object Non-modal", "object.mode_set", {"mode": "EDIT", "toggle": True}),
        ("Window", "wm.search_menu", {}),
        ("3D View", "view3d.toggle_shading", {"type": "WIREFRAME"}),
        ("3D View", "wm.context_toggle", {"data_path": "space_data.overlay.show_overlays"}),
        ("3D View", "view3d.toggle_xray", {}),
        ("Frames", "screen.frame_offset", {"delta": -1}),
        ("Frames", "screen.frame_offset", {"delta": 1}),
        ("Frames", "screen.frame_jump", {"end": False}),
        ("Frames", "screen.frame_jump", {"end": True}),
        ("Frames", "screen.keyframe_jump", {"next": False}),
        ("Frames", "screen.keyframe_jump", {"next": True}),
        ("Frames", "screen.animation_play", {}),
        ("Object Mode", "object.subdivision_set", {"level": 2}),
        ("Object Mode", "object.subdivision_set", {"level": 1}),
    ]
    values = {}
    for chord, (table, op, args) in zip(chords, expected, strict=True):
        *mods, key = chord.split("+")
        want = {{"control": "ctrl", "option": "alt", "shift": "shift"}[name] for name in mods}
        symbol = symbols.get(key, key.upper().replace("NUMPAD", "NUMPAD_"))
        for candidate, event, options in tables[table]:
            if candidate != op or event["type"] != symbol or event["value"] != "PRESS":
                continue
            if {flag for flag in ("ctrl", "shift", "alt", "oskey") if event.get(flag)} != want:
                continue
            params = dict((options or {}).get("properties", []))
            if all(params.get(k) == v for k, v in args.items()):
                values[chord] = params
                break
        else:
            raise AssertionError((table, chord, op, args))
    print("Default Blender shortcuts verified", len(values))
    cube = bpy.context.active_object
    assert cube and cube.type == "MESH" and len(cube.data.polygons) == 6
    for _ in range(2):
        assert "FINISHED" in bpy.ops.object.mode_set(**values["tab"])
        print("Cube mode", cube.mode)
    assert cube.mode == "OBJECT"
    for chord, wanted in (("control+1", 24), ("control+2", 96)):
        assert "FINISHED" in bpy.ops.object.subdivision_set(**values[chord])
        obj = cube.evaluated_get(bpy.context.evaluated_depsgraph_get())
        assert len(obj.data.polygons) == wanted
        print("Evaluated faces", wanted)
    assert len(cube.data.polygons) == 6 and len(cube.modifiers) == 1
    print("PASS on unsaved startup geometry. No desktop events.")


if __name__ == "__main__":
    if "--" in sys.argv and "--factory-startup" in sys.argv:
        check(json.loads(sys.argv[-1]))
    elif len(sys.argv) == 2:
        driver(sys.argv[1])
    else:
        raise SystemExit(__doc__)
