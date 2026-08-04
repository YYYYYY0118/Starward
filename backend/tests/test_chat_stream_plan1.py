"""方案 1（B 落地）chat_stream 流内编排集成测试。

覆盖：
- 辅助纯函数（_last_assistant_from_history / _text_delta / _capabilities_block）格式正确；
- flag 关：SSE 不含 capabilities 块（完全走旧链路，行为不变）；
- flag 开 + 模型返回 tool_calls：SSE 含 capabilities 块且 run_streaming 被调用（省去第二轮 FC）；
- flag 开 + run_streaming 异常：降级为不含块（前端 pendingCapabilities 仍 null → 走旧 /capabilities 兜底）。

真实 LLM 调用被 _FakeProvider 替代；DB / 记忆召回等副作用被 monkeypatch 为 noop，
不依赖火山方舟账户余额。需本地 `pytest tests/test_chat_stream_plan1.py` 验证。
"""
import json
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient
from unittest.mock import patch, AsyncMock

from app.main import app
from app.api.deps import get_current_user
from app.core.db import get_db
from app.routes import chat as chat_route
from app.capabilities.outputs import CapabilityResult


def _has_capabilities_block(text: str) -> bool:
    """判断 SSE 文本是否含 capabilities 块（解析而非字符串匹配，与序列化格式解耦）。

    后端 `_capabilities_block` 用默认 json.dumps（带空格），此处逐行解析 `data: ` 负载，
    避免测试对 JSON 空格敏感而误判（见 test_flag_on_with_calls_emits_block 历史失败）。
    """
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("data: "):
            continue
        try:
            payload = json.loads(line[6:])
        except json.JSONDecodeError:
            continue
        if isinstance(payload, dict) and payload.get("type") == "capabilities":
            return True
    return False


class _FakeProvider:
    """替代真实 provider：按 tools 是否为空决定 yield 文本字符串 还是 结构化 chunk。"""

    model = "fake"
    available = True

    def __init__(self, mode: str) -> None:
        # 'with_calls' 在结构化分支额外 yield 一个 tool_calls 块；
        # 'no_calls' 只 yield 文本（模拟闲聊/无意图）。
        self.mode = mode

    async def stream_chat(self, messages, tools=None):
        # 按 mode 决定返回（忽略 tools 参数）：测试只关心「当模型返回 tool_calls 时
        # chat.py 是否正确编排」，因此稳定模拟模型行为，不受 eligible 计算影响。
        yield {"type": "text", "content": "你好"}
        if self.mode == "with_calls":
            yield {
                "type": "tool_calls",
                "tool_calls": [
                    {
                        "id": "c1",
                        "type": "function",
                        "function": {"name": "create_goal", "arguments": "{}"},
                    }
                ],
            }
        # mode == "no_calls"（闲聊/无意图）：已只返回文本，不返回 tool_calls 块。


async def _fake_run_streaming(self, trigger, ctx, tool_calls):
    return CapabilityResult()


async def _fake_run_streaming_boom(self, trigger, ctx, tool_calls):
    raise RuntimeError("boom")


class _FakeProviderReply:
    """替代真实 provider：yield 指定「本轮回复」文本 + 一个 create_goal tool_calls 块。"""

    model = "fake"
    available = True

    def __init__(self, reply: str) -> None:
        self.reply = reply

    async def stream_chat(self, messages, tools=None):
        yield {"type": "text", "content": self.reply}
        yield {
            "type": "tool_calls",
            "tool_calls": [
                {
                    "id": "c1",
                    "type": "function",
                    "function": {"name": "create_goal", "arguments": "{}"},
                }
            ],
        }


async def _fake_run_streaming_with_draft(self, trigger, ctx, tool_calls):
    """模拟 extract_goal 成功：返回一条目标草稿（title 必填）。"""
    from app.schemas.goal import GoalCreate

    return CapabilityResult(drafts=[GoalCreate(title="三个月学会弹《稻香》")])


def _extract_capabilities_payload(text: str) -> dict:
    """从 SSE 文本提取 capabilities 块的 payload（与 _has_capabilities_block 同解析口径）。"""
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith("data: "):
            continue
        try:
            payload = json.loads(line[6:])
        except json.JSONDecodeError:
            continue
        if isinstance(payload, dict) and payload.get("type") == "capabilities":
            return payload["payload"]
    return {}


@pytest.fixture
def client(monkeypatch):
    def fake_user():
        return SimpleNamespace(id=1)

    async def fake_db():
        yield SimpleNamespace()

    app.dependency_overrides[get_current_user] = fake_user
    app.dependency_overrides[get_db] = fake_db
    # 屏蔽所有 DB / 记忆副作用，避免假 db 抛错中断流
    monkeypatch.setattr(chat_route, "_recall_memory_block", AsyncMock(return_value=""))
    monkeypatch.setattr(chat_route, "_ensure_conversation_summary", AsyncMock(return_value=""))
    monkeypatch.setattr(chat_route, "_fetch_active_goal_titles", AsyncMock(return_value=[]))
    monkeypatch.setattr(chat_route, "_persist_assistant_message", AsyncMock())
    yield TestClient(app)
    app.dependency_overrides.clear()


# ---------------- 辅助纯函数 ----------------


def test_last_assistant_from_history():
    h = [
        SimpleNamespace(role="user", content="hi"),
        SimpleNamespace(role="ai", content="你好"),
    ]
    assert chat_route._last_assistant_from_history(h) == "你好"
    assert chat_route._last_assistant_from_history(None) == ""
    assert chat_route._last_assistant_from_history([]) == ""
    assert chat_route._last_assistant_from_history([SimpleNamespace(role="user", content="x")]) == ""


def test_text_delta_format():
    s = chat_route._text_delta("你好")
    assert s.startswith("data: ")
    payload = json.loads(s[len("data: ") :])
    assert payload["choices"][0]["delta"]["content"] == "你好"


def test_capabilities_block_format():
    s = chat_route._capabilities_block(CapabilityResult())
    payload = json.loads(s[len("data: ") :])
    assert payload["type"] == "capabilities"
    assert "drafts" in payload["payload"]
    assert "intents" in payload["payload"]


# ---------------- 流内编排接线 ----------------


def test_flag_off_no_capabilities_block(client, monkeypatch):
    """flag 关：cap_tools=None，完全走旧链路，SSE 不得含 capabilities 块。"""
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", False)
    prov = _FakeProvider("with_calls")
    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=_fake_run_streaming
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "hi", "history": [], "persona": "gentle"},
        )
    assert resp.status_code == 200
    assert not _has_capabilities_block(resp.text)
    assert "你好" in resp.text


def test_flag_on_with_calls_emits_block(client, monkeypatch):
    """flag 开 + 模型返回 tool_calls：SSE 含 capabilities 块，且 run_streaming 被调用。"""
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", True)
    prov = _FakeProvider("with_calls")
    called: dict = {}

    async def spy_run(self, trigger, ctx, tool_calls):
        called["yes"] = True
        return await _fake_run_streaming(self, trigger, ctx, tool_calls)

    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=spy_run
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "我想学钢琴", "history": [], "persona": "gentle"},
        )
    assert resp.status_code == 200
    assert _has_capabilities_block(resp.text)
    assert called.get("yes") is True


def test_flag_on_run_streaming_boom_degrades(client, monkeypatch):
    """flag 开但流内编排异常：不 yield 块（前端 pendingCapabilities 仍 null → 走旧链路兜底）。"""
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", True)
    prov = _FakeProvider("with_calls")
    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=_fake_run_streaming_boom
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "x", "history": [], "persona": "gentle"},
        )
    assert resp.status_code == 200
    assert not _has_capabilities_block(resp.text)


def test_force_merge_true_overrides_flag_off(client, monkeypatch):
    """A/B 开关：全局 flag=False 时 force_merge=true 仍走合并分支（SSE 含 capabilities 块）。"""
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", False)
    prov = _FakeProvider("with_calls")
    called: dict = {}

    async def spy_run(self, trigger, ctx, tool_calls):
        called["yes"] = True
        return await _fake_run_streaming(self, trigger, ctx, tool_calls)

    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=spy_run
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "我想学钢琴", "history": [], "persona": "gentle", "force_merge": True},
        )
    assert resp.status_code == 200
    assert _has_capabilities_block(resp.text)
    assert called.get("yes") is True


def test_force_merge_false_overrides_flag_on(client, monkeypatch):
    """A/B 开关：全局 flag=True 时 force_merge=false 走旧链路（SSE 不含 capabilities 块）。"""
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", True)
    prov = _FakeProvider("with_calls")
    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=_fake_run_streaming
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "x", "history": [], "persona": "gentle", "force_merge": False},
        )
    assert resp.status_code == 200
    assert not _has_capabilities_block(resp.text)


def test_plan1_no_suppress_when_user_answered_prev_question(client, monkeypatch):
    """回归（#追问误杀）：上一轮 AI 含追问，但本轮回复已不含追问（用户已作答）→ 不该压卡。

    修复前：chat.py 用 cap_ctx.last_assistant（= body.history 的上一条追问）判门，
    即使用户已回答，本轮 draft 仍被压制。修复后：改查本轮回复，门不再误杀。
    """
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", True)
    # body.history 含上一轮追问（末尾是本轮 user 消息，不含本周 AI 回复）
    history = [
        {"role": "user", "content": "想学首歌"},
        {"role": "ai", "content": "你想学哪首歌？多久能学会？"},
        {"role": "user", "content": "三个月学会弹《稻香》"},
    ]
    prov = _FakeProviderReply("用三个月锁定一首歌，目标特别清晰，这个动力会很足 ✨")
    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=_fake_run_streaming_with_draft
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "三个月学会弹《稻香》", "history": history, "persona": "gentle"},
        )
    assert resp.status_code == 200
    assert _has_capabilities_block(resp.text)
    payload = _extract_capabilities_payload(resp.text)
    assert len(payload.get("drafts", [])) == 1, "用户已作答，本轮草稿不应被追问硬门压制"


def test_plan1_suppress_when_current_reply_is_question(client, monkeypatch):
    """对照：本轮回复仍是追问 → 硬门方向正确，仍应压卡（避免边问边出卡）。"""
    monkeypatch.setattr(chat_route.settings, "LLM_MERGE_INTENT", True)
    prov = _FakeProviderReply("你想练多久呢？每天能花多少时间？")
    with patch.object(chat_route, "get_provider", return_value=prov), patch.object(
        chat_route.CapabilityOrchestrator, "run_streaming", new=_fake_run_streaming_with_draft
    ):
        resp = client.post(
            "/api/chat/stream",
            json={"content": "想学钢琴", "history": [], "persona": "gentle"},
        )
    assert resp.status_code == 200
    assert _has_capabilities_block(resp.text)
    payload = _extract_capabilities_payload(resp.text)
    assert len(payload.get("drafts", [])) == 0, "本轮仍在追问，草稿应被硬门压制"
