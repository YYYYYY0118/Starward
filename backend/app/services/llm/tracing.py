"""LLM 调用 tracer（阶段2+ 可观测性，先日志后 Langfuse）。

设计目标：在路由层用 ``async with span(...)`` 把 ``provider.function_call``
+ ``cap.parse`` 包起来，记录结构化 span（入参/出参/延迟/token/状态）。
- 现在：``JsonlTracer`` 把 span 追加到 ``logs/traces.jsonl``（零依赖）。
- 将来：设 ``LANGFUSE_PUBLIC_KEY`` / ``LANGFUSE_SECRET_KEY`` / ``LANGFUSE_HOST``，
  ``get_tracer()`` 自动切到 ``LangfuseTracer``，**路由代码零改动**。

隐私：``redact()`` 在落地前截断消息/解析内容，避免明文 PII 落入日志。
"""
from __future__ import annotations

import functools
import json
import logging
import os
import threading
import time
import copy
from collections import deque
import uuid
from contextvars import ContextVar
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional

from contextlib import asynccontextmanager

logger = logging.getLogger(__name__)

# 请求级 trace_id：同一请求内多次 LLM 调用（未来多步流水线）共享。
_TRACE_CTX: ContextVar[Optional[str]] = ContextVar("goalkeeper_trace_id", default=None)
# 父子层级：当前「父 span」的 id，子 span 据此记录 parent_id 形成调用树。
_PARENT_SPAN_CTX: ContextVar[Optional[str]] = ContextVar("goalkeeper_parent_span", default=None)
# 最近一次 LLM 调用的 token 用量：provider 在调用完成后写入（per-task 隔离，
# 因 get_provider 是模块级单例，不能存实例属性，否则并发请求互相覆盖）。
_USAGE_CTX: ContextVar[Optional[Dict]] = ContextVar("goalkeeper_last_usage", default=None)

_LOGS_DIR = Path(__file__).resolve().parents[3] / "logs"
_JSONL_PATH = _LOGS_DIR / "traces.jsonl"
_write_lock = threading.Lock()

# ---------------------------------------------------------------------------
# 轻量 metrics：度量 record 阻塞事件循环的成本（零依赖，线程安全）
# ---------------------------------------------------------------------------
# record 在 ``async with span`` 的 ``__aexit__`` 里被「同步」调用，其耗时即
# 事件循环线程被阻塞的时长。观测它即可用数据回答「要不要改造为异步线程池」，
# 而非凭感觉优化。压测后调用 ``get_record_metrics()`` 读数。
class _RecordMetrics:
    """record 耗时的滑动窗口直方图（最近 N 个样本，nearest-rank 分位）。"""

    def __init__(self, max_samples: int = 2000) -> None:
        self._lock = threading.Lock()
        self._count = 0
        self._total = 0.0
        self._max = 0.0
        self._samples: deque = deque(maxlen=max_samples)

    def observe(self, seconds: float) -> None:
        with self._lock:
            self._count += 1
            self._total += seconds
            if seconds > self._max:
                self._max = seconds
            self._samples.append(seconds)

    def snapshot(self) -> Dict[str, float]:
        with self._lock:
            if self._count == 0:
                return {"count": 0, "mean_s": 0.0, "p50_s": 0.0,
                        "p95_s": 0.0, "p99_s": 0.0, "max_s": 0.0}
            s = sorted(self._samples)
            n = len(s)

            def pct(p: int) -> float:
                k = max(1, (p * n + 99) // 100)  # nearest-rank 向上取整
                return s[min(k, n) - 1]

            return {
                "count": self._count,
                "mean_s": self._total / self._count,
                "p50_s": pct(50),
                "p95_s": pct(95),
                "p99_s": pct(99),
                "max_s": self._max,
            }


_RECORD_METRICS = _RecordMetrics()


def get_record_metrics() -> Dict[str, float]:
    """返回 record 耗时快照（单位：秒）。

    压测后读取即可判断阻塞成本，例如：

        >>> get_record_metrics()
        {'count': 1234, 'mean_s': 0.00021, 'p50_s': 0.00018,
         'p95_s': 0.00041, 'p99_s': 0.00088, 'max_s': 0.0021}

    判读与「是否改造 record」的运维标准
    ------------------------------------
    record 在 ``async with span`` 的 ``__aexit__`` 里**同步**执行，其耗时即事件循环
    线程被阻塞的时长。用 p99 占单次请求耗时（通常数百 ms）的比例决定要不要改：

    * 占比 < 1%  → 暂不改。当前 Jsonl 后端的同步写盘占比极小，改造属于过早优化。
    * 占比 1%~5% → 持续观察：保留本 metrics，过一阵再读一次确认趋势。
    * 占比 >= 5% → 值得改造。优先「方案 B：专用 asyncio.Queue + 单消费者」
                  （record 仅 ``await queue.put(span)`` 亚微秒、严格 FIFO、独立资源，
                  且与 memory_agent 的生产者-消费者同构），而非线程池方案
                  （会挤占 uvicorn 全局池、弱 FIFO）。
    * 切到 Langfuse 后端（设了 ``LANGFUSE_*`` 环境变量）→ 立即考虑方案 B：
                  LangfuseTracer.record 是同步 HTTP 请求（几十~几百 ms），
                  会冻结整个事件循环，收益为数量级。

    压测脚本见 backend/bench_tracing_record.py（零依赖，跑
    ``python bench_tracing_record.py -n 5000 -c 16`` 即可，支持 serial/concurrent 两种模式）。
    """
    return _RECORD_METRICS.snapshot()

# 脱敏配置（环境变量可关 / 调长度）
_REDACT_ENABLED = os.getenv("TRACE_REDACT", "1") != "0"
_REDACT_LEN = int(os.getenv("TRACE_REDACT_LEN", "200"))


@dataclass
class Span:
    """一次 LLM 调用的结构化记录。字段与 tracing 设计文档一致。"""

    name: str
    kind: str = "capability"  # 'capability' | 'chat' | 'memory' | 'summary'
    user_id: Optional[int] = None
    model: str = ""
    trace_id: str = field(default_factory=lambda: _TRACE_CTX.get() or str(uuid.uuid4()))
    span_id: str = field(default_factory=lambda: str(uuid.uuid4()))
    parent_id: Optional[str] = None
    conversation_id: Optional[int] = None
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
        _t0 = time.monotonic()
        try:
            redact(span)
            self.path.parent.mkdir(parents=True, exist_ok=True)
            line = json.dumps(asdict(span), ensure_ascii=False)
            with _write_lock:
                with self.path.open("a", encoding="utf-8") as f:
                    f.write(line + "\n")
        except Exception:  # 观测失败绝不影响主流程
            logger.exception("failed to write trace span")
        finally:
            _RECORD_METRICS.observe(time.monotonic() - _t0)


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
        _t0 = time.monotonic()
        try:
            redact(span)
            self.client.generation(
                trace_id=span.trace_id,
                id=span.span_id,
                parent_observation_id=span.parent_id,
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
        finally:
            _RECORD_METRICS.observe(time.monotonic() - _t0)


def redact(span: Span) -> None:
    """落地前脱敏：截断可能含 PII 的字段（开发期默认开启，可关）。

    注意：先深拷贝 input/output 再改写，避免红化逻辑原地篡改调用方持有的
    messages/output 对象（Span.input 经 set_input 存的是引用，与调用方同源，
    原地改写会污染例如测试中捕获的 messages，导致内容被截断）。
    """
    if not _REDACT_ENABLED:
        return
    # 隔离：红化只作用于 span 自有副本，不影响调用方数据
    span.input = copy.deepcopy(span.input)
    span.output = copy.deepcopy(span.output)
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


def set_last_usage(usage: Optional[Dict]) -> None:
    """由 provider 在 LLM 调用完成后写入最近一次 token 用量；span 退出时自动采集。

    走 contextvar 而非 provider 实例属性：``get_provider`` 是模块级单例，并发请求
    共享同一实例，实例属性会被互相覆盖；contextvar 按 asyncio task 隔离，安全。
    """
    _USAGE_CTX.set(usage)


def get_last_usage() -> Optional[Dict]:
    return _USAGE_CTX.get()


@asynccontextmanager
async def request_trace(trace_id: Optional[str] = None):
    """请求级 trace 串联：令其内所有 span 共享同一 trace_id。

    在 FastAPI endpoint 上用 ``@traced`` 装饰即可；或显式包裹一段逻辑：
        async with request_trace("conv-123"):
            ...
    内部的 span 会复用此处设置的 trace_id（span 仅在 ``_TRACE_CTX`` 为 None 时
    才新建，故不会各自生成独立 id）。
    """
    token = _TRACE_CTX.set(trace_id or str(uuid.uuid4()))
    try:
        yield
    finally:
        _TRACE_CTX.reset(token)


def traced(handler):
    """装饰 FastAPI endpoint：自动套一层 ``request_trace`` 串联请求内 span。

    用 ``functools.wraps`` 保留原函数签名，FastAPI 依赖注入（``Depends`` 等）
    完全不受影响。
    """
    @functools.wraps(handler)
    async def wrapper(*args, **kwargs):
        async with request_trace():
            return await handler(*args, **kwargs)
    return wrapper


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
    conversation_id: Optional[int] = None,
):
    """包裹一次 LLM 调用（或一段编排），退出时自动记录 span。

    用法：
        async with span("extract_goal", user_id=u.id, model=provider.model) as s:
            s.set_input(messages=..., tools=[...])
            result = await provider.function_call(...)
            s.set_output(raw=result)
            args = cap.parse(result)
            s.set_parsed(args)

    层级与串联：
    - 父层级：进入时把当前 span_id 写入 ``_PARENT_SPAN_CTX``，子 span 据此记录
      ``parent_id``，形成父子调用树（如 orchestrator 编排 span 下挂具体能力 FC span）。
    - trace_id：沿用 ``request_trace`` 设置的请求级 id；若未设置则自动新建，
      保证同一次请求内的多个 span 共享同一 trace_id（便于聚合分析）。
    - usage：退出时自动从 ``_USAGE_CTX`` 采集最近一次 LLM 调用的 token 用量
      （provider 在调用期间写入），消费后清空，避免父 span 误采子调用用量。
    """
    ctx_token = None
    if _TRACE_CTX.get() is None:
        ctx_token = _TRACE_CTX.set(str(uuid.uuid4()))
    s = Span(name=name, kind=kind, user_id=user_id, model=model, conversation_id=conversation_id)
    s.parent_id = _PARENT_SPAN_CTX.get()
    parent_token = _PARENT_SPAN_CTX.set(s.span_id)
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
        _PARENT_SPAN_CTX.reset(parent_token)
        try:
            usage = get_last_usage()
            if usage is not None:
                s.set_metrics(usage=usage)
                _USAGE_CTX.set(None)  # 消费后清空，避免父 span 误采子调用用量
            get_tracer().record(s)
        except Exception:  # 观测失败绝不影响主流程
            logger.exception("tracer.record failed")
