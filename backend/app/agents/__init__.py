"""多 Agent 子包。

当前落地 Memory/Reflector Agent（F12 记忆内核的写入侧），把 L2/L3 记忆维护
从主对话进程里物理搬出，通过队列与主 Agent 解耦，支持独立 worker 进程运行。
"""
