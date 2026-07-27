"""OpenAICompatibleProvider.function_call 默认 max_tokens 锁值测试。

背景：目标抽取的 arguments 是嵌套 JSON（多 KR × 多 milestones），
max_tokens 默认值必须足够大，否则思考型模型的 reasoning 挤占预算，
会截在最后一个 milestone 的 title 中途 → 关键步骤内容被截断。
该值一旦被覆盖，回归路径是：用户实测 milestone 又截断 → 排查耗时。
"""
import asyncio
from unittest.mock import patch

import httpx

from app.services.llm.openai_compatible import OpenAICompatibleProvider


class _FakeResp:
    def __init__(self, payload: dict) -> None:
        self.status_code = 200
        self._payload = payload

    def raise_for_status(self) -> None:
        pass

    def json(self) -> dict:
        return self._payload


class _CapturingClient:
    """捕获请求 payload，模拟一次成功 FC 响应。"""

    def __init__(self) -> None:
        self.captured: dict | None = None

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc) -> bool:
        return False

    async def post(self, *args, **kwargs) -> _FakeResp:
        self.captured = kwargs.get("json")
        return _FakeResp(
            {
                "choices": [
                    {"message": {"content": "", "tool_calls": []}, "finish_reason": "stop"}
                ],
                "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
            }
        )


def _make_provider() -> OpenAICompatibleProvider:
    p = OpenAICompatibleProvider(
        api_key="test-key", base_url="http://fake", model="m", name="fake"
    )
    p.available = True
    return p


def test_function_call_default_max_tokens_is_8192():
    """默认 max_tokens 必须给足空间（4096 在思考模型上仍会截断里程碑）。"""

    async def _run() -> None:
        p = _make_provider()
        cap = _CapturingClient()
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: cap,
        ):
            await p.function_call([{"role": "user", "content": "hi"}], tools=[])
        assert cap.captured is not None
        assert cap.captured["max_tokens"] == 8192

    asyncio.run(_run())


def test_function_call_kwargs_override_max_tokens():
    """调用方可通过 kwargs 覆盖默认值（防止默认值未来再调大时被迫改调用方）。"""

    async def _run() -> None:
        p = _make_provider()
        cap = _CapturingClient()
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: cap,
        ):
            await p.function_call(
                [{"role": "user", "content": "hi"}], tools=[], max_tokens=2048
            )
        assert cap.captured["max_tokens"] == 2048

    asyncio.run(_run())


def test_extract_prompt_requires_kr_for_behavioral_kr():
    """行为型 KR（无量化指标，如『建立扎实的指法』）也必须给 kr 字段，
    否则前端 TextInput 会退化成『0 0 1』无单位占位，用户看不懂。"""
    from app.capabilities.extract_goal import _EXTRACT_SYSTEM_PROMPT

    assert "行为型 KR" in _EXTRACT_SYSTEM_PROMPT
    assert "startValue:0, currentValue:0, targetValue:1, unit:'项'" in _EXTRACT_SYSTEM_PROMPT
    assert "前端没收到 kr 会退化成" in _EXTRACT_SYSTEM_PROMPT