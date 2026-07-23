"""DeepSeek 官方 API Provider（P0.6）。

继承 OpenAICompatibleProvider（OpenAI 兼容协议），**直连** ``api.deepseek.com``，
配置来自 ``settings.DEEPSEEK_*``。

模型选型建议：
- 主模型推荐 ``deepseek-chat``（V3）：通用对话强、支持 Function Calling、
  便宜、快，契合本项目「对话即建目标」的 tool-use 硬依赖与陪伴场景。
- ``deepseek-reasoner``（R1）为推理模型：原生 tool-use 弱于 V3，延迟高，
  且 reasoning_content 流前端暂未渲染，不建议作主对话模型。
"""
from typing import Optional

from app.core.config import settings
from app.services.llm.openai_compatible import OpenAICompatibleProvider


class DeepSeekProvider(OpenAICompatibleProvider):
    """DeepSeek 官方 API 提供方（OpenAI 兼容协议，直连）。"""

    def __init__(self, model: Optional[str] = None) -> None:
        super().__init__(
            api_key=settings.DEEPSEEK_API_KEY,
            base_url=settings.DEEPSEEK_BASE_URL,
            model=model or settings.DEEPSEEK_MODEL,
            name="DeepSeek",
        )
