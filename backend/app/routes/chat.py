"""对话路由（P2/P2.2/P2.4）：接 LLMProvider，提供非流式 ``/api/chat`` 与流式 ``/api/chat/stream``（SSE）。

前端 ChatPage 发送用户消息，后端用 ``get_provider()`` 推理，返回 AI 文本回复。
P2.1 增强：多轮上下文（history）+ 人设注入（persona → system prompt）。
P2.2 流式：VolcengineProvider.stream_chat() → SSE chunks，前端自写 SSE 解析器逐字渲染。
P2.4 目标抽取：对话流结束后调用 ``/api/chat/extract-goal``，由 Capability registry 提供抽取能力（prompt+tool+parser）。
"""
import json
import logging
import contextlib
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends
from fastapi.responses import StreamingResponse
from pydantic import BaseModel, ValidationError

from app.api.deps import get_current_user
from app.models import User
from app.schemas.goal import GoalCreate
from app.services.llm import get_provider
from app.services.llm.tracing import span
from app.capabilities import get_capability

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

    chat / chat_stream / extract-goal 共用，避免三处重复组装逻辑。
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


class ExtractGoalResponse(BaseModel):
    """抽取结果：goal 为 None 表示本轮对话未形成明确目标。"""

    goal: Optional[GoalCreate] = None


@router.post("/extract-goal", response_model=ExtractGoalResponse)
async def extract_goal(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
) -> ExtractGoalResponse:
    """目标抽取端点（Capability 型能力）。

    对话保持纯粹流式（/stream），本端点独立于对话，在流结束后由前端调用，
    从 Capability registry 取出 ``extract_goal`` 能力（prompt + tool + parser），
    用 Function Calling 结构化输出，返回 GoalCreate 草稿。
    无明确目标时返回 goal=None，前端不展示确认卡。
    """
    cap = get_capability("extract_goal")
    if cap is None:
        logger.error("extract_goal capability 未注册")
        return ExtractGoalResponse(goal=None)

    messages = _build_messages(body, cap.system_prompt)
    provider = get_provider()
    tool_name = (cap.tool_schema.get("function") or {}).get("name")
    async with span("extract_goal", kind="capability",
                   user_id=current_user.id, model=provider.model) as s:
        s.set_input(
            tools=[tool_name] if tool_name else [],
            tool_choice=cap.tool_choice,
            messages=messages,
        )
        try:
            result = await provider.function_call(
                messages,
                [cap.tool_schema],
                **({"tool_choice": cap.tool_choice} if cap.tool_choice else {}),
            )
        except Exception as exc:  # provider 不可用 / 调用异常：静默返回无目标，不打断前端
            logger.exception("goal extraction failed")
            s.status = "error"
            s.error = str(exc)
            return ExtractGoalResponse(goal=None)

        s.set_output(raw=result)
        if isinstance(result, dict) and result.get("usage"):
            s.set_metrics(usage=result["usage"])
        args = cap.parse(result)
        if args is None:
            s.status = "no_tool_call"
            return ExtractGoalResponse(goal=None)
        s.set_parsed(args)
        try:
            goal = GoalCreate(**args)
        except ValidationError as exc:
            s.status = "validation_error"
            logger.warning("goal extraction args invalid: %s", exc)
            return ExtractGoalResponse(goal=None)
        return ExtractGoalResponse(goal=goal)


class ExtractDeleteResponse(BaseModel):
    """删除意图抽取结果：goal_title 为 None 表示本轮对话无删除意图。"""

    goal_title: Optional[str] = None


@router.post("/extract-delete", response_model=ExtractDeleteResponse)
async def extract_delete(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
) -> ExtractDeleteResponse:
    """删除意图识别端点（Capability 型能力）。

    对话保持纯粹流式（/stream），本端点独立于对话，在流结束后由前端调用，
    从 Capability registry 取出 ``delete_goal`` 能力（prompt + tool + parser），
    用 Function Calling 结构化输出用户想删除的目标标题。
    无删除意图时返回 goal_title=None，前端不展示确认卡。
    """
    cap = get_capability("delete_goal")
    if cap is None:
        logger.error("delete_goal capability 未注册")
        return ExtractDeleteResponse(goal_title=None)

    # 把当前用户的目标标题作为 hint 注入 system prompt，提升 LLM 抽取精度的标题匹配。
    # 惰性导入 db / 模型并手动管理 session 生命周期，避免模块级循环依赖（get_db 处于导入回环中）。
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
    except Exception:  # 拉取标题失败不影响删除意图识别，仅失去 hint
        goal_titles = []

    system_prompt = cap.system_prompt
    if goal_titles:
        system_titles = "\n".join(f"- {t}" for t in goal_titles)
        system_prompt = (
            cap.system_prompt
            + f"\n\n当前已存在目标的标题列表（goal_titles）：\n{system_titles}"
        )

    messages = _build_messages(body, system_prompt)
    provider = get_provider()
    tool_name = (cap.tool_schema.get("function") or {}).get("name")
    async with span("delete_goal", kind="capability",
                   user_id=current_user.id, model=provider.model) as s:
        s.set_input(
            tools=[tool_name] if tool_name else [],
            tool_choice=cap.tool_choice,
            messages=messages,
        )
        try:
            result = await provider.function_call(
                messages,
                [cap.tool_schema],
                **({"tool_choice": cap.tool_choice} if cap.tool_choice else {}),
            )
        except Exception as exc:  # provider 不可用 / 调用异常：静默返回无意图，不打断前端
            logger.exception("delete intent extraction failed")
            s.status = "error"
            s.error = str(exc)
            return ExtractDeleteResponse(goal_title=None)

        s.set_output(raw=result)
        if isinstance(result, dict) and result.get("usage"):
            s.set_metrics(usage=result["usage"])
        args = cap.parse(result)
        if args is None:
            s.status = "no_tool_call"
            return ExtractDeleteResponse(goal_title=None)
        s.set_parsed(args)
        title = args.get("goal_title")
        if not isinstance(title, str) or title.strip() == "":
            s.status = "validation_error"
            return ExtractDeleteResponse(goal_title=None)
        return ExtractDeleteResponse(goal_title=title.strip())
