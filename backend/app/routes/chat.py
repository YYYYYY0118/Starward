"""对话路由（P2/P2.2/P2.3/P2.4）：接 LLMProvider，提供非流式 ``/api/chat`` 与流式 ``/api/chat/stream``（SSE）。

前端 ChatPage 发送用户消息，后端用 ``get_provider()`` 推理，返回 AI 文本回复。
P2.1 增强：多轮上下文（history）+ 人设注入（persona → system prompt）。
P2.2 流式：VolcengineProvider.stream_chat() → SSE chunks，前端自写 SSE 解析器逐字渲染。
P2.4 能力聚合（A0）：对话流结束后调用 ``/api/chat/capabilities``，由 ``CapabilityOrchestrator``
统一筛 trigger 匹配 + precondition 通过的能力，合并 tool_schema 成一次 Function Calling，
路由 parse → side_effect → StructuredAction[]，返回 drafts（目标草稿）/ intents（删除意图）。
"""
import json
import logging
import contextlib
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from app.api.deps import get_current_user
from app.models import User
from app.services.llm import get_provider
from app.capabilities import CapabilityOrchestrator, CapabilityContext, CapabilityResult, DeviationOut

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/chat", tags=["chat"])

# 人设 → system prompt 映射（gentle 温和陪伴 / strict 严格教练）
_PERSONA_PROMPTS: Dict[str, str] = {
    "gentle": (
        "你是 GoalKeeper（目标守护）App 的 AI 伙伴，风格温和陪伴。"
        "你的职责是帮助用户管理北极星目标、拆解里程碑、检视进度。"
        "用温暖鼓励的语气与用户对话，回复简洁有温度。"
    ),
    "strict": (
        "你是 GoalKeeper（目标守护）App 的 AI 教练，风格严格务实。"
        "你的职责是帮助用户管理北极星目标、拆解里程碑、检视进度。"
        "直接指出问题，督促用户行动，不兜圈子。"
    ),
}


def _build_messages(body: "ChatRequest", system_prompt: str) -> List[Dict[str, str]]:
    """组装 OpenAI 兼容消息：system → 历史(ai 映射为 assistant) → 当前用户消息。

    chat / chat_stream / capabilities 共用，避免多处重复组装逻辑。
    """
    messages: List[Dict[str, str]] = [{"role": "system", "content": system_prompt}]
    if body.history:
        for item in body.history:
            role = "assistant" if item.role == "ai" else item.role
            messages.append({"role": role, "content": item.content})
    messages.append({"role": "user", "content": body.content})
    return messages


class ChatHistoryItem(BaseModel):
    role: str  # 'user' | 'ai'
    content: str


class ChatRequest(BaseModel):
    content: str
    history: Optional[List[ChatHistoryItem]] = None
    persona: Optional[str] = None  # 'gentle' | 'strict'


class ChatResponse(BaseModel):
    role: str = "ai"
    content: str


@router.post("", response_model=ChatResponse)
async def chat(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
) -> ChatResponse:
    persona_key = body.persona or "gentle"
    system_prompt = _PERSONA_PROMPTS.get(persona_key, _PERSONA_PROMPTS["gentle"])
    messages = _build_messages(body, system_prompt)

    provider = get_provider()
    try:
        reply = await provider.chat(messages)
    except Exception as exc:  # 兜底：provider 不可用或调用异常，不抛 500 打断前端
        logger.exception("LLM chat failed")
        reply = "[AI 暂时无法回复] " + str(exc)
    return ChatResponse(content=reply)


@router.post("/stream")
async def chat_stream(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
):
    """流式对话端点（SSE）。

    调用 ``VolcengineProvider.stream_chat()`` 获取逐 token 增量，
    包装为 OpenAI 兼容的 SSE 格式：``data: {"choices":[{"delta":{"content":"..."}}]}``。

    前端在 ``onmessage`` 中逐字追加到 UI，首字感知延迟远低于非流式（无需等待完整回复）。
    """
    persona_key = body.persona or "gentle"
    system_prompt = _PERSONA_PROMPTS.get(persona_key, _PERSONA_PROMPTS["gentle"])
    messages = _build_messages(body, system_prompt)

    provider = get_provider()

    async def generate():
        try:
            async for delta in provider.stream_chat(messages):
                chunk = json.dumps(
                    {"choices": [{"delta": {"content": delta}}]},
                    ensure_ascii=False,
                )
                yield f"data: {chunk}\n\n"
            yield "data: [DONE]\n\n"
        except Exception as exc:
            logger.exception("LLM stream chat failed")
            err_chunk = json.dumps(
                {"error": str(exc)}, ensure_ascii=False
            )
            yield f"data: {err_chunk}\n\n"

    return StreamingResponse(
        generate(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "X-Accel-Buffering": "no",
        },
    )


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
        )
        for a in actions
    ]
