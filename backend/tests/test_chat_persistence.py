"""F12 Phase-1 会话持久化测试。

验证 /api/chat 与 /api/chat/stream 把对话落到 conversations/messages 表，
并返回 conversation_id；/api/chat/history 能按默认会话读回，顺序正确。

LLM 用本地假 provider 打桩（不连真实火山），保证测试稳定、离线可跑。
"""
import pytest

from app.services.llm import LLMProvider


class _FakeProvider(LLMProvider):
    """确定文案的假 provider，覆盖三个抽象方法。"""

    name = "fake"
    available = True

    async def chat(self, messages, **kwargs) -> str:
        return "好的，已记下你的目标。"

    async def stream_chat(self, messages, **kwargs):
        for tok in ["好的", "，", "已记下。"]:
            yield tok

    async def function_call(self, messages, tools, **kwargs) -> dict:
        return {}


@pytest.fixture
def fake_provider(monkeypatch):
    """把 chat 路由里使用的 get_provider 替换为假 provider。"""
    import app.routes.chat as chat_route

    fake = _FakeProvider()
    monkeypatch.setattr(chat_route, "get_provider", lambda: fake)
    return fake


def test_chat_persists_and_returns_conversation_id(client, auth_headers, fake_provider):
    resp = client.post("/api/chat", json={"content": "我想学钢琴"}, headers=auth_headers)
    assert resp.status_code == 200
    data = resp.json()
    assert data["conversation_id"] is not None

    hist = client.get(
        f"/api/chat/history?conversation_id={data['conversation_id']}",
        headers=auth_headers,
    )
    assert hist.status_code == 200
    msgs = hist.json()
    assert len(msgs) == 2
    assert msgs[0]["role"] == "user"
    assert msgs[0]["content"] == "我想学钢琴"
    assert msgs[1]["role"] == "assistant"
    assert "已记下" in msgs[1]["content"]


def test_stream_persists_messages(client, auth_headers, fake_provider):
    resp = client.post("/api/chat/stream", json={"content": "今天做了什么"}, headers=auth_headers)
    assert resp.status_code == 200
    assert "[DONE]" in resp.text

    hist = client.get("/api/chat/history", headers=auth_headers)
    msgs = hist.json()
    assert len(msgs) == 2
    assert msgs[0]["role"] == "user"
    assert msgs[1]["role"] == "assistant"
    assert "已记下" in msgs[1]["content"]


def test_history_default_reuses_same_conversation(client, auth_headers, fake_provider):
    # 默认会话（不传 conversation_id）在两次调用间应复用，按时间顺序累积
    client.post("/api/chat", json={"content": "第一条"}, headers=auth_headers)
    client.post("/api/chat", json={"content": "第二条"}, headers=auth_headers)

    hist = client.get("/api/chat/history", headers=auth_headers)
    msgs = hist.json()
    assert len(msgs) == 4
    assert [m["content"] for m in msgs] == [
        "第一条",
        "好的，已记下你的目标。",
        "第二条",
        "好的，已记下你的目标。",
    ]


def test_history_no_conversation_returns_empty(client, auth_headers):
    """读接口在无会话时返回空列表，且不因读而新建会话（读即写副作用已消除）。"""
    hist = client.get("/api/chat/history", headers=auth_headers)
    assert hist.status_code == 200
    assert hist.json() == []
    # 再次读仍为空——确认第一次读没有副作用地创建空会话
    assert client.get("/api/chat/history", headers=auth_headers).json() == []
