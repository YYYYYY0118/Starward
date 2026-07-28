"""Memory Agent 运行时：生产者-消费者解耦的记忆沉淀服务。

设计要点（对应 multi-agent 优点）：
- 端点只调 ``enqueue``（同步快返回），不碰任何 LLM/DB 写入，主请求零阻塞。
- 消费者（``consume_loop`` / 独立 worker）持有自己的 session 与 provider 实例，
  与主对话进程物理隔离：错误不污染主服务、模型可异构（未来指向小模型）、可水平扩展。
- 写入全程异常降级：失败只丢本轮记忆丰富度，绝不阻断主对话流。

阶段 1 轻量优化已落地：``provider_factory`` 默认 ``get_lightweight_provider()``
（指向 VOLCENGINE_LIGHTWEIGHT_MODEL，留空回退主模型），使记忆抽取/摘要降成本，
且无需改动任何业务 job 逻辑。
"""
from __future__ import annotations

import asyncio
import logging
from typing import Callable, Optional

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.agents.memory_agent.extract import (
    apply_extractions,
    extract_memories,
    should_extract_memory,
)
from app.agents.memory_agent.queue import (
    InProcessQueue,
    MemoryJob,
    MemoryQueue,
)
from app.core.db import SessionLocal
from app.models import Memory
from app.services.llm import get_lightweight_provider

logger = logging.getLogger("starward.memory_agent")


class MemoryAgent:
    def __init__(
        self,
        queue: Optional[MemoryQueue] = None,
        provider_factory: Callable[[], object] = get_lightweight_provider,
        session_factory=SessionLocal,
    ) -> None:
        self.queue: MemoryQueue = queue or InProcessQueue()
        self.provider_factory = provider_factory
        self.session_factory = session_factory
        self._consumer_task: Optional[asyncio.Task] = None

    # ── 生产者侧（端点调用，快返回）────────────────────────────
    def enqueue(
        self,
        user_id: int,
        conversation_id: Optional[int],
        user_text: str,
        assistant_text: str,
        trace_id: Optional[str] = None,
    ) -> bool:
        """投递记忆沉淀任务，返回是否真投递（False=空输入或降频过滤）。

        端点只调本方法（快返回），不碰任何 LLM/DB 写入，主请求零阻塞。
        """
        if not user_text or not assistant_text:
            return False
        # L3 降频：无明显新事实的闲聊/确认不投递，避免无效 LLM 调用
        if not should_extract_memory(user_text, assistant_text):
            return False
        try:
            self.queue.enqueue(
                MemoryJob(
                    user_id=user_id,
                    conversation_id=conversation_id,
                    user_text=user_text,
                    assistant_text=assistant_text,
                    trace_id=trace_id,
                )
            )
            return True
        except Exception:
            logger.warning("enqueue memory job failed", exc_info=True)
            return False

    # ── 消费者侧（worker 调用）────────────────────────────────
    async def _run_job(self, job: MemoryJob) -> None:
        """L3 写入侧核心：抽取本轮稳定软事实 → 语义去重/更新 → 落库。

        异常静默降级，绝不阻断主对话流。
        """
        if not job.user_text or not job.assistant_text:
            return
        try:
            provider = self.provider_factory()
            async with self.session_factory() as db:
                existing = (
                    await db.execute(
                        select(Memory)
                        .where(Memory.user_id == job.user_id)
                        .order_by(
                            Memory.importance.desc(), Memory.last_reinforced_at.desc()
                        )
                        .limit(10)
                    )
                ).scalars().all()
                parsed = await extract_memories(
                    provider, job.user_text, job.assistant_text, existing, job.user_id,
                    conversation_id=job.conversation_id,
                )
                if not parsed:
                    return
                await apply_extractions(
                    db, job.user_id, job.conversation_id, parsed
                )
                await db.commit()
        except Exception:
            logger.warning("memory write pipeline failed", exc_info=True)

    async def _consume_one(self) -> None:
        """取一个任务并执行（测试/驱动用，便于确定性验证）。"""
        job = await self.queue.get()
        try:
            await self._run_job(job)
        finally:
            # 标记完成，使 queue.join() 能正确计数（优雅关闭前排空依赖它）。
            self.queue.task_done()

    async def consume_loop(self) -> None:
        """本进程常驻消费循环（InProcessQueue 模式，由 lifespan 起后台 task）。"""
        while True:
            await self._consume_one()

    def start_consumer(self) -> None:
        """FastAPI lifespan 启动：在本进程后台起消费协程（仅 InProcessQueue）。"""
        if self._consumer_task is None or self._consumer_task.done():
            self._consumer_task = asyncio.create_task(self.consume_loop())

    async def stop_consumer(self) -> None:
        if self._consumer_task is None:
            return
        # 优雅关闭：先排空队列（等现存任务处理完），再取消常驻消费循环。
        # 带超时保护，避免关闭阶段卡死；超时仍未处理完的任务静默丢弃
        # （仅损失本轮记忆丰富度，绝不阻断主服务）。
        try:
            await asyncio.wait_for(self.queue.join(), timeout=10)
        except asyncio.TimeoutError:
            logger.warning("memory queue drain timed out on shutdown, remaining jobs dropped")
        self._consumer_task.cancel()
        try:
            await self._consumer_task
        except asyncio.CancelledError:
            pass
        self._consumer_task = None

    def serve(self) -> None:
        """独立 worker 进程入口（``python -m app.agents.memory_agent.worker``）。

        InProcessQueue 模式下仅同进程任务可被消费（通常测试用）；生产请改用
        RQQueue + ``rq worker`` 进程以获进程级隔离。本方法阻塞运行消费循环。
        """
        asyncio.run(self.consume_loop())


_agent: Optional[MemoryAgent] = None


def get_memory_agent() -> MemoryAgent:
    """模块级单例（每个进程一份，类似 get_provider）。"""
    global _agent
    if _agent is None:
        _agent = MemoryAgent()
    return _agent


def enqueue_memory(
    user_id: int,
    conversation_id: Optional[int],
    user_text: str,
    assistant_text: str,
    trace_id: Optional[str] = None,
) -> None:
    """端点便捷入口：把本轮对话投递给 Memory Agent 异步沉淀。"""
    get_memory_agent().enqueue(
        user_id, conversation_id, user_text, assistant_text, trace_id
    )
