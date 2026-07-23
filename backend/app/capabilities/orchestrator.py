"""能力编排器（A0 核心，拆包自原 capabilities.py）。

run() 逻辑逐行等价，仅按拆包方案把原单函数拆成三段私有方法
（_build_messages / _invoke_llm / _collect_actions），降低圈复杂度、便于单测，
prompt / 异常分支 / 分发规则一律保持原状。
"""
import asyncio
import logging
from typing import Dict, List, Optional

import httpx
from pydantic import ValidationError

from app.schemas.goal import GoalCreate
from app.services.llm.tracing import span

from .base import (
    CAPABILITIES,
    Clarification,
    CapabilityContext,
    DailyReviewAction,
    DeleteIntentAction,
    GoalDraftAction,
    ProgressSuggestionAction,
    StructuredAction,
    WeeklyReportAction,
    _STYLE_RULES,
)
from .outputs import (
    CapabilityResult,
    DailyReviewOut,
    DeleteIntentOut,
    ProgressSuggestionOut,
    WeeklyReportOut,
)

logger = logging.getLogger(__name__)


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
    ) -> CapabilityResult:
        eligible = [c for c in CAPABILITIES.values() if c.trigger == trigger]
        eligible = [c for c in eligible if c.precondition(ctx)]
        if not eligible:
            return CapabilityResult()

        messages = self._build_messages(eligible, content, history, ctx)
        result = await self._invoke_llm(eligible, messages, ctx)
        if result is None:
            return CapabilityResult()
        return self._collect_actions(eligible, result, ctx)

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
                result = await provider.function_call(messages, tools)
                s.set_output(raw=result)
                s.set_metrics(usage=result.get("usage"))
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
        clarifications: List[Clarification] = []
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
                    clarifications.extend(action.clarifications)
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
            clarifications=clarifications,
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
