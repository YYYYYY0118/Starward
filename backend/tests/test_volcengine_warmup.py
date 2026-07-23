"""VolcengineProvider 启动期鉴权探测 + 友好兜底单测。

不触网：用 unittest.mock 把 httpx.AsyncClient 替换成返回指定状态码的假客户端，
验证 warmup 的可用标记逻辑，以及 available=False 时方法入口直接抛
ProviderUnavailableError（走路由层友好兜底，不再每次真实请求都拿 403）。
"""
import asyncio
from unittest.mock import patch

import httpx
import pytest

from app.services.llm.base import ProviderUnavailableError
from app.services.llm.volcengine import VolcengineProvider


class _FakeResp:
    def __init__(self, status: int) -> None:
        self.status_code = status

    def raise_for_status(self) -> None:
        if self.status_code >= 400:
            raise httpx.HTTPStatusError("err", request=object(), response=self)


class _FakeClient:
    def __init__(self, status: int) -> None:
        self._status = status

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc) -> bool:
        return False

    async def post(self, *args, **kwargs) -> _FakeResp:
        return _FakeResp(self._status)


def _make_provider() -> VolcengineProvider:
    p = VolcengineProvider()
    # 绕过 settings，直接注入实例属性，避免触网/依赖环境变量
    p.api_key = "test-key"
    p.base_url = "http://fake"
    p.model = "m"
    p.available = True
    return p


def test_warmup_403_marks_unavailable():
    async def _run() -> None:
        p = _make_provider()
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: _FakeClient(403),
        ):
            await p.warmup()
        assert p.available is False

    asyncio.run(_run())


def test_warmup_200_keeps_available():
    async def _run() -> None:
        p = _make_provider()
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: _FakeClient(200),
        ):
            await p.warmup()
        assert p.available is True

    asyncio.run(_run())


def test_warmup_500_keeps_available():
    """5xx/网络不确定：不误杀有效 key，保留 available=True。"""

    async def _run() -> None:
        p = _make_provider()
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: _FakeClient(500),
        ):
            await p.warmup()
        assert p.available is True

    asyncio.run(_run())


def test_stream_chat_raises_when_unavailable():
    """available=False 时 stream_chat 在入口直接抛，不触网。"""

    async def _run() -> None:
        p = _make_provider()
        p.available = False
        with pytest.raises(ProviderUnavailableError):
            async for _ in p.stream_chat([{"role": "user", "content": "hi"}]):
                pass

    asyncio.run(_run())


def test_check_resp_403_raises_provider_unavailable():
    async def _run() -> None:
        p = _make_provider()
        try:
            p._check_resp(_FakeResp(403))
            raise AssertionError("expected ProviderUnavailableError")
        except ProviderUnavailableError:
            pass
        assert p.available is False

    asyncio.run(_run())
