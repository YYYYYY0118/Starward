"""ORM 模型：镜像前端 models.ts（F0–F10 概念在后端的关系投影）。

表清单：
- User      最小用户（设备绑定），P0.4 鉴权使用
- Goal      长期/短期目标（北极星/KR 树/行动清单/星尘等）
- ParkItem  候航区暂存项
- Alert     预警项
- Witness   见证人
- ChatLog   对话消息日志（文本/草案/分支）
- Checkin   打卡历史（连续之光/星尘累计）
- ProgressRecord 日进度记录（Task #98；日检视卡片滑块落库，按 goal/kr/m/date 量化）
- WeeklyReport 周报（F2 每周深检视；突破 A1 契约，LLM 产出可直接落库）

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
    # 账号体系（F11）：第三方登录绑定字段，均 nullable。游客路径仅 device_id 即可登录。
    union_id: Mapped[str | None] = mapped_column(
        String(128), unique=True, index=True, nullable=True
    )  # 华为 unionId（OAuth 授权码换得）
    phone: Mapped[str | None] = mapped_column(
        String(32), unique=True, index=True, nullable=True
    )  # 手机号（短信验证码登录）
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)
    # F12 会话活跃时间：每次对话更新，供 F4「失联(silent)」规则判定（此前缺数据源未做）
    last_active: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)


class RevokedToken(Base):
    """已吊销的 JWT（退出登录主动失效）。

    仅存 jti + exp：吊销检查（deps.get_current_user）查 jti 是否在表内即可，
    过期 token 的 jti 由定时清理（或查询时按 exp 过滤）回收，避免无限增长。
    """

    __tablename__ = "revoked_tokens"

    id: Mapped[int] = mapped_column(primary_key=True)
    jti: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    exp: Mapped[datetime | None] = mapped_column(DateTime, nullable=True)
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
    # 目标结构（2026-07-24 重构）：长目标 krs（KR+关键步骤），短目标 actions（行动清单）
    polaris: Mapped[str | None] = mapped_column(String(512), nullable=True)
    due_days: Mapped[int | None] = mapped_column(Integer, nullable=True)
    stardust: Mapped[int] = mapped_column(Integer, default=0)
    badges: Mapped[list | None] = mapped_column(JSON, nullable=True)  # string[]
    archived: Mapped[bool] = mapped_column(Boolean, default=False)
    today_task: Mapped[dict | None] = mapped_column(JSON, nullable=True)  # TodayTask
    start_date: Mapped[str | None] = mapped_column(String(32), nullable=True)
    end_date: Mapped[str | None] = mapped_column(String(32), nullable=True)
    ai_assessment: Mapped[str | None] = mapped_column(Text, nullable=True)
    krs: Mapped[dict | None] = mapped_column(JSON, nullable=True)  # KRItem[]：长目标关键结果+其下关键步骤
    actions: Mapped[dict | None] = mapped_column(JSON, nullable=True)  # ActionItem[]：短目标行动清单(done 可勾选)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)
    updated_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow, onupdate=_utcnow)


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


class ProgressRecord(Base):
    """日进度记录（Task #98）：日检视卡片滑块写入的细粒度进度。

    - upsert 键：(user_id, goal_id, kr_index, milestone_index, date)。同日重复写入
      （用户改了滑块）覆盖 progress/note，不堆多行；不同日期自然累积成历史曲线。
    - kr_index / milestone_index 可空：用户只评「目标级」进度时两者皆 None；
      选了 KR 未选具体里程碑 m 时 milestone_index 为 None（KR 级进度）。
    - 与 Checkin（打卡状态 done/partial/skipped）互补：Checkin 是「是否做了」，
      ProgressRecord 是「做到百分之几」，前者不量化、后者量化，二者不互斥。
    """

    __tablename__ = "progress_records"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), nullable=True, index=True
    )
    goal_id: Mapped[int | None] = mapped_column(
        ForeignKey("goals.id", ondelete="CASCADE"), nullable=True, index=True
    )
    kr_index: Mapped[int | None] = mapped_column(Integer, nullable=True)
    milestone_index: Mapped[int | None] = mapped_column(Integer, nullable=True)
    progress: Mapped[int] = mapped_column(Integer, default=0)  # 0-100
    note: Mapped[str | None] = mapped_column(String(512), nullable=True)
    date: Mapped[date] = mapped_column(Date, default=date.today, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)
    source: Mapped[str] = mapped_column(String(16), default="manual")  # manual|chat|checkin


class WeeklyReport(Base):
    """周报（F2 每周深检视；突破 A1 契约的首个落库型 LLM 能力产出）。

    - 由 weekly_review 能力在 USER_INITIATED（用户主动触发，如周末首次打开）时生成，
      经端点落库本表（A1 原契约下 LLM 产出只进内存 CapabilityResult 不落库；周报属
      用户主动发起、可回溯查阅的周期性总结，故允许直接落库）。
    - completion_rate：本周完成率（0-100），来自 LLM 评估或降级时目标均值。
    - summary/gaps/next_week_plan：周报文本主体（完成率/差距/下周计划）。
    - 投入趋势（investment_trend）因 Q8 无数据源暂不建字段，前端以隐藏取代造数。
    - week_start：本周一日期，用于唯一定位某周报告、避免重复生成。
    """

    __tablename__ = "weekly_reports"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int | None] = mapped_column(
        ForeignKey("users.id"), nullable=True, index=True
    )
    week_start: Mapped[date] = mapped_column(Date, nullable=False, index=True)
    completion_rate: Mapped[float] = mapped_column(default=0.0)  # 0-100
    summary: Mapped[str] = mapped_column(Text, default="")
    gaps: Mapped[str] = mapped_column(Text, default="")
    next_week_plan: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)


class Conversation(Base):
    """F12 会话线程（会话持久化前置）。

    - 一个用户可有多条会话（多会话列表 Q44 后续启用），当前默认单条。
    - 记忆隔离（A5）：消息与会话均按 user_id 归属，查询强制 user_id 过滤。
    - 仅存会话级元信息，具体消息落 Message 表。
    """

    __tablename__ = "conversations"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    title: Mapped[str] = mapped_column(String(255), default="")
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime, default=_utcnow, onupdate=_utcnow
    )
    # L2 情景摘要（Q39 压缩的语义补丁）：被滑动窗口砍掉的较早轮次由 LLM 浓缩为此字段，
    # 后续对话以 [早期对话摘要] 注入 system，避免「只留最近 6 轮」丢前情。
    # 与 L3 软事实（Memory 表，跨会话长期）区分：本列是「本次会话内」的情景回填，按会话隔离。
    summary: Mapped[str | None] = mapped_column(Text, nullable=True)


class Message(Base):
    """F12 会话消息：聊天线程的最小持久单元，按 conversation 组织。

    - role：user | assistant。
    - 与 Conversation 级联删除；user_id 冗余存储便于按用户隔离查询与记忆召回。
    - token_count 等压缩相关字段留待 Q39 实现时补，本阶段只落原文。
    """

    __tablename__ = "messages"

    id: Mapped[int] = mapped_column(primary_key=True)
    conversation_id: Mapped[int] = mapped_column(
        ForeignKey("conversations.id", ondelete="CASCADE"), index=True
    )
    user_id: Mapped[int] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    role: Mapped[str] = mapped_column(String(16), default="user")  # user | assistant
    content: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)


class Memory(Base):
    """L3 语义记忆写入侧（Q37/Q38 落库半边）：对话中由 LLM 沉淀的长期事实片段。

    - 与结构化表（Goal/Alert/WeeklyReport）互补：后者是「硬事实」，本表收用户随口
      提及的「软事实」（偏好/习惯/情境/约束），由 STREAM_END 后 LLM 提取、语义去重落库。
    - 记忆是 user_id 级的，独立于会话生命周期：``source_conversation_id`` 仅溯源、
      不建外键，避免会话删除级联清掉记忆；对所有会话/多会话天然生效。
    - ``importance`` 1-3 用于召回排序与预算分配；``last_reinforced_at`` 在重复/冲突更新时
      刷新，可作陈旧度信号（后续 TTL/归档参考）。
    """

    __tablename__ = "memories"

    id: Mapped[int] = mapped_column(primary_key=True)
    user_id: Mapped[int] = mapped_column(
        ForeignKey("users.id", ondelete="CASCADE"), index=True
    )
    content: Mapped[str] = mapped_column(Text)
    category: Mapped[str] = mapped_column(
        String(32), default="context"
    )  # preference | habit | context | constraint
    importance: Mapped[int] = mapped_column(Integer, default=2)  # 1-3
    # 仅溯源，不建外键：记忆独立于会话生命周期（会话删除不级联清记忆）
    source_conversation_id: Mapped[int | None] = mapped_column(Integer, nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime, default=_utcnow)
    last_reinforced_at: Mapped[datetime] = mapped_column(
        DateTime, default=_utcnow, onupdate=_utcnow
    )
