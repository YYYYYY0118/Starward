"""独立 Memory Agent worker 进程入口。

用法：
    python -m app.agents.memory_agent.worker

- 生产（物理隔离）：队列后端用 RQQueue（Redis broker），由 ``rq worker memory``
  进程消费；此时本文件的 ``run_job_remote`` 在 worker 进程内被 rq 调用。
- 演示/测试：默认 InProcessQueue，``serve()`` 在本进程阻塞消费（仅同进程 enqueue
  的任务会被消费，一般用于单测或本地手动验证）。
"""
from __future__ import annotations

import asyncio
import logging

from app.agents.memory_agent.agent import MemoryAgent
from app.agents.memory_agent.queue import MemoryJob

logger = logging.getLogger("starward.memory_agent")


async def run_job_remote(job: MemoryJob) -> None:
    """RQ 模式下的远程执行入口：在 worker 进程里跑单条任务。"""
    await MemoryAgent()._run_job(job)


def main() -> None:
    # 生产可在 settings 里按环境变量选择 RQQueue；此处演示默认后端。
    logger.info("starting memory agent worker (in-process queue)")
    MemoryAgent().serve()


if __name__ == "__main__":
    main()
