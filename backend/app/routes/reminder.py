"""收星提醒选项路由（P0.5）：用户级的 reminder_options 读写。

对齐前端 GoalRepository.reminderOptions（在设备登录时一并提交，此处可单独更新）。
"""
from typing import List

from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import User
from app.schemas.goal import ReminderOptionsUpdate

router = APIRouter(prefix="/reminder-options", tags=["reminder"])


@router.get("", response_model=List[str])
async def get_reminder_options(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return current_user.reminder_options or []


@router.put("", response_model=List[str])
async def update_reminder_options(
    payload: ReminderOptionsUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    current_user.reminder_options = payload.reminder_options
    await db.commit()
    await db.refresh(current_user)
    return current_user.reminder_options or []
