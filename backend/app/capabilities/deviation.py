"""deviation_detect 能力（B 防偏离引擎，规则型，不调 LLM）。

拆包自原 capabilities.py，逻辑逐行等价。基于目标数据
（due_days/end_date/progress/milestones/checkins）检测偏离：
滞后(lag)/停滞(stagnant)/饥饿(starving)。失联(silent)缺 last_active 数据源暂不做。
规则引擎产出 DeviationAction，由端点落 Alert 表（客观数据判断，安全落库）。
trigger=SCHEDULED（数据驱动），Orchestrator.run_compute 仅跑此类能力，不调 LLM。
"""
import contextlib
import logging
from typing import List

from .base import (
    Capability,
    CapabilityContext,
    DeviationAction,
    StructuredAction,
    register,
)

logger = logging.getLogger(__name__)


_STAGNANT_DAYS_SHORT = 7
_STARVING_DAYS_LONG = 14
_LAG_PROGRESS_THRESHOLD = 50
_LAG_EXPECTED_GAP = 15  # 时间脊柱：实际比"应到进度"落后≥15个百分点即判 lag


def _parse_date(s):
    if not s:
        return None
    from datetime import datetime as _dt
    for fmt in ("%Y-%m-%d", "%Y/%m/%d"):
        try:
            return _dt.strptime(s, fmt).date()
        except ValueError:
            continue
    return None


def _expected_progress(start_date, end_date, due_days, today) -> float:
    """时间脊柱：基于开始/达成日返回今天"应该完成"的进度 0-100；无法计算返回 -1。

    兼容 short 目标：无 end_date 但有 due_days 时按 start+due_days 推导 end。
    镜像前端 goalLogic.ets:expectedProgress，并补充 short 的 due_days→end 推导
    （前端 short mock 仅靠 endDate，后端 short 仅持 start_date+due_days）。
    """
    from datetime import timedelta
    start = _parse_date(start_date)
    if start is None:
        return -1.0
    end = _parse_date(end_date)
    if end is None and due_days:
        try:
            end = start + timedelta(days=int(due_days))
        except (TypeError, ValueError):
            end = None
    if end is None:
        return -1.0
    total_days = (end - start).days
    if total_days <= 0:
        return 100.0
    elapsed_days = (today - start).days
    return max(0.0, min(100.0, elapsed_days / total_days * 100))


def _kr_progress(kr) -> float:
    """单个 KR 进度：
    - 有 milestones → 取 mean(m.progress)（m 正式并进进度，progress 缺省时由 status 派生）
    - 无 m 有 kr 量化值 → (current-start)/(target-start)
    - 均无 → 0
    镜像前端 goalLogic.ets:krProgress。
    """
    if not isinstance(kr, dict):
        return 0.0
    ms = kr.get("milestones")
    if isinstance(ms, list) and ms:
        vals: list[float] = []
        for m in ms:
            if not isinstance(m, dict):
                continue
            p = m.get("progress")
            if p is None:
                # 旧数据兼容:status → progress（done=100/active=50/todo=0）
                p = {"done": 100, "active": 50, "todo": 0}.get(m.get("status"), 0)
            try:
                vals.append(float(p))
            except (TypeError, ValueError):
                vals.append(0.0)
        if vals:
            return round(sum(vals) / len(vals))
        return 0.0
    # 量化 KR（无 m）
    kv = kr.get("kr")
    if not isinstance(kv, dict):
        return 0.0
    s = kv.get("start_value") or 0
    c = kv.get("current_value")
    t = kv.get("target_value")
    if c is None or t is None:
        return 0.0
    if t == s:
        return 100.0 if c >= t else 0.0
    return max(0.0, min(100.0, (c - s) / (t - s) * 100))


def _compute_plan_progress(goal) -> float:
    """目标统一进度：long=各 KR 进度的简单平均（纯由 kr 推导，无 weight）；
    short=已完成行动数/总行动数；无骨架回退 goal.progress。

    镜像前端 goalLogic.ets:computePlanProgress。
    """
    gtype = getattr(goal, "type", "long")
    if gtype == "short":
        actions = goal.actions if isinstance(getattr(goal, "actions", None), list) else []
        if not actions:
            return float(goal.progress if goal.progress is not None else 0)
        done = sum(1 for a in actions if isinstance(a, dict) and a.get("done"))
        return round(done / len(actions) * 100)
    krs = goal.krs if isinstance(getattr(goal, "krs", None), list) else []
    if not krs:
        return float(goal.progress if goal.progress is not None else 0)
    progs = [
        _kr_progress(k) if isinstance(k, dict) else 0.0 for k in krs
    ]
    return round(sum(progs) / len(progs))


async def _compute_deviation(ctx: CapabilityContext) -> List[StructuredAction]:
    """拉取当前用户 active 目标 + 里程碑 + 最近打卡，按规则产出偏离动作。

    规则引擎（不调 LLM）：滞后 lag / 停滞 stagnant / 饥饿 starving。
    复杂度为 4 条规则 × 2 目标类型的固有分支，集中于本函数便于一处维护与单测。
    """
    from app.core.db import get_db
    from app.models import Goal as GoalModel, Checkin
    from sqlalchemy import select, func
    from datetime import date

    actions: List[StructuredAction] = []
    try:
        db_gen = get_db()
        db = await db_gen.__anext__()
        try:
            goals = (
                await db.execute(
                    select(GoalModel)
                    .where(
                        GoalModel.user_id == ctx.user_id,
                        GoalModel.archived.is_(False),
                    )
                )
            ).scalars().all()

            for g in goals:
                title = g.title
                gid = g.id
                # —— 滞后（lag）：实际加权进度 vs 时间脊柱"应到进度" ——
                actual = _compute_plan_progress(g)
                expected = _expected_progress(g.start_date, g.end_date, g.due_days, date.today())
                lag = False
                gap = 0.0
                if expected >= 0:
                    # 有时间脊柱：实际比应到进度落后 ≥ 阈值即滞后
                    gap = expected - actual
                    if gap >= _LAG_EXPECTED_GAP:
                        lag = True
                else:
                    # 无日期（老数据/缺 start）：回退原"过半程"硬判断，保持兼容
                    if g.type == "short" and g.due_days and g.start_date:
                        start = _parse_date(g.start_date)
                        if start:
                            elapsed = (date.today() - start).days
                            if elapsed > g.due_days / 2 and g.progress < _LAG_PROGRESS_THRESHOLD:
                                lag = True
                                gap = _LAG_PROGRESS_THRESHOLD - actual
                    # 长目标默认带 end_date，走上面时间脊柱分支；无日期时不判 lag。
                if lag:
                    sev = "high" if gap >= 30 else "mid"
                    if expected >= 0:
                        message = (f"「{title}」按时间应完成 {expected:.0f}%，"
                                   f"实际仅 {actual:.0f}%，需加快节奏")
                    else:
                        message = f"「{title}」已过半程但进度仅 {actual:.0f}%，需加快节奏"
                    actions.append(DeviationAction(
                        goal_id=gid,
                        deviation_type="lag",
                        severity=sev,
                        message=message,
                        expected_progress=expected if expected >= 0 else None,
                        actual_progress=actual,
                    ))

                # —— 停滞/饥饿：基于最近打卡间隔 ——
                last = (
                    await db.execute(
                        select(func.max(Checkin.check_date)).where(
                            Checkin.goal_id == gid,
                            Checkin.status.in_(["done", "partial"]),
                        )
                    )
                ).scalar()
                ref = last or _parse_date(g.start_date) or (g.created_at.date() if g.created_at else date.today())
                days_since = (date.today() - ref).days
                if g.type == "short" and days_since > _STAGNANT_DAYS_SHORT:
                    sev = "high" if days_since > _STAGNANT_DAYS_SHORT * 2 else "mid"
                    actions.append(DeviationAction(
                        goal_id=gid,
                        deviation_type="stagnant",
                        severity=sev,
                        message=f"「{title}」已 {days_since} 天无行动打卡，节奏断了",
                    ))
                elif g.type == "long" and days_since > _STARVING_DAYS_LONG:
                    sev = "high" if days_since > _STARVING_DAYS_LONG * 2 else "mid"
                    actions.append(DeviationAction(
                        goal_id=gid,
                        deviation_type="starving",
                        severity=sev,
                        message=f"「{title}」已 {days_since} 天无进展，长期目标容易冷却",
                    ))
        finally:
            with contextlib.suppress(Exception):
                await db_gen.aclose()
    except Exception:
        logger.exception("deviation compute failed")
        return []
    return actions


register(
    Capability(
        name="deviation_detect",
        description="基于目标数据检测偏离（滞后/停滞/饥饿），产出可落库的偏离动作",
        system_prompt="",  # 规则引擎不调 LLM，占位
        tool_schema={"type": "function", "function": {"name": "_noop", "parameters": {}}},
        parse=lambda _r: None,  # 不调 LLM，parse 永不触发
        trigger="SCHEDULED",
        compute=_compute_deviation,
    )
)
