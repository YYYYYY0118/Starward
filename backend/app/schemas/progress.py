"""进度记录 DTO（Task #98）：日检视卡片滑块写入的细粒度进度。

- ProgressWriteRequest：前端滑块确认时提交（kr_index/milestone_index 可空 = 目标级进度）。
- ProgressRecordOut：落库后回显（id/date/created_at 由后端补）。
"""
from typing import Optional

from pydantic import Field

from app.schemas import BaseSchema


class ProgressWriteRequest(BaseSchema):
    """写入一条日进度。progress 必填 0-100；kr/milestone 索引可空（目标级进度）。

    前端发 camelCase（krIndex/milestoneIndex/date），由 BaseSchema 别名 + populate_by_name 接受。
    """

    kr_index: Optional[int] = None
    milestone_index: Optional[int] = None
    progress: int = Field(..., ge=0, le=100, description="当日进度百分比 0-100")
    note: Optional[str] = None
    # 可选：指定日期（ISO，如 2026-07-28）；缺省取服务端当天
    date: Optional[str] = None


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
