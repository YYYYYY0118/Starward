"""目标域 DTO：镜像前端 Goal / KRItem / ActionItem。

约定：字段名用 snake_case，由 BaseSchema 的 alias_generator 自动生成 camelCase 别名。
- 序列化（response）：输出 camelCase，对齐鸿蒙端 GoalRepository，HttpGoalRepository 零改。
- from_attributes：按 snake_case 字段名从 ORM 读取属性（与 models.py 列名一致）。
- 请求体：前端发 camelCase JSON，靠别名 + populate_by_name 接受。

目标结构（2026-07-24 重构）：
- 长目标 Goal → krs[]（关键结果），每个 KR 含 kr 量化取值 + 其下 milestones[]（关键步骤）。
- 短目标 Goal → actions[]（简单行动清单，done 可勾选）。
- KR 进度完全由 kr{current/target} 推导，不引入 weight / 手动进度字段。
"""
from __future__ import annotations

from typing import List, Optional

from pydantic import model_validator

from app.schemas import BaseSchema


class KRValues(BaseSchema):
    """KR 的量化取值：进度 = (current - start) / (target - start)。"""

    start_value: Optional[float] = None
    current_value: Optional[float] = None
    target_value: Optional[float] = None
    unit: Optional[str] = None

    @model_validator(mode="after")
    def _normalize_nulls(self) -> "KRValues":
        """LLM 抽取可能给出部分 null（如 {"targetValue": 7, 其余 null}）。
        一旦 kr 对象存在，数值字段就必须是安全数字——前端按 number 渲染，
        null 会导致 null.toString() 闪退（2026-07-24 真机事故）。
        归一化规则：start 缺省 0；current 缺省跟随 start；target 缺省 1。
        """
        if self.start_value is None:
            self.start_value = 0.0
        if self.current_value is None:
            self.current_value = self.start_value
        if self.target_value is None:
            self.target_value = 1.0
        return self


class KRMilestoneCreate(BaseSchema):
    """KR 下的关键步骤（里程碑）。

    - progress：0-100 滑块直接写的值；缺省 None 时由 status 派生（done=100/active=50/todo=0），
      前端同理（models.ts KRMilestone.progress 可选）。
    - status：圆点颜色（todo 灰/active 蓝/done 绿），由 progress 派生；保留以支持旧数据 / 纯勾选交互。
    - ⚠️ 必须声明 progress 字段：BaseSchema 未开 extra='allow'，缺字段会在 GET 序列化时被吞掉
      （Task#101：详情页拖动进度落库后重拉变回 status 派生值的根因之一）。
    """

    title: str
    progress: Optional[int] = None
    status: str = "todo"  # todo | active | paused | done
    note: Optional[str] = None
    order_index: int = 0


class KRItemCreate(BaseSchema):
    title: str
    kr: Optional[KRValues] = None
    milestones: List[KRMilestoneCreate] = []


class ActionItemCreate(BaseSchema):
    title: str
    done: bool = False


class TodayTaskSchema(BaseSchema):
    # ⚠️ title/question 必须可选：7 圆点打卡会应用到「所有」目标，含未配置今日任务问句的目标；
    # checkin_goal 对这类目标会写出裸状态 {'status','streakDays'}，校验不过会 500（2026-08-05 真机事故）。
    title: Optional[str] = None
    question: Optional[str] = None
    options: List[str] = []
    status: str = "none"  # none | done | partial | skipped
    streak_days: int = 0


class GoalSchema(BaseSchema):
    id: int
    title: str
    type: str  # long | short
    progress: int = 0  # 0-100（可由 krs/actions 推导回填，亦可前端直传）
    health: str = "green"  # green | yellow | red
    next_action: str = ""
    streak_days: int = 0
    polaris: Optional[str] = None
    due_days: Optional[int] = None
    stardust: int = 0
    badges: Optional[List[str]] = None
    archived: bool = False
    today_task: Optional[TodayTaskSchema] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    ai_assessment: Optional[str] = None
    # —— 新结构（2026-07-24）——
    krs: List[KRItemCreate] = []  # long：关键结果 + 其下关键步骤
    actions: List[ActionItemCreate] = []  # short：行动清单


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


# ——— 请求模型 ———


class GoalCreate(BaseSchema):
    title: str
    type: str = "long"  # long | short
    polaris: Optional[str] = None
    due_days: Optional[int] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    today_task: Optional[TodayTaskSchema] = None
    krs: List[KRItemCreate] = []  # long
    actions: List[ActionItemCreate] = []  # short


class GoalUpdate(BaseSchema):
    title: Optional[str] = None
    type: Optional[str] = None
    progress: Optional[int] = None
    health: Optional[str] = None
    next_action: Optional[str] = None
    polaris: Optional[str] = None
    due_days: Optional[int] = None
    stardust: Optional[int] = None
    badges: Optional[List[str]] = None
    archived: Optional[bool] = None
    today_task: Optional[TodayTaskSchema] = None
    start_date: Optional[str] = None
    end_date: Optional[str] = None
    ai_assessment: Optional[str] = None
    krs: Optional[List[KRItemCreate]] = None
    actions: Optional[List[ActionItemCreate]] = None


class ParkItemCreate(BaseSchema):
    text: str
    conflict: Optional[str] = None


class CheckinRequest(BaseSchema):
    status: str  # done | partial | skipped
    note: Optional[str] = None


# —— 历史打卡聚合（GET /api/goals/checkin-history）——
class CheckinDayGoal(BaseSchema):
    goal_id: int
    title: str
    status: str  # none | done | partial | skipped（该目标当天打卡状态）


class CheckinDay(BaseSchema):
    date: str  # YYYY-MM-DD
    status: str  # done（当天活跃目标全部完成）| partial（有打卡但非全部完成）| none（无打卡记录/无活跃目标）
    goals: List[CheckinDayGoal] = []


class CheckinHistoryResponse(BaseSchema):
    from_date: str
    to_date: str
    days: List[CheckinDay] = []
    account_streak: int = 0  # 账户级连续绿日：从今天往回数「当天全部活跃目标都完成」的连续天数（今天未打卡不算中断）


class ReminderOptionsUpdate(BaseSchema):
    reminder_options: List[str] = []
