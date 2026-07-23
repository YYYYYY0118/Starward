"""能力注册表 + 编排器（Capability Registry + Orchestrator）。

阶段2 轻量能力抽象层：把需要 LLM 结构化输出的能力（目标抽取、防偏离检测、
进度量化等）统一描述为 ``Capability``，注册进 ``CAPABILITIES``，由
``CapabilityOrchestrator`` 按需取用，避免每条能力在各自路由里重复
prompt + tool_schema + parser 三件套。

本包由原单文件 ``capabilities.py`` 拆分而来，模块划分：
- base        核心抽象：Context / Action 家族 / Capability / 注册表 / _STYLE_RULES
- parsing     LLM tool_call arguments 容错解析（纯函数）
- outputs     能力聚合响应模型（*Out / CapabilityResult / WeeklyReportResponse）
- orchestrator  CapabilityOrchestrator（run 拆为 build/invoke/collect 三段）
- extract_goal / delete_goal / daily_review / progress_quant / weekly_review  各能力
- deviation   规则型防偏离引擎（不调 LLM）

本 ``__init__`` 作为兼容层：re-export 全部对外公共名 + 测试引用的私有名，
并按序 import 各能力模块以触发 ``register()`` 副作用（import 本包即完成全部注册）。
新增能力 = 新文件 + 此处一行 import。
"""
# —— 核心抽象与注册表 ——
from .base import (
    CAPABILITIES,
    Capability,
    CapabilityContext,
    Clarification,
    DailyReviewAction,
    DeleteIntentAction,
    DeviationAction,
    GoalDraftAction,
    ProgressSuggestionAction,
    StructuredAction,
    WeeklyReportAction,
    _STYLE_RULES,
    get_capability,
    register,
)

# —— 容错解析（纯函数） ——
from .parsing import (
    _close_brackets,
    _extract_first_balanced,
    _recover_truncated,
    _safe_json_loads,
)

# —— 聚合响应模型 ——
from .outputs import (
    CapabilityResult,
    DailyReviewOut,
    DeleteIntentOut,
    DeviationOut,
    ProgressSuggestionOut,
    WeeklyReportOut,
    WeeklyReportResponse,
)

# —— 编排器 ——
from .orchestrator import CapabilityOrchestrator

# —— 各能力模块：import 即触发 register() 注册进 CAPABILITIES ——
from .extract_goal import _side_effect_extract_goal, _validate_goal_slots
from . import delete_goal  # noqa: F401
from . import daily_review  # noqa: F401
from . import progress_quant  # noqa: F401
from . import weekly_review  # noqa: F401
from .deviation import (
    _compute_deviation,
    _compute_plan_progress,
    _expected_progress,
    _parse_date,
    _plan_item_progress,
)

__all__ = [
    # 核心抽象
    "CAPABILITIES",
    "Capability",
    "CapabilityContext",
    "Clarification",
    "StructuredAction",
    "GoalDraftAction",
    "DeleteIntentAction",
    "DailyReviewAction",
    "ProgressSuggestionAction",
    "DeviationAction",
    "WeeklyReportAction",
    "register",
    "get_capability",
    # 响应模型
    "CapabilityResult",
    "DeleteIntentOut",
    "DailyReviewOut",
    "ProgressSuggestionOut",
    "DeviationOut",
    "WeeklyReportOut",
    "WeeklyReportResponse",
    # 编排器
    "CapabilityOrchestrator",
    # 测试/脚本引用的私有名
    "_side_effect_extract_goal",
    "_validate_goal_slots",
    "_compute_deviation",
    "_compute_plan_progress",
    "_expected_progress",
]
