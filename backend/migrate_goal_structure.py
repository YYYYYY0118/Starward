"""一次性数据迁移（迁移策略 C）：把旧结构 plan / current_actions / milestones 折成新结构 krs / actions。

旧模型（2026-07-23 及之前）：
- Goal.plan：统一计划树，节点 kind ∈ {kr, milestone, cadence}，带 weight / done / 量化字段。
- Goal.current_actions：short 目标的 string[] 行动清单。
- Milestone 表：goal 级独立里程碑列表。

新模型（2026-07-24 起）：
- 长目标 goal.krs：KRItem[]，每个含 title / kr{startValue,currentValue,targetValue,unit} / milestones[]。
- 短目标 goal.actions：ActionItem[]，每个含 title / done。

映射规则：
- long：plan 中 kind=kr 节点 → 顶层 KR（kr 量化字段原样搬入）；其余 milestone/cadence 节点
  与 Milestone 表行 → 归入首个 KR 的 milestones（title+status）；若无 kr 节点则建一个
  「关键推进」KR 承载全部里程碑。
- short：current_actions(string[]) → actions（done=false）；若无则 fallback 用 plan 节点标题。

用法：
    python migrate_goal_structure.py            # 仅转换写入，保留旧列（可重跑，幂等）
    python migrate_goal_structure.py --drop     # 转换后 DROP 旧列与 milestones 表（破坏性，需确认）

依赖：app.core.db.engine（自动按 .env 装配）。
"""
from __future__ import annotations

import argparse
import json
import logging

from sqlalchemy import text

from app.core.db import engine

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
logger = logging.getLogger("migrate_goal_structure")


def _to_kr_values(node: dict) -> dict | None:
    sv = node.get("start_value")
    cv = node.get("current_value")
    tv = node.get("target_value")
    unit = node.get("unit")
    if tv is None and cv is None and sv is None and not unit:
        return None
    return {
        "startValue": sv,
        "currentValue": cv,
        "targetValue": tv,
        "unit": unit,
    }


def _node_to_milestone(node: dict) -> dict:
    return {
        "title": node.get("title", ""),
        "status": "done" if node.get("done") else "todo",
        "note": node.get("note"),
        "orderIndex": node.get("order_index", 0),
    }


def _transform(row: dict, milestones: list[dict]) -> tuple[list, list]:
    """返回 (krs, actions)。"""
    gtype = (row.get("type") or "long").lower()
    try:
        plan = json.loads(row["plan"]) if row.get("plan") else []
    except (json.JSONDecodeError, TypeError):
        plan = []
    if not isinstance(plan, list):
        plan = []
    current_actions = row.get("current_actions")
    if isinstance(current_actions, str):
        try:
            current_actions = json.loads(current_actions)
        except (json.JSONDecodeError, TypeError):
            current_actions = []
    if not isinstance(current_actions, list):
        current_actions = []

    if gtype == "short":
        actions = [{"title": a, "done": False} for a in current_actions if isinstance(a, str)]
        if not actions and plan:
            actions = [{"title": p.get("title", ""), "done": bool(p.get("done"))}
                       for p in plan if isinstance(p, dict)]
        return [], actions

    # long
    kr_nodes = [p for p in plan if isinstance(p, dict) and p.get("kind") == "kr"]
    other_nodes = [p for p in plan if isinstance(p, dict) and p.get("kind") != "kr"]
    krs = []
    for k in kr_nodes:
        krs.append({
            "title": k.get("title", ""),
            "kr": _to_kr_values(k),
            "milestones": [],
        })
    ms = []
    for m in milestones:
        ms.append({
            "title": m.get("title", ""),
            "status": m.get("status", "todo"),
            "note": m.get("note"),
            "orderIndex": m.get("order_index", 0),
        })
    for p in other_nodes:
        ms.append(_node_to_milestone(p))
    if krs:
        krs[0]["milestones"].extend(ms)
    else:
        krs.append({
            "title": f"{row.get('title', '目标')}的关键推进",
            "kr": None,
            "milestones": ms,
        })
    return krs, []


async def run(drop: bool = False) -> None:
    async with engine.begin() as db:
        result = await db.execute(text(
            "SELECT id, type, title, plan, current_actions FROM goals"
        ))
        goals = result.mappings().all()

        # milestones 表若存在则读取（旧库才有）
        try:
            ms_result = await db.execute(text(
                "SELECT goal_id, title, status, note, order_index FROM milestones"
            ))
            ms_rows = ms_result.mappings().all()
        except Exception:
            ms_rows = []
        ms_by_goal: dict[int, list[dict]] = {}
        for m in ms_rows:
            ms_by_goal.setdefault(m["goal_id"], []).append(dict(m))

        converted = 0
        for g in goals:
            krs, actions = _transform(dict(g), ms_by_goal.get(g["id"], []))
            await db.execute(text(
                "UPDATE goals SET krs = :krs, actions = :actions WHERE id = :gid"
            ), {"krs": json.dumps(krs, ensure_ascii=False),
                "actions": json.dumps(actions, ensure_ascii=False),
                "gid": g["id"]})
            converted += 1
        logger.info("已转换 %d 个目标", converted)

        if drop:
            # 破坏性：确认旧列/表已无用后再执行
            try:
                await db.execute(text("ALTER TABLE goals DROP COLUMN plan"))
                logger.info("已 DROP goals.plan")
            except Exception as e:  # 列不存在等情况
                logger.warning("DROP goals.plan 跳过: %s", e)
            try:
                await db.execute(text("ALTER TABLE goals DROP COLUMN current_actions"))
                logger.info("已 DROP goals.current_actions")
            except Exception as e:
                logger.warning("DROP goals.current_actions 跳过: %s", e)
            try:
                await db.execute(text("DROP TABLE milestones"))
                logger.info("已 DROP TABLE milestones")
            except Exception as e:
                logger.warning("DROP TABLE milestones 跳过: %s", e)
            logger.info("旧结构清理完成")


if __name__ == "__main__":
    import asyncio

    parser = argparse.ArgumentParser(description="迁移 plan/milestones/current_actions → krs/actions")
    parser.add_argument("--drop", action="store_true", help="转换后删除旧列与 milestones 表（破坏性）")
    args = parser.parse_args()
    asyncio.run(run(drop=args.drop))
