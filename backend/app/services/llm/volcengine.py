"""火山方舟（doubao）Provider（P0.6 骨架 / P2 接入真模型）。

实现 OpenAI 兼容的 /chat/completions 调用。密钥缺失时 ``available=False``，
调用时抛 ``ProviderUnavailableError``，由路由层兜底返回友好提示。

⚠️ 调用失败（限流 / 模型名错误 / 网络）会抛异常上浮，路由层 ``chat()``
已有 try/except 兜底返回 ``[AI 暂时无法回复]``，前端不会白屏。
"""
import json
import logging
from typing import AsyncGenerator, Dict, List, Optional

import httpx

from app.core.config import settings
from app.services.llm.base import LLMProvider, ProviderUnavailableError

logger = logging.getLogger(__name__)

_TIMEOUT = 30.0


class VolcengineProvider(LLMProvider):
    """火山方舟 doubao 提供方（OpenAI 兼容协议）。"""

    def __init__(self, model: Optional[str] = None) -> None:
        self.name = "volcengine"
        self.model = model or settings.VOLCENGINE_MODEL
        self.api_key = settings.VOLCENGINE_API_KEY
        self.base_url = settings.VOLCENGINE_BASE_URL.rstrip("/")
        self.available = bool(self.api_key)

    def _headers(self) -> Dict[str, str]:
        return {
            "Authorization": f"Bearer {self.api_key}",
            "Content-Type": "application/json",
        }

    def _endpoint(self) -> str:
        return f"{self.base_url}/chat/completions"

    async def chat(self, messages: List[Dict[str, str]], **kwargs) -> str:
        if not self.available:
            raise ProviderUnavailableError("VOLCENGINE_API_KEY 未配置")
        payload = {"model": self.model, "messages": messages, "stream": False}
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            resp = await client.post(
                self._endpoint(), headers=self._headers(), json=payload
            )
            resp.raise_for_status()
            return resp.json()["choices"][0]["message"]["content"]

    async def stream_chat(
        self, messages: List[Dict[str, str]], **kwargs
    ) -> AsyncGenerator[str, None]:
        if not self.available:
            raise ProviderUnavailableError("VOLCENGINE_API_KEY 未配置")
        payload = {"model": self.model, "messages": messages, "stream": True}
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            async with client.stream(
                "POST",
                self._endpoint(),
                headers=self._headers(),
                json=payload,
            ) as resp:
                resp.raise_for_status()
                async for line in resp.aiter_lines():
                    if not line or not line.startswith("data:"):
                        continue
                    data = line[len("data:") :].strip()
                    if data == "[DONE]":
                        break
                    try:
                        delta = json.loads(data)["choices"][0]["delta"]
                    except (json.JSONDecodeError, KeyError, IndexError):
                        continue
                    if delta.get("content"):
                        yield delta["content"]

    async def function_call(
        self,
        messages: List[Dict[str, str]],
        tools: List[Dict],
        **kwargs,
    ) -> Dict:
        if not self.available:
            raise ProviderUnavailableError("VOLCENGINE_API_KEY 未配置")
        # tool_choice 默认 auto；抽取类场景可传
        # {"type": "function", "function": {"name": "create_goal"}} 强制模型调用指定工具。
        tool_choice = kwargs.get("tool_choice", "auto")
        payload = {
            "model": self.model,
            "messages": messages,
            "tools": tools,
            "tool_choice": tool_choice,
            "stream": False,
        }
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            resp = await client.post(
                self._endpoint(), headers=self._headers(), json=payload
            )
            resp.raise_for_status()
            data = resp.json()
            msg = data["choices"][0]["message"]
            return {
                "content": msg.get("content"),
                "tool_calls": msg.get("tool_calls", []),
                # 供 tracer 采集 token 用量（缺失时 tracer 视为 null，不影响主流程）
                "usage": data.get("usage"),
            }
