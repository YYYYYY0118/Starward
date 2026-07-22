"""Memory Agent：L3 语义记忆的异步写入侧（独立于主对话进程）。

公开入口：
- ``enqueue_memory(...)``   端点调用，快返回（enqueue 进队列）。
- ``get_memory_agent()``    单例，可注入 queue/provider/session 便于测试。
- ``MemoryJob`` / ``InProcessQueue`` / ``RQQueue``  队列抽象与两种后端。
"""
from app.agents.memory_agent.agent import (
    MemoryAgent,
    enqueue_memory,
    get_memory_agent,
)
from app.agents.memory_agent.queue import (
    InProcessQueue,
    MemoryJob,
    MemoryQueue,
    RQQueue,
)

__all__ = [
    "MemoryAgent",
    "enqueue_memory",
    "get_memory_agent",
    "MemoryJob",
    "MemoryQueue",
    "InProcessQueue",
    "RQQueue",
]
