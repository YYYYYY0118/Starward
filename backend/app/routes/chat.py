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
from pydantic import BaseModel, ValidationError

from app.api.deps import get_current_user
from app.models import User
from app.schemas.goal import GoalCreate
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


# 目标抽取专家 system prompt：仅在对话明显形成具体目标时调用 create_goal 工具。
_EXTRACT_SYSTEM_PROMPT = (
    "你是 GoalKeeper（目标守护）App 的目标抽取引擎。"
    "你会收到一段用户与 AI 的对话。请判断对话中是否浮现了一个"
    "用户明确想要达成的具体目标。\n"
    "判定规则：\n"
    "1. 只有当用户清晰表达了『想要做成/达成某事』时，才调用 create_goal 工具；"
    "日常闲聊、吐槽、纯提问、未成形的想法不要抽取。\n"
    "2. type 归类：若目标是长期习惯 / 持续追求 / 无明确终点的志向 → 'long'；"
    "若是能在近期内（约 30 天内）完成的具体任务 → 'short'。\n"
    "3. polaris：用一句话提炼这个目标的『北极星』内核（它为什么重要）。\n"
    "4. milestones：拆 2-4 个可执行的子步骤。\n"
    "5. 若是 short 目标且有大致期限，给出 due_days 估算；long 目标不要填。\n"
    "6. 没有清晰目标时，不要调用工具，正常简短回应即可。"
)

# 抽取工具 schema：字段对齐前端 GoalCreate / 后端 schemas.goal.GoalCreate。
_CREATE_GOAL_TOOL: Dict = {
    "type": "function",
    "function": {
        "name": "create_goal",
        "description": "当用户对话中浮现一个明确想要达成的目标时调用，提取结构化目标信息。",
        "parameters": {
            "type": "object",
            "properties": {
                "title": {
                    "type": "string",
                    "description": "目标标题，简洁具体，如『每天晨跑 3 公里』",
                },
                "type": {
                    "type": "string",
                    "enum": ["long", "short"],
                    "description": "long=长期习惯/持续追求；short=近期内可完成的具体任务",
                },
                "polaris": {
                    "type": "string",
                    "description": "一句话北极星内核：这个目标为什么重要",
                },
                "milestones": {
                    "type": "array",
                    "description": "2-4 个可执行的子步骤",
                    "items": {
                        "type": "object",
                        "properties": {"title": {"type": "string"}},
                        "required": ["title"],
                    },
                },
                "due_days": {
                    "type": "integer",
                    "description": "short 目标的预计完成天数（约 30 天内）；long 目标不填",
                },
            },
            "required": ["title", "type"],
        },
    },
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

    前端 ``fetch_event_source`` 在 ``onmessage`` 中逐字追加到 UI，
    首字感知延迟远低于非流式（无需等待完整回复）。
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
    """目标抽取端点（Skill 型能力）。

    对话保持纯粹流式（/stream），本端点独立于对话，在流结束后由前端调用，
    用 Function Calling 强制结构化输出，返回 GoalCreate 草稿。
    无明确目标时返回 goal=None，前端不展示确认卡。
    """
    messages = _build_messages(body, _EXTRACT_SYSTEM_PROMPT)
    provider = get_provider()
    try:
        result = await provider.function_call(messages, [_CREATE_GOAL_TOOL])
    except Exception as exc:  # provider 不可用 / 调用异常：静默返回无目标，不打断前端
        logger.exception("goal extraction failed")
        return ExtractGoalResponse(goal=None)

    tool_calls = result.get("tool_calls") or []
    for tc in tool_calls:
        fn = tc.get("function") or {}
        if fn.get("name") != "create_goal":
            continue
        raw_args = fn.get("arguments") or "{}"
        try:
            args = json.loads(raw_args) if isinstance(raw_args, str) else raw_args
            goal = GoalCreate(**args)
        except (json.JSONDecodeError, ValidationError) as exc:
            logger.warning("goal extraction args invalid: %s", exc)
            continue
        return ExtractGoalResponse(goal=goal)
    return ExtractGoalResponse(goal=None)
