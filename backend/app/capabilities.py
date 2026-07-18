"""能力注册表 + 编排器（Capability Registry + Orchestrator，阶段2 轻量能力抽象层）。

把需要 LLM 结构化输出的能力（目标抽取、防偏离检测、进度量化等）统一描述为
``Capability``，注册进 ``CAPABILITIES``，由 ``CapabilityOrchestrator`` 按需取用，
避免每条能力在各自路由里重复 prompt + tool_schema + parser 三件套。

声明式能力模型（A0 引入）：
- trigger                何时触发（'STREAM_END' | 'USER_INITIATED' | 'SCHEDULED'）
- precondition(ctx)      前置条件，false 则该轮跳过（如删除能力在无目标时跳过）
- build_system_prompt(ctx)  运行时拼装 system 指令（如删除能力注入当前目标标题）
- parse(result)          从 provider.function_call 的 result 提取结构化参数 dict
- side_effect(args, ctx) 把解析结果转换为 StructuredAction[]（不直接执行）

编排器 ``run``：筛 trigger 匹配 + precondition 通过的能力 → 合并 tool_schema 成
**一次** FC 调用（单次并行多工具）→ 按 tool 名路由 parse → 调 side_effect → 得
StructuredAction[] → 组装为 ``CapabilityResult``（drafts / intents）。
后续加能力前端零改动：注册一个新 Capability 即可，路由与前端都不动。
"""
import json
import logging
from dataclasses import dataclass, field
from typing import Callable, Dict, List, Optional

from pydantic import BaseModel, ValidationError

from app.schemas import BaseSchema
from app.schemas.goal import GoalCreate

logger = logging.getLogger(__name__)


@dataclass
class CapabilityContext:
    """一次编排运行的上下文（注入给 precondition / build_system_prompt / side_effect）。"""

    user_id: int = 0
    goal_titles: List[str] = field(default_factory=list)


class StructuredAction(BaseModel):
    """能力副作用的抽象载体；由编排器映射到响应字段。"""

    kind: str  # 'goal_draft' | 'delete_intent'


class GoalDraftAction(StructuredAction):
    kind: str = "goal_draft"
    goal: GoalCreate


class DeleteIntentAction(StructuredAction):
    kind: str = "delete_intent"
    goal_title: str


class Capability:
    """一个 LLM 结构化能力的定义、前置、提示拼装与副作用。"""

    def __init__(
        self,
        name: str,
        description: str,
        system_prompt: str,
        tool_schema: Dict,
        parse: Callable[[Dict], Optional[Dict]],
        trigger: str = "STREAM_END",
        precondition: Optional[Callable[["CapabilityContext"], bool]] = None,
        build_system_prompt: Optional[Callable[["CapabilityContext"], str]] = None,
        side_effect: Optional[Callable[[Dict, "CapabilityContext"], List[StructuredAction]]] = None,
        tool_choice: Optional[Dict] = None,
    ) -> None:
        self.name = name
        self.description = description
        self.system_prompt = system_prompt
        self.tool_schema = tool_schema
        self.parse = parse
        self.trigger = trigger
        # 缺省语义：无条件触发、用自身 system_prompt、无副作用
        self.precondition = precondition or (lambda _ctx: True)
        self.build_system_prompt = build_system_prompt or (lambda _ctx: self.system_prompt)
        self.side_effect = side_effect or (lambda _args, _ctx: [])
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


def _side_effect_extract_goal(args: Dict, ctx: CapabilityContext) -> List[StructuredAction]:
    """解析结果校验为 GoalCreate，产出目标草稿动作；校验失败静默丢弃。"""
    try:
        goal = GoalCreate(**args)
    except ValidationError:
        return []
    return [GoalDraftAction(goal=goal)]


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
            return json.loads(raw_args) if isinstance(raw_args, str) else raw_args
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


# ——— 聚合响应模型（A0）———

class DeleteIntentOut(BaseSchema):
    """删除意图（对齐前端 DeleteIntentItem.goalTitle）。"""

    goal_title: str


class CapabilityResult(BaseSchema):
    """能力聚合端点响应：drafts=目标草稿，intents=删除意图。空数组表示本轮无产出。"""

    drafts: List[GoalCreate] = []
    intents: List[DeleteIntentOut] = []


class CapabilityOrchestrator:
    """单次往返合并多能力的编排器（A0 核心）。

    流程：筛 trigger 匹配 → precondition 通过 → 合并 tool_schema → 一次 FC 调用
    （模型可在单次响应里并行调用多个工具）→ 逐个能力 parse → side_effect →
    汇总 StructuredAction[] 为 CapabilityResult。
    """

    async def run(
        self,
        trigger: str,
        content: str,
        history: List[Dict[str, str]],
        ctx: CapabilityContext,
    ) -> CapabilityResult:
        eligible = [c for c in CAPABILITIES.values() if c.trigger == trigger]
        eligible = [c for c in eligible if c.precondition(ctx)]
        if not eligible:
            return CapabilityResult()

        system_prompt = "\n\n".join(c.build_system_prompt(ctx) for c in eligible)
        messages: List[Dict[str, str]] = [{"role": "system", "content": system_prompt}]
        for item in history:
            role = "assistant" if item.get("role") == "ai" else item.get("role", "user")
            messages.append({"role": role, "content": item.get("content", "")})
        messages.append({"role": "user", "content": content})

        tools = [c.tool_schema for c in eligible]
        # 懒导入避免潜在的模块级循环依赖（get_provider 处于导入回环中）
        from app.services.llm import get_provider
        provider = get_provider()
        try:
            result = await provider.function_call(messages, tools)
        except Exception as exc:  # provider 不可用 / 调用异常：静默返回空，不打断前端
            logger.exception("capability orchestration failed")
            return CapabilityResult()

        drafts: List[GoalCreate] = []
        intents: List[DeleteIntentOut] = []
        for cap in eligible:
            args = cap.parse(result)
            if args is None:
                continue
            for action in cap.side_effect(args, ctx):
                if isinstance(action, GoalDraftAction):
                    drafts.append(action.goal)
                elif isinstance(action, DeleteIntentAction):
                    intents.append(DeleteIntentOut(goal_title=action.goal_title))
        return CapabilityResult(drafts=drafts, intents=intents)
