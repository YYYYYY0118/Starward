"""OpenAI 兼容 Provider 公共基类（P0.6）。

火山方舟（Volcengine Ark）/ DeepSeek 官方 API 等**OpenAI 兼容**的
``/chat/completions`` 端点共用此基类，子类只需提供厂商标签与配置来源
（通过构造参数注入），无需重复实现 chat / stream_chat / function_call /
鉴权探测等通用逻辑。

统一行为：
- 密钥缺失时 ``available=False``，调用方法入口即抛 ``ProviderUnavailableError``，
  由路由层 try/except 兜底返回友好提示（不 500、前端不白屏）。
- ``_check_resp`` 把 401/403 鉴权失败转 ``ProviderUnavailableError``（带 ``status_code``），
  其它 HTTP 错误仍上浮。
- ``validate_credentials`` / ``warmup`` 启动期鉴权探测：失效 key 直接标记
  ``available=False``，后续请求走友好兜底（而非每次真实请求都拿 403）。

⚠️ 调用失败（限流 / 模型名错误 / 网络）会抛异常上浮，路由层已有兜底。
"""
import json
import logging
from typing import AsyncGenerator, Dict, List, Optional

import httpx

from app.services.llm.base import LLMProvider, ProviderUnavailableError

logger = logging.getLogger(__name__)

_TIMEOUT = 120.0  # 原 30s 对 DeepSeek reasoning 模型偏紧（推理 token 波动大），调至 120s 兜底
_PROBE_TIMEOUT = 10.0


class OpenAICompatibleProvider(LLMProvider):
    """OpenAI 兼容提供方基类（火山方舟 / DeepSeek 等共用）。"""

    def __init__(
        self,
        *,
        api_key: str,
        base_url: str,
        model: Optional[str],
        name: str,
    ) -> None:
        self.name = name
        self.model = model or ""
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")
        self.available = bool(self.api_key)

    # ---- 端点 / 头 ----
    def _headers(self) -> Dict[str, str]:
        return {
            "Authorization": f"Bearer {self.api_key}",
            "Content-Type": "application/json",
        }

    def _endpoint(self) -> str:
        return f"{self.base_url}/chat/completions"

    def _check_resp(self, resp: "httpx.Response") -> None:
        """替代 resp.raise_for_status()：401/403 鉴权失败转 ProviderUnavailableError
        （让路由层走友好兜底），其它错误仍上浮。
        """
        if resp.status_code in (401, 403):
            self.available = False
            raise ProviderUnavailableError(
                f"{self.name} 鉴权失败（{resp.status_code}），请检查 API Key / 模型权限 / 账户额度",
                status_code=resp.status_code,
            )
        resp.raise_for_status()

    # ---- 主接口 ----
    async def chat(self, messages: List[Dict[str, str]], **kwargs) -> str:
        if not self.available:
            raise ProviderUnavailableError(f"{self.name} API Key 未配置")
        payload = {"model": self.model, "messages": messages, "stream": False}
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            resp = await client.post(
                self._endpoint(), headers=self._headers(), json=payload
            )
            self._check_resp(resp)
            return resp.json()["choices"][0]["message"]["content"]

    async def stream_chat(
        self, messages: List[Dict[str, str]], **kwargs
    ) -> AsyncGenerator[str, None]:
        if not self.available:
            raise ProviderUnavailableError(f"{self.name} API Key 未配置")
        payload = {"model": self.model, "messages": messages, "stream": True}
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            async with client.stream(
                "POST",
                self._endpoint(),
                headers=self._headers(),
                json=payload,
            ) as resp:
                self._check_resp(resp)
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
                    # 注：DeepSeek-R1（reasoner）的 reasoning_content 流在此被忽略，
                    # 前端当前未做 reasoning 渲染；主模型建议用 V3（deepseek-chat）。
                    if delta.get("content"):
                        yield delta["content"]

    async def function_call(
        self,
        messages: List[Dict[str, str]],
        tools: List[Dict],
        **kwargs,
    ) -> Dict:
        if not self.available:
            raise ProviderUnavailableError(f"{self.name} API Key 未配置")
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
            self._check_resp(resp)
            data = resp.json()
            msg = data["choices"][0]["message"]
            return {
                "content": msg.get("content"),
                "tool_calls": msg.get("tool_calls", []),
                # 供 tracer 采集 token 用量（缺失时 tracer 视为 null，不影响主流程）
                "usage": data.get("usage"),
            }

    # ---- 启动期鉴权探测 ----
    async def validate_credentials(self) -> Optional[bool]:
        """轻量鉴权探测：用极小的一次性请求验证 key 是否被接受。

        返回 True=key 有效(2xx)；False=鉴权失败(401/403)；
        None=不确定(网络/超时/5xx)，此时不改动 available，避免误杀有效 key。
        """
        if not self.api_key:
            return False
        payload = {
            "model": self.model,
            "messages": [{"role": "user", "content": "ping"}],
            "stream": False,
            "max_tokens": 1,
        }
        try:
            async with httpx.AsyncClient(timeout=_PROBE_TIMEOUT) as client:
                resp = await client.post(
                    self._endpoint(), headers=self._headers(), json=payload
                )
        except (httpx.TimeoutException, httpx.ConnectError, httpx.RequestError):
            logger.warning("%s 鉴权探测网络异常，保留原 available 状态", self.name)
            return None
        if resp.status_code in (401, 403):
            return False
        if resp.status_code < 400:
            return True
        logger.warning(
            "%s 鉴权探测返回 %s，保留原 available 状态", self.name, resp.status_code
        )
        return None

    async def warmup(self) -> None:
        """启动期鉴权探测：失效 key 直接标记 available=False，
        后续请求在方法入口即抛 ProviderUnavailableError，由路由层走友好兜底
        （而非每次真实请求都拿 403）。网络不确定时不误杀有效 key。
        """
        if not self.api_key:
            self.available = False
            return
        result = await self.validate_credentials()
        if result is False:
            self.available = False
            key_env = f"{self.name.upper().replace(' ', '_')}_API_KEY"
            logger.warning(
                "%s API key 鉴权失败（401/403），provider 标记为不可用，"
                "后续请求走友好兜底。请检查 %s / 模型权限 / 账户额度。",
                self.name, key_env,
            )
        # result 为 True 或 None -> 保持 available=True
