"""LLM Provider 抽象层（P0.6）。

定义统一的对话接口，屏蔽具体厂商差异。

接口设计对齐前端需求：
- ``chat``            一次性回复（非流式，简单场景）
- ``stream_chat``     流式逐块回复（匹配前端 ChatPage 的 SSE 渲染）
- ``function_call``   Function Calling，返回模型选择的工具调用（F1/F2/F3 编排用）
"""
from abc import ABC, abstractmethod
from typing import Any, AsyncGenerator, Dict, List, Optional, Union


class ProviderUnavailableError(RuntimeError):
    """Provider 未就绪（如缺失 API Key / 鉴权失败）时由具体实现抛出。

    ``status_code`` 可选携带上游 HTTP 状态码（如 401/403/429/500），
    便于路由层把错误码透传给前端展示。
    """

    def __init__(self, message: str, status_code: Optional[int] = None) -> None:
        super().__init__(message)
        self.status_code = status_code


# 结构化流式块（工具调用透传场景）：
#   {"type": "text", "content": "<增量文本>"}
#   {"type": "tool_calls", "tool_calls": [OpenAI 标准格式...]}
# 注意：stream_chat 在 tools=None 时仍 yield 纯 str（向后兼容旧 chat.py 消费端），
# 仅在传入 tools 时才产出结构化 StreamChunk。
StreamChunk = Dict[str, Any]


class LLMProvider(ABC):
    """所有 LLM 提供方需实现的统一接口。"""

    name: str = "base"
    model: str = ""
    available: bool = False

    @abstractmethod
    async def chat(self, messages: List[Dict[str, str]], **kwargs) -> str:
        """一次性返回完整回复（非流式）。"""

    @abstractmethod
    async def stream_chat(
        self, messages: List[Dict[str, str]], **kwargs
    ) -> AsyncGenerator[Union[str, StreamChunk], None]:
        """流式返回回复（逐块），用于前端 SSE。

        默认（不传 tools）逐块 yield 纯文本 ``str``，向后兼容旧消费端；
        传入 ``tools`` 时，除 yield 文本块外，流结束前再 yield 一个
        ``{"type": "tool_calls", "tool_calls": [...]}`` 结构化块——
        其 tool_calls 聚合结果严格等价于 ``function_call`` 一次性返回的
        ``msg["tool_calls"]``（方案 1：主流式顺带透传意图，省去第二轮 FC）。
        """

    @abstractmethod
    async def function_call(
        self,
        messages: List[Dict[str, str]],
        tools: List[Dict],
        **kwargs,
    ) -> Dict:
        """Function Calling：返回模型选择的工具调用（tool_calls）。"""
