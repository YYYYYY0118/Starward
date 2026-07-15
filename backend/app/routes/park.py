"""候航区路由（P0.5）：park_items 的 CRUD。"""
from typing import List

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import ParkItem, User
from app.schemas.goal import ParkItemCreate, ParkItemSchema

router = APIRouter(prefix="/park", tags=["park"])


async def _get_owned_item(item_id: int, user: User, db: AsyncSession) -> ParkItem:
    item = await db.get(ParkItem, item_id)
    if item is None or item.user_id != user.id:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="候航区项不存在")
    return item


@router.get("", response_model=List[ParkItemSchema])
async def list_park(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    result = await db.execute(
        select(ParkItem).where(ParkItem.user_id == current_user.id).order_by(ParkItem.id)
    )
    return result.scalars().all()


@router.post("", response_model=ParkItemSchema, status_code=status.HTTP_201_CREATED)
async def create_park(
    payload: ParkItemCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    item = ParkItem(user_id=current_user.id, text=payload.text, conflict=payload.conflict)
    db.add(item)
    await db.commit()
    await db.refresh(item)
    return item


@router.delete("/{item_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_park(
    item_id: int,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    item = await _get_owned_item(item_id, current_user, db)
    await db.delete(item)
    await db.commit()
    return None
