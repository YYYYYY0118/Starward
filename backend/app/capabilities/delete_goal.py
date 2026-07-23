"""delete_goal 能力：识别「删除/去掉某个已存在目标」的意图并抽取目标名称。

拆包自原 capabilities.py，逻辑逐行等价。破坏性操作：仅抽取意图与名称，
真正删除由前端二次确认后调用 DELETE /api/goals/{id}。
"""
import json
from typing import Dict, List, Optional

from .base import (
    Capability,
    CapabilityContext,
    DeleteIntentAction,
    StructuredAction,
    register,
)
from .parsing import _safe_json_loads


_DELETE_SYSTEM_PROMPT = (
    "你是 Starward（目标守护）App 的删除意图识别引擎。"
    "你会收到一段对话，以及用户当前已存在目标的标题列表（goal_titles）。\n"
    "请判断用户是否明确表达了想【删除 / 去掉 / 移除 / 不要了】某个已存在目标。\n"
    "判定规则：\n"
    "1. 只有在用户清晰表达了要删除某个具体目标时，才调用 delete_goal 工具；"
    "日常闲聊、吐槽、纯提问、犹豫不决不要抽取。\n"
    "2. goal_title：返回用户想删除的那个目标的【精确标题】。"
    "优先从下方 goal_titles 列表里选最匹配的一项原文返回；"
    "若用户口述的名称与列表项不完全一致，请映射到列表中最相近的标题原文。\n"
    "3. 用户未明确指向某个目标（如只说『我想删掉一些目标』但没指名）时，不要调用工具，正常回应即可。\n"
    "4. 没有删除意图时，不要调用工具。"
)


def _build_delete_system_prompt(ctx: CapabilityContext) -> str:
    """运行时把当前目标标题注入 system prompt，提升标题匹配精度。"""
    prompt = _DELETE_SYSTEM_PROMPT
    if ctx.goal_titles:
        titles = "\n".join(f"- {t}" for t in ctx.goal_titles)
        prompt = prompt + f"\n\n当前已存在目标的标题列表（goal_titles）：\n{titles}"
    return prompt


def _precondition_delete_goal(ctx: CapabilityContext) -> bool:
    """无目标时删除意图无意义，直接跳过，省一次 LLM 调用。"""
    return bool(ctx.goal_titles)


_DELETE_GOAL_TOOL: Dict = {
    "type": "function",
    "function": {
        "name": "delete_goal",
        "description": "当用户明确想删除某个已存在目标时调用，提取该目标的精确标题。",
        "parameters": {
            "type": "object",
            "properties": {
                "goal_title": {
                    "type": "string",
                    "description": "用户想删除的目标的精确标题，应与 goal_titles 列表中的某一项一致",
                },
            },
            "required": ["goal_title"],
        },
    },
}


def _parse_delete_goal(result: Dict) -> Optional[Dict]:
    """从 function_call 结果提取 delete_goal 的参数 dict；无效返回 None。"""
    tool_calls = result.get("tool_calls") or []
    for tc in tool_calls:
        fn = tc.get("function") or {}
        if fn.get("name") != "delete_goal":
            continue
        raw_args = fn.get("arguments") or "{}"
        try:
            return _safe_json_loads(raw_args)
        except json.JSONDecodeError:
            return None
    return None


def _side_effect_delete_goal(args: Dict, ctx: CapabilityContext) -> List[StructuredAction]:
    """把解析出的目标标题产出为删除意图动作；空标题静默丢弃。"""
    title = args.get("goal_title")
    if not isinstance(title, str) or not title.strip():
        return []
    return [DeleteIntentAction(goal_title=title.strip())]


register(
    Capability(
        name="delete_goal",
        description="从对话中识别删除意图，抽取目标精确标题",
        system_prompt=_DELETE_SYSTEM_PROMPT,
        tool_schema=_DELETE_GOAL_TOOL,
        parse=_parse_delete_goal,
        precondition=_precondition_delete_goal,
        build_system_prompt=_build_delete_system_prompt,
        side_effect=_side_effect_delete_goal,
    )
)
