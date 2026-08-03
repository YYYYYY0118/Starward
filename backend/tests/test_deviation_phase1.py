"""
Phase1 防偏离多维引擎测试（docs/deviation-engine-design.md）。

覆盖：
- 单维纯函数：_compute_d_time / _compute_d_rhythm / _compute_d_action / _fuse
- 端到端 _compute_deviation：多维融合、硬/软偏离触发、向后兼容 deviation_type、
  health 映射、健康目标不产出。

日期用相对 today 的 timedelta 计算，避免硬编码导致跨日失效。
"""
import asyncio
import os
import sys
from datetime import date, datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker

from app.capabilities.base import CapabilityContext
from app.capabilities.deviation import (
    _compute_d_action,
    _compute_d_rhythm,
    _compute_d_time,
    _compute_deviation,
    _fuse,
)
from app.models import Checkin, Goal
from app.core.db import engine as app_core_engine


class _FakeGoal:
    """最小 goal 替身，支持 getattr 访问字段（与 ORM Goal 行为一致）。"""

    def __init__(self, **kw):
        self.type = "long"
        self.title = "g"
        self.progress = 0
        self.due_days = None
        self.start_date = None
        self.end_date = None
        self.krs = None
        self.actions = None
        self.created_at = None
        self.__dict__.update(kw)


# ——————————————————————————————————————————————
# 单维纯函数单测
# ——————————————————————————————————————————————

def test_d_time_healthy_and_lagging():
    today = date(2026, 8, 3)
    # 时间过半、进度仅 20% → 大幅落后
    lagging = _FakeGoal(
        type="long", start_date="2026-01-01", end_date="2026-12-31", progress=20
    )
    d = _compute_d_time(lagging, today)
    assert d is not None
    # expected≈58.8, gap≈38.8, /40 → ≈0.97
    assert 0.9 <= d <= 1.0

    # 进度超前 → 0
    ahead = _FakeGoal(
        type="long", start_date="2026-01-01", end_date="2026-12-31", progress=90
    )
    assert _compute_d_time(ahead, today) == 0.0


def test_d_time_no_timeline_returns_none():
    # 无任何日期 → 无法构建时间脊柱 → 不参与融合
    g = _FakeGoal(type="long")
    assert _compute_d_time(g, date(2026, 8, 3)) is None


def test_d_rhythm_short_and_long():
    today = date(2026, 8, 3)
    # short 无打卡、无起点 → 视为今天，偏差 0
    zero = _FakeGoal(type="short")
    assert _compute_d_rhythm(zero, None, today) == 0.0

    # short 21 天无打卡 → (21-7)/14 = 1.0（满分）
    long_gap = _FakeGoal(type="short")
    assert _compute_d_rhythm(long_gap, today - timedelta(days=21), today) == 1.0

    # long 14 天无打卡 → 刚起偏 (14-14)/28 = 0.0
    long_just = _FakeGoal(type="long")
    assert _compute_d_rhythm(long_just, today - timedelta(days=14), today) == 0.0


def test_d_action_short_only():
    # short 3 项完成 1 → 1 - 1/3 ≈ 0.667
    short = _FakeGoal(type="short", actions=[{"done": True}, {"done": False}, {"done": False}])
    assert abs(_compute_d_action(short) - 2 / 3) < 1e-6

    # long 无 actions → None（Phase1 不参与融合）
    long_g = _FakeGoal(type="long")
    assert _compute_d_action(long_g) is None

    # short 无 actions → None
    short_empty = _FakeGoal(type="short", actions=[])
    assert _compute_d_action(short_empty) is None


def test_fuse_weights_and_health():
    # 硬偏离优先：time=0.97（≥0.75）→ red，dominant=time
    D, dom, health = _fuse({"time": 0.97, "rhythm": 0.1})
    assert health == "red"
    assert dom == "time"
    # D = (0.3*0.97 + 0.25*0.1)/(0.55) ≈ 0.574
    assert 0.55 <= D <= 0.60

    # 无硬偏离但综合高：rhythm=1.0 + action=0.667 → D≈0.851 red, dominant=rhythm
    D2, dom2, h2 = _fuse({"rhythm": 1.0, "action": 0.667})
    assert h2 == "red"
    assert dom2 == "rhythm"
    assert D2 > 0.8

    # 温和：time=0.2 + rhythm=0.1 → D≈0.154 green
    D3, dom3, h3 = _fuse({"time": 0.2, "rhythm": 0.1})
    assert h3 == "green"
    assert dom3 == "time"

    # 空 → 0/green
    assert _fuse({}) == (0.0, "", "green")

    # 缺失维排除后权重重新归一（不会因 action 缺位而重复加权 rhythm）
    # 仅 rhythm 有效 → D = rhythm 本身
    D4, _, _ = _fuse({"rhythm": 0.5})
    assert abs(D4 - 0.5) < 1e-6


# ——————————————————————————————————————————————
# 端到端集成测
# ——————————————————————————————————————————————

@pytest.fixture
def deviation_db(monkeypatch, db_engine):
    """让 _compute_deviation 走测试 DB。"""
    Session = async_sessionmaker(db_engine, expire_on_commit=False)

    async def _override_core_get_db():
        async with Session() as session:
            yield session

    # _compute_deviation 在调用点 `from app.core.db import get_db`，运行时重读模块属性
    monkeypatch.setattr("app.core.db.get_db", _override_core_get_db)
    return Session


async def _seed_three_goals(Session, today: date):
    async with Session() as s:
        # 1) 严重 long：时间脊柱落后大 + 无打卡
        s.add(Goal(
            id=1, user_id=1, type="long", title="长期目标A",
            start_date=(today - timedelta(days=200)).isoformat(),
            end_date=(today + timedelta(days=160)).isoformat(),
            progress=10,
        ))
        # 2) 严重 short：行动密度低（3 完成 1）+ 30 天无打卡
        s.add(Goal(
            id=2, user_id=1, type="short", title="短期目标B",
            actions=[{"done": True}, {"done": False}, {"done": False}],
            created_at=datetime.combine(today - timedelta(days=30), datetime.min.time()),
        ))
        # 3) 健康 long：进度正常 + 今天打卡
        s.add(Goal(
            id=3, user_id=1, type="long", title="健康目标C",
            start_date=(today - timedelta(days=30)).isoformat(),
            end_date=(today + timedelta(days=30)).isoformat(),
            progress=60,
        ))
        await s.commit()
        s.add(Checkin(goal_id=3, user_id=1, check_date=today, status="done"))
        await s.commit()


def test_compute_deviation_end_to_end(deviation_db):
    today = date.today()
    asyncio.run(_seed_three_goals(deviation_db, today))

    ctx = CapabilityContext(user_id=1, goal_titles=[])
    actions = asyncio.run(_compute_deviation(ctx))

    # 仅严重 long + 严重 short 产出，健康目标不产
    by_id = {a.goal_id: a for a in actions}
    assert set(by_id.keys()) == {1, 2}
    assert 3 not in by_id

    # 严重 long → time 主导，deviation_type 向后兼容 'lag'，health red
    a1 = by_id[1]
    assert a1.deviation_type == "lag"
    assert a1.dominant_dimension == "time"
    assert a1.health == "red"
    assert a1.overall_deviation is not None and a1.overall_deviation >= 0.9

    # 严重 short → rhythm 主导，deviation_type 'stagnant'（short 兼容名），health red
    a2 = by_id[2]
    assert a2.deviation_type == "stagnant"
    assert a2.dominant_dimension == "rhythm"
    assert a2.health == "red"
    assert a2.overall_deviation is not None and a2.overall_deviation > 0.8

    # DeviationAction 旧字段仍保留
    for a in actions:
        assert a.goal_id and a.severity in ("high", "mid", "low")
        assert a.message


def test_healthy_goal_no_alert(deviation_db):
    """全部健康时不产出任何 DeviationAction（D<0.5）。"""
    today = date.today()
    Session = deviation_db

    async def _seed():
        async with Session() as s:
            s.add(Goal(
                id=10, user_id=1, type="long", title="健康",
                start_date=(today - timedelta(days=10)).isoformat(),
                end_date=(today + timedelta(days=350)).isoformat(),
                progress=5,
            ))
            await s.commit()
            s.add(Checkin(goal_id=10, user_id=1, check_date=today, status="done"))
            await s.commit()

    asyncio.run(_seed())

    ctx = CapabilityContext(user_id=1, goal_titles=[])
    actions = asyncio.run(_compute_deviation(ctx))
    assert actions == []
