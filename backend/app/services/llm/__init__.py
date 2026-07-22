"""LLM Provider 装配入口（P0.6）。

提供 ``get_provider()`` 单例工厂：使用火山方舟 doubao 推理。
密钥缺失时 ``available=False``，调用时抛 ``ProviderUnavailableError``，
由路由层 try/except 兜底返回友好提示。
"""
from app.core.config import settings
from app.services.llm.base import (
    LLMProvider,
    ProviderUnavailableError,
)
from app.services.llm.volcengine import VolcengineProvider

_PROVIDER: "LLMProvider | None" = None
_LIGHTWEIGHT_PROVIDER: "LLMProvider | None" = None


def get_provider() -> LLMProvider:
    """返回当前生效的 provider（懒加载单例）。

    始终返回 VolcengineProvider；密钥缺失时 available=False，
    调用 chat 等方法会抛 ProviderUnavailableError，由路由层兜底。
    """
    global _PROVIDER
    if _PROVIDER is None:
        _PROVIDER = VolcengineProvider()
    return _PROVIDER


def get_lightweight_provider() -> LLMProvider:
    """记忆抽取/摘要等旁路任务用的轻量 provider（懒加载单例）。

    指向 ``VOLCENGINE_LIGHTWEIGHT_MODEL``；留空时回退到主模型，
    行为与 ``get_provider`` 一致（零风险切换）。记忆 Agent 默认使用它降成本。
    """
    global _LIGHTWEIGHT_PROVIDER
    if _LIGHTWEIGHT_PROVIDER is None:
        _LIGHTWEIGHT_PROVIDER = VolcengineProvider(
            model=settings.VOLCENGINE_LIGHTWEIGHT_MODEL or None
        )
    return _LIGHTWEIGHT_PROVIDER


__all__ = [
    "get_provider",
    "get_lightweight_provider",
    "LLMProvider",
    "VolcengineProvider",
    "ProviderUnavailableError",
]
