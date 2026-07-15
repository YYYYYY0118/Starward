"""看板聚合路由（P0.5）：返回对齐前端 GoalRepository 的顶层结构。

{ goals, parkItems, alerts, allBadges, reminderOptions }
goals 含嵌套 milestones；allBadges 由各目标的 badges 聚合去重。
P0.4 阶段数据为空，仅验证受保护路由 + DTO 驼峰链路；P0.5 起返回真实数据。
"""
from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Alert, Goal, ParkItem, User
from app.schemas.goal import GoalBoardSchema

router = APIRouter(prefix="/board", tags=["board"])


@router.get("", response_model=GoalBoardSchema)
async def get_board(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    goals = (
        await db.execute(
            select(Goal)
            .where(Goal.user_id == current_user.id, Goal.archived.is_(False))
            .options(selectinload(Goal.milestones))
            .order_by(Goal.id)
        )
    ).scalars().all()

    park_items = (
        await db.execute(
            select(ParkItem).where(ParkItem.user_id == current_user.id).order_by(ParkItem.id)
        )
    ).scalars().all()

    alerts = (
        await db.execute(
            select(Alert).where(Alert.user_id == current_user.id).order_by(Alert.id)
        )
    ).scalars().all()

    # 聚合已获星徽（去重）
    badge_rows = (
        await db.execute(
            select(Goal.badges).where(
                Goal.user_id == current_user.id,
                Goal.archived.is_(False),
                Goal.badges.isnot(None),
            )
        )
    ).all()
    all_badges: list[str] = []
    for (badges,) in badge_rows:
        if badges:
            for b in badges:
                if b not in all_badges:
                    all_badges.append(b)

    return GoalBoardSchema(
        goals=goals,
        park_items=park_items,
        alerts=alerts,
        all_badges=all_badges,
        reminder_options=current_user.reminder_options or [],
    )
