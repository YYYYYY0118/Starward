"""能力核心抽象：上下文 / 副作用动作家族 / Capability 定义 / 注册表。

拆包自原 capabilities.py，逻辑逐行等价。声明式能力模型（A0 引入）：
- trigger                何时触发（'STREAM_END' | 'USER_INITIATED' | 'SCHEDULED'）
- precondition(ctx)      前置条件，false 则该轮跳过（如删除能力在无目标时跳过）
- build_system_prompt(ctx)  运行时拼装 system 指令（如删除能力注入当前目标标题）
- parse(result)          从 provider.function_call 的 result 提取结构化参数 dict
- side_effect(args, ctx) 把解析结果转换为 StructuredAction[]（不直接执行）
"""
from dataclasses import dataclass, field
from typing import Callable, Dict, List, Optional

from pydantic import BaseModel

from app.schemas import BaseSchema
from app.schemas.goal import GoalCreate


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
    last_assistant: str = ""  # 上一条 AI 回复（流结束后）：用于判定主 LLM 是否仍在追问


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
    # Phase1 多维引擎增强（向后兼容，旧字段保留）：
    dominant_dimension: Optional[str] = None  # 主导偏离维度 'time'|'rhythm'|'action'
    overall_deviation: Optional[float] = None  # 综合偏离分 D ∈ [0,1]
    health: Optional[str] = None  # 目标实时健康度 'green'|'yellow'|'red'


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
