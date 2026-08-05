"""进度记录 DTO（Task #98 / 方案 Y）：日检视卡片/详情页/聊天写入的细粒度进度。

- ProgressWriteRequest：前端提交（kr_index/milestone_index 可空 = 目标级进度）。
- ProgressRecordOut：落库后回显（id/date/created_at 由后端补）。
- ProgressWriteResponse（方案 Y）：record + 更新后的 goal，供前端「写回即拿真相」根治回退。
"""
from typing import Optional

from pydantic import Field

from app.schemas import BaseSchema
from app.schemas.goal import GoalSchema


class ProgressWriteRequest(BaseSchema):
    """写入一条日进度。progress 必填 0-100；kr/milestone 索引可空（目标级进度）。

    前端发 camelCase（krIndex/milestoneIndex/date），由 BaseSchema 别名 + populate_by_name 接受。
    source 标记进度来源（方案 Y 三源汇入）：manual=详情页显式设置 / chat=聊天建议采用 /
    checkin=日检视打卡携带增量；缺省 manual。
    """

    kr_index: Optional[int] = None
    milestone_index: Optional[int] = None
    progress: int = Field(..., ge=0, le=100, description="当日进度百分比 0-100")
    note: Optional[str] = None
    # 可选：指定日期（ISO，如 2026-07-28）；缺省取服务端当天
    date: Optional[str] = None
    source: Optional[str] = "manual"  # manual|chat|checkin


class ProgressRecordOut(BaseSchema):
    """日进度记录对外响应（id/date/created_at 由后端生成）。"""

    id: int
    goal_id: int
    kr_index: Optional[int] = None
    milestone_index: Optional[int] = None
    progress: int
    note: Optional[str] = None
    date: str
    created_at: str
    source: str


class ProgressWriteResponse(BaseSchema):
    """方案 Y 写回响应：落库的进度记录 + 更新后的目标（含被回写的 krs 进度）。

    前端据此用服务端确认值直接回填本地，消除「乐观改本地 + 重拉快照覆盖」导致的回退。
    """

    record: ProgressRecordOut
    goal: GoalSchema
