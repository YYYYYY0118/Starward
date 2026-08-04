"""方案 1 验证：stream_chat 流式 tool_calls 聚合 ≡ function_call 一次性返回。

目标：在不动真实 LLM 的前提下，证明「主流式透传意图」聚合出的 tool_calls
与「单独第二轮 FC」返回的 tool_calls 逐元素等价，从而保证
``CapabilityOrchestrator.run_streaming`` 与 ``run`` 的能力分发结果一致
（效果不变差）。

mock 风格沿用 test_llm_function_call_maxtokens.py：``patch httpx.AsyncClient``
注入假流式响应，零真实网络、零新依赖。
"""
import asyncio
import json
from unittest.mock import AsyncMock, patch

from app.capabilities import get_capability
from app.capabilities.base import CapabilityContext
from app.capabilities.orchestrator import CapabilityOrchestrator
from app.services.llm.openai_compatible import (
    OpenAICompatibleProvider,
    aggregate_stream_tool_calls,
)


# ---- 等价基准（非流式 function_call 会返回的 tool_calls）----

def _fc_style_tool_calls() -> list:
    return [
        {
            "id": "call_1",
            "type": "function",
            "function": {
                "name": "create_goal",
                "arguments": '{"title": "每天晨跑3公里", "type": "long"}',
            },
        },
        {
            "id": "call_2",
            "type": "function",
            "function": {"name": "delete_goal", "arguments": '{"goal_title": "旧目标"}'},
        },
    ]


def _stream_deltas_for(equivalent: list) -> list:
    """把『一次性返回』的 tool_calls 反向拆成流式分片（多 index、arguments 多片）。"""
    deltas = []
    for idx, tc in enumerate(equivalent):
        deltas.append(
            {
                "index": idx,
                "id": tc["id"],
                "type": tc["type"],
                "function": {
                    "name": tc["function"]["name"],
                    "arguments": tc["function"]["arguments"][:10],
                },
            }
        )
        rest = tc["function"]["arguments"][10:]
        for i in range(0, len(rest), 12):
            deltas.append({"index": idx, "function": {"arguments": rest[i : i + 12]}})
    return deltas


def _sse_line(obj: dict) -> str:
    return "data: " + json.dumps(obj)


# ---- 假流式 HTTP client ----

class _FakeStreamResp:
    def __init__(self, lines):
        self._lines = lines
        self.status_code = 200

    def raise_for_status(self):
        pass

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    async def aiter_lines(self):
        for ln in self._lines:
            yield ln


class _FakeStreamClient:
    def __init__(self, lines):
        self._lines = lines

    async def __aenter__(self):
        return self

    async def __aexit__(self, *exc):
        return False

    def stream(self, *args, **kwargs):
        return _FakeStreamResp(self._lines)


def _make_provider() -> OpenAICompatibleProvider:
    p = OpenAICompatibleProvider(api_key="test", base_url="http://fake", model="m", name="fake")
    p.available = True
    return p


# ---- 聚合纯函数测试（核心保证）----

def test_aggregate_single_call_multi_chunk_arguments():
    equivalent = [
        {
            "id": "c1",
            "type": "function",
            "function": {"name": "create_goal", "arguments": '{"title":"x"}'},
        }
    ]
    deltas = _stream_deltas_for(equivalent)
    assert aggregate_stream_tool_calls(deltas) == equivalent


def test_aggregate_multi_index_order_and_split():
    equivalent = _fc_style_tool_calls()
    deltas = _stream_deltas_for(equivalent)
    assert aggregate_stream_tool_calls(deltas) == equivalent


def test_aggregate_robust_to_interleaved_arrival():
    """真实流式语义：不同 index 的分片可任意交错，但**同一 index 的分片必然按流序到达**。

    此处构造「按 index 交错但组内保序」的合法流序，验证聚合只依赖
    index 归并 + 组内顺序，不依赖分片在流中的交错位置。
    """
    from collections import defaultdict

    equivalent = _fc_style_tool_calls()
    deltas = _stream_deltas_for(equivalent)
    groups = defaultdict(list)
    for d in deltas:
        groups[d["index"]].append(d)
    interleaved = []
    while groups:
        for idx in sorted(groups):
            if groups[idx]:
                interleaved.append(groups[idx].pop(0))
            else:
                del groups[idx]
    assert aggregate_stream_tool_calls(interleaved) == equivalent


# ---- stream_chat 集成（mock 网络）----

def test_stream_chat_tools_none_yields_str_backward_compat():
    """tools=None 时行为与原版完全一致：yield 纯 str（现有 chat.py 不受影响）。"""

    async def _run():
        p = _make_provider()
        lines = [
            _sse_line({"choices": [{"delta": {"content": "你好"}}]}),
            "data: [DONE]",
        ]
        chunks = []
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: _FakeStreamClient(lines),
        ):
            async for c in p.stream_chat([{"role": "user", "content": "hi"}]):
                chunks.append(c)
        assert chunks == ["你好"]

    asyncio.run(_run())


def test_stream_chat_with_tools_yields_text_and_tool_calls_chunk():
    """tools 提供时：文本块 + 末尾一个 tool_calls 块，且聚合 ≡ function_call。"""

    async def _run():
        p = _make_provider()
        equivalent = _fc_style_tool_calls()
        deltas = _stream_deltas_for(equivalent)
        lines = [_sse_line({"choices": [{"delta": {"content": "好的，帮你处理。"}}]})]
        for d in deltas:
            lines.append(_sse_line({"choices": [{"delta": {"tool_calls": [d]}}]}))
        lines.append("data: [DONE]")

        collected = []
        with patch(
            "app.services.llm.openai_compatible.httpx.AsyncClient",
            lambda *a, **k: _FakeStreamClient(lines),
        ):
            async for c in p.stream_chat(
                [{"role": "user", "content": "hi"}],
                tools=[{"type": "function", "function": {"name": "x"}}],
            ):
                collected.append(c)

        texts = [c for c in collected if c.get("type") == "text"]
        tc_chunks = [c for c in collected if c.get("type") == "tool_calls"]
        assert texts and texts[0]["content"] == "好的，帮你处理。"
        assert len(tc_chunks) == 1
        assert tc_chunks[0]["tool_calls"] == equivalent

    asyncio.run(_run())


# ---- run_streaming 等价性（效果不变差护栏）----

def test_run_streaming_matches_run_on_same_tool_calls():
    """核心护栏：run_streaming（吃聚合 tool_calls）与 run（mock FC 返回同 tool_calls）
    在相同输入下能力分发结果完全一致。"""

    async def _run():
        orch = CapabilityOrchestrator()
        cap = get_capability("delete_goal")
        assert cap is not None
        tool_calls = [
            {
                "id": "c1",
                "type": "function",
                "function": {
                    "name": "delete_goal",
                    "arguments": '{"goal_title": "每天晨跑3公里"}',
                },
            }
        ]
        ctx = CapabilityContext(user_id=1, goal_titles=["每天晨跑3公里"])
        with patch(
            "app.capabilities.orchestrator.ensure_plan_quality", new=AsyncMock()
        ):
            out_stream = await orch.run_streaming(cap.trigger, ctx, tool_calls)
            with patch.object(
                orch,
                "_invoke_llm",
                new=AsyncMock(return_value={"content": None, "tool_calls": tool_calls}),
            ):
                out_run = await orch.run(cap.trigger, "", [], ctx)
        assert out_stream.intents == out_run.intents
        assert out_stream.intents[0].goal_title == "每天晨跑3公里"

    asyncio.run(_run())


def test_run_streaming_no_eligible_returns_empty():
    """无匹配能力的 trigger -> 空 CapabilityResult（与 run 空分支一致）。"""

    async def _run():
        orch = CapabilityOrchestrator()
        tool_calls = [
            {
                "id": "c1",
                "type": "function",
                "function": {"name": "delete_goal", "arguments": '{"goal_title": "x"}'},
            }
        ]
        with patch(
            "app.capabilities.orchestrator.ensure_plan_quality", new=AsyncMock()
        ):
            out = await orch.run_streaming("NO_SUCH_TRIGGER", CapabilityContext(user_id=1), tool_calls)
        assert out.intents == []

    asyncio.run(_run())
