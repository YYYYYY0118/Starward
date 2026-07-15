"""对话路由（P2）：接 LLMProvider，提供非流式 ``/api/chat``。

前端 ChatPage 发送用户消息，后端用 ``get_provider()`` 推理，返回 AI 文本回复。
流式（SSE）为后续增强：当前 ArkTS http 模块一次性返回响应体，不支持逐块读取。
"""
import logging
from typing import Dict, List, Optional

from fastapi import APIRouter, Depends
from pydantic import BaseModel

from app.api.deps import get_current_user
from app.models import User
from app.services.llm import get_provider

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/chat", tags=["chat"])


class ChatHistoryItem(BaseModel):
    role: str
    content: str


class ChatRequest(BaseModel):
    content: str
    history: Optional[List[ChatHistoryItem]] = None


class ChatResponse(BaseModel):
    role: str = "ai"
    content: str


@router.post("", response_model=ChatResponse)
async def chat(
    body: ChatRequest,
    current_user: User = Depends(get_current_user),
) -> ChatResponse:
    # 组装消息：历史在前、当前用户消息在后
    messages: List[Dict[str, str]] = []
    if body.history:
        for item in body.history:
            messages.append({"role": item.role, "content": item.content})
    messages.append({"role": "user", "content": body.content})

    provider = get_provider()
    try:
        reply = await provider.chat(messages)
    except Exception as exc:  # 兜底：provider 不可用或调用异常，不抛 500 打断前端
        logger.exception("LLM chat failed")
        reply = "[AI 暂时无法回复] " + str(exc)
    return ChatResponse(content=reply)
