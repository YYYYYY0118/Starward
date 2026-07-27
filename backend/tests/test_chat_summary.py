"""L2 情景摘要（Q39 压缩语义补丁）单元测试 + 端点集成测试。

验证：
1. 短 history（≤6 轮）不写摘要，conv.summary 保持原状。
2. 长 history 超预算：调 LLM 生成摘要并落库 conv.summary。
3. 短 dropped（被砍部分本身很短）：不调 LLM，直接截断存。
4. 增量整合：既有 conv.summary 作为 existing 传入 LLM prompt。
5. _compress_messages 注入 [早期对话摘要] 块替代空泛占位（无摘要时仍走原占位）。
6. 端点级：超长 history 触发，messages 中出现 [早期对话摘要]。
"""
import asyncio
import pytest

from sqlalchemy.ext.asyncio import async_sessionmaker

from app.models import Conversation
from app.routes.chat import (
    ChatHistoryItem,
    _PERSONA_PROMPTS,
    _build_messages,
    _compress_messages,
    _ensure_conversation_summary,
)
from app.services.llm import LLMProvider


class _FakeSummaryProvider(LLMProvider):
    """可指定返回文本 / 记录调用的假 provider。"""

    name = "fake"
    available = True

    def __init__(self, reply="用户早先定下三个季度目标并讨论加班冲突"):
        self.reply = reply
        self.captured: list = []
        self.last_messages = None
        self.calls = 0

    async def chat(self, messages, **kwargs) -> str:
        self.captured.append(messages)
        self.last_messages = messages
        self.calls += 1
        return self.reply

    async def stream_chat(self, messages, **kwargs):
        yield "x"

    async def function_call(self, messages, tools, **kwargs) -> dict:
        return {}


@pytest.fixture
def capture_provider(monkeypatch):
    """把 chat 路由的 get_provider / get_lightweight_provider 都替换为假 provider。

    L2 摘要内部改用轻量模型，测试同样需被捕获，否则端点集成测试会因
    轻量 provider 未配置而降级（不生成摘要）。
    """
    import app.routes.chat as chat_route

    cap = _FakeSummaryProvider()
    monkeypatch.setattr(chat_route, "get_provider", lambda: cap)
    monkeypatch.setattr(chat_route, "get_lightweight_provider", lambda: cap)
    return cap


def _make_history(turns: int, fill: str = "目标执行细节记录") -> list:
    """造 turns 轮（2*turns 条）history，每条内容重复 fill 以放大 token。"""
    history = []
    for i in range(turns):
        history.append(ChatHistoryItem(role="user", content=fill * 20 + str(i)))
        history.append(ChatHistoryItem(role="ai", content=("收到，已记录你的进展" * 20) + str(i)))
    return history


def _m(role: str, content: str) -> dict:
    return {"role": role, "content": content}


# ——— 纯单测：直接调 _ensure_conversation_summary（db_engine 临时库）———


def test_summary_short_history_noop(db_engine):
    """不足 6 轮：不砍，不调 LLM，conv.summary 保持原状（None）。"""

    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            conv = Conversation(user_id=1)
            s.add(conv)
            await s.flush()
            prov = _FakeSummaryProvider()
            result = await _ensure_conversation_summary(s, conv, _make_history(3), prov)
            await s.refresh(conv)
            assert result is None
            assert conv.summary is None
            assert prov.calls == 0

    asyncio.run(_run())


def test_summary_long_history_triggers_llm_and_persists(db_engine):
    """超长 history：较早轮次超预算，调 LLM 并把结果落库 conv.summary。"""

    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            conv = Conversation(user_id=1)
            s.add(conv)
            await s.flush()
            prov = _FakeSummaryProvider(reply="用户正在备战马拉松，每周三/五晨跑")
            result = await _ensure_conversation_summary(s, conv, _make_history(30), prov)
            await s.refresh(conv)
            assert prov.calls == 1
            assert conv.summary == "用户正在备战马拉松，每周三/五晨跑"
            assert result == conv.summary

    asyncio.run(_run())


def test_summary_short_dropped_no_llm(db_engine):
    """被砍部分本身很短（≤预算）：走短路径，不调 LLM，直接截断存。"""

    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            conv = Conversation(user_id=1)
            s.add(conv)
            await s.flush()
            history = [ChatHistoryItem(role="user", content="我喜欢晨跑")]
            history += [ChatHistoryItem(role="ai", content="好的")]
            # 补足最近 6 轮占位，使 len>12 进入摘要逻辑
            for i in range(12):
                history.append(ChatHistoryItem(role="user", content=f"细节{i}"))
                history.append(ChatHistoryItem(role="ai", content=f"收到{i}"))
            prov = _FakeSummaryProvider()
            result = await _ensure_conversation_summary(s, conv, history, prov)
            await s.refresh(conv)
            assert prov.calls == 0  # 短路径不调 LLM
            assert conv.summary is not None
            assert "晨跑" in conv.summary

    asyncio.run(_run())


def test_summary_incremental_merge_passes_existing(db_engine):
    """既有 conv.summary 作为 existing 传入 LLM prompt（验证增量整合入口）。"""

    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            conv = Conversation(user_id=1, summary="旧摘要：用户想学吉他")
            s.add(conv)
            await s.flush()
            prov = _FakeSummaryProvider(reply="整合后：用户想学吉他并筹备马拉松")
            result = await _ensure_conversation_summary(s, conv, _make_history(30), prov)
            await s.refresh(conv)
            # existing 真的被送进 LLM prompt
            joined = str(prov.captured[0])
            assert "旧摘要：用户想学吉他" in joined
            # 结果整合了新旧信息（fake reply 含两者）
            assert "吉他" in conv.summary and "马拉松" in conv.summary
            assert result == conv.summary

    asyncio.run(_run())


# ——— 纯单测：_compress_messages 注入摘要块 ———


def test_compress_injects_summary_block():
    msgs = [_m("system", "sys")]
    for i in range(20):
        msgs.append(_m("user", "问题" + str(i) * 15))
        msgs.append(_m("assistant", "回答" + str(i) * 15))
    msgs.append(_m("user", "当前问题"))
    out = _compress_messages(
        msgs, max_tokens=300, keep_recent_turns=6,
        history_summary="用户早先定下三个季度目标",
    )
    assert any(m["role"] == "system" and "[早期对话摘要]" in m["content"] for m in out)
    assert any("用户早先定下三个季度目标" in m["content"] for m in out)
    # 不再出现旧的空泛占位文案
    assert not any("已省略以控制上下文长度" in m["content"] for m in out)


def test_compress_without_summary_keeps_placeholder():
    """无 history_summary 时仍走原占位（向后兼容既有压缩行为）。"""
    msgs = [_m("system", "sys")]
    for i in range(20):
        msgs.append(_m("user", "问题" + str(i) * 15))
        msgs.append(_m("assistant", "回答" + str(i) * 15))
    msgs.append(_m("user", "当前问题"))
    out = _compress_messages(msgs, max_tokens=300, keep_recent_turns=6)
    assert any("已省略以控制上下文长度" in m["content"] for m in out)
    assert not any("[早期对话摘要]" in m["content"] for m in out)


# ——— 端点集成测试：超长 history 触发 L2 摘要注入 ———


def test_endpoint_long_history_injects_summary(
    client, auth_headers, capture_provider
):
    # 注意：内容须「长且多样」——若全为相同短串（刷屏），会被 _sanitize_history 去重折叠，
    # 压缩不触发、也就不注入摘要块；若过短则总 token 不超预算同样不触发。这里带下标保证各异
    # 且每条足够长，验证真实长历史的 L2 摘要注入（去刷屏不影响正常长历史的压缩路径）。
    seg_u = "我正在详细记录本次目标执行的进度与复盘反思内容"
    seg_a = "收到，已记录你的进展并保持追踪"
    long_history = []
    for i in range(30):
        long_history.append({"role": "user", "content": seg_u * 8 + f"第{i}次更新"})
        long_history.append({"role": "assistant", "content": seg_a * 8 + f"第{i}次确认"})
    resp = client.post(
        "/api/chat",
        json={"content": "现在呢", "history": long_history},
        headers=auth_headers,
    )
    assert resp.status_code == 200
    msgs = capture_provider.last_messages
    assert msgs is not None
    # L2 摘要块被注入（而非仅空泛占位）
    assert any("[早期对话摘要]" in m["content"] for m in msgs)
