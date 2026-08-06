"""目标域路由（P0.5）：goals 完整 CRUD + 日检视打卡。

对齐前端 GoalRepository.goals 的数据形态；HttpGoalRepository 未来按此接口对接，页面零改。
长目标用 krs（KR+关键步骤），短目标用 actions（行动清单），均为 JSON 列，无需关系预加载。
"""
import copy
from datetime import date as _date, datetime, timedelta
from zoneinfo import ZoneInfo
from typing import List, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.models import Checkin, Goal, ProgressRecord, User
from app.schemas.goal import (
    CheckinDay,
    CheckinDayGoal,
    CheckinHistoryResponse,
    CheckinRequest,
    GoalCreate,
    GoalSchema,
    GoalUpdate,
)
from app.schemas.progress import ProgressRecordOut, ProgressWriteRequest, ProgressWriteResponse
from app.capabilities.extract_goal import _default_dates

router = APIRouter(prefix="/goals", tags=["goals"])

_VALID_CHECKIN = {"done", "partial", "skipped"}

# 业务时区（用户所在东八区）。打卡日期统一用业务时区，避免部署机 UTC 导致跨天错位一天。
BIZ_TZ = ZoneInfo("Asia/Shanghai")


def today_biz() -> _date:
    return datetime.now(BIZ_TZ).date()


# —— 连续天数（连续之光）反推：必须从打卡历史计算，杜绝「只增不减」累加器的虚高/错位 ——
# 统一口径：从今天往回数；今天尚未打卡不算中断（grace）——若今天非绿/未完成，则从昨天起算。

async def _compute_account_streak(
    db: AsyncSession, user_id: int, today: _date, max_days: int = 400
) -> int:
    """账户级连续绿日：从今天往回数「当天全部活跃目标都 done」的连续天数。
    今天未打卡不算中断（grace）；过去任何一天未全完成即中断。无活跃目标→0。"""
    from_d = today - timedelta(days=max_days)
    goals = (
        await db.execute(
            select(Goal.id, Goal.created_at).where(
                Goal.user_id == user_id, Goal.archived.is_(False)
            )
        )
    ).all()
    active: List[tuple] = [
        (g[0], (g[1].date() if g[1] else _date.min)) for g in goals
    ]
    if not active:
        return 0
    recs = (
        await db.execute(
            select(Checkin)
            .where(
                Checkin.user_id == user_id,
                Checkin.check_date >= from_d,
                Checkin.check_date <= today,
            )
            .order_by(Checkin.id.asc())
        )
    ).scalars().all()
    latest: dict = {}
    for c in recs:
        if c.goal_id is None or c.check_date is None:
            continue
        latest[(c.check_date, c.goal_id)] = c.status

    def is_green(day: _date) -> bool:
        denom = [g for g in active if g[1] <= day]
        if not denom:
            return False
        for (gid, _c) in denom:
            if latest.get((day, gid)) != "done":
                return False
        return True

    d = today
    if not is_green(d):
        d = d - timedelta(days=1)  # grace：今天未全完成→从昨天起算
    streak = 0
    while is_green(d):
        streak += 1
        d = d - timedelta(days=1)
    return streak


async def _compute_goal_streak(
    db: AsyncSession, user_id: int, goal_id: int, today: _date, max_days: int = 400
) -> int:
    """单目标连续完成天数：从今天往回数该目标 status=='done' 的连续天数（今天未打不算中断）。"""
    from_d = today - timedelta(days=max_days)
    recs = (
        await db.execute(
            select(Checkin.check_date, Checkin.status)
            .where(
                Checkin.user_id == user_id,
                Checkin.goal_id == goal_id,
                Checkin.check_date >= from_d,
                Checkin.check_date <= today,
            )
            .order_by(Checkin.check_date.desc())
        )
    ).all()
    done_dates = {r[0] for r in recs if r[1] == "done" and r[0] is not None}
    if not done_dates:
        return 0
    d = today if today in done_dates else today - timedelta(days=1)  # grace
    streak = 0
    while d in done_dates:
        streak += 1
        d = d - timedelta(days=1)
    return streak


async def _get_owned_goal(goal_id: int, user: User, db: AsyncSession) -> Goal:
    goal = (
        await db.execute(
            select(Goal)
            .where(Goal.id == goal_id, Goal.user_id == user.id)
        )
    ).scalars().first()
    if goal is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="目标不存在")
    return goal


@router.get("", response_model=List[GoalSchema])
async def list_goals(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """当前用户的目标列表（不含已归档）。"""
    result = await db.execute(
        select(Goal)
        .where(Goal.user_id == current_user.id, Goal.archived.is_(False))
        .order_by(Goal.id)
    )
    return result.scalars().all()


@router.post("", response_model=GoalSchema, status_code=status.HTTP_201_CREATED)
async def create_goal(
    payload: GoalCreate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    # 兜底：抽取链路（extract_goal）已做时间/北极星默认，但直接 POST /api/goals
    # （如前端草稿含未归一化时间）也应自洽——复用同一套 _default_dates，
    # 保证长目标 start/end 永不缺失、相对时间被确定性转绝对 ISO。
    _default_dates(payload)
    goal = Goal(
        user_id=current_user.id,
        title=payload.title,
        type=payload.type,
        polaris=payload.polaris,
        due_days=payload.due_days,
        start_date=payload.start_date,
        end_date=payload.end_date,
        today_task=payload.today_task.model_dump() if payload.today_task else None,
        krs=[k.model_dump() for k in payload.krs],
        actions=[a.model_dump() for a in payload.actions],
    )
    db.add(goal)
    await db.commit()
    await db.refresh(goal)
    return goal


@router.get("/checkin-history", response_model=CheckinHistoryResponse)
async def checkin_history(
    from_date: str = Query(..., alias="from", description="起始日期 YYYY-MM-DD（含）"),
    to_date: str = Query(..., alias="to", description="结束日期 YYYY-MM-DD（含）"),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """历史打卡聚合（方案 Y 历史视图）：按天返回当天活跃目标的整体打卡状态 + 各目标明细。

    - 分母 = 当天已存在（created_at <= 该日）且未归档的活跃目标，避免「目标创建前」的日期被误判未完成。
    - 聚合口径：全部活跃目标都 done → done；有任意打卡但非全部 done → partial；当天无任何打卡 → none。
    - 同一天同一目标多次打卡：取 id 最大（最新）一条的状态。
    - 前端映射（与顶部圆点三态一致）：future→灰；done→绿；其余→黄。
    - 注册顺序：必须早于 GET /{goal_id}，否则 'checkin-history' 会被当成 goal_id(int) 解析失败 422。
    """
    try:
        f_d = _date.fromisoformat(from_date)
        t_d = _date.fromisoformat(to_date)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="日期格式应为 YYYY-MM-DD",
        )
    if f_d > t_d:
        f_d, t_d = t_d, f_d
    if (t_d - f_d).days > 400:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="查询区间不得超过 400 天",
        )

    # 活跃目标（含创建日，用于历史口径分母）
    # 注意：created_at 仅 Python 侧 default，生产库可能存在 NULL（历史数据/迁移），须判空，
    # 否则 g[2].date() 会 AttributeError 冒泡成 500（deviation.py 已有同样的判空防护）。
    goals = (
        await db.execute(
            select(Goal.id, Goal.title, Goal.created_at).where(
                Goal.user_id == current_user.id, Goal.archived.is_(False)
            )
        )
    ).all()
    active: List[tuple] = [
        (g[0], g[1], (g[2].date() if g[2] else _date.min)) for g in goals
    ]

    # 区间内打卡记录（按 id 升序，后者覆盖前者 = 当天最新状态）
    recs = (
        await db.execute(
            select(Checkin)
            .where(
                Checkin.user_id == current_user.id,
                Checkin.check_date >= f_d,
                Checkin.check_date <= t_d,
            )
            .order_by(Checkin.id.asc())
        )
    ).scalars().all()
    latest: dict = {}
    for c in recs:
        if c.goal_id is None:
            continue
        latest[(c.check_date.isoformat() if c.check_date else _date.today().isoformat(), c.goal_id)] = c.status

    days: List[CheckinDay] = []
    d = f_d
    while d <= t_d:
        d_iso = d.isoformat()
        denom = [g for g in active if g[2] <= d]
        if not denom:
            days.append(CheckinDay(date=d_iso, status="none", goals=[]))
            d = d + timedelta(days=1)
            continue
        done_all = True
        any_check = False
        detail: List[CheckinDayGoal] = []
        for (gid, title, _c) in denom:
            st = latest.get((d_iso, gid), "none")
            if st != "none":
                any_check = True
            if st != "done":
                done_all = False
            detail.append(CheckinDayGoal(goal_id=gid, title=title, status=st))
        if done_all:
            st_agg = "done"
        elif any_check:
            st_agg = "partial"
        else:
            st_agg = "none"
        days.append(CheckinDay(date=d_iso, status=st_agg, goals=detail))
        d = d + timedelta(days=1)

    # 账户级连续绿日：从打卡历史反推（与 from/to 区间无关，始终以今天为终点、含 grace）
    account_streak = await _compute_account_streak(db, current_user.id, today_biz())
    return CheckinHistoryResponse(
        from_date=from_date, to_date=to_date, days=days, account_streak=account_streak
    )


@router.get("/{goal_id}", response_model=GoalSchema)
async def get_goal(
    goal_id: int,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await _get_owned_goal(goal_id, current_user, db)


@router.put("/{goal_id}", response_model=GoalSchema)
async def update_goal(
    goal_id: int,
    payload: GoalUpdate,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    goal = await _get_owned_goal(goal_id, current_user, db)
    data = payload.model_dump(exclude_unset=True)
    for field, value in data.items():
        if field == "today_task" and payload.today_task is not None:
            value = payload.today_task.model_dump()
        if field == "krs" and payload.krs is not None:
            value = [k.model_dump() for k in payload.krs]
        if field == "actions" and payload.actions is not None:
            value = [a.model_dump() for a in payload.actions]
        setattr(goal, field, value)
    await db.commit()
    await db.refresh(goal)
    return goal


@router.delete("/{goal_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_goal(
    goal_id: int,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    goal = await _get_owned_goal(goal_id, current_user, db)
    await db.delete(goal)
    await db.commit()
    return None


@router.post("/{goal_id}/checkin", response_model=GoalSchema)
async def checkin_goal(
    goal_id: int,
    payload: CheckinRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """日检视打卡：更新今日任务状态、累计连胜，并写一条打卡记录。"""
    if payload.status not in _VALID_CHECKIN:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"status 必须是 {sorted(_VALID_CHECKIN)} 之一",
        )
    goal = await _get_owned_goal(goal_id, current_user, db)

    db.add(
        Checkin(
            user_id=current_user.id,
            goal_id=goal.id,
            status=payload.status,
            note=payload.note,
            check_date=today_biz(),
        )
    )
    await db.flush()  # 让刚写入的打卡记录对下方连胜反推查询可见

    tt = dict(goal.today_task or {})
    tt["status"] = payload.status
    # 单目标连续完成天数：从打卡历史反推（含 grace：今天未打不算中断），取代只增不减的累加器
    goal.streak_days = await _compute_goal_streak(db, current_user.id, goal.id, today_biz())
    tt["streakDays"] = goal.streak_days
    goal.today_task = tt

    await db.commit()
    await db.refresh(goal)
    return goal


def _progress_response(rec: ProgressRecord) -> ProgressRecordOut:
    """ProgressRecord ORM → 响应模型（POST/GET 共用，消重复）。"""
    return ProgressRecordOut(
        id=rec.id,
        goal_id=rec.goal_id,
        kr_index=rec.kr_index,
        milestone_index=rec.milestone_index,
        progress=rec.progress,
        note=rec.note,
        date=rec.date.isoformat(),
        created_at=rec.created_at.isoformat() if rec.created_at else "",
        source=rec.source,
    )


def _parse_progress_date(raw: Optional[str], label: str = "date") -> _date:
    """解析可选日期字符串；缺省取今天，格式错误抛 400。"""
    if not raw:
        return _date.today()
    try:
        return _date.fromisoformat(raw)
    except ValueError:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"{label} 格式应为 YYYY-MM-DD",
        )


def _progress_upsert_conds(
    user_id: int,
    goal_id: int,
    kr_index: Optional[int],
    milestone_index: Optional[int],
    rec_date: _date,
):
    """upsert 唯一键条件：同日同 (user, goal, kr, m) 一条；None 用 IS NULL 匹配。"""
    return [
        ProgressRecord.user_id == user_id,
        ProgressRecord.goal_id == goal_id,
        ProgressRecord.date == rec_date,
        (
            ProgressRecord.kr_index == kr_index
            if kr_index is not None
            else ProgressRecord.kr_index.is_(None)
        ),
        (
            ProgressRecord.milestone_index == milestone_index
            if milestone_index is not None
            else ProgressRecord.milestone_index.is_(None)
        ),
    ]


def _derive_milestone_status(progress: int) -> str:
    """进度 → 圆点状态（对齐前端 deriveMilestoneStatus / 详情页交互约定）。"""
    if progress >= 100:
        return "done"
    if progress > 0:
        return "active"
    return "todo"


def _apply_milestone_progress(goal: "Goal", kr_idx: int, m_idx: int, progress: int) -> bool:
    """里程碑级进度回写 Goal.krs JSON（Task#101 核心）：让重拉目标不再丢失拖动值。

    - 仅在 kr_index / milestone_index 都合法时写入；越界/类型错返回 False 跳过回写
      （日进度快照 ProgressRecord 仍照常落库，互不干扰）。
    - ⚠️ 必须 deepcopy 后再改再赋值：若原地改 goal.krs 嵌套 dict 再 list() 重赋值，
      "当前值"已含改动 → SQLAlchemy 判"赋值前后相等" → 漏发 UPDATE → 落库失败。
    - 同步回写整体进度 goal.progress（防偏离 / 看板依赖），失败不影响里程碑主写入。
    """
    krs = goal.krs
    if not isinstance(krs, list) or not (0 <= kr_idx < len(krs)):
        return False
    kr = krs[kr_idx]
    if not isinstance(kr, dict):
        return False
    ms = kr.get("milestones")
    if not isinstance(ms, list) or not (0 <= m_idx < len(ms)):
        return False
    if not isinstance(ms[m_idx], dict):
        return False
    # 深拷贝后再改：新值与"当前值"内容不同，触发 SQLAlchemy 脏跟踪 → 实发 UPDATE
    krs = copy.deepcopy(krs)
    krs[kr_idx]["milestones"][m_idx]["progress"] = progress
    krs[kr_idx]["milestones"][m_idx]["status"] = _derive_milestone_status(progress)
    goal.krs = krs
    try:
        from app.capabilities.deviation import _compute_plan_progress

        goal.progress = int(_compute_plan_progress(goal))
    except Exception:
        # 整体进度回写为增强项；里程碑进度已落，绝不因附加计算失败回滚
        pass
    return True


@router.post("/{goal_id}/progress", response_model=ProgressWriteResponse, status_code=status.HTTP_201_CREATED)
async def record_progress(
    goal_id: int,
    payload: ProgressWriteRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """记录/更新一条日进度（日检视卡片/详情页/聊天落库，Task #98 / 方案 Y）。

    upsert 键：(user_id, goal_id, kr_index, milestone_index, date) —— 同日重复写入覆盖
    progress/note，不堆多行；不同日期自然累积。kr_index/milestone_index 可空（目标级进度）。

    Task#101：当 kr_index 与 milestone_index 同时给出（里程碑级拖动手势），额外把进度回写
    Goal.krs 的对应里程碑「当前状态」，使 HTTP 模式重拉目标时拖动值不再被旧 JSON 覆盖。

    方案 Y：source 标记进度来源（manual|chat|checkin），统一汇入 Goal.progress 单一真相；
    响应携带更新后的 goal，供前端「写回即拿真相」根治乐观改本地后被快照覆盖的回退（#131）。
    """
    goal = await _get_owned_goal(goal_id, current_user, db)
    # 索引非负校验（None = 目标级，合法）
    for name, val in (("kr_index", payload.kr_index), ("milestone_index", payload.milestone_index)):
        if val is not None and val < 0:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=f"{name} 不能为负")

    # —— Task#101：里程碑级写入回写 Goal.krs（当前进度真相）——
    if payload.kr_index is not None and payload.milestone_index is not None:
        _apply_milestone_progress(goal, payload.kr_index, payload.milestone_index, payload.progress)

    src = payload.source or "manual"
    rec_date = _parse_progress_date(payload.date)
    conds = _progress_upsert_conds(
        current_user.id, goal.id, payload.kr_index, payload.milestone_index, rec_date
    )
    existing = (
        await db.execute(select(ProgressRecord).where(*conds))
    ).scalars().first()

    if existing:
        existing.progress = payload.progress
        existing.note = payload.note
        existing.source = src
        rec = existing
    else:
        rec = ProgressRecord(
            user_id=current_user.id,
            goal_id=goal.id,
            kr_index=payload.kr_index,
            milestone_index=payload.milestone_index,
            progress=payload.progress,
            note=payload.note,
            date=rec_date,
            source=src,
        )
        db.add(rec)
    await db.commit()
    await db.refresh(rec)
    await db.refresh(goal)
    return ProgressWriteResponse(record=_progress_response(rec), goal=goal)


@router.get("/{goal_id}/progress", response_model=List[ProgressRecordOut])
async def list_progress(
    goal_id: int,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
    date_from: Optional[str] = Query(default=None, alias="dateFrom"),
    date_to: Optional[str] = Query(default=None, alias="dateTo"),
):
    """某目标的日进度历史（供前端连续之光 / 历史回看，Task #98）。

    可按 date_from / date_to（YYYY-MM-DD，闭区间）过滤；默认返回全部，按日期倒序。
    """
    goal = await _get_owned_goal(goal_id, current_user, db)
    stmt = select(ProgressRecord).where(
        ProgressRecord.goal_id == goal.id,
        ProgressRecord.user_id == current_user.id,
    )
    if date_from:
        stmt = stmt.where(ProgressRecord.date >= _parse_progress_date(date_from, "date_from"))
    if date_to:
        stmt = stmt.where(ProgressRecord.date <= _parse_progress_date(date_to, "date_to"))
    stmt = stmt.order_by(
        ProgressRecord.date.desc(),
        ProgressRecord.kr_index,
        ProgressRecord.milestone_index,
    )
    rows = (await db.execute(stmt)).scalars().all()
    return [_progress_response(r) for r in rows]
