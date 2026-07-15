"""星徽路由（P0.5）：聚合当前用户已获得的星徽（来自各目标的 badges 字段）。

P3 的激励系统会正式产出徽章；此处先做只读聚合，对齐前端 GoalRepository.allBadges。
"""
from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Goal, User

router = APIRouter(prefix="/badges", tags=["badges"])


@router.get("", response_model=list[str])
async def list_badges(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    result = await db.execute(
        select(Goal.badges).where(
            Goal.user_id == current_user.id,
            Goal.archived.is_(False),
            Goal.badges.isnot(None),
        )
    )
    collected: list[str] = []
    for (badges,) in result.all():
        if badges:
            for b in badges:
                if b not in collected:
                    collected.append(b)
    return collected
