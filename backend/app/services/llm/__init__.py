"""LLM Provider 装配入口（P0.6）。

提供 ``get_provider()`` 单例工厂：使用火山方舟 doubao 推理。
密钥缺失时 ``available=False``，调用时抛 ``ProviderUnavailableError``，
由路由层 try/except 兜底返回友好提示。
"""
from app.services.llm.base import (
    LLMProvider,
    ProviderUnavailableError,
)
from app.services.llm.volcengine import VolcengineProvider

_PROVIDER: "LLMProvider | None" = None


def get_provider() -> LLMProvider:
    """返回当前生效的 provider（懒加载单例）。

    始终返回 VolcengineProvider；密钥缺失时 available=False，
    调用 chat 等方法会抛 ProviderUnavailableError，由路由层兜底。
    """
    global _PROVIDER
    if _PROVIDER is None:
        _PROVIDER = VolcengineProvider()
    return _PROVIDER


__all__ = [
    "get_provider",
    "LLMProvider",
    "VolcengineProvider",
    "ProviderUnavailableError",
]
