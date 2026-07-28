"""记忆任务队列抽象（生产者-消费者解耦）。

两种后端：
- ``InProcessQueue``：进程内 asyncio.Queue，零依赖。实现“逻辑解耦”，
  但不跨进程（非物理隔离）——开发/测试/单机快速模式用。
- ``RQQueue``：经 Redis broker 投递到独立 worker 进程（物理隔离），
  需 ``pip install redis rq``，生产模式用。

迁移到 RQ 时，业务 job（``MemoryJob``）与 ``MemoryAgent._run_job`` 不变，
只把 queue 后端从 ``InProcessQueue`` 换成 ``RQQueue``，即可获得进程级隔离、
重试、死信队列等能力。
"""
from __future__ import annotations

import asyncio
import logging
from abc import ABC, abstractmethod
from dataclasses import dataclass
from typing import Optional

logger = logging.getLogger("starward.memory_agent")


@dataclass
class MemoryJob:
    """一条记忆沉淀任务。"""

    user_id: int
    conversation_id: Optional[int]
    user_text: str
    assistant_text: str
    trace_id: Optional[str] = None  # 透传 goalkeeper_trace_id 做跨进程追踪


class MemoryQueue(ABC):
    """队列抽象：生产者 enqueue（同步快返回），消费者 await get。"""

    @abstractmethod
    def enqueue(self, job: MemoryJob) -> None:
        """投递任务，必须同步快返回，绝不阻塞调用方。"""

    @abstractmethod
    async def get(self) -> MemoryJob:
        """阻塞取出一个任务（消费者协程调用）。"""

    def task_done(self) -> None:
        """标记当前任务处理完成（供 join 计数）。默认空实现，远端/无界队列无需。"""

    async def join(self) -> None:
        """阻塞至所有已入队任务处理完。默认空实现，远端/无界队列无需。"""


# 进程内队列默认上限：记忆写入尖峰（高流量 / LLM 变慢）时兜住内存，
# 超出则 enqueue 降级丢单条并告警。可按需调大或经配置覆盖。
DEFAULT_MAXSIZE = 1000


class InProcessQueue(MemoryQueue):
    """进程内队列：开发/测试/单机模式。零依赖，但任务只在本进程内流转。

    ``maxsize`` 给队列设上限，避免记忆写入尖峰（高流量 / LLM 变慢）时无限增长
    撑爆内存；满时 ``enqueue`` 降级丢弃单条任务并告警（不阻塞生产者，符合
    “同步快返回”契约）。
    """

    def __init__(self, maxsize: int = DEFAULT_MAXSIZE) -> None:
        self._maxsize = maxsize
        self._q: asyncio.Queue[MemoryJob] = asyncio.Queue(maxsize=maxsize)

    def enqueue(self, job: MemoryJob) -> None:
        try:
            self._q.put_nowait(job)
        except asyncio.QueueFull:
            # 背压降级：丢单条记忆（仅损失本轮丰富度），绝不阻塞主请求。
            logger.warning(
                "memory in-process queue full (maxsize=%d), drop job user_id=%s",
                self._maxsize, job.user_id,
            )

    async def get(self) -> MemoryJob:
        return await self._q.get()

    def task_done(self) -> None:
        self._q.task_done()

    async def join(self) -> None:
        await self._q.join()


DEFAULT_REDIS_URL = "redis://localhost:6379/0"


class RQQueue(MemoryQueue):
    """生产队列：任务经 Redis 投递到独立 worker 进程。

    懒导入 redis/rq，import 本类不会触发第三方依赖；只有实例化才需要。
    消费者侧由 ``rq worker`` 进程接管（消费 ``run_job_remote``），本进程无需 get。
    """

    def __init__(self, name: str = "memory", redis_url: str = DEFAULT_REDIS_URL) -> None:
        from redis import Redis
        from rq import Queue

        self._q: "Queue" = Queue(name, connection=Redis.from_url(redis_url))

    def enqueue(self, job: MemoryJob) -> None:
        # 远程执行：worker 进程里调 run_job_remote 跑 MemoryAgent._run_job
        from app.agents.memory_agent.worker import run_job_remote

        self._q.enqueue(run_job_remote, job)

    async def get(self) -> MemoryJob:
        raise NotImplementedError("RQQueue 由 rq worker 进程消费，无需本进程 get")
