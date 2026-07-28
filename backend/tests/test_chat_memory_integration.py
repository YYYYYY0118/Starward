"""L3 语义记忆召回 · 端点集成测试（档2）。

锁定两个核心承诺（即此前讲解里用户最卡壳的两点）：
1. memory 真的被拼进 system（messages[0]），而非混进会被压缩的历史。
2. 即使历史塞满触发 _compress_messages 滑动窗口，system 里的 memory 文本不被砍。

复用 test_chat_persistence 的范式：用 fake provider 打桩 LLM，离线、不连真实火山；
并扩展一个「捕获 messages」的 provider 供断言。
"""
import asyncio
import uuid

import pytest
from sqlalchemy.ext.asyncio import async_sessionmaker

from app.core.config import settings
from app.models import Goal
from app.routes.chat import _compress_messages, _PERSONA_PROMPTS
from app.services.llm import LLMProvider


class _CaptureProvider(LLMProvider):
    """记录最后一次收到的 messages，便于断言 system 拼装。"""

    name = "fake"
    available = True
    last_messages: list = None

    async def chat(self, messages, **kwargs) -> str:
        self.last_messages = messages
        return "好的，已记下你的目标。"

    async def stream_chat(self, messages, **kwargs):
        for tok in ["好的", "，", "已记下。"]:
            yield tok

    async def function_call(self, messages, tools, **kwargs) -> dict:
        return {}


@pytest.fixture
def capture_provider(monkeypatch):
    """把 chat 路由里使用的 get_provider 替换为可捕获 messages 的假 provider。"""
    import app.routes.chat as chat_route

    cap = _CaptureProvider()
    monkeypatch.setattr(chat_route, "get_provider", lambda: cap)
    return cap


def _seed_goal(db_engine, title="健身减脂", **kw):
    """往同一测试库插一条目标，使 client 的会话能读到（共享同一 sqlite 文件库）。"""

    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            g = Goal(user_id=1, type="long", title=title, progress=60, health="yellow",
                     next_action="周三游泳", due_days=12, **kw)
            s.add(g)
            await s.commit()

    asyncio.run(_run())


def test_memory_injected_into_system_via_endpoint(
    client, auth_headers, capture_provider, db_engine
):
    """档2-A：走真实 /api/chat 端点，断言目标标题出现在 messages[0]（system）中。"""
    _seed_goal(db_engine)

    resp = client.post(
        "/api/chat", json={"content": "我最近进度怎么样？"}, headers=auth_headers
    )
    assert resp.status_code == 200

    msgs = capture_provider.last_messages
    assert msgs is not None
    system_text = msgs[0]["content"]
    # 承诺1：memory 拼进 system（messages[0]），且带 header 分隔（F1 后 header 改为「用户历史记忆数据」）
    assert "[用户历史记忆数据" in system_text
    assert "健身减脂" in system_text
    assert "进度60%" in system_text


def test_memory_survives_compression(
    client, auth_headers, capture_provider, db_engine
):
    """档2-B：单次请求注入超长 history 触发 _compress_messages，system 里的 memory 仍完整保留。

    注：/api/chat 的历史来自 body.history（前端本地维护后传回），非从 DB 读取，
    故这里在单次请求里直接注入超长 history 以确定性触发压缩。
    """
    _seed_goal(db_engine)

    # 注意：history 必须用「多样、不可折叠」的长文本。若用完全相同的重复内容，
    # _sanitize_history 的 _collapse_repeated_pairs / _collapse_intra_repetition 会将其
    # 折叠成极短文本，导致 token 数远低于 CHAT_CONTEXT_MAX_TOKENS，压缩永不触发，
    # 该测试要验证的「压缩发生 + memory 仍保留」前提就无法成立。
    long_history = []
    for i in range(30):
        u_user = "".join(uuid.uuid4().hex for _ in range(6))  # 192 字符非重复
        u_ai = "".join(uuid.uuid4().hex for _ in range(6))
        long_history.append({"role": "user", "content": f"第{i}轮目标执行上下文：{u_user}"})
        long_history.append({"role": "assistant", "content": f"已记录第{i}轮进展：{u_ai}"})

    resp = client.post(
        "/api/chat",
        json={"content": "现在呢", "history": long_history},
        headers=auth_headers,
    )
    assert resp.status_code == 200

    msgs = capture_provider.last_messages
    assert msgs is not None
    system_text = msgs[0]["content"]
    # 承诺2：压缩只砍 history（messages[1:]），system 永远保住 memory
    assert "健身减脂" in system_text
    assert "[用户历史记忆数据" in system_text
    # 且压缩确实发生了（history 中出现「已省略」占位 system）
    assert any("[较早的" in m["content"] for m in msgs)


def test_memory_in_system_is_protected_from_compress_unit():
    """档2-C（纯单测 _compress_messages）：超预算时历史被砍，但 messages[0] 的 memory 不动。"""
    memory = "[用户目标上下文]\n·【长期】健身减脂 — 进度60%"
    system_prompt = _PERSONA_PROMPTS["gentle"] + "\n\n" + memory
    messages = [{"role": "system", "content": system_prompt}]
    # 制造 30 轮超长历史（远超限），确保触发压缩
    for _ in range(30):
        messages.append({"role": "user", "content": "我在执行目标的细节记录" * 40})
        messages.append({"role": "assistant", "content": "收到，已记录你的进展" * 40})
    messages.append({"role": "user", "content": "现在呢"})

    original_len = len(messages)
    compressed = _compress_messages(
        messages, max_tokens=settings.CHAT_CONTEXT_MAX_TOKENS, keep_recent_turns=6
    )

    # 历史确实被压缩了
    assert len(compressed) < original_len
    # 但 system（含 memory）毫发无损
    assert compressed[0]["role"] == "system"
    assert "健身减脂" in compressed[0]["content"]
    assert "[用户目标上下文]" in compressed[0]["content"]
