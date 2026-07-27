"""开发期种子数据：把前端 mock 的示例目标搬进库，便于联调一上来就有真实内容。

仅通过 dev 端点手动触发（幂等：用户已有目标则跳过），不自动写入业务数据。
"""
from sqlalchemy import select

from app.models import Alert, Goal, ParkItem


def _demo_long_goal(user) -> Goal:
    """长期目标示例：雅思 7.0（北极星 + KR 树 + 关键步骤 + 今日任务）。"""
    return Goal(
        user_id=user.id,
        type="long",
        title="雅思总分 7.0",
        polaris="雅思 7 分，打开留学/移民通道",
        progress=62,
        health="green",
        next_action="今晚完成 1 套听力 Section 3",
        streak_days=5,
        stardust=120,
        badges=["早起鸟"],
        today_task={
            "title": "听力练习",
            "question": "今天听力任务完成了吗？",
            "options": ["完成", "部分完成", "没做"],
            "status": "none",
            "streakDays": 5,
        },
        start_date="2026-07-01",
        end_date="2026-12-20",
        krs=[
            {
                "title": "总分 7.0",
                "kr": {"startValue": 6.5, "currentValue": 6.7, "targetValue": 7.0, "unit": "分"},
                "milestones": [
                    {"title": "词汇量 8000+", "status": "done", "orderIndex": 0},
                    {"title": "听力 6.5→7.5", "status": "active", "orderIndex": 1},
                    {"title": "写作 6.0→6.5", "status": "todo", "orderIndex": 2},
                ],
            }
        ],
    )


def _demo_short_goal(user) -> Goal:
    """短期目标示例：读完 3 本技术书（行动清单 + 截止天数 + 今日任务）。"""
    return Goal(
        user_id=user.id,
        type="short",
        title="读完 3 本技术书",
        progress=33,
        health="yellow",
        next_action="今晚读《设计数据密集型应用》第 4 章",
        streak_days=2,
        due_days=45,
        badges=[],
        actions=[
            {"title": "《DDIA》第 4 章", "done": True},
            {"title": "《重构》第 2 章", "done": False},
        ],
        today_task={
            "title": "阅读",
            "question": "今天阅读目标达成了吗？",
            "options": ["达成", "未达成"],
            "status": "none",
            "streakDays": 2,
        },
    )


async def seed_demo_data(user, db) -> dict:
    """为当前用户写入示例数据。已有时直接跳过，保证幂等。"""
    existing = (
        await db.execute(select(Goal).where(Goal.user_id == user.id))
    ).scalars().first()
    if existing is not None:
        return {"seeded": False, "message": "用户已有目标数据，跳过种子"}

    db.add(_demo_long_goal(user))
    db.add(_demo_short_goal(user))
    db.add(ParkItem(user_id=user.id, text="考驾照科目二", conflict="与晚间英语学习抢时间"))
    db.add(
        Alert(
            user_id=user.id,
            title="连续 2 天未打卡",
            detail="雅思听力任务已连续 2 天未标记为完成，注意偏离风险。",
            level="yellow",
        )
    )

    await db.commit()
    return {"seeded": True, "message": "已写入示例数据（2 目标 + 1 候航区 + 1 预警）"}
