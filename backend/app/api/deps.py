"""FastAPI 依赖注入：数据库会话与当前用户解析。"""
import asyncio
import logging
from typing import AsyncGenerator, Optional

from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy import delete, func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.db import get_db
from app.core.security import decode_token
from app.models import RevokedToken, User

logger = logging.getLogger(__name__)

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


async def purge_expired_revoked_tokens(db: AsyncSession) -> int:
    """删除已过期的吊销记录（exp 非空且早于当前时间）。

    保留 ``exp IS NULL`` 的记录：它们是兼容旧 token / 无 jti 的永久吊销，
    不能因"无过期时间"被清理，否则会重新放行已注销会话（安全回归）。
    返回被删除的行数。
    """
    result = await db.execute(
        delete(RevokedToken).where(
            RevokedToken.exp.is_not(None),
            RevokedToken.exp < func.now(),
        )
    )
    await db.commit()
    return result.rowcount or 0


async def _revoked_token_purge_loop(interval_seconds: int = 3600) -> None:
    """后台周期清理已过期吊销 token 的协程，由 lifespan 以 ``create_task`` 启动。

    进程关闭时由 lifespan ``cancel()``；循环体捕获非取消异常，避免单次 DB
    错误导致整个清理循环退出。无限 ``sleep`` 使 cancel 总能命中睡眠点。
    """
    from app.core.db import SessionLocal

    while True:
        try:
            await asyncio.sleep(interval_seconds)
        except asyncio.CancelledError:
            raise
        try:
            async with SessionLocal() as db:
                deleted = await purge_expired_revoked_tokens(db)
            if deleted:
                logger.info("purged %d expired revoked tokens", deleted)
        except Exception:
            logger.exception("revoked token purge loop error")
