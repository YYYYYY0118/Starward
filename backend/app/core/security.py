"""JWT 鉴权工具（P0.4 最小 user）。

登录形态：鸿蒙设备号（device_id）换 token，无需密码。
token 内承载 user_id（sub）与 device_id（dev），便于后续校验换机。
jti 用于主动吊销（退出登录时把 jti 写入 RevokedToken 表）。
"""
import uuid
from datetime import datetime, timedelta, timezone

import jwt
from fastapi import HTTPException, status

from app.core.config import settings


def _now() -> datetime:
    return datetime.now(timezone.utc)


def create_access_token(*, user_id: int, device_id: str, login_type: str = "device") -> str:
    """签发访问令牌。有效期由配置 ACCESS_TOKEN_EXPIRE_MINUTES 控制。

    login_type 标记本次登录方式（device/huawei/phone），写入 payload.typ，
    便于后续审计与多端换绑判断（同一 user 可由不同方式登录）。
    jti 为唯一标识，供退出登录时主动吊销（见 deps.get_current_user 的吊销检查）。
    """
    expire = _now() + timedelta(minutes=settings.ACCESS_TOKEN_EXPIRE_MINUTES)
    payload = {
        "sub": str(user_id),
        "dev": device_id,
        "exp": expire,
        "iat": _now(),
        "typ": login_type,
        "jti": uuid.uuid4().hex,
    }
    return jwt.encode(payload, settings.JWT_SECRET, algorithm=settings.JWT_ALGORITHM)


def decode_token(token: str) -> dict:
    """解码并校验令牌。失败统一抛 401（缺签名/过期/被篡改）。"""
    try:
        return jwt.decode(token, settings.JWT_SECRET, algorithms=[settings.JWT_ALGORITHM])
    except jwt.PyJWTError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="无效或已过期的凭证",
            headers={"WWW-Authenticate": "Bearer"},
        ) from exc
