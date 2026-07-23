"""daily_review 能力（A1）：从对话中识别当日进展/心情，产出结构化日检视结语。

拆包自原 capabilities.py，逻辑逐行等价。A1 契约：只产结果进
CapabilityResult.reviews，不落库、不改世界。工具内联定义（不 import
tools.py），规避 app.services.llm 的模块级循环导入雷区。
"""
import json
from typing import Dict, List, Optional

from .base import (
    Capability,
    CapabilityContext,
    DailyReviewAction,
    StructuredAction,
    register,
)
from .parsing import _safe_json_loads


_DAILY_REVIEW_SYSTEM_PROMPT = (
    "你是 Starward（目标守护）App 的日检视引擎。"
    "你会收到一段用户与 AI 的对话。请判断用户是否在【描述今天的进展、状态或心情】。\n"
    "判定规则：\n"
    "1. 只有当用户明确谈及『今天做了什么 / 进展如何 / 现在的状态心情』时，才调用 daily_review 工具；"
    "纯提问、闲聊、未涉及当日进展的内容不要抽取。\n"
    "2. progress_text：用一两句凝练用户今日的进展。\n"
    "3. mood：从对话语气判断 good（积极）/ ok（平稳）/ low（低落）。\n"
    "4. blockers：如用户提到卡点/困难则填写，否则留空。\n"
    "5. 未涉及当日进展时，不要调用工具。"
)

_DAILY_REVIEW_TOOL: Dict = {
    "type": "function",
    "function": {
        "name": "daily_review",
        "description": "当用户在对话中描述今日进展、状态或心情时调用，产出结构化当日结语。",
        "parameters": {
            "type": "object",
            "properties": {
                "progress_text": {
                    "type": "string",
                    "description": "用户今日进展的凝练描述",
                },
                "mood": {
                    "type": "string",
                    "enum": ["good", "ok", "low"],
                    "description": "从对话语气判断的心情：good 积极 / ok 平稳 / low 低落",
                },
                "blockers": {
                    "type": "string",
                    "description": "用户提到的卡点/困难；无则留空",
                },
            },
            "required": ["progress_text", "mood"],
        },
    },
}


def _parse_daily_review(result: Dict) -> Optional[Dict]:
    """从 function_call 结果提取 daily_review 的参数 dict；无效返回 None。"""
    tool_calls = result.get("tool_calls") or []
    for tc in tool_calls:
        fn = tc.get("function") or {}
        if fn.get("name") != "daily_review":
            continue
        raw_args = fn.get("arguments") or "{}"
        try:
            return _safe_json_loads(raw_args)
        except json.JSONDecodeError:
            return None
    return None


def _side_effect_daily_review(args: Dict, ctx: CapabilityContext) -> List[StructuredAction]:
    """把日检视结果产出为 DailyReviewAction；缺 progress_text 静默丢弃。"""
    progress_text = args.get("progress_text")
    if not isinstance(progress_text, str) or not progress_text.strip():
        return []
    mood = args.get("mood") if args.get("mood") in ("good", "ok", "low") else "ok"
    blockers = args.get("blockers")
    return [
        DailyReviewAction(
            progress_text=progress_text.strip(),
            mood=mood,
            blockers=blockers.strip() if isinstance(blockers, str) else "",
        )
    ]


register(
    Capability(
        name="daily_review",
        description="从对话中识别当日进展/心情，产出结构化日检视结语",
        system_prompt=_DAILY_REVIEW_SYSTEM_PROMPT,
        tool_schema=_DAILY_REVIEW_TOOL,
        parse=_parse_daily_review,
        side_effect=_side_effect_daily_review,
    )
)
