"""火山方舟（doubao）Provider（P0.6）。

继承 OpenAICompatibleProvider（OpenAI 兼容协议），配置来自 ``settings.VOLCENGINE_*``。
密钥缺失时 ``available=False``，调用时抛 ``ProviderUnavailableError``，由路由层兜底返回友好提示。
"""
from typing import Optional

from app.core.config import settings
from app.services.llm.openai_compatible import OpenAICompatibleProvider


class VolcengineProvider(OpenAICompatibleProvider):
    """火山方舟 doubao 提供方（OpenAI 兼容协议）。"""

    def __init__(self, model: Optional[str] = None) -> None:
        super().__init__(
            api_key=settings.VOLCENGINE_API_KEY,
            base_url=settings.VOLCENGINE_BASE_URL,
            model=model or settings.VOLCENGINE_MODEL,
            name="Volcengine",
        )
