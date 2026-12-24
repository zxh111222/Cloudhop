"""Offline paired text and instant-command benchmark. No model, network or screen access.

Install tiktoken==0.14.0 separately and populate its o200k_base cache before
disconnecting. Pass a checkout of Freefall 88520b2 as --reference.
"""

import argparse
import statistics
import sys
import timeit
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", required=True, type=Path)
    args = parser.parse_args()
    for root in (Path(__file__).resolve().parents[1], args.reference.resolve()):
        sys.path.insert(0, str(root / "src"))
    if not (args.reference / "src/freefall/brain/prompt.py").is_file():
        parser.error("Missing reference source tree")
    import tiktoken
    from freefall import instant as original
    from freefall.brain import prompt as baseline
    from freefall.elements import parse_table as original_table
    from skydive import instant
    from skydive.brain import aim, prompt
    from skydive.brain.economy import compact_prompt, prompt_rows
    from skydive.elements import parse_table
    from skydive.identity import named_prompt
    from skydive.types import Frame

    enc = tiktoken.get_encoding("o200k_base")
    frame = Frame(b"", 1280, 800, 0)
    fields = [
        dict(n=i, role="AXButton", title=f"项目 {i}", x=10 + i % 10 * 124, y=i // 10 * 48, w=78, h=25)
        for i in range(1, 151)
    ]
    fields[148]["title"] = "导出为 PDF"
    fields[149]["layer"] = "sheet"
    data = dict(frame=[1280, 800], frame_seq=1, table="test", elements=fields)
    print("Text tokens (o200k_base), first turn, no images, no chat wrappers")
    for case, guide, count, task in [
        ("screen", False, 0, "在访达中找到今天修改的文稿"),
        ("app-24", False, 24, "打开项目 12 并显示详情"),
        ("app-150", False, 150, "找到导出为 PDF"),
        ("guide", True, 0, "告诉我如何添加书签"),
        ("sequence", False, 0, "每轮看清当前目标，点击同名按钮，直到显示练习完成就停。"),
    ]:
        opts = dict(
            guide=guide,
            language="zh",
            draw=True,
            draw_visible=True,
            elements=bool(count),
            platform="macos",
            app_client=True,
        )
        common = dict(task=task, frame=frame, turn=1, max_turns=25, held="none", confirmed=[], feedback=[], guide=guide)
        sample = {**data, "elements": fields[:count]}
        old, new = original_table(sample), parse_table(sample)
        rows, cut = prompt_rows(new, task, "pixels", True)
        if count == 150:
            assert any(r.startswith("#149 ") for r in rows)
            assert any(r.startswith("#150 ") for r in rows)
        a = (
            baseline.system_prompt(**opts),
            baseline.build_context(**common, elements=old.lines() or None, elements_truncated=old.truncated),
        )
        # Keep the original four common-capability samples for comparison.
        # The fifth includes both extra instructions of a paired Mac in Drive.
        system = compact_prompt(**opts)
        if case == "sequence":
            assert aim.click_sequence(task)
            system += "\n" + aim.INSTRUCTION + "\n" + aim.SEQUENCE_HINT
        b = (
            named_prompt(system, "云跃"),
            prompt.build_context(**common, elements=rows, elements_truncated=cut),
        )
        before, after = [sum(len(enc.encode_ordinary(m)) for m in pair) for pair in (a, b)]
        print(f"{case:9} {before:5} -> {after:5}  saved {(1 - after / before):.1%}  rows {count} -> {len(rows or [])}")

    en = ["scroll down", "scroll up", "page down", "page up", "next tab", "previous tab", "right click", "double click"]
    zh = ["向下滚动", "向上滚动", "下一页", "上一页", "下一个标签页", "上一个标签页", "右键", "双击"]
    for phrases in (en, zh):
        for name, lib in [("Freefall", original), ("Cloudhop", instant)]:

            def run(lib=lib, phrases=phrases):
                return [lib.match(t, platform="macos", app="Safari") for t in phrases]

            intents = run()
            if name == "Cloudhop" or phrases == en:
                for match, english in zip(intents, en):
                    assert match
                    assert lib.plan(match, 1280, 800, (400, 300)) == original.plan(
                        original.match(english), 1280, 800, (400, 300)
                    )
            times = timeit.repeat(run, number=2000, repeat=11)
            us = statistics.median(times) * 1e6 / (2000 * len(phrases))
            print(
                f"{'EN' if phrases == en else 'ZH'} {name:9} local {sum(map(bool, intents))}/{len(phrases)}  {us:.3f} µs/match"
            )


if __name__ == "__main__":
    main()
