"""应用配置。

通过 pydantic-settings 从环境变量 / .env 读取，所有配置集中在此。
双库支持：DATABASE_URL 默认 sqlite（开发/沙箱兜底），配置为
postgresql+asyncpg://... 时自动切换为 PostgreSQL（asyncpg 驱动）。
"""
from functools import lru_cache
from typing import List

from pydantic import model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# 开发占位默认值：生产环境若未覆盖，启动即失败（fail-fast），避免静默使用弱密钥
_DEV_JWT_SECRET_DEFAULT = "dev-secret-change-me-please-override-in-prod-32b"


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    # 应用
    PROJECT_NAME: str = "GoalKeeper API"
    API_V1_PREFIX: str = "/api"
    # 运行环境：development（默认，挂载 dev 路由与 /db-check）/ production（移除开发辅助端点）
    ENVIRONMENT: str = "development"

    # 数据库：默认 sqlite 兜底，便于无 PG 环境直接连库验证
    DATABASE_URL: str = "sqlite+aiosqlite:///./goalkeeper.db"
    DB_ECHO: bool = False

    # JWT（P0.4 鉴权使用，此处先定义）
    # 开发默认占位，长度满足 HS256 推荐下限；生产须用强随机覆盖（见 .env.example）
    JWT_SECRET: str = _DEV_JWT_SECRET_DEFAULT
    JWT_ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60 * 24 * 30  # 30 天

    # CORS：供鸿蒙前端 HttpGoalRepository 联调；逗号分隔
    CORS_ORIGINS: List[str] = ["http://localhost:8000", "http://127.0.0.1:8000"]

    # 火山方舟（P0.6 接入 LLM）。API Key 不在此硬编码，请通过 .env 的
    # VOLCENGINE_API_KEY 注入；未配置时 available=False，调用会抛
    # ProviderUnavailableError，由路由层兜底返回友好提示。
    VOLCENGINE_API_KEY: str = ""
    VOLCENGINE_BASE_URL: str = "https://ark.cn-beijing.volces.com/api/v3"
    # 火山方舟模型/接入点 ID（doubao 系列，或你在方舟开通的 endpoint 如 ep-xxxx）。
    # 注意：不要填其他厂商模型名（如智谱 glm-*），方舟不认会导致调用失败。
    VOLCENGINE_MODEL: str = ""

    @model_validator(mode="after")
    def _enforce_production_secrets(self) -> "Settings":
        """生产环境下强制校验密钥安全性（fail-fast）。

        开发/测试环境保持宽松（默认占位可用，便于无 .env 直接跑）；
        一旦 ENVIRONMENT=production，JWT_SECRET 必须被强随机值覆盖，
        否则启动直接抛错，杜绝静默使用可预测的开发密钥导致 token 伪造。
        """
        if self.ENVIRONMENT.strip().lower() == "production":
            secret = self.JWT_SECRET or ""
            if secret == _DEV_JWT_SECRET_DEFAULT or not secret.strip():
                raise ValueError(
                    "生产环境未覆盖 JWT_SECRET：仍为开发默认占位值或为空。"
                    "请在 .env / 环境变量中设置强随机 JWT_SECRET 后再启动。"
                )
            if len(secret) < 32:
                raise ValueError(
                    f"生产环境 JWT_SECRET 过短（{len(secret)} < 32 字节）。"
                    "HS256 建议至少 32 字节，请改用更长的强随机密钥。"
                )
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()


settings = get_settings()
