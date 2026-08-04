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
from typing import Any, AsyncGenerator, Dict, List, Optional

import httpx

from app.services.llm.base import LLMProvider, ProviderUnavailableError
from app.services.llm.tracing import set_last_usage

logger = logging.getLogger(__name__)

_TIMEOUT = 120.0  # 原 30s 对 DeepSeek reasoning 模型偏紧（推理 token 波动大），调至 120s 兜底
_PROBE_TIMEOUT = 10.0


def aggregate_stream_tool_calls(deltas: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """把 OpenAI 流式 ``delta.tool_calls`` 分片聚合为标准 ``tool_calls`` 列表。

    严格等价于 ``function_call`` 一次性返回的 ``msg["tool_calls"]``——
    这是方案 1「主流式透传意图，省去第二轮 FC」正确性保证的核心。

    OpenAI 流式分片规则：
    - 同一工具调用用 ``index`` 关联（可能跨多个 chunk）；
    - ``id`` / ``type`` 仅在第一片出现，直接赋值；
    - ``function.name`` / ``function.arguments`` 是**增量字符串**，需按 index 拼接；
    - 最终每个 index 产出 ``{"id", "type": "function", "function": {"name", "arguments"}}``，
      顺序按 index 升序（与非流式一致）。
    """
    acc: Dict[int, Dict[str, Any]] = {}
    for tc in deltas:
        idx = tc.get("index", 0)
        slot = acc.setdefault(
            idx,
            {"id": "", "type": "function", "function": {"name": "", "arguments": ""}},
        )
        if tc.get("id"):
            slot["id"] = tc["id"]
        if tc.get("type"):
            slot["type"] = tc["type"]
        fn = tc.get("function") or {}
        if fn.get("name"):
            slot["function"]["name"] += fn["name"]
        if fn.get("arguments"):
            slot["function"]["arguments"] += fn["arguments"]
    return [acc[i] for i in sorted(acc)]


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
            data = resp.json()
            # 记录 token 用量供 tracer 自动采集（per-task contextvar，无并发问题）
            set_last_usage(data.get("usage"))
            return data["choices"][0]["message"]["content"]

    async def stream_chat(
        self,
        messages: List[Dict[str, str]],
        tools: Optional[List[Dict[str, Any]]] = None,
        **kwargs,
    ) -> AsyncGenerator[Any, None]:
        """流式回复；传入 ``tools`` 时顺带透传工具调用分片（方案 1）。

        - ``tools=None``（默认）：行为与原版**完全兼容**——逐块 yield 纯文本 ``str``，
          现有 chat.py 消费端无需改动。
        - ``tools`` 提供：除 yield 文本块外，流结束前再 yield 一个
          ``{"type": "tool_calls", "tool_calls": [...]}`` 块；其 tool_calls 由
          :func:`aggregate_stream_tool_calls` 聚合，严格等价于 ``function_call``
          一次性返回，供后端 ``run_streaming`` 直接编排、省去第二轮 FC。
        """
        if not self.available:
            raise ProviderUnavailableError(f"{self.name} API Key 未配置")
        payload = {"model": self.model, "messages": messages, "stream": True}
        if tools:
            payload["tools"] = tools
            # 火山方舟支持 stream_options.include_usage，便于采集 token 用量
            payload["stream_options"] = {"include_usage": True}
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            async with client.stream(
                "POST",
                self._endpoint(),
                headers=self._headers(),
                json=payload,
            ) as resp:
                self._check_resp(resp)
                usage = None
                tool_deltas: List[Dict[str, Any]] = []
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
                        # tools=None 时保持旧契约（纯 str）；tools 时包装为结构化块
                        yield {"type": "text", "content": delta["content"]} if tools else delta["content"]
                    # 工具调用分片：收集后由 aggregate_stream_tool_calls 统一聚合
                    # （tools=None 时模型极少自发调用，即使有也按旧行为丢弃，与历史一致）
                    for tc in delta.get("tool_calls") or []:
                        tool_deltas.append(tc)
                    # 部分 server 在最后一块附带 usage（需请求带 stream_options），
                    # 尽力采集；缺失则为 None，tracer 不记录 usage。
                    if delta.get("usage"):
                        usage = delta["usage"]
                # 流结束：若带 tools 且有工具调用分片，产出聚合后的结构化块
                if tools and tool_deltas:
                    yield {
                        "type": "tool_calls",
                        "tool_calls": aggregate_stream_tool_calls(tool_deltas),
                    }
                # 流式消费结束后再写入用量，确保 span 退出时能采到
                set_last_usage(usage)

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
        # 目标抽取的 arguments 是嵌套 JSON（long 目标 = 多 KR × 多 milestones），
        # 不显式设上限时依赖平台默认（常偏小；thinking 模型 reasoning 还会挤占输出预算），
        # 极易在最后一个 milestone 的 title 中途被截断 → 下游 _recover_truncated 补引号
        # 把半截标题"救活"，表现为关键步骤内容被截断。
        # 4096 在 thinking 模型上仍不够（实测 milestone 仍被截），提到 8192 给足空间；
        # 调用方可用 kwargs 覆盖；若仍截断再调大（多数模型上限 ≥ 16384）。
        max_tokens = kwargs.get("max_tokens", 8192)
        payload = {
            "model": self.model,
            "messages": messages,
            "tools": tools,
            "tool_choice": tool_choice,
            "stream": False,
            "max_tokens": max_tokens,
        }
        async with httpx.AsyncClient(timeout=_TIMEOUT) as client:
            resp = await client.post(
                self._endpoint(), headers=self._headers(), json=payload
            )
            self._check_resp(resp)
            data = resp.json()
            choice = data["choices"][0]
            msg = choice["message"]
            # 截断可观测：finish_reason=length 说明输出被 max_tokens 截断，
            # arguments 可能残缺（关键步骤等靠后的长字段最易丢），需调大 max_tokens。
            if choice.get("finish_reason") == "length":
                logger.warning(
                    "%s function_call 输出被 max_tokens(%s) 截断，arguments 可能残缺；"
                    "如目标关键步骤内容缺失，请调大 max_tokens。",
                    self.name,
                    max_tokens,
                )
            # 记录 token 用量供 tracer 自动采集（per-task contextvar，无并发问题）
            set_last_usage(data.get("usage"))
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
