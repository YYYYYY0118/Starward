"""FastAPI 依赖注入：数据库会话与当前用户解析。"""
from typing import AsyncGenerator, Optional

from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.db import get_db
from app.core.security import decode_token
from app.models import User

# 自动从 Authorization: Bearer <token> 提取；缺头时不立即报错（交给我们自己判断）
_bearer = HTTPBearer(auto_error=False)


async def get_current_user(
    creds: Optional[HTTPAuthorizationCredentials] = Depends(_bearer),
    db: AsyncSession = Depends(get_db),
) -> User:
    """受保护路由依赖：解析 token、加载 user；任何失败均 401。"""
    if creds is None or not creds.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="缺少访问凭证",
            headers={"WWW-Authenticate": "Bearer"},
        )
    payload = decode_token(creds.credentials)
    user_id = int(payload.get("sub"))
    # 主动吊销检查（退出登录写入 RevokedToken）；旧 token 无 jti 时跳过（兼容升级前签发）。
    jti = payload.get("jti")
    if jti is not None:
        from sqlalchemy import select

        from app.models import RevokedToken

        result = await db.execute(select(RevokedToken).where(RevokedToken.jti == jti))
        revoked = result.scalar_one_or_none()
        if revoked is not None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="凭证已失效，请重新登录",
                headers={"WWW-Authenticate": "Bearer"},
            )
    user = await db.get(User, user_id)
    if user is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="用户不存在或已被删除",
        )
    return user
