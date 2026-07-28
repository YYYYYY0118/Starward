"""开发期端点（P0.5 起）：种子数据 + LLM provider 诊断。

属开发辅助，受 api/__init__.py 的 ENVIRONMENT 开关控制（生产环境不挂载）。

注意：用户数据管理端点（清空会话/目标 ``/clear``）已拆分到本模块的
``user_data_router``，由 api/__init__.py **无条件挂载**——前端「清空会话与目标」
按钮在生产环境同样需要可用，且只删除当前登录用户自身数据，风险可控。
"""
from fastapi import APIRouter, Depends
from pydantic import BaseModel
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.core.seed import seed_demo_data
from app.models import (
    Alert,
    ChatLog,
    Checkin,
    Conversation,
    Goal,
    Memory,
    Message,
    ParkItem,
    User,
    WeeklyReport,
    Witness,
)
from app.services.llm import get_provider

router = APIRouter(prefix="/dev", tags=["dev"])

# 用户数据管理路由：生产环境也挂载（与 dev.router 解耦，避免误随 dev 开关关闭）
user_data_router = APIRouter(prefix="/dev", tags=["user-data"])


@router.post("/seed")
async def seed(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await seed_demo_data(current_user, db)


@router.get("/llm-status")
async def llm_status(current_user: User = Depends(get_current_user)):
    """诊断当前生效的 LLM provider 装配（volcengine）。"""
    p = get_provider()
    return {"provider": p.name, "model": p.model, "available": p.available}


class ClearRequest(BaseModel):
    # 默认范围（B）：会话 + 目标 + 记忆/周报/聊天日志，保留 park/alert/witness 等产品数据。
    # "all"：再额外清 park_items + alerts + witnesses（全量个人数据重置）。
    scope: str = "conversations_goals_memories"


@user_data_router.post("/clear")
async def clear_data(
    body: ClearRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """用户数据管理：清空当前登录用户的会话与目标等数据。

    生产环境也开放（前端「清空会话与目标」按钮依赖），仅删除当前用户自身数据，
    且需 JWT 鉴权 + 二次确认，风险可控。显式按 user_id（或 goal_id 子查询）删除，
    不依赖 SQLite 外键级联，确保所有相关行都被清掉。
    """
    # 目标 ids（milestones 只挂 goal_id，无 user_id，需按 goal 删）
    goal_ids = (
        await db.execute(select(Goal.id).where(Goal.user_id == current_user.id))
    ).scalars().all()

    # 1) 会话历史：messages + conversations（均按 user_id）
    await db.execute(delete(Message).where(Message.user_id == current_user.id))
    await db.execute(delete(Conversation).where(Conversation.user_id == current_user.id))

    # 2) 目标 + 级联 checkins
    if goal_ids:
        await db.execute(delete(Checkin).where(Checkin.goal_id.in_(goal_ids)))
    await db.execute(delete(Checkin).where(Checkin.user_id == current_user.id))
    await db.execute(delete(Goal).where(Goal.user_id == current_user.id))

    # 3) 记忆 / 周报 / 旧聊天日志
    await db.execute(delete(Memory).where(Memory.user_id == current_user.id))
    await db.execute(delete(WeeklyReport).where(WeeklyReport.user_id == current_user.id))
    await db.execute(delete(ChatLog).where(ChatLog.user_id == current_user.id))

    # 4) 全量范围：搁置区 / 偏离提醒 / 见证人
    if body.scope == "all":
        await db.execute(delete(ParkItem).where(ParkItem.user_id == current_user.id))
        await db.execute(delete(Alert).where(Alert.user_id == current_user.id))
        await db.execute(delete(Witness).where(Witness.user_id == current_user.id))

    await db.commit()
    return {"status": "cleared", "scope": body.scope, "user_id": current_user.id}
