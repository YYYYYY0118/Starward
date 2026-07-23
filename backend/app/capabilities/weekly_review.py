"""weekly_review 能力（#56 突破 A1）：周末主动触发，LLM 生成结构化周报。

拆包自原 capabilities.py，逻辑逐行等价。突破 A1 契约：该能力产出经端点直接
落库 WeeklyReport（周报为用户主动发起、可回溯查阅的周期性总结，故允许落库）。
仅 USER_INITIATED 触发，STREAM_END 不自动落库，守住「AI 不擅自改世界」底线。
投入趋势（investment_trend）因 Q8 无数据源，本期不产出，避免造数。
"""
import json
from typing import Dict, List, Optional

from .base import (
    Capability,
    CapabilityContext,
    StructuredAction,
    WeeklyReportAction,
    register,
)
from .parsing import _safe_json_loads


_WEEKLY_REVIEW_SYSTEM_PROMPT = (
    "你是 Starward（目标守护）App 的每周深检视引擎。"
    "你会收到用户本周的目标列表与进展摘要。请生成一份克制的周报。\n"
    "判定规则：\n"
    "1. completion_rate：综合各目标进度给出本周整体完成率整数（0-100），不虚高。\n"
    "2. summary：一两句本周概览，点出主推进与目标状态。\n"
    "3. gaps：本周暴露的差距或风险（如某目标停滞、进度偏低），没有则留空。\n"
    "4. next_week_plan：基于差距给出下周 1-3 条可执行建议。\n"
    "5. 用平实语言，不使用 emoji。"
)


def _build_weekly_review_system_prompt(ctx: CapabilityContext) -> str:
    """运行时注入目标标题列表，让周报基于真实目标数据。"""
    prompt = _WEEKLY_REVIEW_SYSTEM_PROMPT
    if ctx.goal_titles:
        titles = "\n".join(f"- {t}" for t in ctx.goal_titles)
        prompt = prompt + f"\n\n用户当前目标（标题）：\n{titles}"
    return prompt


def _precondition_weekly_review(ctx: CapabilityContext) -> bool:
    """无目标则周报无意义，直接跳过，省一次 LLM 调用。"""
    return bool(ctx.goal_titles)


_WEEKLY_REVIEW_TOOL: Dict = {
    "type": "function",
    "function": {
        "name": "weekly_review",
        "description": "周末深检视：基于本周目标进展生成结构化周报（完成率/差距/下周计划）。",
        "parameters": {
            "type": "object",
            "properties": {
                "completion_rate": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 100,
                    "description": "本周整体完成率整数（0-100）",
                },
                "summary": {
                    "type": "string",
                    "description": "本周概览，一两句",
                },
                "gaps": {
                    "type": "string",
                    "description": "本周差距或风险；无则留空",
                },
                "next_week_plan": {
                    "type": "string",
                    "description": "下周 1-3 条可执行建议",
                },
            },
            "required": ["completion_rate", "summary", "next_week_plan"],
        },
    },
}


def _parse_weekly_review(result: Dict) -> Optional[Dict]:
    """从 function_call 结果提取 weekly_review 的参数 dict；无效返回 None。"""
    tool_calls = result.get("tool_calls") or []
    for tc in tool_calls:
        fn = tc.get("function") or {}
        if fn.get("name") != "weekly_review":
            continue
        raw_args = fn.get("arguments") or "{}"
        try:
            return _safe_json_loads(raw_args)
        except json.JSONDecodeError:
            return None
    return None


def _side_effect_weekly_review(args: Dict, ctx: CapabilityContext) -> List[StructuredAction]:
    """把周报结果产出为 WeeklyReportAction；缺必填项或进度非法则丢弃，进度裁剪到 0-100。"""
    summary = args.get("summary")
    plan = args.get("next_week_plan")
    if not isinstance(summary, str) or not summary.strip():
        return []
    if not isinstance(plan, str) or not plan.strip():
        return []
    raw = args.get("completion_rate")
    if not isinstance(raw, (int, float)) or isinstance(raw, bool):
        return []
    completion_rate = max(0.0, min(100.0, float(raw)))
    gaps = args.get("gaps")
    return [
        WeeklyReportAction(
            completion_rate=completion_rate,
            summary=summary.strip(),
            gaps=gaps.strip() if isinstance(gaps, str) else "",
            next_week_plan=plan.strip(),
        )
    ]


register(
    Capability(
        name="weekly_review",
        description="周末深检视：生成结构化周报（完成率/差距/下周计划），突破 A1 落库",
        system_prompt=_WEEKLY_REVIEW_SYSTEM_PROMPT,
        tool_schema=_WEEKLY_REVIEW_TOOL,
        parse=_parse_weekly_review,
        precondition=_precondition_weekly_review,
        build_system_prompt=_build_weekly_review_system_prompt,
        side_effect=_side_effect_weekly_review,
        trigger="USER_INITIATED",
    )
)
