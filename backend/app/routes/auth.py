"""鉴权路由：设备号登录换 token（最小 user，P0.4）。"""
from typing import List, Optional

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.core.security import create_access_token
from app.models import User
from app.schemas import BaseSchema

router = APIRouter(prefix="/auth", tags=["auth"])


class DeviceLoginRequest(BaseSchema):
    device_id: str  # 请求体 camelCase(deviceId) -> 别名自动接收
    reminder_options: Optional[List[str]] = None


class TokenResponse(BaseSchema):
    access_token: str  # 响应体 camelCase(accessToken) 输出
    token_type: str = "bearer"


class UserSchema(BaseSchema):
    id: int
    device_id: str
    reminder_options: Optional[List[str]] = None


@router.post("/device-login", response_model=TokenResponse)
async def device_login(body: DeviceLoginRequest, db: AsyncSession = Depends(get_db)):
    """设备号登录：已存在则更新提醒选项，否则创建最小 user。返回 JWT。"""
    result = await db.execute(select(User).where(User.device_id == body.device_id))
    user = result.scalar_one_or_none()
    if user is None:
        user = User(device_id=body.device_id)
        db.add(user)
    if body.reminder_options is not None:
        user.reminder_options = body.reminder_options
    await db.commit()
    await db.refresh(user)

    token = create_access_token(user_id=user.id, device_id=user.device_id)
    return TokenResponse(access_token=token)


@router.get("/me", response_model=UserSchema)
async def me(current_user: User = Depends(get_current_user)):
    """返回当前登录用户（携带有效 token 方可访问，验证鉴权链路）。"""
    return current_user
