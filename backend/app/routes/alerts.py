"""预警路由（P0.5）：当前用户的预警列表。

P3 会接入规则引擎自动生成；此处先提供读取能力，供前端 AlertItem 渲染。
"""
from typing import List

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Alert, User
from app.schemas.goal import AlertItemSchema

router = APIRouter(prefix="/alerts", tags=["alerts"])


@router.get("", response_model=List[AlertItemSchema])
async def list_alerts(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    result = await db.execute(
        select(Alert).where(Alert.user_id == current_user.id).order_by(Alert.id)
    )
    return result.scalars().all()
