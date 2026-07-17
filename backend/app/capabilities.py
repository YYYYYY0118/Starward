"""能力注册表（Capability Registry，阶段2 轻量能力抽象层）。

把需要 LLM 结构化输出的能力（目标抽取、防偏离检测、进度量化等）统一描述为
``Capability``，注册进 ``CAPABILITIES``，由路由/编排器按需取用，避免每条能力
在各自路由里重复 prompt + tool_schema + parser 三件套。

每个 Capability 由四部分组成：
- system_prompt：该能力的专属 system 指令
- tool_schema：    Function Calling 的工具定义（OpenAI 兼容）
- tool_choice：    可选，强制模型调用某工具（None=不强制，走 auto）
- parse：          从 provider.function_call 的 result 提取结构化参数 dict；
                   返回 None 表示该轮无有效结构化输出（如纯闲聊/工具未调用）

路由层负责把 parse 得到的 dict 用对应 Pydantic schema 校验落库。
"""
import json
from typing import Callable, Dict, Optional


class Capability:
    """一个 LLM 结构化能力的定义与解析器。"""

    def __init__(
        self,
        name: str,
        description: str,
        system_prompt: str,
        tool_schema: Dict,
        parse: Callable[[Dict], Optional[Dict]],
        tool_choice: Optional[Dict] = None,
    ) -> None:
        self.name = name
        self.description = description
        self.system_prompt = system_prompt
        self.tool_schema = tool_schema
        self.parse = parse
        self.tool_choice = tool_choice


CAPABILITIES: Dict[str, Capability] = {}


def register(cap: Capability) -> None:
    """注册一个能力到全局表。重复注册同名会覆盖。"""
    CAPABILITIES[cap.name] = cap


def get_capability(name: str) -> Optional[Capability]:
    """按名称取能力；未注册返回 None。"""
    return CAPABILITIES.get(name)


# ——— extract_goal 能力 ———

_EXTRACT_SYSTEM_PROMPT = (
    "你是 GoalKeeper（目标守护）App 的目标抽取引擎。"
    "你会收到一段用户与 AI 的对话。请判断对话中是否浮现了一个"
    "用户明确想要达成的具体目标。\n"
    "判定规则：\n"
    "1. 只有当用户清晰表达了『想要做成/达成某事』时，才调用 create_goal 工具；"
    "日常闲聊、吐槽、纯提问、未成形的想法不要抽取。\n"
    "2. type 归类：若目标是长期习惯 / 持续追求 / 无明确终点的志向 → 'long'；"
    "若是能在近期内（约 30 天内）完成的具体任务 → 'short'。\n"
    "3. polaris：用一句话提炼这个目标的『北极星』内核（它为什么重要）。\n"
    "4. milestones：拆 2-4 个可执行的子步骤。\n"
    "5. 若是 short 目标且有大致期限，给出 due_days 估算；long 目标不要填。\n"
    "6. 没有清晰目标时，不要调用工具，正常简短回应即可。"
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
                    "description": "short 目标的预计完成天数（约 30 天内）；long 目标不填",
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
        try:
            return json.loads(raw_args) if isinstance(raw_args, str) else raw_args
        except json.JSONDecodeError:
            return None
    return None


register(
    Capability(
        name="extract_goal",
        description="从对话中识别明确目标，结构化为 GoalCreate 草稿",
        system_prompt=_EXTRACT_SYSTEM_PROMPT,
        tool_schema=_CREATE_GOAL_TOOL,
        parse=_parse_extract_goal,
    )
)


# ——— delete_goal 能力 ———
# 识别「删除/去掉某个已存在目标」的意图，从对话中抽取用户想删的目标名称。
# 破坏性操作：仅抽取意图与名称，真正删除由前端二次确认后调用 DELETE /api/goals/{id}。

_DELETE_SYSTEM_PROMPT = (
    "你是 GoalKeeper（目标守护）App 的删除意图识别引擎。"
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
            return json.loads(raw_args) if isinstance(raw_args, str) else raw_args
        except json.JSONDecodeError:
            return None
    return None


register(
    Capability(
        name="delete_goal",
        description="从对话中识别删除意图，抽取目标精确标题",
        system_prompt=_DELETE_SYSTEM_PROMPT,
        tool_schema=_DELETE_GOAL_TOOL,
        parse=_parse_delete_goal,
    )
)
