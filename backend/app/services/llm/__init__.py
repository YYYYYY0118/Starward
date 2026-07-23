"""LLM Provider 装配入口（P0.6）。

提供 get_provider() / get_lightweight_provider() 单例工厂：按 settings.LLM_PROVIDER
装配火山方舟（VolcengineProvider）或 DeepSeek 官方 API（DeepSeekProvider）。
密钥缺失时 available=False，调用时抛 ProviderUnavailableError，由路由层
try/except 兜底返回友好提示。
"""
import logging

from app.core.config import settings
from app.services.llm.base import (
    LLMProvider,
    ProviderUnavailableError,
)
from app.services.llm.volcengine import VolcengineProvider
from app.services.llm.deepseek import DeepSeekProvider

logger = logging.getLogger(__name__)

_PROVIDER: "LLMProvider | None" = None
_LIGHTWEIGHT_PROVIDER: "LLMProvider | None" = None


def _build_provider(kind: str) -> LLMProvider:
    """按 settings.LLM_PROVIDER 装配 provider。

    kind="main" 返回主对话 provider；kind="lightweight" 返回旁路轻量
    provider（用各厂商的 LIGHTWEIGHT_MODEL，留空则回退主模型）。
    """
    name = (settings.LLM_PROVIDER or "volcengine").lower()
    if name == "deepseek":
        lightweight_model = settings.DEEPSEEK_LIGHTWEIGHT_MODEL or None
        return DeepSeekProvider(
            model=lightweight_model if kind == "lightweight" else None
        )
    # 默认火山方舟
    lightweight_model = settings.VOLCENGINE_LIGHTWEIGHT_MODEL or None
    return VolcengineProvider(
        model=lightweight_model if kind == "lightweight" else None
    )


def get_provider() -> LLMProvider:
    """返回当前生效的主 provider（懒加载单例）。"""
    global _PROVIDER
    if _PROVIDER is None:
        _PROVIDER = _build_provider("main")
    return _PROVIDER


def get_lightweight_provider() -> LLMProvider:
    """返回旁路轻量 provider（懒加载单例）。

    指向各厂商的 LIGHTWEIGHT_MODEL；留空时回退到主模型，
    行为与 get_provider 一致（零风险切换）。记忆 Agent 默认使用它降成本。
    """
    global _LIGHTWEIGHT_PROVIDER
    if _LIGHTWEIGHT_PROVIDER is None:
        _LIGHTWEIGHT_PROVIDER = _build_provider("lightweight")
    return _LIGHTWEIGHT_PROVIDER


async def warmup_providers() -> None:
    """启动期鉴权探测：失效 key 直接标记 available=False，
    后续请求走路由层友好兜底（而非每次真实请求都拿 403）。
    best-effort：探测本身失败不影响应用启动。
    """
    for factory in (get_provider, get_lightweight_provider):
        try:
            await factory().warmup()
        except Exception:
            logger.warning(
                "provider warmup 失败（%s），跳过", factory.__name__, exc_info=True
            )


__all__ = [
    "get_provider",
    "get_lightweight_provider",
    "warmup_providers",
    "LLMProvider",
    "VolcengineProvider",
    "DeepSeekProvider",
    "ProviderUnavailableError",
]
