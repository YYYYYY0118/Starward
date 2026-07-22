"""目标域 DTO：镜像前端 Goal / Milestone / TodayTask / ParkItem / AlertItem。

约定：字段名用 snake_case，由 BaseSchema 的 alias_generator 自动生成 camelCase 别名。
- 序列化（response）：输出 camelCase，对齐鸿蒙端 GoalRepository，HttpGoalRepository 零改。
- from_attributes：按 snake_case 字段名从 ORM 读取属性（与 models.py 列名一致）。
- 请求体：前端发 camelCase JSON，靠别名 + populate_by_name 接受。

P0.5 新增：GoalCreate / GoalUpdate / MilestoneCreate / ParkItemCreate /
CheckinRequest / ReminderOptionsUpdate 等请求模型。
"""
from __future__ import annotations

from typing import List, Optional

from app.schemas import BaseSchema


class MilestoneSchema(BaseSchema):
    id: int
    title: str
    status: str  # done | active | paused | todo
    note: Optional[str] = None
    order_index: int = 0


class TodayTaskSchema(BaseSchema):
    title: str
    question: str
    options: List[str] = []
    status: str = "none"  # none | done | partial | skipped
    streak_days: int = 0


class GoalSchema(BaseSchema):
    id: int
    title: str
    type: str  # long | short
    progress: int = 0  # 0-100
    health: str = "green"  # green | yellow | red
    next_action: str = ""
    streak_days: int = 0
    # —— v2 星图扩展 ——
    polaris: Optional[str] = None
    milestones: List[MilestoneSchema] = []
    current_actions: Optional[List[str]] = None
    due_days: Optional[int] = None
    stardust: int = 0
    badges: Optional[List[str]] = None
    archived: bool = False
    today_task: Optional[TodayTaskSchema] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    ai_assessment: Optional[str] = None
    plan: List[PlanItemCreate] = []


class ParkItemSchema(BaseSchema):
    id: int
    text: str
    conflict: Optional[str] = None


class AlertItemSchema(BaseSchema):
    id: int
    title: str
    detail: str = ""
    level: str = "yellow"  # green | yellow | red


class GoalBoardSchema(BaseSchema):
    """对齐前端 GoalRepository 的顶层结构：HttpGoalRepository 零改的契约。"""

    goals: List[GoalSchema] = []
    park_items: List[ParkItemSchema] = []
    alerts: List[AlertItemSchema] = []
    all_badges: List[str] = []
    reminder_options: List[str] = []


# ——— 请求模型（P0.5）———


class MilestoneCreate(BaseSchema):
    title: str
    status: str = "todo"
    note: Optional[str] = None
    order_index: int = 0


class PlanItemCreate(BaseSchema):
    """统一计划树节点：kind 区分可量化(KR)/里程碑/节奏类。

    - kr: 可量化关键结果，start/current/target + unit 自动算 %。
    - milestone: 不可量化节点，done 与否（二值）。
    - cadence: 节奏类行动，freq_per_week 配合打卡记录算达成率。
    weight 默认 1.0；多个节点时建议总和≈1（前端可改）。
    """

    kind: str  # kr | milestone | cadence
    title: str
    id: Optional[str] = None  # 落库时路由补；LLM 抽取通常不提供
    weight: float = 1.0
    done: bool = False  # milestone 类：完成与否（二值），对齐前端 PlanItem.done
    # —— kr ——
    start_value: Optional[float] = None
    current_value: Optional[float] = None
    target_value: Optional[float] = None
    unit: Optional[str] = None
    # —— cadence ——
    freq_per_week: Optional[int] = None
    done_this_week: int = 0  # 本周已完成次数；cadence 进度 = done/freq，对齐前端 Cadence.doneThisWeek


class GoalCreate(BaseSchema):
    title: str
    type: str = "long"  # long | short
    polaris: Optional[str] = None
    milestones: List[MilestoneCreate] = []
    current_actions: Optional[List[str]] = None
    due_days: Optional[int] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    today_task: Optional[TodayTaskSchema] = None
    plan: List[PlanItemCreate] = []


class GoalUpdate(BaseSchema):
    title: Optional[str] = None
    type: Optional[str] = None
    progress: Optional[int] = None
    health: Optional[str] = None
    next_action: Optional[str] = None
    polaris: Optional[str] = None
    current_actions: Optional[List[str]] = None
    due_days: Optional[int] = None
    stardust: Optional[int] = None
    badges: Optional[List[str]] = None
    archived: Optional[bool] = None
    today_task: Optional[TodayTaskSchema] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    ai_assessment: Optional[str] = None
    plan: Optional[List[PlanItemCreate]] = None


class ParkItemCreate(BaseSchema):
    text: str
    conflict: Optional[str] = None


class CheckinRequest(BaseSchema):
    status: str  # done | partial | skipped
    note: Optional[str] = None


class ReminderOptionsUpdate(BaseSchema):
    reminder_options: List[str] = []
