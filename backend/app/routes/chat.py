"""对话路由（P2/P2.2）：接 LLMProvider，提供非流式 ``/api/chat`` 与流式 ``/api/chat/stream``（SSE）。

前端 ChatPage 发送用户消息，后端用 ``get_provider()`` 推理，返回 AI 文本回复。
P2.1 增强：多轮上下文（history）+ 人设注入（persona → system prompt）。
P2.2 流式：VolcengineProvider.stream_chat() → SSE chunks，前端 fetch_event_source 逐字渲染。
"""
import json
import logging
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends
from fastapi.responses import StreamingResponse
from pydantic import BaseModel

from app.api.deps import get_current_user
from app.models import User
from app.services.llm import get_provider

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
    # 组装消息：system(人设) → 历史 → 当前用户消息
    messages: List[Dict[str, str]] = []
    persona_key = body.persona or "gentle"
    system_prompt = _PERSONA_PROMPTS.get(persona_key, _PERSONA_PROMPTS["gentle"])
    messages.append({"role": "system", "content": system_prompt})
    if body.history:
        for item in body.history:
            # 前端用 'ai'，OpenAI 兼容协议用 'assistant'
            role = "assistant" if item.role == "ai" else item.role
            messages.append({"role": role, "content": item.content})
    messages.append({"role": "user", "content": body.content})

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

    前端 ``fetch_event_source`` 在 ``onmessage`` 中逐字追加到 UI，
    首字感知延迟远低于非流式（无需等待完整回复）。
    """
    # 组装消息（逻辑与非流式完全一致，未来可抽取为公共函数）
    messages: List[Dict[str, str]] = []
    persona_key = body.persona or "gentle"
    system_prompt = _PERSONA_PROMPTS.get(persona_key, _PERSONA_PROMPTS["gentle"])
    messages.append({"role": "system", "content": system_prompt})
    if body.history:
        for item in body.history:
            role = "assistant" if item.role == "ai" else item.role
            messages.append({"role": role, "content": item.content})
    messages.append({"role": "user", "content": body.content})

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
