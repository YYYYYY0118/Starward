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
import asyncio
import json
import logging
import re
from dataclasses import dataclass, field
from typing import Callable, Dict, List, Optional

import httpx
from pydantic import BaseModel, ValidationError

from app.schemas import BaseSchema
from app.schemas.goal import GoalCreate
from app.services.llm.tracing import span

logger = logging.getLogger(__name__)


# —— LLM tool_call arguments 容错解析 ——
# 模型生成长 JSON 时极易出现截断（字符串未闭合）、多余括号、尾逗号等
# 瑕疵；此前用严格 json.loads，任何错误都静默 return None 导致草稿被丢弃、
# 目标卡永不出现且无日志。这里改为「尽力修复 + 打 warning」，把可恢复的
# 畸形输入转成合法 dict，救回大部分本应产出的草稿。
def _extract_first_balanced(s: str) -> Optional[str]:
    """切出文本里第一个配平的大括号对象（处理多余括号/尾部残余）。

    从首个 '{' 起按括号深度走到 depth 归零，返回该子串；找不到配平对象返回 None。
    字符串内的括号/转义均会被正确忽略。
    """
    start = s.find('{')
    if start < 0:
        return None
    depth = 0
    in_str = False
    esc = False
    for i in range(start, len(s)):
        c = s[i]
        if esc:
            esc = False
            continue
        if c == '\\' and in_str:
            esc = True
            continue
        if c == '"':
            in_str = not in_str
            continue
        if in_str:
            continue
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0:
                return s[start:i + 1]
    return None


def _close_brackets(s: str) -> str:
    """逆序闭合未闭合括号，并补闭合可能被截断的字符串、去掉尾逗号。"""
    s = re.sub(r',\s*$', '', s.strip())
    stack: List[str] = []
    in_str = False
    esc = False
    for c in s:
        if esc:
            esc = False
            continue
        if c == '\\' and in_str:
            esc = True
            continue
        if c == '"':
            in_str = not in_str
            continue
        if in_str:
            continue
        if c in '[{':
            stack.append(c)
        elif c in ']}':
            if stack:
                stack.pop()
    closing = ''
    if in_str:
        closing += '"'
    closing += ''.join(']' if b == '[' else '}' for b in reversed(stack))
    return s + closing


def _recover_truncated(s: str) -> Optional[str]:
    """尽力修复被截断的 JSON 文本（模型输出被 max_tokens/推理截断）。

    1) 仅缺闭合括号：直接逆序补上；
    2) 截断发生在某嵌套字段值中间：从右到左逐层在逗号处丢弃尾部，
       取首个能解析出合法 JSON 的片段——避免“只切一刀”漏掉更外层结构，
       导致内层字段残缺（如 plan 节点丢了 title 触发校验失败）；
    3) 退路：取首个配平对象。
    """
    s = s.strip()
    s = re.sub(r',\s*$', '', s)
    # 1) 仅缺闭合括号
    candidate = _close_brackets(s)
    try:
        json.loads(candidate)
        return candidate
    except json.JSONDecodeError:
        pass
    # 2) 截断发生在嵌套字段值中间：从右到左逐逗号尝试
    comma_positions = [m.start() for m in re.finditer(r',', s)]
    for pos in reversed(comma_positions):
        cand = _close_brackets(s[:pos])
        try:
            json.loads(cand)
            return cand
        except json.JSONDecodeError:
            continue
    # 3) 退路：首个配平对象
    return _extract_first_balanced(s)


def _safe_json_loads(raw: object) -> Optional[Dict]:
    """容错解析 tool_call arguments：严格 → 配平提取 → 截断修复。

    返回解析后的 dict；全失败返回 None（但会打 warning，不再静默）。
    raw 已是 dict 则原样返回；非字符串/空串返回 None。
    """
    if isinstance(raw, dict):
        return raw
    if not isinstance(raw, str) or raw.strip() == '':
        return None
    s = raw.strip()
    # 1) 严格解析
    try:
        return json.loads(s)
    except json.JSONDecodeError:
        pass
    # 2) 配平提取（处理多余括号 / 尾部残余）
    balanced = _extract_first_balanced(s)
    if balanced is not None and balanced != s:
        try:
            return json.loads(balanced)
        except json.JSONDecodeError:
            pass
    # 3) 截断修复（处理模型输出被截断）
    recovered = _recover_truncated(s)
    if recovered is not None:
        logger.warning(
            "能力抽取 arguments 经容错修复后解析成功（原 JSON 非法，可能模型输出截断）：%s",
            raw[:160],
        )
        return json.loads(recovered)
    logger.warning(
        "能力抽取 arguments JSON 解析失败，草稿被丢弃：%s", raw[:160]
    )
    return None


# 共享输出风格约束（A 方案：软约束，禁用 emoji）。
# 在 Orchestrator.run() 拼装 system 指令时统一注入，所有 LLM 能力一次覆盖。
_STYLE_RULES = (
    "【输出风格】\n"
    "- 回复中不要使用任何 emoji 或表情符号（如 🌟 ⭐ 💡 ✨ 🎯 🚀 等），保持纯文本。\n"
    "- 用平实、克制的语言组织内容，避免花哨装饰。"
)


@dataclass
class CapabilityContext:
    """一次编排运行的上下文（注入给 precondition / build_system_prompt / side_effect）。"""

    user_id: int = 0
    goal_titles: List[str] = field(default_factory=list)


class StructuredAction(BaseModel):
    """能力副作用的抽象载体；由编排器映射到响应字段。"""

    kind: str  # 'goal_draft' | 'delete_intent'


class Clarification(BaseSchema):
    """目标草稿缺失信息的一次澄清请求，供前端反问补全。

    与 SRS / 方向 A 对齐：按目标 type 校验必填槽位，缺什么问什么，
    避免 LLM 一次性脑补出不准的目标。
    """

    field: str  # 缺失字段名，如 'polaris' / 'due_days' / 'plan' / 'end_date'
    question: str  # 向用户提出的具体问题
    reason: str = ""  # 为什么需要该信息（可选，前端可展示）
    input_type: str = "text"  # 前端渲染控件提示：text|number|date|select|textarea


class GoalDraftAction(StructuredAction):
    kind: str = "goal_draft"
    goal: GoalCreate
    clarifications: List[Clarification] = []


class DeleteIntentAction(StructuredAction):
    kind: str = "delete_intent"
    goal_title: str


class DailyReviewAction(StructuredAction):
    kind: str = "daily_review"
    progress_text: str
    mood: str = "ok"
    blockers: str = ""


class ProgressSuggestionAction(StructuredAction):
    kind: str = "progress_suggestion"
    goal_title: str
    progress: int
    reason: str = ""


class DeviationAction(StructuredAction):
    """偏离检测结果（规则引擎产出，可安全落库，非 LLM 越权）。"""

    kind: str = "deviation"
    goal_id: int
    deviation_type: str  # 'lag' | 'stagnant' | 'starving' | 'silent'
    severity: str = "mid"  # 'low' | 'mid' | 'high'
    message: str = ""
    # 仅 lag 有：时间脊柱"应到"百分比 0-100；无日期/非 lag 为 None
    expected_progress: Optional[float] = None
    # 仅 lag 有：实际加权进度 0-100
    actual_progress: Optional[float] = None


class WeeklyReportAction(StructuredAction):
    """周报产出（突破 A1：LLM 生成、允许直接落库，而非仅产意图）。"""

    kind: str = "weekly_report"
    completion_rate: float = 0.0  # 0-100
    summary: str = ""
    gaps: str = ""
    next_week_plan: str = ""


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
        compute: Optional[Callable[["CapabilityContext"], "List[StructuredAction]"]] = None,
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
        # compute 型能力（规则引擎，不调 LLM）：存在则绕过 provider.function_call
        self.compute = compute
        self.is_llm = compute is None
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


# ——— delete_goal 能力 ———
# 识别「删除/去掉某个已存在目标」的意图，从对话中抽取用户想删的目标名称。
# 破坏性操作：仅抽取意图与名称，真正删除由前端二次确认后调用 DELETE /api/goals/{id}。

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


# ——— daily_review 能力（A1）———
# 日检视收星：对话中用户描述当日进展/心情/卡点时，产出结构化当日结语。
# A1 契约：只产结果进 CapabilityResult.reviews，不落库、不改世界（后续 P2 前端消费时再接 /checkin）。
# 工具内联定义（不 import tools.py），规避 app.services.llm 的模块级循环导入雷区。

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


# ——— progress_quant 能力（A1）———
# 进度量化：对话中用户提及某目标的推进情况时，评估该目标的建议进度值（0-100）。
# A1 契约：只产「进度建议意图」进 CapabilityResult.progress_suggestions，不自动改 Goal.progress
# （改世界须前端二次确认，守住 A0 安全契约）。precondition=有目标才量化。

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


# ——— weekly_review 能力（#56 突破 A1）———
# 每周深检视：用户在周末首次打开时主动触发（USER_INITIATED），由 LLM 基于本周目标
# 进展/偏离生成结构化周报（完成率/差距/下周计划）。
# 突破 A1 契约：该能力产出经端点直接落库 WeeklyReport（A1 原约定 LLM 产出只进内存
# CapabilityResult、不落库；周报为用户主动发起、可回溯查阅的周期性总结，故允许落库）。
# 仅 USER_INITIATED 触发，STREAM_END 不自动落库，守住「AI 不擅自改世界」底线。
# 投入趋势（investment_trend）因 Q8 无数据源，本期不产出，避免造数。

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


# ——— 聚合响应模型（A0）———

class DeleteIntentOut(BaseSchema):
    """删除意图（对齐前端 DeleteIntentItem.goalTitle）。"""

    goal_title: str


class DailyReviewOut(BaseSchema):
    """日检视结语（A1；前端暂不消费，进响应 + trace 可观测）。"""

    progress_text: str
    mood: str = "ok"
    blockers: str = ""


class ProgressSuggestionOut(BaseSchema):
    """进度量化建议（A1；只产建议不改世界，后续前端确认后再改 Goal.progress）。"""

    goal_title: str
    progress: int
    reason: str = ""


class DeviationOut(BaseSchema):
    """偏离检测结果（对外响应；也可落 Alert 表供通知/历史）。"""

    goal_id: int
    deviation_type: str
    severity: str
    message: str
    expected_progress: Optional[float] = None
    actual_progress: Optional[float] = None


class WeeklyReportOut(BaseSchema):
    """周报产出（突破 A1；经端点落库 WeeklyReport。投入趋势因 Q8 无数据源未含）。"""

    completion_rate: float = 0.0
    summary: str = ""
    gaps: str = ""
    next_week_plan: str = ""


class WeeklyReportResponse(BaseSchema):
    """周报对外响应（端点返回，含落库后的 id/week_start/created_at）。"""

    id: int
    week_start: str
    completion_rate: float = 0.0
    summary: str = ""
    gaps: str = ""
    next_week_plan: str = ""
    created_at: str = ""


class CapabilityResult(BaseSchema):
    """能力聚合端点响应。空数组表示本轮该类无产出。

    A0：drafts=目标草稿，intents=删除意图（前端确认后落库/删除）。
    A1：reviews=日检视结语，progress_suggestions=进度量化建议（前端暂不消费，可观测）。
    """

    drafts: List[GoalCreate] = []
    intents: List[DeleteIntentOut] = []
    reviews: List[DailyReviewOut] = []
    progress_suggestions: List[ProgressSuggestionOut] = []
    weekly_reports: List[WeeklyReportOut] = []
    clarifications: List[Clarification] = []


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

        system_prompt = _STYLE_RULES + "\n\n" + "\n\n".join(
            c.build_system_prompt(ctx) for c in eligible
        )
        messages: List[Dict[str, str]] = [{"role": "system", "content": system_prompt}]
        for item in history:
            role = "assistant" if item.get("role") == "ai" else item.get("role", "user")
            messages.append({"role": role, "content": item.get("content", "")})
        messages.append({"role": "user", "content": content})

        tools = [c.tool_schema for c in eligible]
        # 懒导入避免潜在的模块级循环依赖（get_provider 处于导入回环中）
        from app.services.llm import get_provider, ProviderUnavailableError
        provider = get_provider()
        cap_names = ",".join(c.name for c in eligible)
        try:
            async with span(
                name=f"capability:{cap_names}",
                kind="capability",
                user_id=ctx.user_id,
                model=provider.model,
            ) as s:
                s.set_input(messages=messages, tools=tools)
                result = await provider.function_call(messages, tools)
                s.set_output(raw=result)
                s.set_metrics(usage=result.get("usage"))
        except ProviderUnavailableError as exc:
            # LLM 不可用（key 未配置 / 鉴权失败）：预期内降级，warning 不打 traceback
            logger.warning("LLM 不可用，能力聚合走空结果兜底：%s", exc)
            return CapabilityResult()
        except httpx.HTTPError as exc:
            # 网络/传输层或 HTTP 状态错误（限流、超时、服务端 5xx、读中断等）：
            # 外部服务调用失败属预期范畴，warning 即可，不打 traceback 噪声
            logger.warning(
                "能力聚合调用外部 LLM 失败（网络/HTTP 层），走空结果兜底：%s: %s",
                type(exc).__name__, exc,
            )
            return CapabilityResult()
        except Exception as exc:
            # 其它未预期调用异常：保留完整堆栈便于排查，仍返回空结果
            logger.exception("capability orchestration failed")
            return CapabilityResult()

        drafts: List[GoalCreate] = []
        intents: List[DeleteIntentOut] = []
        reviews: List[DailyReviewOut] = []
        progress_suggestions: List[ProgressSuggestionOut] = []
        weekly_reports: List[WeeklyReportOut] = []
        clarifications: List[Clarification] = []
        for cap in eligible:
            args = cap.parse(result)
            if args is None:
                continue
            try:
                actions = cap.side_effect(args, ctx)
            except ValidationError as exc:
                # 单条能力 side_effect 因（容错修复后的）参数结构异常而校验失败：
                # 记 warning 并跳过该能力，避免整条路由 500，其余能力不受影响。
                logger.warning(
                    "能力 %s 的 side_effect 校验失败，跳过：%s", cap.name, exc
                )
                continue
            except Exception as exc:  # 其它未预期异常：保留堆栈，仍只跳过该能力
                logger.exception("能力 %s 的 side_effect 执行失败，跳过", cap.name)
                continue
            for action in actions:
                if isinstance(action, GoalDraftAction):
                    drafts.append(action.goal)
                    clarifications.extend(action.clarifications)
                elif isinstance(action, DeleteIntentAction):
                    intents.append(DeleteIntentOut(goal_title=action.goal_title))
                elif isinstance(action, DailyReviewAction):
                    reviews.append(DailyReviewOut(
                        progress_text=action.progress_text,
                        mood=action.mood,
                        blockers=action.blockers,
                    ))
                elif isinstance(action, ProgressSuggestionAction):
                    progress_suggestions.append(ProgressSuggestionOut(
                        goal_title=action.goal_title,
                        progress=action.progress,
                        reason=action.reason,
                    ))
                elif isinstance(action, WeeklyReportAction):
                    weekly_reports.append(WeeklyReportOut(
                        completion_rate=action.completion_rate,
                        summary=action.summary,
                        gaps=action.gaps,
                        next_week_plan=action.next_week_plan,
                    ))
        return CapabilityResult(
            drafts=drafts,
            intents=intents,
            reviews=reviews,
            progress_suggestions=progress_suggestions,
            weekly_reports=weekly_reports,
            clarifications=clarifications,
        )

    async def run_compute(self, trigger: str, ctx: CapabilityContext) -> List[StructuredAction]:
        """只跑 compute 型能力（规则引擎，不调 LLM），返回 StructuredAction[]。

        供 SCHEDULED/数据驱动能力（如 deviation_detect）使用；与 run() 的 LLM
        合并路径互不干扰，现有 STREAM_END 能力零影响。
        """
        actions: List[StructuredAction] = []
        for cap in CAPABILITIES.values():
            if cap.trigger != trigger or not cap.compute:
                continue
            if not cap.precondition(ctx):
                continue
            result = cap.compute(ctx)
            if asyncio.iscoroutine(result):
                result = await result
            actions.extend(result or [])
        return actions


# ——— deviation_detect 能力（B 防偏离引擎，规则型，不调 LLM）———
# 基于目标数据（due_days/end_date/progress/milestones/checkins）检测偏离：
# 滞后(lag)/停滞(stagnant)/饥饿(starving)。失联(silent)缺 last_active 数据源暂不做。
# 规则引擎产出 DeviationAction，由端点落 Alert 表（客观数据判断，安全落库）。
# trigger=SCHEDULED（数据驱动），Orchestrator.run_compute 仅跑此类能力，不调 LLM。

import contextlib

_STAGNANT_DAYS_SHORT = 7
_STARVING_DAYS_LONG = 14
_LAG_PROGRESS_THRESHOLD = 50
_LAG_EXPECTED_GAP = 15  # 时间脊柱：实际比"应到进度"落后≥15个百分点即判 lag


def _parse_date(s):
    if not s:
        return None
    from datetime import datetime as _dt
    for fmt in ("%Y-%m-%d", "%Y/%m/%d"):
        try:
            return _dt.strptime(s, fmt).date()
        except ValueError:
            continue
    return None


def _expected_progress(start_date, end_date, due_days, today) -> float:
    """时间脊柱：基于开始/达成日返回今天"应该完成"的进度 0-100；无法计算返回 -1。

    兼容 short 目标：无 end_date 但有 due_days 时按 start+due_days 推导 end。
    镜像前端 goalLogic.ets:expectedProgress，并补充 short 的 due_days→end 推导
    （前端 short mock 仅靠 endDate，后端 short 仅持 start_date+due_days）。
    """
    from datetime import timedelta
    start = _parse_date(start_date)
    if start is None:
        return -1.0
    end = _parse_date(end_date)
    if end is None and due_days:
        try:
            end = start + timedelta(days=int(due_days))
        except (TypeError, ValueError):
            end = None
    if end is None:
        return -1.0
    total_days = (end - start).days
    if total_days <= 0:
        return 100.0
    elapsed_days = (today - start).days
    return max(0.0, min(100.0, elapsed_days / total_days * 100))


def _plan_item_progress(item: dict) -> float:
    """单计划节点进度 0-100；镜像前端 goalLogic.ets:planItemProgress。

    item 为落库 JSON dict（snake_case 字段：kind/weight/start_value/
    current_value/target_value/freq_per_week/done_this_week/done）。
    """
    if not isinstance(item, dict):
        return 0.0
    kind = item.get("kind")
    if kind == "kr":
        s = item.get("start_value") or 0
        c = item.get("current_value") or 0
        t = item.get("target_value")
        if t is None or t == s:
            return 100.0 if (c is not None and c >= (t or 0)) else 0.0
        return max(0.0, min(100.0, (c - s) / (t - s) * 100))
    if kind == "cadence":
        freq = item.get("freq_per_week") or 0
        if freq <= 0:
            return 0.0
        done = item.get("done_this_week") or 0
        return max(0.0, min(100.0, done / freq * 100))
    # milestone 及其他
    return 100.0 if item.get("done") else 0.0


def _compute_plan_progress(goal) -> float:
    """目标统一进度 = Σ(权重×节点进度)/Σ权重；无计划树回退 goal.progress。

    镜像前端 goalLogic.ets:computePlanProgress。goal.plan 为落库 JSON list。
    """
    items = goal.plan if isinstance(getattr(goal, "plan", None), list) else []
    if not items:
        return float(goal.progress if goal.progress is not None else 0)
    wsum = 0.0
    acc = 0.0
    for it in items:
        if not isinstance(it, dict):
            continue
        w = it.get("weight") or 1.0
        if w <= 0:
            w = 1.0
        wsum += w
        acc += w * _plan_item_progress(it)
    if wsum <= 0:
        return float(goal.progress if goal.progress is not None else 0)
    return round(acc / wsum)


async def _compute_deviation(ctx: CapabilityContext) -> List[StructuredAction]:
    """拉取当前用户 active 目标 + 里程碑 + 最近打卡，按规则产出偏离动作。

    规则引擎（不调 LLM）：滞后 lag / 停滞 stagnant / 饥饿 starving。
    复杂度为 4 条规则 × 2 目标类型的固有分支，集中于本函数便于一处维护与单测。
    """
    from app.core.db import get_db
    from app.models import Goal as GoalModel, Checkin
    from sqlalchemy import select, func
    from sqlalchemy.orm import selectinload
    from datetime import date

    actions: List[StructuredAction] = []
    try:
        db_gen = get_db()
        db = await db_gen.__anext__()
        try:
            goals = (
                await db.execute(
                    select(GoalModel)
                    .options(selectinload(GoalModel.milestones))
                    .where(
                        GoalModel.user_id == ctx.user_id,
                        GoalModel.archived.is_(False),
                    )
                )
            ).scalars().all()

            for g in goals:
                title = g.title
                gid = g.id
                # —— 滞后（lag）：实际加权进度 vs 时间脊柱"应到进度" ——
                actual = _compute_plan_progress(g)
                expected = _expected_progress(g.start_date, g.end_date, g.due_days, date.today())
                lag = False
                gap = 0.0
                if expected >= 0:
                    # 有时间脊柱：实际比应到进度落后 ≥ 阈值即滞后
                    gap = expected - actual
                    if gap >= _LAG_EXPECTED_GAP:
                        lag = True
                else:
                    # 无日期（老数据/缺 start）：回退原"过半程"硬判断，保持兼容
                    if g.type == "short" and g.due_days and g.start_date:
                        start = _parse_date(g.start_date)
                        if start:
                            elapsed = (date.today() - start).days
                            if elapsed > g.due_days / 2 and g.progress < _LAG_PROGRESS_THRESHOLD:
                                lag = True
                                gap = _LAG_PROGRESS_THRESHOLD - actual
                    elif g.type == "long" and g.end_date and g.start_date:
                        start = _parse_date(g.start_date)
                        end = _parse_date(g.end_date)
                        if end and start and start < end:
                            total = (end - start).days
                            remaining = (end - date.today()).days
                            done_m = sum(1 for m in g.milestones if m.status == "done")
                            total_m = len(g.milestones) or 1
                            ms_ratio = done_m / total_m
                            if remaining < total / 2 and (
                                g.progress < _LAG_PROGRESS_THRESHOLD and ms_ratio < 0.5
                            ):
                                lag = True
                                gap = _LAG_PROGRESS_THRESHOLD - actual
                if lag:
                    sev = "high" if gap >= 30 else "mid"
                    if expected >= 0:
                        message = (f"「{title}」按时间应完成 {expected:.0f}%，"
                                   f"实际仅 {actual:.0f}%，需加快节奏")
                    else:
                        message = f"「{title}」已过半程但进度仅 {actual:.0f}%，需加快节奏"
                    actions.append(DeviationAction(
                        goal_id=gid,
                        deviation_type="lag",
                        severity=sev,
                        message=message,
                        expected_progress=expected if expected >= 0 else None,
                        actual_progress=actual,
                    ))

                # —— 停滞/饥饿：基于最近打卡间隔 ——
                last = (
                    await db.execute(
                        select(func.max(Checkin.check_date)).where(
                            Checkin.goal_id == gid,
                            Checkin.status.in_(["done", "partial"]),
                        )
                    )
                ).scalar()
                ref = last or _parse_date(g.start_date) or (g.created_at.date() if g.created_at else date.today())
                days_since = (date.today() - ref).days
                if g.type == "short" and days_since > _STAGNANT_DAYS_SHORT:
                    sev = "high" if days_since > _STAGNANT_DAYS_SHORT * 2 else "mid"
                    actions.append(DeviationAction(
                        goal_id=gid,
                        deviation_type="stagnant",
                        severity=sev,
                        message=f"「{title}」已 {days_since} 天无行动打卡，节奏断了",
                    ))
                elif g.type == "long" and days_since > _STARVING_DAYS_LONG:
                    sev = "high" if days_since > _STARVING_DAYS_LONG * 2 else "mid"
                    actions.append(DeviationAction(
                        goal_id=gid,
                        deviation_type="starving",
                        severity=sev,
                        message=f"「{title}」已 {days_since} 天无进展，长期目标容易冷却",
                    ))
        finally:
            with contextlib.suppress(Exception):
                await db_gen.aclose()
    except Exception:
        logger.exception("deviation compute failed")
        return []
    return actions


register(
    Capability(
        name="deviation_detect",
        description="基于目标数据检测偏离（滞后/停滞/饥饿），产出可落库的偏离动作",
        system_prompt="",  # 规则引擎不调 LLM，占位
        tool_schema={"type": "function", "function": {"name": "_noop", "parameters": {}}},
        parse=lambda _r: None,  # 不调 LLM，parse 永不触发
        trigger="SCHEDULED",
        compute=_compute_deviation,
    )
)
