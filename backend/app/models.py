"""ORM 模型：镜像前端 models.ts（F0–F10 概念在后端的关系投影）。

表清单：
- User      最小用户（设备绑定），P0.4 鉴权使用
- Goal      长期/短期目标（北极星/里程碑/行动/星尘等）
- Milestone 目标的里程碑（长期目标的进度骨架）
- ParkItem  候航区暂存项
- Alert     预警项
- Witness   见证人
- ChatLog   对话消息日志（文本/草案/分支）
- Checkin   打卡历史（连续之光/星尘累计）

JSON 字段统一用 SQLAlchemy.JSON，兼容 sqlite 与 postgresql。
"""
from datetime import date, datetime, timezone

from sqlalchemy import (
    Boolean,
    Date,
    DateTime,
    ForeignKey,
    Integer,
    JSON,
    String,
    Text,
)
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.core.db import Base


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


class User(Base):
    __tablename__ = "users"

    id: Mapped[int] = mapped_column(primary_key=True)
    device_id: Mapped[str] = mapped_column(String(128), unique=True, index=True)
    reminder_options: Mapped[list | None] = mapped_column(JSON, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)


class Goal(Base):
    __tablename__ = "goals"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(ForeignKey("users.id"), nullable=True, index=True)
    # 挂靠关系：长期=北极星+里程碑，短期=行动清单；未来支持父目标挂靠
    parent_goal_id: Mapped[int | None] = mapped_column(ForeignKey("goals.id"), nullable=True, index=True)
    type: Mapped[str] = mapped_column(String(16), default="long")  # long | short
    title: Mapped[str] = mapped_column(String(255))
    progress: Mapped[int] = mapped_column(Integer, default=0)  # 0-100
    health: Mapped[str] = mapped_column(String(16), default="green")  # green | yellow | red
    next_action: Mapped[str] = mapped_column(String(512), default="")
    streak_days: Mapped[int] = mapped_column(Integer, default=0)
    # v2 星图扩展
    polaris: Mapped[str | None] = mapped_column(String(512), nullable=True)
    current_actions: Mapped[list | None] = mapped_column(JSON, nullable=True)  # string[]
    due_days: Mapped[int | None] = mapped_column(Integer, nullable=True)
    stardust: Mapped[int] = mapped_column(Integer, default=0)
    badges: Mapped[list | None] = mapped_column(JSON, nullable=True)  # string[]
    archived: Mapped[bool] = mapped_column(Boolean, default=False)
    today_task: Mapped[dict | None] = mapped_column(JSON, nullable=True)  # TodayTask
    start_date: Mapped[str | None] = mapped_column(String(32), nullable=True)
    end_date: Mapped[str | None] = mapped_column(String(32), nullable=True)
    ai_assessment: Mapped[str | None] = mapped_column(Text, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow, onupdate=_utcnow)

    milestones: Mapped[list["Milestone"]] = relationship(
        back_populates="goal", cascade="all, delete-orphan"
    )


class Milestone(Base):
    __tablename__ = "milestones"

    id: Mapped[int] = mapped_column(primary_key=True)
    goal_id: Mapped[int] = mapped_column(ForeignKey("goals.id", ondelete="CASCADE"), index=True)
    title: Mapped[str] = mapped_column(String(255))
    status: Mapped[str] = mapped_column(String(16), default="todo")  # done|active|paused|todo
    note: Mapped[str | None] = mapped_column(String(255), nullable=True)
    order_index: Mapped[int] = mapped_column(Integer, default=0)

    goal: Mapped["Goal"] = relationship(back_populates="milestones")


class ParkItem(Base):
    __tablename__ = "park_items"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(ForeignKey("users.id"), nullable=True, index=True)
    text: Mapped[str] = mapped_column(String(512))
    conflict: Mapped[str | None] = mapped_column(String(255), nullable=True)


class Alert(Base):
    __tablename__ = "alerts"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(ForeignKey("users.id"), nullable=True, index=True)
    title: Mapped[str] = mapped_column(String(255))
    detail: Mapped[str] = mapped_column(Text, default="")
    level: Mapped[str] = mapped_column(String(16), default="yellow")  # green|yellow|red


class Witness(Base):
    __tablename__ = "witnesses"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(ForeignKey("users.id"), nullable=True, index=True)
    name: Mapped[str] = mapped_column(String(128))
    relation: Mapped[str] = mapped_column(String(128), default="")


class ChatLog(Base):
    __tablename__ = "chat_logs"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(ForeignKey("users.id"), nullable=True, index=True)
    role: Mapped[str] = mapped_column(String(16), default="user")  # ai | user
    kind: Mapped[str] = mapped_column(String(16), default="text")  # text|draft|branches
    text: Mapped[str | None] = mapped_column(Text, nullable=True)
    draft_title: Mapped[str | None] = mapped_column(String(255), nullable=True)
    steps: Mapped[list | None] = mapped_column(JSON, nullable=True)  # DraftStep[]
    branches: Mapped[list | None] = mapped_column(JSON, nullable=True)  # string[]
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)


class Checkin(Base):
    __tablename__ = "checkins"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(ForeignKey("users.id"), nullable=True, index=True)
    goal_id: Mapped[int | None] = mapped_column(ForeignKey("goals.id", ondelete="CASCADE"), nullable=True, index=True)
    check_date: Mapped[date] = mapped_column(Date, default=date.today)
    status: Mapped[str] = mapped_column(String(16), default="none")  # none|done|partial|skipped
    note: Mapped[str | None] = mapped_column(String(255), nullable=True)
