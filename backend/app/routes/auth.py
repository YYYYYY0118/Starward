"""鉴权路由：设备号 / 华为一键登录 / 手机号验证码登录换 token（F11 账号体系）。

- device-login：游客路径（最小 user，设备号换 JWT），对应入口页「先随便看看」。
- huawei-login：后端用授权码换真实 union_id 建/绑账号（union_id 绝不由前端提供，防冒用）。
- phone-send-code / phone-login：短信验证码登录（未配置短信商走 dev mock）。
- logout：主动吊销当前 token（jti 写入 RevokedToken，旧 JWT 立即失效）。

安全约定：
- 建号统一走 _get_or_create_user，并发唯一冲突回滚重查，避免 race condition 500。
- 生产环境（ENVIRONMENT=production）未配置真实短信商时，手机号登录端点 fail-fast 返回 503，
  禁止把 dev mock 校验带上生产。
- 短信验证码加内存级频率限制（60s/号），防爆破。
- device-login（游客，无 token 前置）加内存级频率限制（按客户端 IP 滑动窗口）+ deviceId
  格式校验，防伪造任意 deviceId 高频刷库建号（S4）。
"""
import re
import time
import uuid
from datetime import datetime, timezone
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends, HTTPException, Request, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.exc import IntegrityError

from app.api.deps import get_current_user
from app.core.config import settings
from app.core.db import get_db
from app.core.huawei import (
    HuaweiExchangeError,
    HuaweiNotConfigured,
    exchange_huawei_code,
)
from app.core.security import create_access_token, decode_token
from app.core.sms import send_code, verify_code
from app.models import RevokedToken, User
from app.schemas import BaseSchema

router = APIRouter(prefix="/auth", tags=["auth"])

_PHONE_RE = re.compile(r"^1[3-9]\d{9}$")
# device-login 的 deviceId 须为标准 UUID（前端 util.generateRandomUUID() 产物），
# 拒绝任意字符串，缩小可被持久化的脏数据面（配合频限共同防刷库）。
_DEVICE_ID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)

# 手机号验证码频率限制：phone -> 上次发送时间戳(monotonic)，内存级（多 worker 不共享，MVP 够用）。
_phone_rate_limit: Dict[str, float] = {}
_PHONE_RATE_WINDOW: float = 60.0

# device-login 频率限制：client IP -> 最近请求时间戳列表（滑动窗口），内存级（MVP 够用）。
# 游客登录仅在 token 失效时偶发触发，60s 内 20 次上限远高于正常需求，足以挡住高频刷库。
_device_rate_limit: Dict[str, list] = {}
_DEVICE_RATE_WINDOW: float = 60.0
_DEVICE_RATE_MAX: int = 20


class DeviceLoginRequest(BaseSchema):
    deviceId: str
    reminderOptions: Optional[List[str]] = None


class HuaweiLoginRequest(BaseSchema):
    authorizationCode: str
    unionId: str  # 前端授权响应附带，仅作一致性校验；建号以后端换得的 union_id 为准


class PhoneCodeRequest(BaseSchema):
    phone: str


class PhoneLoginRequest(BaseSchema):
    phone: str
    code: str


class TokenResponse(BaseSchema):
    accessToken: str
    tokenType: str = "bearer"


class UserSchema(BaseSchema):
    id: int
    device_id: str
    reminder_options: Optional[List[str]] = None


def _gen_device_id() -> str:
    """生成唯一 device_id（华为/手机号新建用户时需要，保证非空唯一）。"""
    return f"acct_{uuid.uuid4().hex}"


def _is_valid_phone(phone: str) -> bool:
    return bool(_PHONE_RE.match(phone or ""))


def _is_valid_device_id(device_id: str) -> bool:
    """deviceId 须为前端生成的 UUID，拒绝任意/畸形字符串。"""
    return bool(_DEVICE_ID_RE.match(device_id or ""))


def _client_ip(request: Request) -> str:
    """取客户端真实 IP：优先 X-Forwarded-For（反向代理后），否则直连 IP。"""
    xff = request.headers.get("X-Forwarded-For")
    if xff:
        return xff.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def _check_device_rate_limit(ip: str) -> None:
    """device-login 滑动窗口频限：60s 内同 IP 超过 _DEVICE_RATE_MAX 次则 429。"""
    now = time.monotonic()
    hits = _device_rate_limit.get(ip, [])
    # 修剪窗口外的时间戳
    hits = [t for t in hits if now - t < _DEVICE_RATE_WINDOW]
    if len(hits) >= _DEVICE_RATE_MAX:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="设备登录过于频繁，请稍后再试",
        )
    hits.append(now)
    _device_rate_limit[ip] = hits


def _issue_token(user: User, login_type: str) -> TokenResponse:
    """统一签发 JWT，login_type 标记来源（device/huawei/phone）。"""
    return TokenResponse(
        accessToken=create_access_token(
            user_id=user.id,
            device_id=user.device_id,
            login_type=login_type,
        )
    )


async def _get_or_create_user(
    db: AsyncSession, lookup: dict, create: Optional[dict] = None
) -> User:
    """按 lookup 查用户，存在则返回；不存在则尝试新建（用 create 字段）。

    并发下双 insert 触发唯一冲突时回滚并重查一次，避免 500（race condition 防护）。
    """
    create = create or dict(lookup)
    result = await db.execute(select(User).filter_by(**lookup))
    user = result.scalar_one_or_none()
    if user is not None:
        return user
    try:
        user = User(**create)
        db.add(user)
        await db.commit()
        await db.refresh(user)
        return user
    except IntegrityError:
        await db.rollback()
        result = await db.execute(select(User).filter_by(**lookup))
        existing = result.scalar_one_or_none()
        if existing is not None:
            return existing
        raise


@router.post("/device-login", response_model=TokenResponse)
async def device_login(
    body: DeviceLoginRequest,
    request: Request,
    db: AsyncSession = Depends(get_db),
):
    """设备号登录（游客）：已存在则更新提醒选项，否则创建最小 user。返回 JWT。

    S4 防护：先按客户端 IP 做滑动窗口频限（防高频刷库），再校验 deviceId 格式。
    """
    _check_device_rate_limit(_client_ip(request))
    if not _is_valid_device_id(body.deviceId):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="deviceId 格式不正确",
        )
    user = await _get_or_create_user(db, {"device_id": body.deviceId}, {"device_id": body.deviceId})
    if body.reminderOptions is not None:
        user.reminderOptions = body.reminderOptions
        await db.commit()
        await db.refresh(user)
    return _issue_token(user, "device")


@router.post("/huawei-login", response_model=TokenResponse)
async def huawei_login(body: HuaweiLoginRequest, db: AsyncSession = Depends(get_db)):
    """华为登录：后端用授权码换真实 union_id 建/绑账号后返回 JWT。

    安全：union_id 由后端解析华为 id_token 得到，绝不信任前端传入值（防冒用）。
    body.unionId 仅作一致性校验（不一致视为前端异常，拒绝）。
    """
    try:
        real_union = await exchange_huawei_code(body.authorizationCode)
    except HuaweiNotConfigured as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc))
    except HuaweiExchangeError as exc:
        raise HTTPException(status_code=status.HTTP_502_BAD_GATEWAY, detail=str(exc))

    if body.unionId and body.unionId != real_union:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="unionId 与授权凭证不一致",
        )

    user = await _get_or_create_user(
        db,
        lookup={"union_id": real_union},
        create={"union_id": real_union, "device_id": _gen_device_id()},
    )
    return _issue_token(user, "huawei")


@router.post("/phone-send-code", status_code=status.HTTP_200_OK)
async def phone_send_code(body: PhoneCodeRequest):
    """发送短信验证码（未配置短信商走 dev mock，验证码打印到服务端日志）。

    频率限制：同一手机号 60s 内仅发一次（内存级防刷）。
    生产环境未配置真实短信商 → 503 fail-fast，禁止 mock 登录带上生产。
    """
    if not _is_valid_phone(body.phone):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="手机号格式不正确")

    now = time.monotonic()
    last = _phone_rate_limit.get(body.phone)
    if last is not None and now - last < _PHONE_RATE_WINDOW:
        raise HTTPException(
            status_code=status.HTTP_429_TOO_MANY_REQUESTS,
            detail="验证码发送过于频繁，请稍后再试",
        )
    _phone_rate_limit[body.phone] = now

    if settings.ENVIRONMENT == "production" and not settings.SMS_API_KEY:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="短信服务未配置，暂不支持手机号登录",
        )

    await send_code(body.phone)
    return {"sent": True}


@router.post("/phone-login", response_model=TokenResponse)
async def phone_login(body: PhoneLoginRequest, db: AsyncSession = Depends(get_db)):
    """手机号验证码登录：校验码后建/绑账号并返回 JWT。"""
    if settings.ENVIRONMENT == "production" and not settings.SMS_API_KEY:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="短信服务未配置，暂不支持手机号登录",
        )
    if not _is_valid_phone(body.phone):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="手机号格式不正确")
    if not await verify_code(body.phone, body.code):
        raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="验证码错误或已过期")
    user = await _get_or_create_user(
        db,
        lookup={"phone": body.phone},
        create={"phone": body.phone, "device_id": _gen_device_id()},
    )
    return _issue_token(user, "phone")


@router.post("/logout", status_code=status.HTTP_200_OK)
async def logout(
    request: Request,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """退出登录：吊销当前 token（jti 写入 RevokedToken），旧 JWT 立即失效。"""
    auth = request.headers.get("Authorization", "")
    if auth.startswith("Bearer "):
        try:
            payload = decode_token(auth[7:])
            jti = payload.get("jti")
            exp = payload.get("exp")
            if jti:
                db.add(
                    RevokedToken(
                        jti=jti,
                        exp=datetime.fromtimestamp(exp, tz=timezone.utc) if exp else None,
                    )
                )
                await db.commit()
        except Exception:
            # 解码失败（理论上不会，get_current_user 已校验）不影响登出结果
            pass
    return {"ok": True}


@router.get("/me", response_model=UserSchema)
async def me(current_user: User = Depends(get_current_user)):
    """返回当前登录用户（携带有效 token 方可访问，验证鉴权链路）。"""
    return current_user
