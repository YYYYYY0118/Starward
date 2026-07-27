"""L3 语义记忆召回回归测试。

直接驱动 ``_build_user_memory_block``（吃 db session），覆盖：
- 无数据返回空串（无目标时不拼 header）
- 目标 + KR 注入（标题/进度/健康度/下一步/剩余天数/KR 关键步骤勾叉）
- 告警 + 近期周报注入；陈旧周报（>2 周）被过滤
- 已归档目标排除、多用户隔离（user_id 强过滤）
- 目标上限 ≤5，且整体不爆预算
"""
import asyncio
from datetime import date, timedelta

from sqlalchemy.ext.asyncio import async_sessionmaker

from app.models import Alert, Goal, WeeklyReport
from app.routes.chat import MEMORY_MAX_TOKENS, _build_user_memory_block


def test_no_data_returns_empty(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            block = await _build_user_memory_block(s, 1)
            assert block == ""

    asyncio.run(_run())


def test_goal_and_kr_injection(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            g = Goal(
                user_id=1,
                type="long",
                title="健身减脂",
                progress=60,
                health="yellow",
                next_action="周三游泳",
                due_days=12,
                krs=[{
                    "title": "体测达标",
                    "kr": None,
                    "milestones": [
                        {"title": "体测", "status": "done", "orderIndex": 0},
                        {"title": "连续2周", "status": "todo", "orderIndex": 1},
                    ],
                }],
            )
            s.add(g)
            await s.commit()

            block = await _build_user_memory_block(s, 1)
            assert "健身减脂" in block
            assert "进度60%" in block
            assert "健康度(黄)" in block
            assert "下一步：周三游泳" in block
            assert "还剩12天" in block
            assert "体测(✓)" in block
            assert "连续2周(✗)" in block

    asyncio.run(_run())


def test_alert_and_recent_weekly_injection(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            s.add(
                Alert(
                    user_id=1,
                    title="健身减脂｜stagnant",
                    detail="连续3天未打卡",
                    level="red",
                )
            )
            ws = date.today() - timedelta(days=3)
            s.add(
                WeeklyReport(
                    user_id=1,
                    week_start=ws,
                    completion_rate=75.0,
                    summary="整体在推进。",
                    gaps="两项偏离",
                    next_week_plan="保持节奏",
                )
            )
            await s.commit()

            block = await _build_user_memory_block(s, 1)
            assert "近期偏离/提醒" in block
            assert "健身减脂｜stagnant" in block
            assert "上周周报" in block
            assert "完成率75%" in block

    asyncio.run(_run())


def test_stale_weekly_filtered(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            ws = date.today() - timedelta(days=30)
            s.add(
                WeeklyReport(
                    user_id=1,
                    week_start=ws,
                    completion_rate=40.0,
                    summary="旧周报",
                    gaps="x",
                    next_week_plan="y",
                )
            )
            await s.commit()

            block = await _build_user_memory_block(s, 1)
            assert "上周周报" not in block

    asyncio.run(_run())


def test_archived_goal_excluded(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            s.add(
                Goal(
                    user_id=1,
                    type="long",
                    title="已归档目标",
                    progress=90,
                    archived=True,
                )
            )
            s.add(
                Goal(
                    user_id=1,
                    type="short",
                    title="进行中目标",
                    progress=30,
                    health="green",
                )
            )
            await s.commit()

            block = await _build_user_memory_block(s, 1)
            assert "已归档目标" not in block
            assert "进行中目标" in block

    asyncio.run(_run())


def test_multi_user_isolation(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            s.add(Goal(user_id=2, type="long", title="别人目标", progress=50))
            await s.commit()

            block = await _build_user_memory_block(s, 1)
            assert "别人目标" not in block
            assert block == ""

    asyncio.run(_run())


def test_goal_cap_and_budget(db_engine):
    async def _run():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            for i in range(10):
                s.add(
                    Goal(
                        user_id=1,
                        type="short",
                        title=f"目标{i}",
                        progress=i * 10,
                        health="green",
                    )
                )
            await s.commit()

            block = await _build_user_memory_block(s, 1)
            # 仅取 ≤5 条目标（避免挤占 history）
            assert block.count("·【") <= 5
            # 整体不爆预算（留出 header/截断余量）
            assert len(block) <= MEMORY_MAX_TOKENS * 3 + 200

    asyncio.run(_run())
