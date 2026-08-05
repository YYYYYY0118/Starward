"""历史打卡聚合接口测试（方案 Y 历史视图）：GET /api/goals/checkin-history。

覆盖：
- 聚合口径：全部活跃目标 done→done；有打卡但非全部→partial；无打卡→none
- 历史分母：仅统计 created_at <= 当日的活跃（未归档）目标，目标创建前的日期视为 none
- 同一天同目标多次打卡取最新（id 最大）
- 鉴权与参数校验（401 / 400 / 区间上限）
"""
import asyncio
from datetime import date, timedelta

from sqlalchemy.ext.asyncio import async_sessionmaker

from app.models import Checkin, Goal


def test_checkin_history_aggregate(client, auth_headers, db_engine):
    def _run():
        async def _go():
            Session = async_sessionmaker(db_engine, expire_on_commit=False)
            base = date.today() - timedelta(days=10)
            async with Session() as s:
                g1 = Goal(user_id=1, title="G1", type="short", created_at=base)
                g2 = Goal(user_id=1, title="G2", type="short", created_at=base)
                s.add_all([g1, g2])
                await s.commit()
                await s.refresh(g1)
                await s.refresh(g2)
                y = date.today() - timedelta(days=1)
                z = date.today() - timedelta(days=2)
                # 昨天：两个都 done
                s.add(Checkin(user_id=1, goal_id=g1.id, check_date=y, status="done"))
                s.add(Checkin(user_id=1, goal_id=g2.id, check_date=y, status="done"))
                # 前天：g1 done，g2 skipped
                s.add(Checkin(user_id=1, goal_id=g1.id, check_date=z, status="done"))
                s.add(Checkin(user_id=1, goal_id=g2.id, check_date=z, status="skipped"))
                await s.commit()
                return g1.id, g2.id

        g1_id, g2_id = asyncio.run(_go())

        f = (date.today() - timedelta(days=5)).isoformat()
        t = date.today().isoformat()
        resp = client.get(f"/api/goals/checkin-history?from={f}&to={t}", headers=auth_headers)
        assert resp.status_code == 200
        body = resp.json()
        by_date = {d["date"]: d for d in body["days"]}
        y_iso = (date.today() - timedelta(days=1)).isoformat()
        z_iso = (date.today() - timedelta(days=2)).isoformat()
        none_iso = (date.today() - timedelta(days=4)).isoformat()

        # 昨天全部完成 → done，且明细两个都 done
        assert by_date[y_iso]["status"] == "done"
        goals_y = {g["goalId"]: g["status"] for g in by_date[y_iso]["goals"]}
        assert goals_y[g1_id] == "done" and goals_y[g2_id] == "done"

        # 前天 g1 done / g2 skipped → partial
        assert by_date[z_iso]["status"] == "partial"
        goals_z = {g["goalId"]: g["status"] for g in by_date[z_iso]["goals"]}
        assert goals_z[g1_id] == "done" and goals_z[g2_id] == "skipped"

        # 无任何打卡的日期 → none
        assert by_date[none_iso]["status"] == "none"

        # 今天（无打卡）→ none（前端显示为黄）
        assert by_date[t]["status"] == "none"

    _run()


def test_checkin_history_takes_latest_per_day(client, auth_headers, db_engine):
    def _run():
        async def _go():
            Session = async_sessionmaker(db_engine, expire_on_commit=False)
            base = date.today() - timedelta(days=10)
            async with Session() as s:
                g = Goal(user_id=1, title="G", type="short", created_at=base)
                s.add(g)
                await s.commit()
                await s.refresh(g)
                d = date.today() - timedelta(days=1)
                # 先 skipped 后 done（同目标同天两条，取最新=done）
                s.add(Checkin(user_id=1, goal_id=g.id, check_date=d, status="skipped"))
                s.add(Checkin(user_id=1, goal_id=g.id, check_date=d, status="done"))
                await s.commit()
                return g.id

        gid = asyncio.run(_go())
        d_iso = (date.today() - timedelta(days=1)).isoformat()
        resp = client.get(
            f"/api/goals/checkin-history?from={d_iso}&to={d_iso}", headers=auth_headers
        )
        assert resp.status_code == 200
        day = resp.json()["days"][0]
        assert day["status"] == "done"
        assert day["goals"][0]["goalId"] == gid
        assert day["goals"][0]["status"] == "done"

    _run()


def test_checkin_history_excludes_future_goals(client, auth_headers, db_engine):
    def _run():
        async def _go():
            Session = async_sessionmaker(db_engine, expire_on_commit=False)
            async with Session() as s:
                # 目标创建于今天，故 5 天前该目标尚不存在 → 那天分母为空 → none
                g = Goal(user_id=1, title="New", type="short", created_at=date.today())
                s.add(g)
                await s.commit()
                return g.id

        asyncio.run(_go())
        old = (date.today() - timedelta(days=5)).isoformat()
        today = date.today().isoformat()
        resp = client.get(
            f"/api/goals/checkin-history?from={old}&to={today}", headers=auth_headers
        )
        assert resp.status_code == 200
        by_date = {d["date"]: d for d in resp.json()["days"]}
        assert by_date[old]["status"] == "none"

    _run()


def test_checkin_history_requires_auth(client):
    resp = client.get("/api/goals/checkin-history?from=2026-01-01&to=2026-01-02")
    assert resp.status_code == 401


def test_checkin_history_bad_date_format(client, auth_headers):
    resp = client.get("/api/goals/checkin-history?from=2026/01/01&to=2026-01-02", headers=auth_headers)
    assert resp.status_code == 400


def test_checkin_history_range_too_long(client, auth_headers):
    resp = client.get(
        "/api/goals/checkin-history?from=2025-01-01&to=2026-12-31", headers=auth_headers
    )
    assert resp.status_code == 400
