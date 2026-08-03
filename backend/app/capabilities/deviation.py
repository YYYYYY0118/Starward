"""deviation_detect 能力（B 防偏离引擎，规则型，不调 LLM）。

拆包自原 capabilities.py，逻辑逐行等价。基于目标数据
（due_days/end_date/progress/milestones/checkins）检测偏离。

Phase1 升级为**多维偏差向量**（设计稿 docs/deviation-engine-design.md）：
- d_time  时间偏差：实际加权进度 vs 时间脊柱"应到进度"（升级原 lag）
- d_rhythm 节律偏差：近打卡间隔塌陷（合并原 stagnant/starving）
- d_action 行动偏差：计划行动 vs 真实完成密度（short 有 actions 时启用；
            long 暂无计划行动基准，Phase1 不参与融合，待 Phase3 补）

各维归一到 [0,1]，对**有效维**加权求和并重新归一权重得到综合偏离分 D；
D<0.5→green（健康，不提醒）、0.5≤D<0.75→yellow（软偏离，温和提醒）、
D≥0.75 或任一维≥0.75→red（硬偏离，立即干预）。

失联(silent)缺 last_active 数据源暂不做（Phase3 补，届时并入 rhythm 极端态）。
规则引擎产出 DeviationAction（带 dominant_dimension/overall_deviation/health），
由端点落 Alert 表（客观数据判断，安全落库）+ 回写 Goal.health。
trigger=SCHEDULED（数据驱动），Orchestrator.run_compute 仅跑此类能力，不调 LLM。
"""
import contextlib
import logging
from datetime import date
from typing import Dict, List, Optional, Tuple

from .base import (
    Capability,
    CapabilityContext,
    DeviationAction,
    StructuredAction,
    register,
)

logger = logging.getLogger(__name__)


# —— 单维阈值（沿用现状语义）——
_STAGNANT_DAYS_SHORT = 7
_STARVING_DAYS_LONG = 14
_LAG_PROGRESS_THRESHOLD = 50

# —— Phase1 多维护权与融合（docs/deviation-engine-design.md §4.1 / §4.4）——
# 权重初值：time0.30 / rhythm0.25 / action0.20（quality/drift/mood 为 Phase2/3）。
# 融合时对**有效维**重新归一权重（缺失维排除，非复制/归零），避免重复加权。
_DIM_WEIGHTS = {"time": 0.30, "rhythm": 0.25, "action": 0.20}
# 任一时序偏差 ≥ 0.75 → 硬偏离（立即干预，不受综合分稀释）
_HARD_THRESHOLD = 0.75
# 综合偏离分 ≥ 0.5 且无硬偏离 → 软偏离（温和提醒）；<0.5 视为健康
_SOFT_THRESHOLD = 0.50
# 时间脊柱：落后 40pp 即视为满分偏离（归一化分母）
_TIME_FULL_GAP = 40.0
# 查询保护：单用户 active 目标上限（dev-standards §2 LIMIT 下推）
_GOAL_QUERY_LIMIT = 500


def _clamp(x: float, lo: float, hi: float) -> float:
    return max(lo, min(hi, x))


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


# ——————————————————————————————————————————————
# Phase1 多维偏差计算（纯函数，便于单测）
# ——————————————————————————————————————————————

def _compute_d_time(goal, today) -> Optional[float]:
    """时间偏差 d_time：实际加权进度 vs 时间脊柱"应到进度"。

    返回 [0,1]；无时间脊柱（缺日期且无法推导）返回 None（不参与融合）。
    """
    actual = _compute_plan_progress(goal)
    expected = _expected_progress(goal.start_date, goal.end_date, goal.due_days, today)
    if expected < 0:
        return None
    gap = expected - actual
    if gap <= 0:
        return 0.0
    return _clamp(gap / _TIME_FULL_GAP, 0.0, 1.0)


def _compute_d_rhythm(goal, last_checkin: Optional[date], today) -> float:
    """节律偏差 d_rhythm：近一次有效打卡距今天数；短/长目标不同参考窗。

    short：>7天起偏，>21天满分；long：>14天起偏，>42天满分。
    """
    ref = last_checkin or _parse_date(goal.start_date) or (
        goal.created_at.date() if goal.created_at else today
    )
    days_since = (today - ref).days
    if goal.type == "short":
        return _clamp((days_since - _STAGNANT_DAYS_SHORT) / 14.0, 0.0, 1.0)
    return _clamp((days_since - _STARVING_DAYS_LONG) / 28.0, 0.0, 1.0)


def _compute_d_action(goal) -> Optional[float]:
    """行动偏差 d_action：计划行动 vs 真实完成密度（与 rhythm 正交：频率 vs 完成度）。

    short 有 actions 清单 → 1 - done/len（计划 N 项、完成 M 项）。
    long 用 krs 无独立行动清单 → Phase1 暂无计划行动基准，返回 None（融合时排除，
    待 Phase3 借 L3/周报 next_week_plan 抽取基准后启用）。
    """
    if goal.type != "short":
        return None
    actions = goal.actions if isinstance(getattr(goal, "actions", None), list) else []
    if not actions:
        return None
    done = sum(1 for a in actions if isinstance(a, dict) and a.get("done"))
    return _clamp(1.0 - done / len(actions), 0.0, 1.0)


def _fuse(dims: Dict[str, float]) -> Tuple[float, str, str]:
    """融合有效维度 → (综合偏离分 D, 主导维度, 健康度)。

    - 对有效维加权求和并重新归一权重（缺失维排除，不复制/归零）。
    - 主导维度：硬偏离优先（任一维≥_HARD_THRESHOLD 取其中最大者），否则取最大维。
    - 健康度：D≥_HARD_THRESHOLD 或存在硬偏离 → red；D≥_SOFT_THRESHOLD → yellow；否则 green。
    """
    if not dims:
        return 0.0, "", "green"
    wsum = sum(_DIM_WEIGHTS[k] for k in dims)
    D = sum(_DIM_WEIGHTS[k] * v for k, v in dims.items()) / wsum
    hard = {k: v for k, v in dims.items() if v >= _HARD_THRESHOLD}
    if hard:
        dominant = max(hard, key=hard.get)
        health = "red"
    else:
        dominant = max(dims, key=dims.get)
        health = "red" if D >= _HARD_THRESHOLD else ("yellow" if D >= _SOFT_THRESHOLD else "green")
    return D, dominant, health


def _type_name(goal, dominant: str) -> str:
    """主导维度 → 向后兼容的 deviation_type（端点 Alert.title 依赖，含 ｜ 保证幂等清理）。"""
    if dominant == "time":
        return "lag"
    if dominant == "rhythm":
        return "stagnant" if goal.type == "short" else "starving"
    if dominant == "action":
        return "action"
    return "lag"


def _build_message(goal, dominant: str, actual: float, expected: float,
                   last_checkin: Optional[date], today) -> str:
    """按主导维度生成提醒文案（复用现状话术风格）。"""
    title = goal.title
    if dominant == "time":
        if expected >= 0:
            return (f"「{title}」按时间应完成 {expected:.0f}%，"
                    f"实际仅 {actual:.0f}%，需加快节奏")
        return f"「{title}」进度仅 {actual:.0f}%，需加快节奏"
    if dominant == "rhythm":
        ref = last_checkin or _parse_date(goal.start_date) or (
            goal.created_at.date() if goal.created_at else today
        )
        days_since = (today - ref).days
        return f"「{title}」已 {days_since} 天无行动打卡，节奏断了"
    if dominant == "action":
        actions = goal.actions if isinstance(getattr(goal, "actions", None), list) else []
        done = sum(1 for a in actions if isinstance(a, dict) and a.get("done"))
        return f"「{title}」计划 {len(actions)} 项行动仅完成 {done} 项，行动密度不足"
    return f"「{title}」出现偏离，请关注"


async def _compute_deviation(ctx: CapabilityContext) -> List[StructuredAction]:
    """拉取当前用户 active 目标 + 最近打卡，算多维偏差 → 融合 → 产出偏离动作。

    零 LLM；每 goal 最多产出 1 条 DeviationAction（代表其整体偏离，带主导维度与 D）。
    复杂度集中于本函数便于一处维护与单测（dev-standards §2 后端自查已落实：
    LIMIT 下推、循环导入 lazy import、顶层异常 logger 兜底不静默吞）。
    """
    from app.core.db import get_db
    from app.models import Goal as GoalModel, Checkin
    from sqlalchemy import select, func

    actions: List[StructuredAction] = []
    try:
        db_gen = get_db()
        db = await db_gen.__anext__()
        try:
            today = date.today()
            goals = (
                await db.execute(
                    select(GoalModel)
                    .where(
                        GoalModel.user_id == ctx.user_id,
                        GoalModel.archived.is_(False),
                    )
                    .limit(_GOAL_QUERY_LIMIT)  # LIMIT 下推（dev-standards §2）
                )
            ).scalars().all()

            for g in goals:
                # 最近一次有效打卡（复用现状查询）
                last = (
                    await db.execute(
                        select(func.max(Checkin.check_date)).where(
                            Checkin.goal_id == g.id,
                            Checkin.status.in_(["done", "partial"]),
                        )
                    )
                ).scalar()

                # 算有效维
                dims: Dict[str, float] = {}
                d_time = _compute_d_time(g, today)
                if d_time is not None:
                    dims["time"] = d_time
                dims["rhythm"] = _compute_d_rhythm(g, last, today)
                d_action = _compute_d_action(g)
                if d_action is not None:
                    dims["action"] = d_action

                D, dominant, health = _fuse(dims)
                hard = any(v >= _HARD_THRESHOLD for v in dims.values())
                needs_alert = (D >= _SOFT_THRESHOLD) or hard
                if not needs_alert:
                    continue

                actual = _compute_plan_progress(g)
                expected = _expected_progress(g.start_date, g.end_date, g.due_days, today)
                message = _build_message(g, dominant, actual, expected, last, today)
                actions.append(DeviationAction(
                    goal_id=g.id,
                    deviation_type=_type_name(g, dominant),
                    severity="high" if health == "red" else "mid",
                    message=message,
                    expected_progress=expected if expected >= 0 else None,
                    actual_progress=actual,
                    # Phase1 多维增强字段
                    dominant_dimension=dominant,
                    overall_deviation=round(D, 3),
                    health=health,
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
        description="基于目标数据检测偏离（多维：时间/节律/行动），产出可落库的偏离动作",
        system_prompt="",  # 规则引擎不调 LLM，占位
        tool_schema={"type": "function", "function": {"name": "_noop", "parameters": {}}},
        parse=lambda _r: None,  # 不调 LLM，parse 永不触发
        trigger="SCHEDULED",
        compute=_compute_deviation,
    )
)
