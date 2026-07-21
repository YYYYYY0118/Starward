"""华为账号登录（服务端）：验证前端传来的 authorization_code 有效性。

标准 OAuth2 授权码流程（server-side）：
  用 client_id + client_secret + authorization_code 调华为 token 接口，验证授权码有效
  （即用户确实在端上完成了华为授权）。用户唯一标识 unionId 由前端授权响应
  AuthorizationWithHuaweiIDCredential 直接提供（含 unionId/nickname/avatarUri），
  无需再调华为 userinfo REST 接口——该端点对 HarmonyOS Account Kit 标准登录不适用
  （实测返回 404）。

client_id 由前端 module.json5 的 metadata 提供（公开安全），client_secret 必须仅存后端
（AppGallery Connect 应用凭据），绝不下发前端。未配置 secret 时直接抛 HuaweiNotConfigured，
由路由层转 503 明确告知「华为登录未配置」。
"""
import base64
import json
import logging

import httpx

from app.core.config import settings

logger = logging.getLogger(__name__)


class HuaweiNotConfigured(Exception):
    """华为登录未配置（client_id / client_secret 为空）。"""


class HuaweiExchangeError(Exception):
    """授权码验证失败（网络/接口/字段缺失）。"""


def _b64url_decode(seg: str) -> bytes:
    seg = seg + "=" * (-len(seg) % 4)
    return base64.urlsafe_b64decode(seg)


def _union_id_from_id_token(id_token: str) -> str:
    """从华为 id_token(JWT) 的 payload 取 union_id。

    依赖后端→华为 token 端点的 TLS 保护（server-to-server，响应不会被中间人篡改）。
    生产环境应进一步验签华为 JWKS（RS256/ES256），此处为 MVP 简化，仅解码 payload。
    """
    try:
        payload_b64 = id_token.split(".")[1]
        payload = json.loads(_b64url_decode(payload_b64))
    except (IndexError, ValueError) as exc:
        raise HuaweiExchangeError(f"华为 id_token 解析失败: {exc}") from exc
    union_id = payload.get("union_id") or payload.get("sub")
    if not union_id:
        raise HuaweiExchangeError("华为 token 响应未包含 union_id")
    return union_id


async def exchange_huawei_code(authorization_code: str) -> str:
    """用授权码换真实 union_id（server-side OAuth2）。返回华为账号 union_id。

    安全要点：union_id 由后端解析华为返回的 id_token 得到，绝不使用前端传入值，
    避免前端伪造任意 unionId 冒用他人账号（原 verify_huawei_code 仅校验 code 有效但信任前端 unionId）。
    """
    client_id: str = settings.HUAWEI_CLIENT_ID
    client_secret: str = settings.HUAWEI_CLIENT_SECRET
    if not client_id or not client_secret:
        raise HuaweiNotConfigured(
            "华为登录未配置：缺少 HUAWEI_CLIENT_ID / HUAWEI_CLIENT_SECRET"
        )

    async with httpx.AsyncClient(timeout=10.0) as client:
        token_resp = await client.post(
            settings.HUAWEI_TOKEN_URL,
            data={
                "grant_type": "authorization_code",
                "client_id": client_id,
                "client_secret": client_secret,
                "code": authorization_code,
                "redirect_uri": settings.HUAWEI_REDIRECT_URI,
            },
            headers={"Content-Type": "application/x-www-form-urlencoded"},
        )
        if token_resp.status_code != 200:
            logger.error(
                "华为 token 接口返回 %s: %s", token_resp.status_code, token_resp.text
            )
            raise HuaweiExchangeError(
                f"华为 token 接口返回 {token_resp.status_code}: {token_resp.text[:200]}"
            )
        data = token_resp.json()
        id_token = data.get("id_token")
        if not id_token:
            raise HuaweiExchangeError("华为 token 响应缺少 id_token（无法取得 union_id）")
        return _union_id_from_id_token(id_token)
