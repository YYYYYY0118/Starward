"""extract_goal 能力：从对话中识别明确目标，结构化为 GoalCreate 草稿。

拆包自原 capabilities.py，逻辑逐行等价。含槽位校验 _validate_goal_slots
（方向 A：short 不产里程碑；缺失项透出 clarifications 供前端反问补全）。
"""
import logging
from typing import Dict, List, Optional

from pydantic import ValidationError

from app.schemas.goal import GoalCreate

from .base import (
    Capability,
    CapabilityContext,
    Clarification,
    GoalDraftAction,
    StructuredAction,
    register,
)
from .parsing import _safe_json_loads

logger = logging.getLogger(__name__)


_EXTRACT_SYSTEM_PROMPT = (
    "你是 Starward（目标守护）App 的目标抽取引擎。"
    "你会收到一段用户与 AI 的对话。请判断对话中是否浮现了一个"
    "用户明确想要达成的具体目标。\n"
    "判定规则：\n"
    "1. 只有当用户清晰表达了『想要做成/达成某事』时，才调用 create_goal 工具；"
    "日常闲聊、吐槽、纯提问、未成形的想法不要抽取。\n"
    "2. type 归类：若目标是长期习惯 / 持续追求 / 无明确终点的志向 → 'long'；"
    "若是能在近期内（约 30 天内）完成的具体任务 → 'short'。\n"
    "3. polaris：用一句话提炼这个目标的『北极星』内核（它为什么重要）。\n"
    "4. milestones：仅【long】长期目标拆 2-4 个可执行的子步骤里程碑；"
    "【short】短期目标不要产出 milestones（用行动清单 today_task + due_days 倒计时即可）。\n"
    "5. 时间：start_date 用 ISO(YYYY-MM-DD)，用户没说开始就填今天；end_date 是目标达成日（long/short 都要尽量给，如『10 月前』→ 2026-10-31）。short 仍可给 due_days(剩余天数) 便于展示。\n"
    "6. plan：统一计划树，2-4 个节点，每个含 kind(title 必填)：\n"
    "   - kr：可量化关键结果，给 start_value/current_value(默认 0)/target_value/unit(如 '分'/'kg')，如『雅思总分 7.0(现 6.5)』。\n"
    "   - milestone：不可量化节点(如『报名考试』)，done 与否。\n"
    "   - cadence：节奏类行动，给 freq_per_week(如每周 3 次)。\n"
    "   weight 建议 0.1-1.0，多个节点总和≈1；不确定就留默认 1.0(前端等权)。\n"
    "7. 没有清晰目标时，不要调用工具，正常简短回应即可。\n"
    "8. 若某些关键信息用户尚未说明（如北极星内核、截止日、具体行动），"
    "不要凭空编造，先填已知项、未知项留空或省略；缺失项会在确认环节被反问补全。"
)

_CREATE_GOAL_TOOL: Dict = {
    "type": "function",
    "function": {
        "name": "create_goal",
        "description": "当用户对话中浮现一个明确想要达成的目标时调用，提取结构化目标信息。",
        "parameters": {
            "type": "object",
            "properties": {
                "title": {
                    "type": "string",
                    "description": "目标标题，简洁具体，如『每天晨跑 3 公里』",
                },
                "type": {
                    "type": "string",
                    "enum": ["long", "short"],
                    "description": "long=长期习惯/持续追求；short=近期内可完成的具体任务",
                },
                "polaris": {
                    "type": "string",
                    "description": "一句话北极星内核：这个目标为什么重要",
                },
                "milestones": {
                    "type": "array",
                    "description": "2-4 个可执行的子步骤",
                    "items": {
                        "type": "object",
                        "properties": {"title": {"type": "string"}},
                        "required": ["title"],
                    },
                },
                "due_days": {
                    "type": "integer",
                    "description": "short 目标的预计剩余天数（约 30 天内）；long 目标不填",
                },
                "start_date": {
                    "type": "string",
                    "description": "开始日期 ISO(YYYY-MM-DD)；用户没说开始就填今天",
                },
                "end_date": {
                    "type": "string",
                    "description": "目标达成日期 ISO(YYYY-MM-DD)，long/short 都尽量给",
                },
                "plan": {
                    "type": "array",
                    "description": "统一计划树 2-4 节点；kind=kr|milestone|cadence",
                    "items": {
                        "type": "object",
                        "properties": {
                            "kind": {"type": "string", "enum": ["kr", "milestone", "cadence"]},
                            "title": {"type": "string"},
                            "weight": {"type": "number", "description": "0.1-1.0，多节点总和≈1；默认 1.0"},
                            "start_value": {"type": "number"},
                            "current_value": {"type": "number"},
                            "target_value": {"type": "number"},
                            "unit": {"type": "string"},
                            "freq_per_week": {"type": "integer"}
                        },
                        "required": ["kind", "title"],
                    },
                },
            },
            "required": ["title", "type"],
        },
    },
}


def _parse_extract_goal(result: Dict) -> Optional[Dict]:
    """从 function_call 结果提取 create_goal 的参数 dict；无效返回 None。"""
    tool_calls = result.get("tool_calls") or []
    for tc in tool_calls:
        fn = tc.get("function") or {}
        if fn.get("name") != "create_goal":
            continue
        raw_args = fn.get("arguments") or "{}"
        return _safe_json_loads(raw_args)
    return None


def _validate_goal_slots(goal: GoalCreate) -> List[Clarification]:
    """按 type 校验目标草稿必填槽位，返回缺失信息澄清清单。

    规则与 SRS / 方向 A 对齐：
    - 所有目标必须有 polaris（北极星内核：为什么重要）。
    - short：需要时间边界（due_days 或 end_date）+ 可执行行动（plan）；
             不要求 milestones（SRS 定义短期无里程碑，已剥离）。
    - long：需要达成日（end_date）+ 执行骨架（plan 或 milestones 至少一个）。
    """
    missing: List[Clarification] = []

    if not (goal.polaris and goal.polaris.strip()):
        missing.append(Clarification(
            field="polaris",
            question="这个目标对你来说为什么重要？用一句话说说它的内核。",
            reason="北极星内核是后续防偏离守护的锚点。",
            input_type="textarea",
        ))

    if goal.type == "short":
        if goal.due_days is None and not goal.end_date:
            missing.append(Clarification(
                field="due_days",
                question="这个短期目标大概多久能完成？给我一个剩余天数或截止日。",
                input_type="number",
            ))
        if not goal.plan:
            missing.append(Clarification(
                field="plan",
                question="为了达成它，你打算具体做哪些事？列出 2-4 个行动。",
                input_type="textarea",
            ))
    else:  # long
        if not goal.end_date:
            missing.append(Clarification(
                field="end_date",
                question="这个长期目标大概什么时候算达成？给个大致的截止日。",
                input_type="date",
            ))
        if not goal.plan and not goal.milestones:
            missing.append(Clarification(
                field="milestones",
                question="可以把它拆成哪几个关键步骤或里程碑？2-4 个就行。",
                input_type="textarea",
            ))

    return missing


def _side_effect_extract_goal(args: Dict, ctx: CapabilityContext) -> List[StructuredAction]:
    """解析结果校验为 GoalCreate，产出目标草稿动作；校验失败静默丢弃。

    短期目标（short）按 SRS 定义不含里程碑，仅以行动清单 + due_days 倒计时
    表达，因此草稿阶段即剥离其 milestones，避免后续落库为死数据。
    产出草稿时附上槽位校验澄清清单（clarifications），供前端反问补全缺失信息。
    """
    try:
        goal = GoalCreate(**args)
    except ValidationError:
        # 兜底：截断常发生在 plan/milestones 等嵌套结构，逐层剥离重试，
        # 避免单个残缺子项导致整条目标草稿被静默丢弃。
        salvaged = dict(args)
        recovered = False
        for drop_key in ("plan", "milestones", "current_actions"):
            if drop_key in salvaged:
                cand = {k: v for k, v in salvaged.items() if k != drop_key}
                try:
                    goal = GoalCreate(**cand)
                    recovered = True
                    break
                except ValidationError:
                    continue
        if not recovered:
            logger.warning("extract_goal 解析结果校验失败，已丢弃草稿: %s", str(args)[:200])
            return []
    if goal.type == "short":
        goal.milestones = []
    clarifications = _validate_goal_slots(goal)
    return [GoalDraftAction(goal=goal, clarifications=clarifications)]


register(
    Capability(
        name="extract_goal",
        description="从对话中识别明确目标，结构化为 GoalCreate 草稿",
        system_prompt=_EXTRACT_SYSTEM_PROMPT,
        tool_schema=_CREATE_GOAL_TOOL,
        parse=_parse_extract_goal,
        side_effect=_side_effect_extract_goal,
    )
)
