"""Per-task accounting for the paired Mac client. No command text is stored."""

from dataclasses import dataclass

from ..commands import MUTATING

# A hold alone is not evidence that the request was carried out.
_ACTIONS = MUTATING - {"hold"}
_INSPECT = {"inspect", "note", "task", "wait"}
_NEXT = (
    "Check the newest full screen against the goal. Zooms and notes do not perform actions. "
    "Use a verified target for the next necessary step, or ask one precise question with say and stop. "
    "Never guess a target or repeat a completed step."
)
_STALE = (
    "The target changed. The rejected line was not posted. Re-locate it in the new full frame. "
    "Do not reuse stale coordinates or repeat earlier changes. Click a verified button directly, "
    "without a preliminary move. For a straight drag use drag X1 Y1 X2 Y2 "
    "in one command instead of separate hold/move/release lines."
)


@dataclass
class TaskProgress:
    limit: int
    actions: int = 0
    last_action_turn: int = 0
    last_credit: int = 0
    inspection_turns: int = 0
    stale: bool = False

    def acknowledged(self, verb: str, turn: int):
        if verb in _ACTIONS:
            self.actions += 1
            self.last_action_turn = turn
            self.stale = False

    def after_turn(self, brain, turn: int, changes: int | None):
        # Credit at most one round after an acknowledged action and a new
        # picture. Time limits, private scope and rejection limits still apply.
        if (
            self.last_action_turn == turn
            and self.last_credit < turn
            and not brain._refused_turn
            and changes is not None
            and brain.ring.changes > changes
            and brain.cfg.max_turns < self.limit
        ):
            self.last_credit = turn
            brain.cfg.max_turns += 1
        if brain._refused_turn or "inspect" not in brain._turn_verbs or not brain._turn_verbs <= _INSPECT:
            self.inspection_turns = 0
            return
        self.inspection_turns += 1
        if self.inspection_turns >= 2:
            brain.feedback.append(_NEXT)

    def rejected_target(self, feedback: list[str]):
        self.stale = True
        feedback.append(_STALE)

    def status(self) -> str:
        if self.actions:
            return f"当前任务还在执行，已收到 {self.actions} 次操作成功的回执。"
        return "正在处理当前任务，还没有已确认的操作。"

    def failure(self, status: str) -> str | None:
        if status not in ("max_turns", "stuck", "timeout"):
            return None
        prefix = f"已执行 {self.actions} 次操作，" if self.actions else "尚无已确认的操作，"
        if status == "timeout":
            return prefix + "任务超时，已停止。请先核对当前界面。"
        if self.stale:
            return prefix + "目标位置或画面持续变化，已停止。请让目标保持可见、静止后再继续。"
        if self.inspection_turns >= 2:
            return prefix + "多次查看画面后仍未定位下一步。请说明要操作的窗口或按钮。"
        if status == "max_turns":
            return prefix + "已到本次操作的轮数上限。请核对进度后再继续。"
        return prefix + "后续步骤被拒绝或反复没有进展，已停止。请核对当前界面。"
