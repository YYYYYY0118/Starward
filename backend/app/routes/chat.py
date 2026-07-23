"""对话路由（P2/P2.2/P2.3/P2.4）：接 LLMProvider，提供非流式 ``/api/chat`` 与流式 ``/api/chat/stream``（SSE）。

前端 ChatPage 发送用户消息，后端用 ``get_provider()`` 推理，返回 AI 文本回复。
P2.1 增强：多轮上下文（history）+ 人设注入（persona → system prompt）。
P2.2 流式：VolcengineProvider.stream_chat() → SSE chunks，前端自写 SSE 解析器逐字渲染。
P2.4 能力聚合（A0）：对话流结束后调用 ``/api/chat/capabilities``，由 ``CapabilityOrchestrator``
统一筛 trigger 匹配 + precondition 通过的能力，合并 tool_schema 成一次 Function Calling，
路由 parse → side_effect → StructuredAction[]，返回 drafts（目标草稿）/ intents（删除意图）。
"""
import asyncio
import json
import logging
import contextlib
from datetime import date, datetime, timedelta, timezone
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends, Query
from fastapi.responses import StreamingResponse
from pydantic import BaseModel
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.api.deps import get_current_user
from app.core.config import settings
from app.core.db import get_db
from app.models import Alert, Conversation, Goal, Memory, Message, User, WeeklyReport
from app.services.llm import (
    get_provider,
    get_lightweight_provider,
    ProviderUnavailableError,
)
from app.services.llm.tracing import span
from app.agents.memory_agent import enqueue_memory
from app.capabilities import (
    CapabilityOrchestrator,
    CapabilityContext,
    CapabilityResult,
    DeviationOut,
    WeeklyReportResponse,
)

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/chat", tags=["chat"])

# 人设 → system prompt 映射（gentle 温和陪伴 / strict 严格教练）
_PERSONA_PROMPTS: Dict[str, str] = {
    "gentle": (
        "你是 Starward（目标守护）App 的 AI 伙伴，风格温和陪伴。"
        "你的职责是帮助用户管理北极星目标、拆解里程碑、检视进度。"
        "用温暖鼓励的语气与用户对话，回复简洁有温度。"
    ),
    "strict": (
        "你是 Starward（目标守护）App 的 AI 教练，风格严格务实。"
        "你的职责是帮助用户管理北极星目标、拆解里程碑、检视进度。"
        "直接指出问题，督促用户行动，不兜圈子。"
    ),
}


def _estimate_tokens(messages: List[Dict[str, str]]) -> int:
    """粗略 token 估算（无需 tiktoken 依赖）。

    中英文混合保守估计：每 3 字符约 1 token + 每条 4 token 结构开销。
    足够用于「是否超预算」的阈值判断，不必精确计数。
    """
    total = 0
    for m in messages:
        total += len(m.get("content", "")) // 3 + 4
    return total


# L3 语义记忆召回（Q37/Q38 前置）：从结构化表拼出用户目标上下文，注入 system prompt，
# 让 LLM 每次对话自带真实事实骨架，无需用户反复陈述、不依赖聊天记录摘要。
MEMORY_MAX_TOKENS = 500  # 约占 1500 字符；限量避免挤占 history 空间（见 _compress_messages 作用域）。
_MEMORY_HEADER = "\n\n[用户目标上下文]\n"


async def _latest_weekly_report(db: AsyncSession, user_id: int):
    """查最新一份周报；超 2 周视为陈旧不注入。异常降级为 None。"""
    try:
        rep_row = (
            await db.execute(
                select(WeeklyReport)
                .where(WeeklyReport.user_id == user_id)
                .order_by(WeeklyReport.week_start.desc())
            )
        ).scalars().first()
        if rep_row is not None and (date.today() - rep_row.week_start).days <= 14:
            return rep_row
    except Exception:
        return None
    return None


async def _query_memory_data(db: AsyncSession, user_id: int):
    """L3 召回：查目标/告警/近期周报/用户长期记忆四表，返回 ``(goals, alerts, rep, mems)``。

    仅做查询与筛选（limit/排序/陈旧过滤），不含格式化；
    与拼装逻辑分离，便于单测与后续扩展（如加索引、换召回策略）。
    """
    # 1) Goal：活跃未归档，long 优先、health 红→黄→绿，≤5 条；一并加载里程碑。
    goal_rows = (
        await db.execute(
            select(Goal)
            .options(selectinload(Goal.milestones))
            .where(Goal.user_id == user_id, Goal.archived.is_(False))
        )
    ).scalars().all()
    health_rank = {"red": 0, "yellow": 1, "green": 2}
    goals = sorted(
        goal_rows,
        key=lambda g: (0 if g.type == "long" else 1, health_rank.get(g.health, 3)),
    )[:5]

    # 2) Alert：当前活跃告警，红→黄→绿，≤3 条。
    alert_rows = (await db.execute(select(Alert).where(Alert.user_id == user_id))).scalars().all()
    alerts = sorted(alert_rows, key=lambda a: health_rank.get(a.level, 3))[:3]

    # 3) WeeklyReport：最新一份且距今 ≤2 周。
    rep = await _latest_weekly_report(db, user_id)

    # 4) Memory：用户长期记忆（软事实），最重要+最近 ≤3 条。
    mems = (
        await db.execute(
            select(Memory)
            .where(Memory.user_id == user_id)
            .order_by(Memory.importance.desc(), Memory.last_reinforced_at.desc())
            .limit(3)
        )
    ).scalars().all()

    return goals, alerts, rep, mems


async def _build_user_memory_block(db: AsyncSession, user_id: int) -> str:
    """L3 语义记忆召回：拼出用户真实目标/偏离/周报/长期记忆，作为 system prompt 的事实骨架。

    - 零额外 LLM 成本（纯查库，user_id 已建 index）。
    - 按优先级截断至 ``MEMORY_MAX_TOKENS``：goals/alerts 硬事实最高，memory 软事实次之，
      周报摘要再次之，周报细节最低。
    - 无数据返回空串，调用方据此决定是否拼 header。
    """
    goals, alerts, rep, mems = await _query_memory_data(db, user_id)

    # 组装带优先级的块（index 用于同优先级保序：goals→alerts→memory→weekly）。
    blocks: List[tuple] = []
    if goals:
        blocks.append((1, 0, _fmt_goals(goals)))
    if alerts:
        blocks.append((1, 1, _fmt_alerts(alerts)))
    if mems:
        blocks.append((2, 0, _fmt_memories(mems)))
    if rep is not None:
        blocks.append((2, 1, _fmt_weekly_summary(rep)))
        blocks.append((3, 1, _fmt_weekly_detail(rep)))

    if not blocks:
        return ""

    blocks.sort(key=lambda b: (b[0], b[1]))
    kept: List[str] = []
    used = 0
    for _prio, _idx, text in blocks:
        t = _estimate_tokens([{"content": text}])
        if used + t <= MEMORY_MAX_TOKENS:
            kept.append(text)
            used += t
        else:
            cut = _truncate_text(text, MEMORY_MAX_TOKENS - used)
            if cut.strip():
                kept.append(cut)
            break
    return "\n".join(kept)


def _fmt_goals(goals: List[Goal]) -> str:
    health_cn = {"red": "红", "yellow": "黄", "green": "绿"}
    type_cn = {"long": "长期", "short": "短期"}
    lines = []
    for g in goals:
        type_s = type_cn.get(g.type, g.type)
        health_s = health_cn.get(g.health, g.health)
        head = f"·【{type_s}】{g.title} — 进度{g.progress}% 健康度({health_s})"
        if g.next_action:
            head += f"；下一步：{g.next_action}"
        if g.due_days is not None:
            head += f"；还剩{g.due_days}天"
        lines.append(head)
        if g.milestones:
            ms = " / ".join(
                f"{m.title}({'✓' if m.status == 'done' else '✗'})"
                for m in sorted(g.milestones, key=lambda x: x.order_index)
            )
            lines.append(f"   里程碑：{ms}")
    return "\n".join(lines)


def _fmt_alerts(alerts: List[Alert]) -> str:
    lines = ["近期偏离/提醒："]
    for a in alerts:
        mark = {"red": "!", "yellow": "⚠", "green": "·"}.get(a.level, "·")
        line = f"{mark} ({a.level}) {a.title}"
        if a.detail:
            line += f" — {a.detail}"
        lines.append(line)
    return "\n".join(lines)


def _fmt_memories(mems: List[Memory]) -> str:
    cat_cn = {"preference": "偏好", "habit": "习惯", "context": "情境", "constraint": "约束"}
    lines = ["用户提及的偏好/习惯（长期有效）："]
    for m in mems:
        cat = cat_cn.get(m.category, m.category)
        lines.append(f"· [{cat}] {m.content}")
    return "\n".join(lines)


def _fmt_weekly_summary(rep: WeeklyReport) -> str:
    ws = rep.week_start.isoformat() if rep.week_start else ""
    rate = int(round(rep.completion_rate))
    return f"上周周报({ws}起)：完成率{rate}%；{rep.summary}".rstrip()


def _fmt_weekly_detail(rep: WeeklyReport) -> str:
    parts = []
    if rep.gaps:
        parts.append(f"差距：{rep.gaps}")
    if rep.next_week_plan:
        parts.append(f"下周：{rep.next_week_plan}")
    return "\n".join(parts)


def _truncate_text(text: str, max_tokens: int) -> str:
    """按 token 预算（≈字符/3）截断文本，末尾补省略号。"""
    max_chars = max(max_tokens, 0) * 3
    if len(text) <= max_chars:
        return text
    return text[:max_chars].rstrip() + "…"


# ——— L2 情景摘要（Q39 压缩的语义补丁）———
# 当一次对话的 history 超预算、较早轮次被 _compress_messages 砍掉时，不再用空泛的
# 「已省略」占位，而是由 LLM 把这些较早轮次浓缩进 Conversation.summary，
# 后续对话以 [早期对话摘要] 注入 system，保留「这次聊了什么」的前情。
# 与 L3（Memory 表，跨会话长期软事实）互补：L2 是会话内情景回填（按会话隔离）。
SUMMARY_MAX_TOKENS = 400  # 摘要预算（≈1200 字符）；与 MEMORY_MAX_TOKENS 同级但用途不同
_SUMMARY_HEADER = "\n\n[早期对话摘要]\n"
_SUMMARY_PROMPT = """你是会话摘要器。请把用户的早期对话轮次压缩为简短的情景摘要，保留对后续对话有用的关键信息（目标、决定、偏好、未决问题），丢弃闲聊与冗余。

【已有摘要】（若存在，请在其基础上整合新内容，不要简单拼接重复）
{existing}

【本次需整合的新轮次】
{new_turns}

输出：一段中文摘要，限制在 {budget} 字以内，简洁连贯。只输出摘要本身，不要任何解释。"""


async def _summarize_dropped_turns(
    provider, dropped_text: str, existing_summary: str
) -> Optional[str]:
    """调 LLM 把被砍的早期轮次整合进既有摘要。任何失败返回 None（降级为空摘要）。"""
    system = _SUMMARY_PROMPT.format(
        existing=existing_summary or "（无）",
        new_turns=dropped_text,
        budget=SUMMARY_MAX_TOKENS * 3,
    )
    messages = [
        {"role": "system", "content": system},
        {"role": "user", "content": "请根据以上指示生成整合后的早期对话摘要。"},
    ]
    try:
        raw = await provider.chat(messages)
    except Exception:
        logger.warning("L2 summary LLM call failed", exc_info=True)
        return None
    return raw.strip() if raw else None


def _build_dropped_text(history: list | None) -> Optional[str]:
    """取被滑动窗口砍掉的较早轮次（history[:-12]）拼成纯文本；无需摘要返回 None。"""
    if not history or len(history) <= 12:
        return None
    dropped = history[:-12]
    text = "\n".join(f"{h.role}: {h.content}" for h in dropped)
    return text if text.strip() else None


def _merge_short_summary(existing: Optional[str], dropped_text: str) -> str:
    """短路径：较早内容已在预算内，直接追加并截断，不调 LLM。"""
    base = (existing or "").strip()
    merged = (base + "\n" + dropped_text).strip() if base else dropped_text
    return _truncate_text(merged, SUMMARY_MAX_TOKENS)


async def _ensure_conversation_summary(
    db: AsyncSession,
    conv: Conversation,
    history: list | None,
    provider=None,
) -> Optional[str]:
    """L2 情景摘要核心：本次 history 超预算（较早轮次被砍）时，把较早轮次浓缩进 conv.summary。

    - 较早轮次很短（≤预算）：_merge_short_summary 直接截断，不调 LLM（省成本）。
    - 较早轮次超预算：_summarize_dropped_turns 在既有摘要上增量整合（用轻量模型降成本）。
    - await 模式（非 fire-and-forget）：保证本次/下次对话即可复用该摘要；
      用请求 db session 提交（与 L3 写入侧用独立 SessionLocal 不同，L2 需与消息同会话一致）。
    """
    dropped_text = _build_dropped_text(history)
    if dropped_text is None:
        return conv.summary
    if _estimate_tokens([{"content": dropped_text}]) <= SUMMARY_MAX_TOKENS:
        merged = _merge_short_summary(conv.summary, dropped_text)
    else:
        # L2 摘要用轻量模型（旁路任务降成本）；未配置则回退主模型。
        # provider 参数保留以便测试注入假 provider。
        if provider is None:
            provider = get_lightweight_provider()
        merged = await _summarize_dropped_turns(provider, dropped_text, conv.summary or "")
        if merged:
            merged = _truncate_text(merged, SUMMARY_MAX_TOKENS)
    if not merged:
        return conv.summary
    conv.summary = merged
    await db.commit()
    return conv.summary


# L3 语义记忆写入侧（抽取/落库/队列解耦）已迁出 → app/agents/memory_agent（见 MemoryAgent）。


def _compress_messages(
    messages: List[Dict[str, str]],
    max_tokens: int,
    keep_recent_turns: int = 6,
    history_summary: Optional[str] = None,
) -> List[Dict[str, str]]:
    """Q39 上下文压缩（P0，确定性滑动窗口，零额外 LLM 成本）+ L2 语义补丁。

    当估算 token 超 ``max_tokens``：保留 system + 一条「较早对话」摘要块
    + 最近 ``keep_recent_turns`` 轮（约 keep_recent_turns*2 条 user/assistant）+ 当前用户提问。
    始终保留 system 与最后一条（当前用户问题）。不修改原始存储的消息。

    L2：若 ``history_summary`` 非空（来自 Conversation.summary 的 LLM 浓缩），用真实摘要块
    替代空泛占位，把被砍掉的较早轮次的语义保留下来，而非彻底丢失前情。
    """
    if _estimate_tokens(messages) <= max_tokens or not messages:
        return messages
    has_system = messages[0].get("role") == "system"
    system = [messages[0]] if has_system else []
    rest = messages[1:] if has_system else messages
    if not rest:
        return system or messages
    keep = keep_recent_turns * 2
    if len(rest) <= keep + 1:
        # 已是最小保留集仍超预算：直接截断到最近 keep+1 条，不再叠加摘要
        return system + rest[-(keep + 1):]
    omitted = len(rest) - (keep + 1)
    kept = rest[-(keep + 1):]
    if history_summary and history_summary.strip():
        # L2：用真实摘要块替代空泛占位，保留被砍轮次的语义
        summary = {
            "role": "system",
            "content": (
                f"[较早的 {omitted} 条对话已省略。]{_SUMMARY_HEADER}{history_summary}"
            ),
        }
    else:
        summary = {
            "role": "system",
            "content": (
                f"[较早的 {omitted} 条对话已省略以控制上下文长度，"
                f"仅保留最近 {keep_recent_turns} 轮与当前问题]"
            ),
        }
    return system + [summary] + kept


def _build_messages(
    body: "ChatRequest",
    system_prompt: str,
    history_summary: Optional[str] = None,
) -> List[Dict[str, str]]:
    """组装 OpenAI 兼容消息：system → 历史(ai 映射为 assistant) → 当前用户消息。

    chat / chat_stream / capabilities 共用，避免多处重复组装逻辑。
    末尾按 ``CHAT_CONTEXT_MAX_TOKENS`` 做上下文压缩（Q39）+ L2 摘要注入，
    超阈值则滑动窗口截断，被砍的较早轮次若有 ``history_summary`` 则以真实摘要块替代占位，
    不影响持久化进 DB 的原始消息。
    """
    messages: List[Dict[str, str]] = [{"role": "system", "content": system_prompt}]
    if body.history:
        for item in body.history:
            role = "assistant" if item.role == "ai" else item.role
            messages.append({"role": role, "content": item.content})
    messages.append({"role": "user", "content": body.content})
    return _compress_messages(
        messages,
        settings.CHAT_CONTEXT_MAX_TOKENS,
        history_summary=history_summary,
    )


async def _get_or_create_conversation(
    db: AsyncSession, user_id: int, conversation_id: Optional[int]
) -> Conversation:
    """F12 会话持久化：定位/创建本次对话所属会话。

    - 显式传 conversation_id 且归属当前用户 → 复用该会话（多会话 Q44 后续启用）。
    - 否则取该用户最近更新的会话；没有则新建（默认单条会话）。
    不在此处 commit：调用方在写入消息后统一提交，保证事务一致。
    """
    if conversation_id is not None:
        conv = await db.get(Conversation, conversation_id)
        if conv is not None and conv.user_id == user_id:
            return conv
    result = await db.execute(
        select(Conversation)
        .where(Conversation.user_id == user_id)
        .order_by(Conversation.updated_at.desc())
    )
    conv = result.scalars().first()
    if conv is None:
        conv = Conversation(user_id=user_id)
        db.add(conv)
        await db.flush()
    return conv


async def _find_conversation(
    db: AsyncSession, user_id: int, conversation_id: Optional[int]
) -> Optional[Conversation]:
    """只读定位会话（供读接口使用）：找不到返回 None，绝不新建。

    与 ``_get_or_create_conversation`` 的区别在于无写副作用——
    读历史/召回等纯查场景不应因查询而落库空会话。
    """
    if conversation_id is not None:
        conv = await db.get(Conversation, conversation_id)
        if conv is not None and conv.user_id == user_id:
            return conv
        return None
    result = await db.execute(
        select(Conversation)
        .where(Conversation.user_id == user_id)
        .order_by(Conversation.updated_at.desc())
    )
    return result.scalars().first()


def _touch_activity(
    db: AsyncSession, user: User, conv: Conversation
) -> None:
    """F12/F4：每次对话刷新用户活跃时间与会话更新时间。

    - user.last_active 给 F4「失联(silent)」规则提供缺失的数据源。
    - conv.updated_at 让默认会话定位始终取到最近会话。
    仅更新内存对象，提交由调用方统一执行。
    """
    now = datetime.now(timezone.utc)
    user.last_active = now
    conv.updated_at = now


async def _persist_assistant_message(
    db: AsyncSession, conv: Conversation, user: User, text: str
) -> None:
    """F12 流结束后持久化 assistant 消息并刷新活跃时间。

    仅在 text 非空时写入；提交异常吞并（流已结束，丢一条 AI 记录不应打断请求）。
    """
    if not text:
        return
    db.add(
        Message(conversation_id=conv.id, user_id=user.id, role="assistant", content=text)
    )
    _touch_activity(db, user, conv)
    try:
        await db.commit()
    except Exception:
        # 流已结束，丢一条 AI 记录不应打断请求；但须告警便于排查
        logger.warning("persist assistant message failed", exc_info=True)


class ChatHistoryItem(BaseModel):
    role: str  # 'user' | 'ai'
    content: str


class ChatRequest(BaseModel):
    content: str
    history: Optional[List[ChatHistoryItem]] = None
    persona: Optional[str] = None  # 'gentle' | 'strict'
    # F12 会话持久化：指定会话（多会话 Q44 后续）；不传则使用默认会话。前端暂可不传。
    conversation_id: Optional[int] = None


class ChatResponse(BaseModel):
    role: str = "ai"
    content: str
    # F12：本次对话归属的会话 id（前端可记录以支持后续多会话/从 DB 续接历史）
    conversation_id: Optional[int] = None


def _extract_error_code(exc: Exception) -> Optional[int]:
    """从 LLM 异常中提取上游 HTTP 状态码（如有）。

    覆盖两类：
    - ``ProviderUnavailableError``：构造时显式传入的 ``status_code``（如 401/403）。
    - ``httpx.HTTPStatusError``：``exc.response.status_code``（如 429 限流 / 500 服务端）。
    其它异常（网络超时等）无状态码，返回 ``None``。
    """
    code = getattr(exc, "status_code", None)
    if code is not None:
        return code
    resp = getattr(exc, "response", None)
    if resp is not None:
        return getattr(resp, "status_code", None)
    return None


def _friendly_fallback(exc: Exception) -> str:
    """构造带错误信息的友好兜底文案，供前端气泡直接展示。

    优先级：
    1. 异常携带 HTTP 状态码（ProviderUnavailableError.status_code / httpx.HTTPStatusError.response.status_code）
       → 展示 ``(错误码：{code})``。
    2. 否则若为 ProviderUnavailableError（其 message 是设计好的安全文案，如「VOLCENGINE_API_KEY 未配置」）
       → 直接透出 message，让用户看到具体原因。
    3. 其它未知异常 → 笼统文案，避免泄露内部细节（异常字符串可能含 url / host）。
    """
    code = _extract_error_code(exc)
    if code is not None:
        return f"[AI 暂时无法回复] 服务暂时不可用（错误码：{code}）"
    if isinstance(exc, ProviderUnavailableError):
        # ProviderUnavailableError 的消息是设计好的友好文案（如「VOLCENGINE_API_KEY 未配置」），可安全透出
        msg = str(exc).strip()
        if msg:
            return f"[AI 暂时无法回复] {msg}"
    return "[AI 暂时无法回复] 服务暂时不可用，请稍后再试"


@router.post("", response_model=ChatResponse)
async def chat(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ChatResponse:
    persona_key = body.persona or "gentle"
    base_prompt = _PERSONA_PROMPTS.get(persona_key, _PERSONA_PROMPTS["gentle"])
    try:
        memory_block = await _build_user_memory_block(db, current_user.id)
    except Exception:
        # 记忆召回失败不应阻断主对话流，降级为空（用户无目标上下文仍可对话）
        logger.warning("memory recall failed, fall back to empty", exc_info=True)
        memory_block = ""
    system_prompt = base_prompt + _MEMORY_HEADER + memory_block if memory_block else base_prompt

    conv = await _get_or_create_conversation(db, current_user.id, body.conversation_id)
    db.add(
        Message(
            conversation_id=conv.id,
            user_id=current_user.id,
            role="user",
            content=body.content,
        )
    )

    provider = get_provider()
    # L2 情景摘要（await）：本次 history 超预算则 LLM 浓缩较早轮次进 conv.summary，
    # 本次对话即可作为 [早期对话摘要] 注入，后续对话复用。
    history_summary = await _ensure_conversation_summary(
        db, conv, body.history or []
    )
    messages = _build_messages(body, system_prompt, history_summary=history_summary)
    try:
        async with span(name="chat", kind="chat", user_id=current_user.id, model=provider.model) as s:
            s.set_input(messages=messages)
            reply = await provider.chat(messages)
            s.set_output(content=reply[:500] if reply else "")
    except ProviderUnavailableError as exc:  # 友好兜底：key 失效/未配置，不抛 500 不打断前端
        logger.warning("LLM 不可用，走友好兜底：%s", exc)
        reply = _friendly_fallback(exc)
    except Exception as exc:  # 兜底：其它调用异常，不抛 500 打断前端
        logger.exception("LLM chat failed")
        reply = _friendly_fallback(exc)

    db.add(
        Message(
            conversation_id=conv.id,
            user_id=current_user.id,
            role="assistant",
            content=reply,
        )
    )
    _touch_activity(db, current_user, conv)
    await db.commit()
    enqueue_memory(current_user.id, conv.id, body.content, reply)
    return ChatResponse(content=reply, conversation_id=conv.id)


@router.post("/stream")
async def chat_stream(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """流式对话端点（SSE）。

    调用 ``VolcengineProvider.stream_chat()`` 获取逐 token 增量，
    包装为 OpenAI 兼容的 SSE 格式：``data: {"choices":[{"delta":{"content":"..."}}]}``。

    前端在 ``onmessage`` 中逐字追加到 UI，首字感知延迟远低于非流式（无需等待完整回复）。

    F12 会话持久化：进入即存 user 消息（先 commit，保证即使流失败也不丢用户发言），
    流结束后再存 assistant 消息并刷新活跃时间。
    """
    persona_key = body.persona or "gentle"
    base_prompt = _PERSONA_PROMPTS.get(persona_key, _PERSONA_PROMPTS["gentle"])
    try:
        memory_block = await _build_user_memory_block(db, current_user.id)
    except Exception:
        # 记忆召回失败不应阻断主对话流，降级为空（用户无目标上下文仍可对话）
        logger.warning("memory recall failed, fall back to empty", exc_info=True)
        memory_block = ""
    system_prompt = base_prompt + _MEMORY_HEADER + memory_block if memory_block else base_prompt

    conv = await _get_or_create_conversation(db, current_user.id, body.conversation_id)
    db.add(
        Message(
            conversation_id=conv.id,
            user_id=current_user.id,
            role="user",
            content=body.content,
        )
    )
    _touch_activity(db, current_user, conv)
    await db.commit()  # 先落用户发言，流失败也不丢

    provider = get_provider()
    # L2 情景摘要（await，在流式响应返回前算好，本次对话即注入）
    history_summary = await _ensure_conversation_summary(
        db, conv, body.history or []
    )
    messages = _build_messages(body, system_prompt, history_summary=history_summary)
    accumulated: List[str] = []

    async def generate():
        try:
            async with span(name="chat_stream", kind="chat", user_id=current_user.id, model=provider.model) as s:
                s.set_input(messages=messages)
                async for delta in provider.stream_chat(messages):
                    accumulated.append(delta)
                    chunk = json.dumps(
                        {"choices": [{"delta": {"content": delta}}]},
                        ensure_ascii=False,
                    )
                    yield f"data: {chunk}\n\n"
                s.set_output(content="".join(accumulated)[:500])
        except ProviderUnavailableError as exc:
            # 友好兜底：key 失效/未配置，推正常 delta 文案（前端按普通回复追加），而非 error chunk
            logger.warning("LLM 不可用，走友好兜底：%s", exc)
            friendly = _friendly_fallback(exc)
            chunk = json.dumps(
                {"choices": [{"delta": {"content": friendly}}]},
                ensure_ascii=False,
            )
            yield f"data: {chunk}\n\n"
        except Exception as exc:
            logger.exception("LLM stream chat failed")
            # 透传上游错误码（若异常携带 HTTP 状态码），避免裸 (无内容)
            friendly = _friendly_fallback(exc)
            chunk = json.dumps(
                {"choices": [{"delta": {"content": friendly}}]},
                ensure_ascii=False,
            )
            yield f"data: {chunk}\n\n"
        finally:
            # 始终补 [DONE]，保证前端 SSE 读取正常结束（无论正常/异常分支）
            yield "data: [DONE]\n\n"
            # 流结束后持久化 assistant 消息（仅有内容时）
            await _persist_assistant_message(
                db, conv, current_user, "".join(accumulated)
            )
            # L3 写入侧：STREAM_END 后投递 Memory Agent 异步沉淀（enqueue 快返回，不阻塞流式响应）
            enqueue_memory(
                current_user.id, conv.id, body.content, "".join(accumulated)
            )

    return StreamingResponse(
        generate(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
        },
    )


class ChatMessageOut(BaseModel):
    """F12 会话历史单条读出（供前端从 DB 续接历史 / 测试验证）。"""

    role: str
    content: str
    created_at: str


@router.get("/history", response_model=List[ChatMessageOut])
async def get_history(
    conversation_id: Optional[int] = Query(default=None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """F12 读回会话消息（默认取该用户最近会话；可指定 conversation_id）。

    纯读：会话不存在时返回空列表，绝不新建（避免读接口写副作用）。
    当前前端仍由本地 history 驱动，此端点暂用于验证持久化与后续从 DB 续接/压缩。
    """
    conv = await _find_conversation(db, current_user.id, conversation_id)
    if conv is None:
        return []
    rows = (
        await db.execute(
            select(Message)
            .where(Message.conversation_id == conv.id)
            .order_by(Message.id.asc())
        )
    ).scalars().all()
    return [
        ChatMessageOut(
            role=m.role,
            content=m.content,
            created_at=m.created_at.isoformat() if m.created_at else "",
        )
        for m in rows
    ]


class RunCapabilitiesRequest(BaseModel):
    """能力聚合请求：流结束后由前端发送 'STREAM_END' 触发。"""

    content: str
    history: Optional[List[ChatHistoryItem]] = None
    persona: Optional[str] = None  # 预留：后续 USER_INITIATED 能力可用
    trigger: str = "STREAM_END"


@router.post("/capabilities", response_model=CapabilityResult)
async def run_capabilities(
    body: RunCapabilitiesRequest,
    current_user: User = Depends(get_current_user),
) -> CapabilityResult:
    """能力聚合端点（A0）：流结束后单次往返触发所有 STREAM_END 能力。

    由 ``CapabilityOrchestrator`` 统一筛选 trigger 匹配 + precondition 通过的能力，
    合并 tool_schema 成一次 Function Calling，路由 parse → side_effect →
    StructuredAction[]，最终返回 drafts（目标草稿）/ intents（删除意图）。
    前端只发这一个事件，后续加能力零改动。
    """
    # 惰性拉取当前用户目标标题（供删除能力 precondition / system prompt 使用）。
    # 惰性导入 db / 模型并手动管理 session 生命周期，避免模块级循环依赖。
    goal_titles: List[str] = []
    try:
        from app.core.db import get_db
        from app.models import Goal as GoalModel
        from sqlalchemy import select
        db_gen = get_db()
        db = await db_gen.__anext__()
        try:
            rows = (
                await db.execute(
                    select(GoalModel.title).where(
                        GoalModel.user_id == current_user.id,
                        GoalModel.archived.is_(False),
                    )
                )
            ).scalars().all()
            goal_titles = list(rows)
        finally:
            with contextlib.suppress(Exception):
                await db_gen.aclose()
    except Exception:  # 拉取标题失败不影响聚合，仅失去删除 hint
        goal_titles = []

    ctx = CapabilityContext(user_id=current_user.id, goal_titles=goal_titles)
    history = [{"role": h.role, "content": h.content} for h in (body.history or [])]
    # LLM 不可用时（key 未配置 / 鉴权失败）直接返回空结果，
    # 省去必败的 function_call 请求；动态 revoke 由 orchestrator.run 内部兜底
    provider = get_provider()
    if not provider.available:
        logger.warning("LLM 不可用，能力聚合走空结果兜底")
        return CapabilityResult()
    orchestrator = CapabilityOrchestrator()
    return await orchestrator.run(
        trigger=body.trigger,
        content=body.content,
        history=history,
        ctx=ctx,
    )


@router.get("/deviations", response_model=List[DeviationOut])
async def get_deviations(current_user: User = Depends(get_current_user)):
    """B 防偏离：触发 deviation_detect 规则扫描，落 Alert（去重）并返回当前偏离。

    规则引擎（非 LLM）基于目标数据检测滞后/停滞/饥饿；扫描时先清该用户旧的
    偏离类 Alert 再插当前检测到的，使 Alert 表反映实时状态（偏离解除即消失）。
    """
    ctx = CapabilityContext(user_id=current_user.id, goal_titles=[])
    orch = CapabilityOrchestrator()
    actions = await orch.run_compute("SCHEDULED", ctx)

    # 落 Alert（先清旧的偏离类 Alert，再插当前检测到的，反映实时状态）
    try:
        from app.core.db import get_db
        from app.models import Goal as GoalModel, Alert
        from sqlalchemy import select

        level_map = {"high": "red", "mid": "yellow", "low": "green"}
        db_gen = get_db()
        db = await db_gen.__anext__()
        try:
            old = (
                await db.execute(
                    select(Alert).where(
                        Alert.user_id == current_user.id,
                        Alert.title.like("%｜%"),
                    )
                )
            ).scalars().all()
            for a in old:
                await db.delete(a)
            for act in actions:
                goal = (
                    await db.execute(
                        select(GoalModel).where(GoalModel.id == act.goal_id)
                    )
                ).scalars().first()
                title = goal.title if goal else str(act.goal_id)
                db.add(Alert(
                    user_id=current_user.id,
                    title=f"{title}｜{act.deviation_type}",
                    detail=act.message,
                    level=level_map.get(act.severity, "yellow"),
                ))
            await db.commit()
        finally:
            with contextlib.suppress(Exception):
                await db_gen.aclose()
    except Exception:
        logger.exception("deviation alert persist failed")

    return [
        DeviationOut(
            goal_id=a.goal_id,
            deviation_type=a.deviation_type,
            severity=a.severity,
            message=a.message,
            expected_progress=a.expected_progress,
            actual_progress=a.actual_progress,
        )
        for a in actions
    ]


@router.post("/weekly-review", response_model=WeeklyReportResponse)
async def generate_weekly_report(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """F2 每周深检视（#56 突破 A1）：触发 weekly_review 能力生成周报并落库 WeeklyReport。

    - 正常：weekly_review（LLM，USER_INITIATED）产出结构化周报，落库。
    - 降级：LLM 不可用/无产出时，基于目标进度均值 + 偏离数合成简化周报落库（不造数）。
    - 同一 week_start 重复触发则更新既有报告，避免每周堆积多份。
    - db 经 Depends(get_db) 注入，与 conftest override 一致，保证测试隔离。
    """
    from datetime import date, timedelta

    from sqlalchemy import select

    from app.models import Goal as GoalModel, WeeklyReport

    uid = current_user.id
    goals = (
        await db.execute(
            select(GoalModel).where(
                GoalModel.user_id == uid, GoalModel.archived.is_(False)
            )
        )
    ).scalars().all()
    goal_titles = [g.title for g in goals]
    ctx = CapabilityContext(user_id=uid, goal_titles=goal_titles)
    orch = CapabilityOrchestrator()
    result = await orch.run(trigger="USER_INITIATED", content="", history=[], ctx=ctx)

    if result.weekly_reports:
        wr = result.weekly_reports[0]
        completion_rate = wr.completion_rate
        summary = wr.summary
        gaps = wr.gaps
        plan = wr.next_week_plan
    else:
        # 降级：基于真实目标数据合成（不造数）。复用 deviation_detect 规则拿偏离数。
        avg = round(sum(g.progress for g in goals) / len(goals)) if goals else 0
        dev_n = 0
        try:
            dev_n = len(await orch.run_compute("SCHEDULED", ctx))
        except Exception:
            dev_n = 0
        completion_rate = float(avg)
        summary = (
            f"本周共 {len(goals)} 项目标，平均完成率约 {avg}%。"
            + ("整体在推进。" if dev_n == 0 else f"其中 {dev_n} 项出现偏离，需关注。")
        )
        gaps = f"本周检测到 {dev_n} 项偏离（滞后/停滞/饥饿）。" if dev_n else ""
        plan = (
            "回顾偏离目标并拆小步行动；无偏离则保持节奏继续推进。"
            if dev_n
            else "保持当前节奏，继续推进各目标。"
        )

    # 落库：同一 week_start 更新既有，避免堆积。
    today = date.today()
    week_start = today - timedelta(days=today.weekday())
    existing = (
        await db.execute(
            select(WeeklyReport).where(
                WeeklyReport.user_id == uid, WeeklyReport.week_start == week_start
            )
        )
    ).scalars().first()
    if existing:
        existing.completion_rate = completion_rate
        existing.summary = summary
        existing.gaps = gaps
        existing.next_week_plan = plan
        rep = existing
    else:
        rep = WeeklyReport(
            user_id=uid,
            week_start=week_start,
            completion_rate=completion_rate,
            summary=summary,
            gaps=gaps,
            next_week_plan=plan,
        )
        db.add(rep)
    await db.commit()
    await db.refresh(rep)

    return WeeklyReportResponse(
        id=rep.id,
        week_start=rep.week_start.isoformat(),
        completion_rate=rep.completion_rate,
        summary=rep.summary,
        gaps=rep.gaps,
        next_week_plan=rep.next_week_plan,
        created_at=rep.created_at.isoformat() if rep.created_at else "",
    )


@router.get("/weekly-report", response_model=WeeklyReportResponse | None)
async def get_weekly_report(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    """取最近一份周报（本周优先，否则最新一份）；无则返回 null。"""
    from datetime import date, timedelta

    from sqlalchemy import select

    from app.models import WeeklyReport

    uid = current_user.id
    try:
        today = date.today()
        week_start = today - timedelta(days=today.weekday())
        rep = (
            await db.execute(
                select(WeeklyReport).where(
                    WeeklyReport.user_id == uid, WeeklyReport.week_start == week_start
                )
            )
        ).scalars().first()
        if rep is None:
            rep = (
                await db.execute(
                    select(WeeklyReport)
                    .where(WeeklyReport.user_id == uid)
                    .order_by(WeeklyReport.week_start.desc())
                )
            ).scalars().first()
    except Exception:
        logger.exception("weekly report fetch failed")
        return None

    if rep is None:
        return None
    return WeeklyReportResponse(
        id=rep.id,
        week_start=rep.week_start.isoformat(),
        completion_rate=rep.completion_rate,
        summary=rep.summary,
        gaps=rep.gaps,
        next_week_plan=rep.next_week_plan,
        created_at=rep.created_at.isoformat() if rep.created_at else "",
    )
