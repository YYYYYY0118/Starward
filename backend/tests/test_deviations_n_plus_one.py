"""
F2 回归测试：get_deviations 的 N+1 → 单次 IN 查询优化。

- test_deviations_single_goal_query_no_n_plus_one：模拟 N 个不同 goal_id 的偏离，
  断言整次请求对 goals 表的 SELECT 只有 1 条（单次 IN 映射），而非 N+1；
  同时校验返回的偏离条目与落库的 Alert 标题映射正确（"标题｜deviation_type"）。
- test_deviations_empty_actions_no_goals_query：actions 为空时不发任何 goals 查询
  （验证空集合下 `if actions:` 守卫避免了 `IN ()` 非法 SQL）。

注意：`get_deviations` 内部直接 `from app.core.db import get_db` 调用（绕过 FastAPI
依赖 override），因此必须 monkeypatch `app.core.db.get_db` 本身，才能让它在测试
DB 上运行、且让种子目标与落库 Alert 落在同一引擎。
"""
import asyncio
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import pytest
from sqlalchemy import event, select
from sqlalchemy.ext.asyncio import async_sessionmaker

from app.capabilities.base import DeviationAction
from app.models import Goal, Alert
from app.core.db import engine as app_core_engine


class _FakeOrch:
    """替身：绕过真实 deviation 规则计算，直接返回指定 actions。"""

    def __init__(self, actions):
        self._actions = actions

    async def run_compute(self, trigger, ctx):
        return self._actions


_DEVIATION_TYPES = ["lag", "stagnant", "starving", "silent"]
_SEVERITIES = ["high", "mid", "low"]


def _make_actions(n: int) -> list:
    return [
        DeviationAction(
            goal_id=100 + i,
            deviation_type=_DEVIATION_TYPES[i % len(_DEVIATION_TYPES)],
            severity=_SEVERITIES[i % len(_SEVERITIES)],
            message=f"deviation message {i}",
            expected_progress=50.0,
            actual_progress=20.0,
        )
        for i in range(n)
    ]


def _count_goals_selects(engine):
    """挂一个只数 `goals` 表 SELECT 的监听器，返回已收集语句的 list + 撤销函数。"""
    captured = []

    def _after(conn, cursor, statement, parameters, context, executemany):
        st = statement.lower()
        if st.startswith("select") and "goals" in st:
            captured.append(statement)

    event.listen(engine.sync_engine, "after_cursor_execute", _after)
    return captured, lambda: event.remove(engine.sync_engine, "after_cursor_execute", _after)


@pytest.fixture
def patched_deviations(db_engine, monkeypatch):
    """让 get_deviations 走测试 DB，并暴露注入用的 hook。"""
    Session = async_sessionmaker(db_engine, expire_on_commit=False)

    async def _override_core_get_db():
        async with Session() as session:
            yield session

    # get_deviations 在调用点 `from app.core.db import get_db`，运行时重新读取模块属性，
    # 故 monkeypatch 模块级 get_db 即可生效。
    monkeypatch.setattr("app.core.db.get_db", _override_core_get_db)
    return Session


def test_deviations_single_goal_query_no_n_plus_one(
    client, db_engine, auth_headers, monkeypatch, patched_deviations
):
    n = 5
    actions = _make_actions(n)
    titles = {100 + i: f"目标{i}" for i in range(n)}

    async def _seed():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            s.add_all([Goal(id=gid, user_id=1, title=t) for gid, t in titles.items()])
            await s.commit()

    asyncio.run(_seed())

    # 替换 get_deviations 内部的 CapabilityOrchestrator 为替身
    monkeypatch.setattr(
        "app.routes.chat.CapabilityOrchestrator",
        lambda: _FakeOrch(actions),
    )

    captured, stop = _count_goals_selects(db_engine)
    try:
        resp = client.get("/api/chat/deviations", headers=auth_headers)
    finally:
        stop()

    assert resp.status_code == 200, resp.text
    data = resp.json()
    assert len(data) == n

    returned_ids = {d["goalId"] for d in data}
    assert returned_ids == set(titles.keys())
    by_id = {d["goalId"]: d for d in data}
    for gid, act in zip(titles.keys(), actions):
        assert by_id[gid]["deviationType"] == act.deviation_type

    # 核心回归点：N 个偏离只应触发 1 条 goals SELECT（单次 IN 映射），而非 N+1
    assert len(captured) == 1, (
        f"F2 回归失败：期望对 goals 表仅 1 条 SELECT（单次 IN 查询），"
        f"实际 {len(captured)} 条（疑似 N+1）：{captured}"
    )

    # 落库的 Alert 标题映射正确："标题｜deviation_type"
    async def _check_alerts():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            rows = (await s.execute(select(Alert).where(Alert.user_id == 1))).scalars().all()
            return [(a.title, a.level) for a in rows]

    alerts = asyncio.run(_check_alerts())
    assert len(alerts) == n
    expected = {
        f"{titles[gid]}｜{act.deviation_type}" for gid, act in zip(titles.keys(), actions)
    }
    assert {t for t, _ in alerts} == expected


def test_deviations_empty_actions_no_goals_query(
    client, db_engine, auth_headers, monkeypatch, patched_deviations
):
    # actions 为空：不应发出任何 goals 查询（验证 `if actions:` 守卫避免 `IN ()`）
    monkeypatch.setattr(
        "app.routes.chat.CapabilityOrchestrator",
        lambda: _FakeOrch([]),
    )

    captured, stop = _count_goals_selects(db_engine)
    try:
        resp = client.get("/api/chat/deviations", headers=auth_headers)
    finally:
        stop()

    assert resp.status_code == 200, resp.text
    assert resp.json() == []
    assert len(captured) == 0, (
        f"空 actions 不应查询 goals 表，实际发了 {len(captured)} 条：{captured}"
    )
