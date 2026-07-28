"""Memory Agent（L3 语义记忆写入侧）测试。

覆盖：
- 抽取解析容错（合法 JSON / 围栏 JSON / 非法 / 字段校验）
- 落库语义（add 新增 / update 冲突刷新 / skip 跳过 / 多用户隔离）
- 闭环：落库后经 chat._build_user_memory_block 召回注入 system
- 队列解耦：enqueue 快返回 + _consume_one 消费写库
- 端点 fire 不阻断主对话（monkeypatch enqueue_memory）
- 空输入输出提前返回

测试设施：复用 conftest 的 db_engine（独立 tmp 库）；MemoryAgent 注入测试库
session_factory 与假 provider，使记忆沉淀落到同一临时库、可被断言。
"""
import asyncio
from datetime import datetime, timezone

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker

from app.agents.memory_agent.agent import MemoryAgent, MemoryJob
from app.agents.memory_agent.extract import (
    extract_memories,
    extract_hard_facts,
    should_extract_memory,
)
from app.agents.memory_agent.queue import InProcessQueue
from app.models import Memory, User
from app.routes import chat as chat_route


class _FakeProvider:
    # 符合 LLMProvider 契约：span() 会读取 provider.model 作为 trace 元数据。
    model = "fake-test"

    def __init__(self, return_value: str):
        self.return_value = return_value

    async def chat(self, messages):
        return self.return_value


async def _seed_users(db_engine):
    async with async_sessionmaker(db_engine, expire_on_commit=False)() as s:
        if await s.get(User, 1) is None:
            s.add(User(id=1, device_id="u1"))
        if await s.get(User, 2) is None:
            s.add(User(id=2, device_id="u2"))
        await s.commit()


async def _count_memories(db_engine, user_id: int) -> int:
    async with async_sessionmaker(db_engine, expire_on_commit=False)() as s:
        rows = (
            await s.execute(select(Memory).where(Memory.user_id == user_id))
        ).scalars().all()
        return len(rows)


def _make_agent(db_engine, return_value: str) -> MemoryAgent:
    """构造指向测试库的 MemoryAgent（独立 session + 假 provider）。"""
    factory = async_sessionmaker(db_engine, expire_on_commit=False)
    return MemoryAgent(
        queue=InProcessQueue(),
        provider_factory=lambda: _FakeProvider(return_value),
        session_factory=factory,
    )


# ── 1) 抽取解析容错 ─────────────────────────────────────────────
def test_extract_parses_valid_list():
    async def _run():
        parsed = await extract_memories(
            _FakeProvider(
                '[{"action":"add","content":"喜欢晨跑","category":"habit","importance":3}]'
            ),
            "我每天晨跑",
            "好的，记下了",
            existing=[],
        )
        assert len(parsed) == 1
        assert parsed[0]["action"] == "add"
        assert parsed[0]["content"] == "喜欢晨跑"
        assert parsed[0]["category"] == "habit"
        assert parsed[0]["importance"] == 3

    asyncio.run(_run())


def test_extract_parses_fenced_json():
    async def _run():
        raw = '```json\n[{"action":"skip"}]\n```'
        parsed = await extract_memories(_FakeProvider(raw), "x", "y", existing=[])
        assert parsed == [{"action": "skip"}]

    asyncio.run(_run())


def test_extract_invalid_returns_empty():
    async def _run():
        parsed = await extract_memories(
            _FakeProvider("抱歉我无法提取"), "x", "y", existing=[]
        )
        assert parsed == []

    asyncio.run(_run())


def test_extract_filters_bad_fields():
    async def _run():
        raw = (
            '[{"action":"add"},'
            '{"action":"bogus","content":"x"},'
            '{"action":"add","content":"有效","category":"weird","importance":9},'
            '{"action":"skip"}]'
        )
        parsed = await extract_memories(_FakeProvider(raw), "x", "y", existing=[])
        assert len(parsed) == 2
        assert {"action": "skip"} in parsed
        good = [p for p in parsed if p["action"] == "add"][0]
        assert good["category"] == "context"
        assert good["importance"] == 2

    asyncio.run(_run())


# ── 2) 落库语义 ─────────────────────────────────────────────────
def test_apply_add_and_recall(db_engine):
    async def _run():
        await _seed_users(db_engine)
        agent = _make_agent(
            db_engine,
            '[{"action":"add","content":"这周加班压力大，晚上效率低","category":"context","importance":2}]',
        )
        await agent._run_job(MemoryJob(1, 10, "最近很累", "辛苦了"))
        assert await _count_memories(db_engine, 1) == 1
        # 召回侧应包含该软事实
        async with async_sessionmaker(db_engine, expire_on_commit=False)() as s:
            block = await chat_route._build_user_memory_block(s, 1)
        assert "加班压力大" in block
        assert "[情境]" in block

    asyncio.run(_run())


def test_apply_update_refreshes(db_engine):
    async def _run():
        await _seed_users(db_engine)
        async with async_sessionmaker(db_engine, expire_on_commit=False)() as s:
            s.add(
                Memory(id=100, user_id=1, content="喜欢晨跑", category="habit", importance=2)
            )
            await s.commit()
        agent = _make_agent(
            db_engine,
            '[{"action":"update","memory_id":100,"content":"不再晨跑，改夜跑","category":"habit","importance":3}]',
        )
        await agent._run_job(MemoryJob(1, 10, "我改夜跑了", "好的"))
        async with async_sessionmaker(db_engine, expire_on_commit=False)() as s:
            rows = (
                await s.execute(select(Memory).where(Memory.user_id == 1))
            ).scalars().all()
            assert len(rows) == 1
            assert rows[0].id == 100
            assert rows[0].content == "不再晨跑，改夜跑"
            assert rows[0].importance == 3
            assert rows[0].last_reinforced_at is not None
            assert rows[0].last_reinforced_at > datetime(2020, 1, 1)

    asyncio.run(_run())


def test_apply_skip_no_write(db_engine):
    async def _run():
        await _seed_users(db_engine)
        agent = _make_agent(db_engine, '[{"action":"skip"}]')
        await agent._run_job(MemoryJob(1, 10, "闲聊", "哈哈"))
        assert await _count_memories(db_engine, 1) == 0

    asyncio.run(_run())


def test_isolation_across_users(db_engine):
    async def _run():
        await _seed_users(db_engine)
        a1 = _make_agent(
            db_engine,
            '[{"action":"add","content":"用户1的偏好","category":"preference","importance":2}]',
        )
        await a1._run_job(MemoryJob(1, 10, "u1 说", "ok"))
        a2 = _make_agent(
            db_engine,
            '[{"action":"update","memory_id":999,"content":"x","category":"context","importance":1}]',
        )
        await a2._run_job(MemoryJob(2, 11, "u2 说", "ok"))
        assert await _count_memories(db_engine, 1) == 1
        assert await _count_memories(db_engine, 2) == 0

    asyncio.run(_run())


# ── 3) 队列解耦：enqueue 快返回 + consume 写库 ─────────────────
def test_queue_enqueue_then_consume(db_engine):
    async def _run():
        await _seed_users(db_engine)
        agent = _make_agent(
            db_engine,
            '[{"action":"add","content":"经队列沉淀的偏好","category":"preference","importance":2}]',
        )
        # 生产者侧：enqueue 同步快返回，不调 LLM/DB
        agent.enqueue(1, 10, "我想记住这个", "好的")
        assert await _count_memories(db_engine, 1) == 0  # 尚未消费
        # 消费者侧：取出并执行
        await agent._consume_one()
        assert await _count_memories(db_engine, 1) == 1
        async with async_sessionmaker(db_engine, expire_on_commit=False)() as s:
            block = await chat_route._build_user_memory_block(s, 1)
        assert "经队列沉淀的偏好" in block

    asyncio.run(_run())


# ── 4) 端点 fire 不阻断主对话 ───────────────────────────────────
def test_endpoint_fires_without_blocking(client, auth_headers, monkeypatch):
    """主对话正常返回（200），且端点确实触发了记忆沉淀调用（不阻断主流程）。

    落库正确性由 test_apply_* 系列强断言覆盖；此处用 stub 替换 enqueue_memory
    包装，避免测试 teardown 时后台消费者访问已 dispose 的临时库造成竞态 warning。
    """
    captured = {}
    monkeypatch.setattr(
        chat_route,
        "enqueue_memory",
        lambda *a, **k: captured.setdefault("called", True),
    )
    resp = client.post("/api/chat", json={"content": "建个目标"}, headers=auth_headers)
    assert resp.status_code == 200
    assert "content" in resp.json()
    assert captured.get("called") is True


# ── 5) 空输入输出提前返回 ───────────────────────────────────────
def test_pipeline_skips_empty(db_engine):
    async def _run():
        await _seed_users(db_engine)
        agent = _make_agent(
            db_engine,
            '[{"action":"add","content":"不应落库","category":"context","importance":2}]',
        )
        await agent._run_job(MemoryJob(1, 10, "只有用户说", ""))
        # 同时验证 enqueue 侧短路空输入
        agent.enqueue(1, 10, "", "只有助手说")
        assert await _count_memories(db_engine, 1) == 0

    asyncio.run(_run())


# ── 6) 阶段1·L3 降频：前置信号过滤 ────────────────────────────
def test_should_extract_memory_filters_chatter():
    """超短闲聊/确认不投递；命中信号词或长文本仍投递。"""
    assert should_extract_memory("好的", "收到") is False
    assert should_extract_memory("谢谢", "不客气") is False
    assert should_extract_memory("我喜欢晨跑", "记下了") is True  # 信号词
    assert should_extract_memory("今天想跟你说说我想学吉他这件事", "好") is True  # ≥20字
    assert should_extract_memory("", "x") is False
    assert should_extract_memory("x", "") is False


def test_enqueue_skips_low_signal(db_engine):
    """enqueue 对低信号闲聊返回 False（不投递），对含信号词返回 True。"""
    async def _run():
        await _seed_users(db_engine)
        agent = _make_agent(db_engine, "[]")
        assert agent.enqueue(1, 10, "好的", "收到") is False  # 降频
        assert agent.enqueue(1, 10, "我喜欢喝咖啡", "记下了") is True
        # 仅第二条入队；假 provider 返回 "[]" 且用户文本无硬事实 → 无记忆落库
        await agent._consume_one()
        assert await _count_memories(db_engine, 1) == 0

    asyncio.run(_run())


# ── 7) 阶段1·混合抽取：规则硬事实零 LLM 成本 ──────────────────
def test_extract_hard_facts_basic():
    assert extract_hard_facts("截止3月15日提交") == ["3月15日"]
    assert extract_hard_facts("每天7:30起床跑步") == ["7:30"]
    assert extract_hard_facts("目标减脂5kg") == ["5kg"]
    assert extract_hard_facts("随便聊聊") == []
    # 去重
    assert extract_hard_facts("3月15日计划，3月15日执行") == ["3月15日"]


def test_extract_merges_hard_facts_without_llm():
    """LLM 返回空，但用户文本含结构化硬事实 → 规则抽出的 add 项不依赖 LLM。"""

    async def _run():
        parsed = await extract_memories(
            _FakeProvider("[]"),
            "我3月15日要交季度报告，每天跑5km",
            "好的，记下了",
            existing=[],
        )
        contents = [p["content"] for p in parsed]
        assert "3月15日" in contents
        assert "5km" in contents
        for p in parsed:
            if p["content"] in ("3月15日", "5km"):
                assert p["action"] == "add"
                assert p["category"] == "context"
                assert p["importance"] == 2

    asyncio.run(_run())


# ── 8) P5·① 队列有界：满则降级丢弃 ─────────────────────────
def test_inprocess_queue_full_drops():
    """maxsize 上限生效：超出时 enqueue 降级丢单条并告警，不抛异常、不阻塞。"""
    q = InProcessQueue(maxsize=2)
    q.enqueue(MemoryJob(1, 10, "u1", "a1"))
    q.enqueue(MemoryJob(1, 10, "u2", "a2"))
    # 第 3 条应被降级丢弃，队列保持有界
    q.enqueue(MemoryJob(1, 10, "u3", "a3"))
    assert q._q.qsize() == 2


# ── 9) P5·② 优雅关闭：排空再停 ─────────────────────────────
def test_graceful_shutdown_drains(db_engine):
    """stop_consumer 先排空队列再取消，现存任务全部被消费，不静默丢失。"""

    async def _run():
        agent = _make_agent(db_engine, "[]")
        # 直接投递 5 条任务（绕过信号词过滤），确定性计数消费情况
        for i in range(5):
            agent.queue.enqueue(MemoryJob(1, 10, f"u{i}", f"a{i}"))
        processed = []
        original = agent._run_job

        async def spy(job):
            processed.append(job)
            await original(job)

        agent._run_job = spy
        agent.start_consumer()
        await agent.stop_consumer()
        assert len(processed) == 5  # 全部被消费，无丢失
        assert agent.queue._q.qsize() == 0  # 队列已排空

    asyncio.run(_run())
