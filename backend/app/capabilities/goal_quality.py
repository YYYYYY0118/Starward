"""长目标拆解质量：代码校验 + 定向重拆（方案 B 增量 1，decompose 阶段雏形）。

设计原则：能用代码断言的质量规则，不写在 prompt 里"求"模型——
prompt 负责引导，这里负责兜底。流程（由 orchestrator 在收集 drafts 后调用）：

    validate_goal_plan(goal) → issues 为空 → 直接出卡
                             → issues 非空 → refine_goal_plan() 带失败原因重拆 ×1
                                             仍不过 → 保留原稿出卡（用户可编辑，不阻塞）

refine 的 prompt 只讲拆解方法论（不掺意图判定），即未来独立
decompose_goal capability 的内核；增量 2 拆两阶段时直接迁移。
"""
import json
import logging
import re
import sys
from datetime import date
from typing import Dict, List, Optional

import httpx
from pydantic import ValidationError

from app.schemas.goal import GoalCreate, KRItemCreate

from .parsing import _safe_json_loads

logger = logging.getLogger(__name__)

# [CAP] 调试探针：uvicorn 默认不给 app.* logger 配 root handler，logger.info 会被吞。
# 挂 stdout handler 保证 timing/质量闸门日志一定可见（调试期可删）。
if not logger.handlers:
    _cap_h = logging.StreamHandler(sys.stdout)
    _cap_h.setLevel(logging.INFO)
    logger.addHandler(_cap_h)
    logger.setLevel(logging.INFO)
    logger.propagate = False

# —— 校验规则常量（与 extract_goal prompt 规则 4 对齐，代码是权威口径）——
# KR 数量下限已放宽：单 KR 合法（产品上接受单维度长期目标），不再因数量触发重拆。
MIN_KRS = 1
MAX_KRS = 4
MIN_MILESTONES = 2

# 套话黑名单：对任何目标/任何 KR 都成立的空泛表述 = 没拆。
# 用短语片段匹配（含于标题即命中），大小写无关场景暂不涉及（中文）。
_GENERIC_PATTERNS = (
    "制定学习计划",
    "制定计划",
    "坚持每天练习",
    "坚持练习",
    "定期复盘",
    "复盘总结",
    "明确第一步",
    "每天推进",
    "保持学习",
    "持续努力",
    "不断提升",
    "养成习惯",
)

# milestone 标题过短阈值：短于该长度基本不可能是"具体步骤"（如「练琴」）。
# 放宽：6 → 4（中文具体动宾常 2-4 字，避免误伤「练音阶」「背谱子」等具象步骤）。
_MIN_MILESTONE_LEN = 4


def _is_generic(title: str) -> bool:
    """标题是否命中套话黑名单。

    放宽策略：仅当标题基本就是套话本身（长度接近套话短语）才判黑，
    避免「制定每周练琴计划」这类含「制定计划」但已具象化的标题被误伤。
    """
    t = title.strip()
    return any(p in t and len(t) <= len(p) + 3 for p in _GENERIC_PATTERNS)


def validate_goal_plan(goal: GoalCreate) -> List[str]:
    """校验 long 目标的拆解质量，返回失败原因列表（空 = 通过）。

    只校验 long（krs 树）；short/无 krs 的目标直接通过（不适用）。
    失败原因写成"给 LLM 看的定向反馈"，直接用于 refine prompt。
    """
    issues: List[str] = []
    if goal.type != "long" or not goal.krs:
        return issues

    n = len(goal.krs)
    # KR 数量下限已放宽到 1：单 KR 合法，不再因数量触发重拆。
    # 仅防御性拦截完全缺失（n==0，实际已被上方 `not goal.krs` 提前 return）。
    if n == 0:
        issues.append(f"长目标至少需要 1 个 KR（当前 {n} 个）")
    if n > MAX_KRS:
        issues.append(f"KR 有 {n} 个，最多 {MAX_KRS} 个，请合并同质项")

    # KR 标题同质化：两两去掉目标标题后仍高度重合（简化：完全相同才报，避免误伤）
    titles = [k.title.strip() for k in goal.krs]
    if len(set(titles)) < len(titles):
        issues.append("存在标题重复的 KR，各 KR 必须覆盖不同维度")

    for i, kr in enumerate(goal.krs, start=1):
        if _is_generic(kr.title):
            issues.append(f"KR{i}『{kr.title}』是通用套话，必须换成该目标特有的维度")
        ms = kr.milestones or []
        if len(ms) < MIN_MILESTONES:
            issues.append(
                f"KR{i}『{kr.title}』的关键步骤只有 {len(ms)} 条，至少 {MIN_MILESTONES} 条"
            )
        for j, m in enumerate(ms, start=1):
            t = (m.title or "").strip()
            if _is_generic(t):
                issues.append(
                    f"KR{i} 的第 {j} 条关键步骤『{t}』是套话，"
                    "必须是推进该 KR 的具体动作"
                )
            elif len(t) < _MIN_MILESTONE_LEN:
                issues.append(
                    f"KR{i} 的第 {j} 条关键步骤『{t}』太笼统（过短），"
                    "要具体到看了就知道做什么"
                )
    return issues


# —— 定向重拆（decompose 雏形）——

_REFINE_SYSTEM_PROMPT = (
    "你是目标拆解专家。给定一个已确定的长期目标（标题/北极星/时间已定，不要改动它们），"
    "你的唯一任务是产出高质量的关键结果树 krs。\n"
    "拆解方法论：\n"
    "1. 拆 1-4 个 KR（建议 2-3 个，覆盖目标的不同维度，如：基础能力 / 实战应用 / 习惯节奏），禁止同质化。\n"
    "2. 每个 KR 下 2-4 条关键步骤 milestones：必须是推进【所属 KR】的具体动作，"
    "挪到别的 KR 下会不通顺才算合格；禁止『制定计划』『坚持练习』『定期复盘』类套话。\n"
    "3. 可量化的 KR 填 kr{startValue,currentValue,targetValue,unit}；"
    "行为型 KR 填默认 {startValue:0,currentValue:0,targetValue:1,unit:'项'}。\n"
    "4. 只输出一个 JSON 对象：{\"krs\": [...]}（结构同 create_goal 工具的 krs 字段），"
    "不要输出其他文字、不要 markdown 代码块。"
)


def _build_refine_user_prompt(goal: GoalCreate, issues: List[str]) -> str:
    """带具体失败原因的定向反馈：告诉模型上一版哪里不合格。"""
    prev = json.dumps(
        [k.model_dump() for k in (goal.krs or [])],
        ensure_ascii=False,
        default=str,
    )
    issue_lines = "\n".join(f"- {i}" for i in issues)
    return (
        f"目标标题：{goal.title}\n"
        f"北极星内核：{goal.polaris or '（无）'}\n"
        f"时间：{goal.start_date or '今天'} → {goal.end_date or '未定'}\n\n"
        f"上一版拆解（不合格）：{prev}\n\n"
        f"不合格原因：\n{issue_lines}\n\n"
        "请针对以上原因重新拆解，输出修正后的完整 krs JSON。"
    )


def _strip_code_fence(text: str) -> str:
    """剥掉可能的 ```json ... ``` 围栏。"""
    t = text.strip()
    m = re.match(r"^```(?:json)?\s*(.*?)\s*```$", t, re.DOTALL)
    return m.group(1) if m else t


def _parse_refined_krs(text: str) -> Optional[List[KRItemCreate]]:
    """解析重拆输出中的 krs；结构非法返回 None（复用容错 JSON 解析）。"""
    data: Optional[Dict] = _safe_json_loads(_strip_code_fence(text))
    if not isinstance(data, dict):
        return None
    raw = data.get("krs")
    if not isinstance(raw, list) or not raw:
        return None
    try:
        return [KRItemCreate(**item) for item in raw]
    except (ValidationError, TypeError):
        logger.warning("重拆 krs 结构校验失败，放弃本次重拆结果")
        return None


async def refine_goal_plan(goal: GoalCreate, issues: List[str]) -> bool:
    """带失败原因做一次定向重拆；成功且新版通过校验则原地替换 goal.krs。

    返回是否替换成功。任何失败（LLM 不可用/解析失败/新版仍不合格）都不抛异常，
    保留原稿——出一张可编辑的次优卡，好过不出卡。
    """
    # 懒导入：get_provider 处于导入回环中（与 orchestrator 同策略）
    from app.services.llm import get_provider, ProviderUnavailableError

    messages = [
        {"role": "system", "content": _REFINE_SYSTEM_PROMPT},
        {"role": "user", "content": _build_refine_user_prompt(goal, issues)},
    ]
    try:
        provider = get_provider()
        text = await provider.chat(messages)
    except ProviderUnavailableError as exc:
        logger.warning("拆解重试跳过（LLM 不可用）：%s", exc)
        return False
    except httpx.HTTPError as exc:
        # 网络/HTTP 层失败属预期范畴：warning 即可，保留原稿不阻塞出卡
        logger.warning("拆解重试网络层失败，保留原稿：%s: %s", type(exc).__name__, exc)
        return False
    except Exception:
        logger.exception("拆解重试调用失败，保留原稿")
        return False

    krs = _parse_refined_krs(text or "")
    if krs is None:
        return False
    candidate = goal.model_copy(deep=True)
    candidate.krs = krs
    remaining = validate_goal_plan(candidate)
    if remaining:
        logger.warning("拆解重试后仍不合格（%d 项），保留原稿：%s", len(remaining), remaining[:3])
        return False
    goal.krs = krs
    logger.info("拆解定向重试成功：KR %d 个，原问题 %d 项已修复", len(krs), len(issues))
    return True


async def ensure_plan_quality(goal: GoalCreate) -> None:
    """质量闸门入口：校验 → 不过则定向重拆 ×1 → 仍不过保留原稿。

    由 orchestrator 在收集到 goal_draft 后、返回给前端前调用。
    """
    issues = validate_goal_plan(goal)
    if not issues:
        logger.info("[CAP] 质量闸门：首稿通过校验，无需重拆")
        return
    logger.info("[CAP] 质量闸门：首稿未过（%d 项），将触发定向重拆：%s",
                len(issues), issues[:5])
    await refine_goal_plan(goal, issues)
    # 时间合理性仅观测（不进 issues、不触发重拆）：重拆只改 krs，改不了时间
    date_issues = validate_goal_dates(goal)
    if date_issues:
        logger.warning("目标时间疑似异常（不影响出卡）：%s", date_issues)


def validate_goal_dates(goal: GoalCreate) -> List[str]:
    """时间合理性检查：结束晚于开始、不早于今天。仅返回问题用于 warning 观测，
    不进质量闸门 issues（避免触发无意义的重拆——重拆只修正 krs 结构，改不了时间）。
    """
    issues: List[str] = []
    sd = goal.start_date
    ed = goal.end_date
    try:
        if sd and ed:
            s = date.fromisoformat(str(sd)[:10])
            e = date.fromisoformat(str(ed)[:10])
            if e <= s:
                issues.append(f"结束日期 {ed} 不晚于开始日期 {sd}")
        elif ed:
            e = date.fromisoformat(str(ed)[:10])
            if e < date.today():
                issues.append(f"结束日期 {ed} 早于今天（疑似时间解析错误）")
    except (ValueError, TypeError):
        issues.append("时间格式无法解析为日期")
    return issues
