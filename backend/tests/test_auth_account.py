"""账号体系端点测试（F11）：手机号 dev mock 全链路 + 华为未配置报错。

测试 DB 由 conftest 的 db_engine fixture 建全新临时库（含 union_id/phone 新列），
dev mock 验证码存于 app.core.sms._dev_codes（进程内），测试直接读取以完成登录流。
"""
from app.core.sms import _dev_codes


def test_phone_login_flow(client):
    """发码 → 读 dev mock 码 → 登录 → 携带 token 访问 /me 全链路。"""
    phone = "13800138000"
    r = client.post("/api/auth/phone-send-code", json={"phone": phone})
    assert r.status_code == 200
    assert r.json()["sent"] is True

    code = _dev_codes.get(phone)
    assert code is not None

    r2 = client.post("/api/auth/phone-login", json={"phone": phone, "code": code})
    assert r2.status_code == 200
    token = r2.json()["accessToken"]
    assert token

    r3 = client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"})
    assert r3.status_code == 200


def test_phone_login_wrong_code(client):
    """验证码错误应 400。"""
    phone = "13800138001"
    client.post("/api/auth/phone-send-code", json={"phone": phone})
    r = client.post("/api/auth/phone-login", json={"phone": phone, "code": "000000"})
    assert r.status_code == 400


def test_phone_send_code_invalid_format(client):
    """手机号格式非法应 400。"""
    r = client.post("/api/auth/phone-send-code", json={"phone": "123"})
    assert r.status_code == 400


def test_huawei_login_not_configured(client, monkeypatch):
    """未配置华为 secret → 503 明确告知未配置（隔离 .env 真实凭据）。"""
    monkeypatch.setattr("app.core.config.settings.HUAWEI_CLIENT_ID", "")
    monkeypatch.setattr("app.core.config.settings.HUAWEI_CLIENT_SECRET", "")
    r = client.post("/api/auth/huawei-login", json={"authorizationCode": "dummy", "unionId": "test_union_1"})
    assert r.status_code == 503


def test_huawei_login_success(client, monkeypatch):
    """授权码验证通过 → 用前端提供的 unionId 建/绑账号并返回 JWT，且幂等。"""
    monkeypatch.setattr("app.core.config.settings.HUAWEI_CLIENT_ID", "x")
    monkeypatch.setattr("app.core.config.settings.HUAWEI_CLIENT_SECRET", "y")

    async def _verify_ok(code: str) -> str:
        return "u_abc"

    monkeypatch.setattr("app.routes.auth.exchange_huawei_code", _verify_ok)

    r = client.post("/api/auth/huawei-login", json={"authorizationCode": "real", "unionId": "u_abc"})
    assert r.status_code == 200
    token = r.json()["accessToken"]
    assert token

    # 同一 unionId 二次登录应返回同一用户（幂等）
    r2 = client.post("/api/auth/huawei-login", json={"authorizationCode": "real2", "unionId": "u_abc"})
    assert r2.status_code == 200
    id1 = client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"}).json()["id"]
    id2 = client.get("/api/auth/me", headers={"Authorization": f"Bearer {r2.json()['accessToken']}"}).json()["id"]
    assert id1 == id2


def test_phone_login_idempotent(client):
    """同手机号多次登录返回同一用户（幂等）。"""
    from app.routes.auth import _phone_rate_limit

    phone = "13800138002"
    client.post("/api/auth/phone-send-code", json={"phone": phone})
    t1 = client.post(
        "/api/auth/phone-login", json={"phone": phone, "code": _dev_codes[phone]}
    ).json()["accessToken"]

    # 重新发码前清空频率限制缓存（verify_code 已消费首码，需发新码；频率限制是测试副作用非被测逻辑）
    _phone_rate_limit.clear()
    client.post("/api/auth/phone-send-code", json={"phone": phone})
    t2 = client.post(
        "/api/auth/phone-login", json={"phone": phone, "code": _dev_codes[phone]}
    ).json()["accessToken"]

    id1 = client.get("/api/auth/me", headers={"Authorization": f"Bearer {t1}"}).json()["id"]
    id2 = client.get("/api/auth/me", headers={"Authorization": f"Bearer {t2}"}).json()["id"]
    assert id1 == id2


def test_device_login_flow(client):
    """游客设备号登录（合法 UUID deviceId）→ 携带 token 访问 /me 全链路。"""
    r = client.post(
        "/api/auth/device-login",
        json={"deviceId": "00000000-0000-4000-8000-000000000001"},
    )
    assert r.status_code == 200
    token = r.json()["accessToken"]
    assert token
    assert client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"}).status_code == 200


def test_device_login_invalid_device_id(client):
    """deviceId 非 UUID（任意字符串）→ 400（S4：拒绝畸形/伪造标识）。"""
    from app.routes.auth import _device_rate_limit

    _device_rate_limit.clear()
    # 畸形 deviceId
    assert client.post("/api/auth/device-login", json={"deviceId": "dev_test_001"}).status_code == 400
    # 空串
    assert client.post("/api/auth/device-login", json={"deviceId": ""}).status_code == 400


def test_device_login_rate_limited(client):
    """同一 IP 在窗口内超过上限 → 429（S4：防伪造 deviceId 高频刷库）。"""
    from app.routes.auth import _device_rate_limit, _DEVICE_RATE_MAX

    _device_rate_limit.clear()
    device_id = "11111111-1111-4111-8111-111111111111"
    ok = 0
    for _ in range(_DEVICE_RATE_MAX):
        r = client.post("/api/auth/device-login", json={"deviceId": device_id})
        if r.status_code == 200:
            ok += 1
    assert ok == _DEVICE_RATE_MAX
    # 超出上限后拒绝
    assert client.post("/api/auth/device-login", json={"deviceId": device_id}).status_code == 429


def test_me_requires_token(client):
    """无 token 访问受保护端点应 401。"""
    assert client.get("/api/auth/me").status_code == 401


def test_me_invalid_token(client):
    """无效 token 应 401。"""
    assert client.get(
        "/api/auth/me", headers={"Authorization": "Bearer not-a-valid-token"}
    ).status_code == 401


def test_phone_disabled_in_prod_without_sms(client, monkeypatch):
    """生产环境未配置真实短信商 → 手机号登录端点 fail-fast 503。"""
    monkeypatch.setattr("app.core.config.settings.ENVIRONMENT", "production")
    monkeypatch.setattr("app.core.config.settings.SMS_API_KEY", "")
    r = client.post("/api/auth/phone-login", json={"phone": "13800138000", "code": "x"})
    assert r.status_code == 503


def test_phone_send_code_rate_limited(client, monkeypatch):
    """同一手机号 60s 内重复发码应 429。"""
    monkeypatch.setattr("app.core.config.settings.ENVIRONMENT", "development")
    monkeypatch.setattr("app.core.config.settings.SMS_API_KEY", "")
    phone = "13800138111"
    assert client.post("/api/auth/phone-send-code", json={"phone": phone}).status_code == 200
    assert client.post("/api/auth/phone-send-code", json={"phone": phone}).status_code == 429


def test_logout_revokes_token(client):
    """登出后旧 token 立即失效（jti 吊销）。"""
    phone = "13800138099"
    client.post("/api/auth/phone-send-code", json={"phone": phone})
    token = client.post(
        "/api/auth/phone-login", json={"phone": phone, "code": _dev_codes[phone]}
    ).json()["accessToken"]
    assert client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"}).status_code == 200
    assert client.post("/api/auth/logout", headers={"Authorization": f"Bearer {token}"}).status_code == 200
    # 旧 token 立即失效
    assert client.get("/api/auth/me", headers={"Authorization": f"Bearer {token}"}).status_code == 401
