"""火山方舟（doubao）Provider 骨架（P0.6）。

实现 OpenAI 兼容的 /chat/completions 调用。密钥缺失时 ``available=False``，
不抛错、可被 MockProvider 兜底；真实推理能力在 P2 接入（prompt 工程与
F1/F2/F3 的 function handler 在编排层落地）。

⚠️ 本文件只搭调用骨架：实际效果（模型质量、function calling 稳定性）需在
P2 用真实 API Key 联调验证，届时可能需调整参数（temperature / top_p /
是否启用 JSON mode 等）。
"""
import json
import logging
from typing import AsyncGenerator, Dict, List, Optional

import httpx

from app.core.config import settings
from app.services.llm.base import LLMProvider, MockProvider, ProviderUnavailableError

logger = logging.getLogger(__name__)

_TIMEOUT = 30.0


class VolcengineProvider(LLMProvider):
    """火山方舟 doubao 提供方（OpenAI 兼容协议）。"""

    def __init__(self) -> None:
        self.name = "volcengine"
        self.model = settings.VOLCENGINE_MODEL
        self.api_key = settings.VOLCENGINE_API_KEY
        self.base_url = settings.VOLCENGINE_BASE_URL.rstrip("/")
        # 密钥缺失即不可用，但不报错（import 安全、可被 Mock 兜底）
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
        try:
            async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
                resp = await client.post(
                    self._endpoint(), headers=self._headers(), json=payload
                )
                resp.raise_for_status()
                return resp.json()["choices"][0]["message"]["content"]
        except Exception as exc:
            # 真模型调用失败（密钥无效 / 模型名错误 / 网络）→ 降级 Mock，保证前端有回复
            logger.warning("Volcengine chat failed, fallback to mock: %s", exc)
            return await MockProvider().chat(messages)

    async def stream_chat(
        self, messages: List[Dict[str, str]], **kwargs
    ) -> AsyncGenerator[str, None]:
        if not self.available:
            raise ProviderUnavailableError("VOLCENGINE_API_KEY 未配置")
        payload = {"model": self.model, "messages": messages, "stream": True}
        try:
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
        except Exception as exc:
            logger.warning("Volcengine stream_chat failed, fallback to mock: %s", exc)
            async for piece in MockProvider().stream_chat(messages):
                yield piece

    async def function_call(
        self,
        messages: List[Dict[str, str]],
        tools: List[Dict],
        **kwargs,
    ) -> Dict:
        if not self.available:
            raise ProviderUnavailableError("VOLCENGINE_API_KEY 未配置")
        payload = {
            "model": self.model,
            "messages": messages,
            "tools": tools,
            "tool_choice": "auto",
            "stream": False,
        }
        try:
            async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
                resp = await client.post(
                    self._endpoint(), headers=self._headers(), json=payload
                )
                resp.raise_for_status()
                msg = resp.json()["choices"][0]["message"]
                return {
                    "content": msg.get("content"),
                    "tool_calls": msg.get("tool_calls", []),
                }
        except Exception as exc:
            logger.warning("Volcengine function_call failed, fallback to mock: %s", exc)
            return await MockProvider().function_call(messages, tools)
