"""P4 回归：L3 记忆召回的 LIMIT 下推。

断言目标/告警召回在 SQL 层完成排序与截断（而非按用户全量拉取后在 Python 切片），
避免用户目标/告警量大时拖慢首 token。
"""
import asyncio

from sqlalchemy.ext.asyncio import async_sessionmaker

from app.models import Alert, Goal
from app.routes.chat import _query_memory_data


async def _seed(db_engine, user_id, goals, alerts):
    Session = async_sessionmaker(db_engine, expire_on_commit=False)
    async with Session() as s:
        for g in goals:
            s.add(Goal(user_id=user_id, **g))
        for a in alerts:
            s.add(Alert(user_id=user_id, **a))
        await s.commit()


async def _query(db_engine, user_id):
    Session = async_sessionmaker(db_engine, expire_on_commit=False)
    async with Session() as s:
        return await _query_memory_data(s, user_id)


def test_goal_recall_limit_pushdown(db_engine):
    """12 个目标（7 short green / 3 long yellow / 2 long red）→ 只取前 5 且 long 优先、红先于黄。"""
    goals = [
        *[
            {"type": "short", "title": f"s{i}", "health": "green", "progress": 0,
             "due_days": 1, "next_action": ""}
            for i in range(7)
        ],
        *[
            {"type": "long", "title": f"ly{i}", "health": "yellow", "progress": 0,
             "due_days": 1, "next_action": ""}
            for i in range(3)
        ],
        *[
            {"type": "long", "title": f"lr{i}", "health": "red", "progress": 0,
             "due_days": 1, "next_action": ""}
            for i in range(2)
        ],
    ]
    asyncio.run(_seed(db_engine, 9001, goals, []))

    g, a, _rep, _mems = asyncio.run(_query(db_engine, 9001))

    # 关键：不多拉全量（12），只取 5
    assert len(g) == 5
    # long 优先：前 5 全是 long
    assert all(x.type == "long" for x in g)
    # 红先于黄：2 red + 3 yellow
    reds = [x for x in g if x.health == "red"]
    yellows = [x for x in g if x.health == "yellow"]
    assert len(reds) == 2 and len(yellows) == 3


def test_alert_recall_limit_pushdown(db_engine):
    """11 个告警（6 green / 3 yellow / 2 red）→ 只取前 3 且按 红→黄→绿。"""
    alerts = [
        *[{"level": "green", "title": f"g{i}"} for i in range(6)],
        *[{"level": "yellow", "title": f"y{i}"} for i in range(3)],
        *[{"level": "red", "title": f"r{i}"} for i in range(2)],
    ]
    asyncio.run(_seed(db_engine, 9002, [], alerts))

    _g, a, _rep, _mems = asyncio.run(_query(db_engine, 9002))

    assert len(a) == 3
    levels = [x.level for x in a]
    # 2 red + 1 yellow（red 先于 yellow 先于 green）
    assert levels == ["red", "red", "yellow"]


def test_recall_bounded_with_many_goals(db_engine):
    """极值守卫：50 个目标也不应拉全量，结果上限恒为 5。"""
    goals = [
        {"type": "short", "title": f"g{i}", "health": "green", "progress": 0,
         "due_days": 1, "next_action": ""}
        for i in range(50)
    ]
    asyncio.run(_seed(db_engine, 9003, goals, []))

    g, _a, _rep, _mems = asyncio.run(_query(db_engine, 9003))

    assert len(g) == 5
