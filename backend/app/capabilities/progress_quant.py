"""progress_quant 能力（A1）：评估对话中提及的某已存在目标的建议进度值。

拆包自原 capabilities.py，逻辑逐行等价。A1 契约：只产「进度建议意图」进
CapabilityResult.progress_suggestions，不自动改 Goal.progress（改世界须前端
二次确认，守住 A0 安全契约）。precondition=有目标才量化。
"""
import json
from typing import Dict, List, Optional

from .base import (
    Capability,
    CapabilityContext,
    ProgressSuggestionAction,
    StructuredAction,
    register,
)
from .parsing import _safe_json_loads


_PROGRESS_QUANT_SYSTEM_PROMPT = (
    "你是 Starward（目标守护）App 的进度量化引擎。"
    "你会收到一段对话，以及用户当前已存在目标的标题列表（goal_titles）。\n"
    "请判断对话中用户是否谈及某个【已存在目标】的推进情况，可据此评估其完成进度。\n"
    "判定规则：\n"
    "1. 只有当用户明确谈及某个已存在目标的推进/完成情况时，才调用 quantify_progress 工具；"
    "泛泛而谈、未指向具体目标、无进度信息的内容不要抽取。\n"
    "2. goal_title：从下方 goal_titles 列表选最匹配的一项原文返回。\n"
    "3. progress：综合对话给出该目标的建议完成度整数（0-100）。\n"
    "4. reason：一句话说明该进度的判断依据（可解释，禁止凭空编造）。\n"
    "5. 对话未指向任一已存在目标时，不要调用工具。"
)


def _build_progress_quant_system_prompt(ctx: CapabilityContext) -> str:
    """运行时把当前目标标题注入 system prompt，让量化指向具体目标。"""
    prompt = _PROGRESS_QUANT_SYSTEM_PROMPT
    if ctx.goal_titles:
        titles = "\n".join(f"- {t}" for t in ctx.goal_titles)
        prompt = prompt + f"\n\n当前已存在目标的标题列表（goal_titles）：\n{titles}"
    return prompt


def _precondition_progress_quant(ctx: CapabilityContext) -> bool:
    """无目标时进度量化无意义，直接跳过，省一次 LLM 调用。"""
    return bool(ctx.goal_titles)


_QUANTIFY_PROGRESS_TOOL: Dict = {
    "type": "function",
    "function": {
        "name": "quantify_progress",
        "description": "当用户谈及某个已存在目标的推进情况时调用，评估该目标的建议完成度。",
        "parameters": {
            "type": "object",
            "properties": {
                "goal_title": {
                    "type": "string",
                    "description": "被评估目标的精确标题，应与 goal_titles 列表中某一项一致",
                },
                "progress": {
                    "type": "integer",
                    "minimum": 0,
                    "maximum": 100,
                    "description": "该目标的建议完成度整数（0-100）",
                },
                "reason": {
                    "type": "string",
                    "description": "该进度判断的依据（可解释，禁止凭空编造）",
                },
            },
            "required": ["goal_title", "progress"],
        },
    },
}


def _parse_progress_quant(result: Dict) -> Optional[Dict]:
    """从 function_call 结果提取 quantify_progress 的参数 dict；无效返回 None。"""
    tool_calls = result.get("tool_calls") or []
    for tc in tool_calls:
        fn = tc.get("function") or {}
        if fn.get("name") != "quantify_progress":
            continue
        raw_args = fn.get("arguments") or "{}"
        try:
            return _safe_json_loads(raw_args)
        except json.JSONDecodeError:
            return None
    return None


def _side_effect_progress_quant(args: Dict, ctx: CapabilityContext) -> List[StructuredAction]:
    """把量化结果产出为 ProgressSuggestionAction；标题空或进度非法则丢弃，进度裁剪到 0-100。"""
    title = args.get("goal_title")
    if not isinstance(title, str) or not title.strip():
        return []
    raw = args.get("progress")
    if not isinstance(raw, (int, float)) or isinstance(raw, bool):
        return []
    progress = max(0, min(100, int(raw)))
    reason = args.get("reason")
    return [
        ProgressSuggestionAction(
            goal_title=title.strip(),
            progress=progress,
            reason=reason.strip() if isinstance(reason, str) else "",
        )
    ]


register(
    Capability(
        name="progress_quant",
        description="从对话中评估某已存在目标的建议进度值",
        system_prompt=_PROGRESS_QUANT_SYSTEM_PROMPT,
        tool_schema=_QUANTIFY_PROGRESS_TOOL,
        parse=_parse_progress_quant,
        precondition=_precondition_progress_quant,
        build_system_prompt=_build_progress_quant_system_prompt,
        side_effect=_side_effect_progress_quant,
    )
)
