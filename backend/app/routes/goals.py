"""目标域路由（P0.5）：goals 完整 CRUD + 日检视打卡。

对齐前端 GoalRepository.goals 的数据形态；HttpGoalRepository 未来按此接口对接，页面零改。
注意：Goal.milestones 是关系属性，异步会话下必须 selectinload 预加载，否则 Pydantic
序列化时触发 lazy load 报 MissingGreenlet。create/update/checkin 返回前也需显式 refresh。
"""
from typing import List

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Checkin, Goal, Milestone, User
from app.schemas.goal import CheckinRequest, GoalCreate, GoalSchema, GoalUpdate

router = APIRouter(prefix="/goals", tags=["goals"])

_VALID_CHECKIN = {"done", "partial", "skipped"}


async def _get_owned_goal(goal_id: int, user: User, db: AsyncSession) -> Goal:
    goal = (
        await db.execute(
            select(Goal)
            .where(Goal.id == goal_id, Goal.user_id == user.id)
            .options(selectinload(Goal.milestones))
        )
    ).scalars().first()
    if goal is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="目标不存在")
    return goal


@router.get("", response_model=List[GoalSchema])
async def list_goals(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """当前用户的目标列表（不含已归档）。"""
    result = await db.execute(
        select(Goal)
        .where(Goal.user_id == current_user.id, Goal.archived.is_(False))
        .options(selectinload(Goal.milestones))
        .order_by(Goal.id)
    )
    return result.scalars().all()


@router.post("", response_model=GoalSchema, status_code=status.HTTP_201_CREATED)
async def create_goal(
    payload: GoalCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    goal = Goal(
        user_id=current_user.id,
        title=payload.title,
        type=payload.type,
        polaris=payload.polaris,
        current_actions=payload.current_actions,
        due_days=payload.due_days,
        start_date=payload.start_date,
        end_date=payload.end_date,
        today_task=payload.today_task.model_dump() if payload.today_task else None,
        plan=[{**p.model_dump(), "id": p.id or f"p{i}"} for i, p in enumerate(payload.plan)],
    )
    # 仅长期目标落里程碑：短期目标按 SRS 定义不含 milestones，忽略越界输入
    if payload.type != "short":
        for m in payload.milestones:
            goal.milestones.append(
                Milestone(title=m.title, status=m.status, note=m.note, order_index=m.order_index)
            )
    db.add(goal)
    await db.commit()
    await db.refresh(goal, attribute_names=["milestones"])
    return goal


@router.get("/{goal_id}", response_model=GoalSchema)
async def get_goal(
    goal_id: int,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await _get_owned_goal(goal_id, current_user, db)


@router.put("/{goal_id}", response_model=GoalSchema)
async def update_goal(
    goal_id: int,
    payload: GoalUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    goal = await _get_owned_goal(goal_id, current_user, db)
    data = payload.model_dump(exclude_unset=True)
    for field, value in data.items():
        if field == "today_task" and payload.today_task is not None:
            value = payload.today_task.model_dump()
        if field == "plan" and payload.plan is not None:
            value = [{**p.model_dump(), "id": p.id or f"p{i}"} for i, p in enumerate(payload.plan)]
        setattr(goal, field, value)
    await db.commit()
    await db.refresh(goal, attribute_names=["milestones"])
    return goal


@router.delete("/{goal_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_goal(
    goal_id: int,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    goal = await _get_owned_goal(goal_id, current_user, db)
    await db.delete(goal)
    await db.commit()
    return None


@router.post("/{goal_id}/checkin", response_model=GoalSchema)
async def checkin_goal(
    goal_id: int,
    payload: CheckinRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """日检视打卡：更新今日任务状态、累计连胜，并写一条打卡记录。"""
    if payload.status not in _VALID_CHECKIN:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"status 必须是 {sorted(_VALID_CHECKIN)} 之一",
        )
    goal = await _get_owned_goal(goal_id, current_user, db)

    tt = dict(goal.today_task or {})
    tt["status"] = payload.status
    if payload.status == "done":
        goal.streak_days += 1
        tt["streakDays"] = goal.streak_days
    goal.today_task = tt

    db.add(
        Checkin(
            user_id=current_user.id,
            goal_id=goal.id,
            status=payload.status,
            note=payload.note,
        )
    )
    await db.commit()
    await db.refresh(goal, attribute_names=["milestones"])
    return goal
