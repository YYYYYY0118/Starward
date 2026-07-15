"""LLM Provider 抽象层（P0.6）。

定义统一的对话接口，屏蔽具体厂商差异。P2 才接真模型推理，
此处先提供 MockProvider 用于联调，VolcengineProvider 为火山方舟骨架。

接口设计对齐前端需求：
- ``chat``            一次性回复（非流式，简单场景）
- ``stream_chat``     流式逐块回复（匹配前端 ChatPage 的 SSE 渲染）
- ``function_call``   Function Calling，返回模型选择的工具调用（F1/F2/F3 编排用）
"""
from abc import ABC, abstractmethod
from typing import AsyncGenerator, Dict, List


class ProviderUnavailableError(RuntimeError):
    """Provider 未就绪（如缺失 API Key）时由具体实现抛出。"""


def _chunk(text: str, size: int = 8) -> List[str]:
    """把文本切成小块，模拟流式输出（仅 MockProvider 用）。"""
    if not text:
        return [""]
    return [text[i : i + size] for i in range(0, len(text), size)]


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


class MockProvider(LLMProvider):
    """开发期占位实现：确定性回复，不依赖任何外部服务。

    用于 P0 阶段验证接口形态与前后端联调；P2 接真模型后自然替换。
    """

    name = "mock"
    model = "mock-local"
    available = True

    async def chat(self, messages: List[Dict[str, str]], **kwargs) -> str:
        last = messages[-1].get("content", "") if messages else ""
        return f"[Mock] 收到：{last[:40]}……（占位回复，P2 将接入真实模型）"

    async def stream_chat(
        self, messages: List[Dict[str, str]], **kwargs
    ) -> AsyncGenerator[str, None]:
        text = await self.chat(messages, **kwargs)
        for piece in _chunk(text):
            yield piece

    async def function_call(
        self,
        messages: List[Dict[str, str]],
        tools: List[Dict],
        **kwargs,
    ) -> Dict:
        # 占位：不真正决策，返回空 tool_calls，由编排层降级处理
        return {"tool_calls": [], "content": None}
