"""LLM 调用 tracer（阶段2+ 可观测性，先日志后 Langfuse）。

设计目标：在路由层用 ``async with span(...)`` 把 ``provider.function_call``
+ ``cap.parse`` 包起来，记录结构化 span（入参/出参/延迟/token/状态）。
- 现在：``JsonlTracer`` 把 span 追加到 ``logs/traces.jsonl``（零依赖）。
- 将来：设 ``LANGFUSE_PUBLIC_KEY`` / ``LANGFUSE_SECRET_KEY`` / ``LANGFUSE_HOST``，
  ``get_tracer()`` 自动切到 ``LangfuseTracer``，**路由代码零改动**。

隐私：``redact()`` 在落地前截断消息/解析内容，避免明文 PII 落入日志。
"""
from __future__ import annotations

import json
import logging
import os
import threading
import time
import uuid
from contextvars import ContextVar
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional

from contextlib import asynccontextmanager

logger = logging.getLogger(__name__)

# 请求级 trace_id：同一请求内多次 LLM 调用（未来多步流水线）共享。
_TRACE_CTX: ContextVar[Optional[str]] = ContextVar("goalkeeper_trace_id", default=None)

_LOGS_DIR = Path(__file__).resolve().parents[3] / "logs"
_JSONL_PATH = _LOGS_DIR / "traces.jsonl"
_write_lock = threading.Lock()

# 脱敏配置（环境变量可关 / 调长度）
_REDACT_ENABLED = os.getenv("TRACE_REDACT", "1") != "0"
_REDACT_LEN = int(os.getenv("TRACE_REDACT_LEN", "200"))


@dataclass
class Span:
    """一次 LLM 调用的结构化记录。字段与 tracing 设计文档一致。"""

    name: str
    kind: str = "capability"  # 'capability' | 'chat'
    user_id: Optional[int] = None
    model: str = ""
    trace_id: str = field(default_factory=lambda: _TRACE_CTX.get() or str(uuid.uuid4()))
    span_id: str = field(default_factory=lambda: str(uuid.uuid4()))
    ts_start: str = field(default_factory=lambda: time.strftime("%Y-%m-%dT%H:%M:%S%z"))
    duration_ms: Optional[float] = None
    input: Dict[str, Any] = field(default_factory=dict)
    output: Dict[str, Any] = field(default_factory=dict)
    metrics: Dict[str, Any] = field(default_factory=dict)
    status: str = "ok"  # ok | no_tool_call | parse_error | validation_error | error
    error: Optional[str] = None

    def set_input(self, **kw: Any) -> None:
        self.input.update(kw)

    def set_output(self, **kw: Any) -> None:
        self.output.update(kw)

    def set_parsed(self, parsed: Any) -> None:
        self.output["parsed"] = parsed

    def set_metrics(self, **kw: Any) -> None:
        self.metrics.update(kw)


class Tracer:
    """后端协议：把 span 落地。"""

    def record(self, span: Span) -> None:  # pragma: no cover - 接口
        raise NotImplementedError


class JsonlTracer(Tracer):
    """零依赖后端：追加一行 JSON 到 logs/traces.jsonl。"""

    def __init__(self, path: Path = _JSONL_PATH) -> None:
        self.path = path

    def record(self, span: Span) -> None:
        try:
            redact(span)
            self.path.parent.mkdir(parents=True, exist_ok=True)
            line = json.dumps(asdict(span), ensure_ascii=False)
            with _write_lock:
                with self.path.open("a", encoding="utf-8") as f:
                    f.write(line + "\n")
        except Exception:  # 观测失败绝不影响主流程
            logger.exception("failed to write trace span")


class LangfuseTracer(Tracer):
    """可选后端：设 LANGFUSE_* 环境变量后由 get_tracer() 自动启用。

    仅在使用时 lazy import langfuse，未安装不触发任何依赖。
    API 细节在真正接入时按当时 langfuse SDK 版本最终敲定；此处保证
    「路由零改动」的切换契约（Span → langfuse generation/trace）。
    """

    def __init__(self) -> None:
        from langfuse import Langfuse  # lazy import

        self.client = Langfuse(
            public_key=os.getenv("LANGFUSE_PUBLIC_KEY", ""),
            secret_key=os.getenv("LANGFUSE_SECRET_KEY", ""),
            host=os.getenv("LANGFUSE_HOST", "https://cloud.langfuse.com"),
        )

    def record(self, span: Span) -> None:
        try:
            redact(span)
            self.client.generation(
                trace_id=span.trace_id,
                id=span.span_id,
                name=span.name,
                model=span.model,
                input=span.input,
                output=span.output,
                metadata={
                    "kind": span.kind,
                    "status": span.status,
                    "user_id": span.user_id,
                },
                usage=span.metrics.get("usage"),
                latency=(span.duration_ms / 1000.0) if span.duration_ms is not None else None,
            )
        except Exception:  # 观测失败绝不影响主流程
            logger.exception("failed to send trace to langfuse")


def redact(span: Span) -> None:
    """落地前脱敏：截断可能含 PII 的字段（开发期默认开启，可关）。"""
    if not _REDACT_ENABLED:
        return
    # 1) input.messages[].content
    msgs = span.input.get("messages")
    if isinstance(msgs, list):
        for m in msgs:
            if isinstance(m, dict) and isinstance(m.get("content"), str):
                c = m["content"]
                if len(c) > _REDACT_LEN:
                    m["content"] = c[:_REDACT_LEN] + "…[redacted]"
    # 2) output.raw tool_calls[].function.arguments（字符串 JSON，可能含目标文本）
    raw = span.output.get("raw")
    if isinstance(raw, dict):
        for tc in raw.get("tool_calls") or []:
            fn = (tc or {}).get("function") or {}
            args = fn.get("arguments")
            if isinstance(args, str) and len(args) > _REDACT_LEN:
                fn["arguments"] = args[:_REDACT_LEN] + "…[redacted]"
    # 3) output.parsed 的标题/北极星
    parsed = span.output.get("parsed")
    if isinstance(parsed, dict):
        for k in ("title", "polaris"):
            v = parsed.get(k)
            if isinstance(v, str) and len(v) > _REDACT_LEN:
                parsed[k] = v[:_REDACT_LEN] + "…[redacted]"


_tracer: Optional[Tracer] = None


def get_tracer() -> Tracer:
    """按环境变量选择后端；未设 Langfuse 则默认 JSONL。结果缓存。"""
    global _tracer
    if _tracer is not None:
        return _tracer
    if os.getenv("LANGFUSE_PUBLIC_KEY") and os.getenv("LANGFUSE_SECRET_KEY"):
        try:
            _tracer = LangfuseTracer()
            logger.info("tracer backend = langfuse")
            return _tracer
        except Exception:
            logger.exception("langfuse init failed, fallback to jsonl")
    _tracer = JsonlTracer()
    logger.info("tracer backend = jsonl")
    return _tracer


@asynccontextmanager
async def span(
    name: str,
    kind: str = "capability",
    user_id: Optional[int] = None,
    model: str = "",
):
    """包裹一次 LLM 调用，退出时自动记录 span。

    用法：
        async with span("extract_goal", user_id=u.id, model=provider.model) as s:
            s.set_input(messages=..., tools=[...])
            result = await provider.function_call(...)
            s.set_output(raw=result)
            args = cap.parse(result)
            s.set_parsed(args)

    异常会标记 status=error 并原样上抛；同请求内的子 span 通过
    contextvar 共享 trace_id（未来多步流水线串联）。
    """
    ctx_token = None
    if _TRACE_CTX.get() is None:
        ctx_token = _TRACE_CTX.set(str(uuid.uuid4()))
    s = Span(name=name, kind=kind, user_id=user_id, model=model)
    start = time.monotonic()
    try:
        yield s
    except Exception as exc:  # 异常：标记后原样上抛，由路由层兜底
        s.status = "error"
        s.error = str(exc)
        raise
    finally:
        s.duration_ms = round((time.monotonic() - start) * 1000, 2)
        if ctx_token is not None:
            _TRACE_CTX.reset(ctx_token)
        try:
            get_tracer().record(s)
        except Exception:  # 观测失败绝不影响主流程
            logger.exception("tracer.record failed")
