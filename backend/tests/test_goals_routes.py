"""目标路由测试（P1）：聚焦新结构契约——long 用 krs、short 用 actions。

验证 POST /api/goals 对 krs / actions 的处理：
- short 目标：用 actions 行动清单，不产 krs
- long 目标：用 krs 关键结果树
"""
from datetime import datetime, timedelta
import asyncio
from zoneinfo import ZoneInfo
from sqlalchemy.ext.asyncio import async_sessionmaker

from app.models import Checkin, Goal

BIZ_TZ = ZoneInfo("Asia/Shanghai")


def test_create_short_goal_uses_actions(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "写完周报",
            "type": "short",
            "dueDays": 3,
            "actions": [{"title": "列提纲"}, {"title": "写正文"}],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["type"] == "short"
    assert len(body["actions"]) == 2
    assert body["actions"][0]["title"] == "列提纲"
    assert body["krs"] == []


def test_create_long_goal_uses_krs(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "雅思7.0",
            "type": "long",
            "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["type"] == "long"
    assert len(body["krs"]) == 1
    assert body["krs"][0]["title"] == "总分"
    assert body["krs"][0]["milestones"][0]["title"] == "报名考试"


def test_get_and_update_goal_krs(client, auth_headers):
    create = client.post(
        "/api/goals",
        headers=auth_headers,
        json={"title": "雅思7.0", "type": "long",
              "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}]},
    )
    gid = create.json()["id"]

    # GET 应正常返回（覆盖 _get_owned_goal 路径，无 milestones 关系预加载）
    got = client.get(f"/api/goals/{gid}", headers=auth_headers)
    assert got.status_code == 200
    assert got.json()["krs"][0]["title"] == "总分"

    # PUT 更新 krs
    upd = client.put(
        f"/api/goals/{gid}",
        headers=auth_headers,
        json={"krs": [{"title": "口语", "milestones": [{"title": "每日跟读"}]}]},
    )
    assert upd.status_code == 200
    body = upd.json()
    assert body["krs"][0]["title"] == "口语"
    assert body["krs"][0]["milestones"][0]["title"] == "每日跟读"


def test_checkin_goal_without_today_task_does_not_500(client, auth_headers):
    """回归：7 圆点打卡会应用到所有目标，含未配置今日任务问句的目标。

    checkin_goal 对这类目标写出裸状态 {'status','streakDays'}，原 TodayTaskSchema
    要求 title/question 必填 → ResponseValidationError 500（2026-08-05 真机事故）。
    """
    create = client.post(
        "/api/goals",
        headers=auth_headers,
        json={"title": "没有今日任务的普通目标", "type": "short",
              "actions": [{"title": "随便做点"}]},
    )
    assert create.status_code == 201
    gid = create.json()["id"]

    resp = client.post(
        f"/api/goals/{gid}/checkin",
        headers=auth_headers,
        json={"status": "done"},
    )
    # 关键断言：不再 500
    assert resp.status_code == 200
    body = resp.json()
    # 打卡状态与连胜应正确回填
    assert body["todayTask"]["status"] == "done"
    assert body["todayTask"]["streakDays"] >= 1
    # 无 today_task 的目标，title/question 可为 null（前端 ?? 兜底）
    assert body["todayTask"]["title"] is None
    assert body["streakDays"] >= 1


def test_checkin_goal_with_today_task_preserves_fields(client, auth_headers):
    """回归：已配置今日任务的目标，打卡后 title/question 应被保留（不被裸状态覆盖）。"""
    create = client.post(
        "/api/goals",
        headers=auth_headers,
        json={"title": "每日背单词", "type": "short",
              "todayTask": {"title": "单词", "question": "背了没有？", "status": "none"},
              "actions": [{"title": "背 20 个"}]},
    )
    gid = create.json()["id"]

    resp = client.post(
        f"/api/goals/{gid}/checkin",
        headers=auth_headers,
        json={"status": "done"},
    )
    assert resp.status_code == 200
    tt = resp.json()["todayTask"]
    assert tt["title"] == "单词"
    assert tt["question"] == "背了没有？"
    assert tt["status"] == "done"


def test_account_streak_grace_and_break(client, auth_headers, db_engine):
    """连续绿日反推：今天未打卡不算中断（grace），过去任一天未全完成即中断。

    场景：单目标，昨天/前天都 done（绿），今天未打卡 → account_streak 应为 2（从昨天起算）。
    """
    gid = 9001
    today = datetime.now(BIZ_TZ).date()
    created = datetime(today.year, today.month, today.day) - timedelta(days=30)

    # 直接建目标 + 回日期打卡记录（绕过 POST，便于控制 created_at / check_date）
    async def _seed():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as s:
            s.add(Goal(id=gid, user_id=1, title="连续绿日验证", type="short",
                       created_at=created))
            s.add(Checkin(user_id=1, goal_id=gid, status="done",
                          check_date=today - timedelta(days=2)))
            s.add(Checkin(user_id=1, goal_id=gid, status="done",
                          check_date=today - timedelta(days=1)))
            await s.commit()
    asyncio.run(_seed())

    # 拉取一段包含今天的历史，断言 account_streak（今天未打卡 → grace 从昨天算 = 2）
    resp = client.get(
        f"/api/goals/checkin-history?from={(today - timedelta(days=7)).isoformat()}"
        f"&to={today.isoformat()}",
        headers=auth_headers,
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body["accountStreak"] == 2, body


def test_account_streak_breaks_when_yesterday_missed(client, auth_headers, db_engine):
    """断更判定：今天未打卡、且昨天也未完成 → 连胜归零。"""
    gid = 9002
    today = datetime.now(BIZ_TZ).date()
    created = datetime(today.year, today.month, today.day) - timedelta(days=30)

    Session = async_sessionmaker(db_engine, expire_on_commit=False)

    async def _seed():
        async with Session() as s:
            s.add(Goal(id=gid, user_id=1, title="断更验证", type="short",
                       created_at=created))
            # 仅前天 done；昨天、今天都不打卡 → 昨天空缺即中断
            s.add(Checkin(user_id=1, goal_id=gid, status="done",
                          check_date=today - timedelta(days=2)))
            await s.commit()
    asyncio.run(_seed())

    resp = client.get(
        f"/api/goals/checkin-history?from={(today - timedelta(days=7)).isoformat()}"
        f"&to={today.isoformat()}",
        headers=auth_headers,
    )
    assert resp.status_code == 200
    assert resp.json()["accountStreak"] == 0
