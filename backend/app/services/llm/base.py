"""LLM Provider 抽象层（P0.6）。

定义统一的对话接口，屏蔽具体厂商差异。

接口设计对齐前端需求：
- ``chat``            一次性回复（非流式，简单场景）
- ``stream_chat``     流式逐块回复（匹配前端 ChatPage 的 SSE 渲染）
- ``function_call``   Function Calling，返回模型选择的工具调用（F1/F2/F3 编排用）
"""
from abc import ABC, abstractmethod
from typing import AsyncGenerator, Dict, List, Optional


class ProviderUnavailableError(RuntimeError):
    """Provider 未就绪（如缺失 API Key / 鉴权失败）时由具体实现抛出。

    ``status_code`` 可选携带上游 HTTP 状态码（如 401/403/429/500），
    便于路由层把错误码透传给前端展示。
    """

    def __init__(self, message: str, status_code: Optional[int] = None) -> None:
        super().__init__(message)
        self.status_code = status_code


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
    ) -> AsyncGenerator[str, None]:
        """流式返回回复（逐块），用于前端 SSE。"""

    @abstractmethod
    async def function_call(
        self,
        messages: List[Dict[str, str]],
        tools: List[Dict],
        **kwargs,
    ) -> Dict:
        """Function Calling：返回模型选择的工具调用（tool_calls）。"""
