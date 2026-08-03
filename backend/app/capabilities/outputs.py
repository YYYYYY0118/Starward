"""能力聚合响应模型（A0/A1，拆包自原 capabilities.py，逐行等价）。"""
from typing import List, Optional

from app.schemas import BaseSchema
from app.schemas.goal import GoalCreate

from .base import Clarification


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
    dominant_dimension: Optional[str] = None  # 主导偏离维度 'time'|'rhythm'|'action'
    overall_deviation: Optional[float] = None  # 综合偏离分 D ∈ [0,1]
    health: Optional[str] = None  # 目标实时健康度 'green'|'yellow'|'red'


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
