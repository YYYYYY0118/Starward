"""安全门禁与 JWT 解析测试（P0）。

覆盖：
- create_access_token / decode_token 往返
- decode 非法 token 抛 401
- config._enforce_production_config 的 fail-fast 门禁（默认密钥/短密钥/默认 CORS 拒绝、强密钥+真实 CORS 放行）
- 开发环境宽松（不触发门禁）
"""
import pytest

from app.core.config import Settings, _DEV_JWT_SECRET_DEFAULT
from app.core.security import create_access_token, decode_token


def test_create_token_roundtrip():
    token = create_access_token(user_id=1, device_id="d1")
    payload = decode_token(token)
    assert payload["sub"] == "1"
    assert payload["dev"] == "d1"
    assert payload["typ"] == "device"


def test_decode_invalid_token_raises():
    with pytest.raises(Exception):
        decode_token("not-a-valid-token")


def test_token_has_jti():
    """每个 token 应带唯一 jti，供退出登录主动吊销。"""
    token = create_access_token(user_id=1, device_id="d1")
    payload = decode_token(token)
    assert "jti" in payload and payload["jti"]
    # 不同 token 的 jti 不同
    assert decode_token(create_access_token(user_id=1, device_id="d1"))["jti"] != payload["jti"]


def test_production_rejects_default_secret():
    with pytest.raises(ValueError):
        Settings(
            _env_file=None,
            ENVIRONMENT="production",
            JWT_SECRET=_DEV_JWT_SECRET_DEFAULT,
        )


def test_production_rejects_short_secret():
    with pytest.raises(ValueError):
        Settings(
            _env_file=None,
            ENVIRONMENT="production",
            JWT_SECRET="short",
        )


def test_production_rejects_default_cors():
    with pytest.raises(ValueError):
        Settings(
            _env_file=None,
            ENVIRONMENT="production",
            JWT_SECRET="x" * 32,
        )


def test_production_ok_with_strong_secret_and_real_cors():
    s = Settings(
        _env_file=None,
        ENVIRONMENT="production",
        JWT_SECRET="x" * 32,
        CORS_ORIGINS="https://app.example.com",
    )
    assert s.ENVIRONMENT == "production"
    assert s.cors_origins == ["https://app.example.com"]


def test_dev_accepts_default_secret():
    # 开发/测试环境宽松，不触发门禁
    s = Settings(_env_file=None, ENVIRONMENT="development")
    assert s.JWT_SECRET == _DEV_JWT_SECRET_DEFAULT
