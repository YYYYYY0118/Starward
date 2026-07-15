"""LLM Provider 装配入口（P0.6）。

提供 ``get_provider()`` 单例工厂：有火山方舟密钥用真模型，否则降级 Mock。
P2 接入真实推理后，编排层直接 ``from app.services.llm import get_provider`` 即可。
"""
from app.core.config import settings
from app.services.llm.base import (
    LLMProvider,
    MockProvider,
    ProviderUnavailableError,
)
from app.services.llm.volcengine import VolcengineProvider

_PROVIDER: "LLMProvider | None" = None


def get_provider() -> LLMProvider:
    """返回当前生效的 provider（懒加载单例）。

    有火山方舟密钥 -> VolcengineProvider；否则 -> MockProvider 兜底。
    """
    global _PROVIDER
    if _PROVIDER is None:
        ve = VolcengineProvider()
        _PROVIDER = ve if ve.available else MockProvider()
    return _PROVIDER


__all__ = [
    "get_provider",
    "LLMProvider",
    "MockProvider",
    "VolcengineProvider",
    "ProviderUnavailableError",
]
