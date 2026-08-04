"""能力编排器（A0 核心，拆包自原 capabilities.py）。

run() 逻辑逐行等价，仅按拆包方案把原单函数拆成三段私有方法
（_build_messages / _invoke_llm / _collect_actions），降低圈复杂度、便于单测，
prompt / 异常分支 / 分发规则一律保持原状。
"""
import asyncio
import logging
import sys
import time
from typing import Any, Dict, List, Optional

import httpx
from pydantic import ValidationError

from app.schemas.goal import GoalCreate
from app.services.llm.tracing import span

from .base import (
    CAPABILITIES,
    CapabilityContext,
    DailyReviewAction,
    DeleteIntentAction,
    GoalDraftAction,
    ProgressSuggestionAction,
    StructuredAction,
    WeeklyReportAction,
    _STYLE_RULES,
)
from .goal_quality import ensure_plan_quality
from .outputs import (
    CapabilityResult,
    DailyReviewOut,
    DeleteIntentOut,
    ProgressSuggestionOut,
    WeeklyReportOut,
)

logger = logging.getLogger(__name__)

# [CAP] 调试探针：uvicorn 默认 LOGGING_CONFIG 不给 app.* logger 配 root handler，
# 导致 logger.info 被静默吞掉。挂载 stdout handler 保证 timing 日志一定可见（调试期可删）。
if not logger.handlers:
    _cap_h = logging.StreamHandler(sys.stdout)
    _cap_h.setLevel(logging.INFO)
    logger.addHandler(_cap_h)
    logger.setLevel(logging.INFO)
    logger.propagate = False


class CapabilityOrchestrator:
    """单次往返合并多能力的编排器（A0 核心）。

    流程：筛 trigger 匹配 → precondition 通过 → 合并 tool_schema → 一次 FC 调用
    （模型可在单次响应里并行调用多个工具）→ 逐个能力 parse → side_effect →
    汇总 StructuredAction[] 为 CapabilityResult。
    """

    async def run(
        self,
        trigger: str,
        content: str,
        history: List[Dict[str, str]],
        ctx: CapabilityContext,
        t_start: Optional[float] = None,
    ) -> CapabilityResult:
        t0 = t_start if t_start is not None else time.monotonic()
        def _dt() -> float:
            return time.monotonic() - t0

        eligible = [c for c in CAPABILITIES.values() if c.trigger == trigger]
        eligible = [c for c in eligible if c.precondition(ctx)]
        logger.info(
            "[CAP][timing] run 入口 eligible=%s 耗时=%.2fs",
            [c.name for c in eligible], _dt(),
        )
        if not eligible:
            logger.info("[CAP][timing] 无可用能力，跳过 LLM 耗时=%.2fs", _dt())
            return CapabilityResult()

        async with span(
            name="capability_orchestrate",
            kind="capability",
            user_id=ctx.user_id,
        ) as s:
            s.set_input(trigger=trigger, eligible=[c.name for c in eligible])
            messages = self._build_messages(eligible, content, history, ctx)
            logger.info("[CAP][timing] build_messages 完成 耗时=%.2fs", _dt())
            result = await self._invoke_llm(eligible, messages, ctx)
            logger.info("[CAP][timing] _invoke_llm 完成 耗时=%.2fs", _dt())
            if result is None:
                s.set_output(status="llm_unavailable")
                return CapabilityResult()
            outcome = self._collect_actions(eligible, result, ctx)
            logger.info(
                "[CAP][timing] collect_actions 完成 drafts=%d intents=%d 耗时=%.2fs",
                len(outcome.drafts), len(outcome.intents), _dt(),
            )
            # 方案 B 增量 1（decompose 阶段雏形）：长目标拆解质量闸门。
            # 校验不过 → 带失败原因定向重拆 ×1 → 仍不过保留原稿（可编辑的次优卡）。
            # 放在 orchestrator（async）而非 side_effect（sync）：重拆需 await LLM。
            for i, draft in enumerate(outcome.drafts):
                await ensure_plan_quality(draft)
                logger.info(
                    "[CAP][timing] ensure_plan_quality 草稿#%d 完成 耗时=%.2fs",
                    i, _dt(),
                )
            s.set_output(
                num_drafts=len(outcome.drafts),
                num_intents=len(outcome.intents),
                num_reviews=len(outcome.reviews),
                num_progress=len(outcome.progress_suggestions),
                num_weekly=len(outcome.weekly_reports),
            )
            return outcome

    async def run_streaming(
        self,
        trigger: str,
        ctx: CapabilityContext,
        tool_calls: List[Dict[str, Any]],
        t_start: Optional[float] = None,
    ) -> CapabilityResult:
        """无 LLM 编排：消费主流式透传下来的 tool_calls（已聚合，等价 function_call 输出）。

        与 :meth:`run` 的唯一区别是跳过 ``_build_messages`` + ``_invoke_llm``——
        工具调用结果由 ``stream_chat`` 在主流式响应里顺带透传并聚合，
        故此处直接构造等价 ``function_call`` 的 result 走 ``_collect_actions``。

        能力分发结果（草稿 / 意图 / 周报等）与 ``run`` 在「相同 tool_calls 输入」
        下完全一致；这是方案 1「主流式合并意图、省去第二轮 FC」效果不变差的保证。
        """
        t0 = t_start if t_start is not None else time.monotonic()

        def _dt() -> float:
            return time.monotonic() - t0

        eligible = [c for c in CAPABILITIES.values() if c.trigger == trigger]
        eligible = [c for c in eligible if c.precondition(ctx)]
        if not eligible:
            return CapabilityResult()

        async with span(
            name="capability_orchestrate_streaming",
            kind="capability",
            user_id=ctx.user_id,
        ) as s:
            s.set_input(trigger=trigger, eligible=[c.name for c in eligible])
            # 构造等价 function_call 的 result：content 在编排中不被使用，置 None
            result = {"content": None, "tool_calls": tool_calls}
            outcome = self._collect_actions(eligible, result, ctx)
            for i, draft in enumerate(outcome.drafts):
                await ensure_plan_quality(draft)
                logger.info(
                    "[CAP][timing] run_streaming ensure_plan_quality 草稿#%d 耗时=%.2fs",
                    i, _dt(),
                )
            s.set_output(
                num_drafts=len(outcome.drafts),
                num_intents=len(outcome.intents),
                num_reviews=len(outcome.reviews),
                num_progress=len(outcome.progress_suggestions),
                num_weekly=len(outcome.weekly_reports),
            )
            return outcome

    def _build_messages(
        self,
        eligible: List,
        content: str,
        history: List[Dict[str, str]],
        ctx: CapabilityContext,
    ) -> List[Dict[str, str]]:
        """拼装 system 指令 + history 角色映射 + 当前 user 消息。"""
        system_prompt = _STYLE_RULES + "\n\n" + "\n\n".join(
            c.build_system_prompt(ctx) for c in eligible
        )
        messages: List[Dict[str, str]] = [{"role": "system", "content": system_prompt}]
        for item in history:
            role = "assistant" if item.get("role") == "ai" else item.get("role", "user")
            messages.append({"role": role, "content": item.get("content", "")})
        messages.append({"role": "user", "content": content})
        return messages

    async def _invoke_llm(
        self,
        eligible: List,
        messages: List[Dict[str, str]],
        ctx: CapabilityContext,
    ) -> Optional[Dict]:
        """一次 FC 调用（单次并行多工具）；任何调用层失败返回 None 走空结果兜底。"""
        tools = [c.tool_schema for c in eligible]
        # 懒导入避免潜在的模块级循环依赖（get_provider 处于导入回环中）
        from app.services.llm import get_provider, ProviderUnavailableError
        provider = get_provider()
        cap_names = ",".join(c.name for c in eligible)
        try:
            async with span(
                name=f"capability:{cap_names}",
                kind="capability",
                user_id=ctx.user_id,
                model=provider.model,
            ) as s:
                s.set_input(messages=messages, tools=tools)
                logger.info("[CAP][timing] 即将调用 LLM model=%s", provider.model)
                result = await provider.function_call(messages, tools)
                s.set_output(raw=result)
        except ProviderUnavailableError as exc:
            # LLM 不可用（key 未配置 / 鉴权失败）：预期内降级，warning 不打 traceback
            logger.warning("LLM 不可用，能力聚合走空结果兜底：%s", exc)
            return None
        except httpx.HTTPError as exc:
            # 网络/传输层或 HTTP 状态错误（限流、超时、服务端 5xx、读中断等）：
            # 外部服务调用失败属预期范畴，warning 即可，不打 traceback 噪声
            logger.warning(
                "能力聚合调用外部 LLM 失败（网络/HTTP 层），走空结果兜底：%s: %s",
                type(exc).__name__, exc,
            )
            return None
        except Exception:
            # 其它未预期调用异常：保留完整堆栈便于排查，仍返回空结果
            logger.exception("capability orchestration failed")
            return None
        return result

    def _collect_actions(
        self,
        eligible: List,
        result: Dict,
        ctx: CapabilityContext,
    ) -> CapabilityResult:
        """逐能力 parse → side_effect → 按 Action 类型汇总为 CapabilityResult。"""
        drafts: List[GoalCreate] = []
        intents: List[DeleteIntentOut] = []
        reviews: List[DailyReviewOut] = []
        progress_suggestions: List[ProgressSuggestionOut] = []
        weekly_reports: List[WeeklyReportOut] = []
        for cap in eligible:
            args = cap.parse(result)
            if args is None:
                continue
            try:
                actions = cap.side_effect(args, ctx)
            except ValidationError as exc:
                # 单条能力 side_effect 因（容错修复后的）参数结构异常而校验失败：
                # 记 warning 并跳过该能力，避免整条路由 500，其余能力不受影响。
                logger.warning(
                    "能力 %s 的 side_effect 校验失败，跳过：%s", cap.name, exc
                )
                continue
            except Exception:  # 其它未预期异常：保留堆栈，仍只跳过该能力
                logger.exception("能力 %s 的 side_effect 执行失败，跳过", cap.name)
                continue
            for action in actions:
                if isinstance(action, GoalDraftAction):
                    drafts.append(action.goal)
                elif isinstance(action, DeleteIntentAction):
                    intents.append(DeleteIntentOut(goal_title=action.goal_title))
                elif isinstance(action, DailyReviewAction):
                    reviews.append(DailyReviewOut(
                        progress_text=action.progress_text,
                        mood=action.mood,
                        blockers=action.blockers,
                    ))
                elif isinstance(action, ProgressSuggestionAction):
                    progress_suggestions.append(ProgressSuggestionOut(
                        goal_title=action.goal_title,
                        progress=action.progress,
                        reason=action.reason,
                    ))
                elif isinstance(action, WeeklyReportAction):
                    weekly_reports.append(WeeklyReportOut(
                        completion_rate=action.completion_rate,
                        summary=action.summary,
                        gaps=action.gaps,
                        next_week_plan=action.next_week_plan,
                    ))
        return CapabilityResult(
            drafts=drafts,
            intents=intents,
            reviews=reviews,
            progress_suggestions=progress_suggestions,
            weekly_reports=weekly_reports,
        )

    async def run_compute(self, trigger: str, ctx: CapabilityContext) -> List[StructuredAction]:
        """只跑 compute 型能力（规则引擎，不调 LLM），返回 StructuredAction[]。

        供 SCHEDULED/数据驱动能力（如 deviation_detect）使用；与 run() 的 LLM
        合并路径互不干扰，现有 STREAM_END 能力零影响。
        """
        actions: List[StructuredAction] = []
        for cap in CAPABILITIES.values():
            if cap.trigger != trigger or not cap.compute:
                continue
            if not cap.precondition(ctx):
                continue
            result = cap.compute(ctx)
            if asyncio.iscoroutine(result):
                result = await result
            actions.extend(result or [])
        return actions
