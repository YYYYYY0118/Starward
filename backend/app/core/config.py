"""应用配置。

通过 pydantic-settings 从环境变量 / .env 读取，所有配置集中在此。
双库支持：DATABASE_URL 默认 sqlite（开发/沙箱兜底），配置为
postgresql+asyncpg://... 时自动切换为 PostgreSQL（asyncpg 驱动）。
"""
import os
from functools import lru_cache
from typing import List

from pydantic import model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# 开发占位默认值：生产环境若未覆盖，启动即失败（fail-fast），避免静默使用弱密钥
_DEV_JWT_SECRET_DEFAULT = "dev-secret-change-me-please-override-in-prod-32b"
# CORS 开发态默认来源（仅本机联调）。生产须显式覆盖，否则启动 fail-fast。
_DEV_CORS_DEFAULT = ["http://localhost:8000", "http://127.0.0.1:8000"]
# 上下文压缩（Q39）默认 token 预算；生产可通过 .env 的 CHAT_CONTEXT_MAX_TOKENS 覆盖
_DEFAULT_CHAT_CONTEXT_MAX_TOKENS = 3000

# backend 根目录（.env 所在）：用 __file__ 推导，避免 pydantic-settings 的
# env_file 相对「进程启动 cwd」解析导致跨目录启动读不到 .env 的问题。
_BACKEND_ROOT = os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
)


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=os.path.join(_BACKEND_ROOT, ".env"),
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    # 应用
    PROJECT_NAME: str = "Starward API"
    API_V1_PREFIX: str = "/api"
    # 运行环境：development（默认，挂载 dev 路由与 /db-check）/ production（移除开发辅助端点）
    ENVIRONMENT: str = "development"

    # 数据库：默认 sqlite 兜底，便于无 PG 环境直接连库验证
    DATABASE_URL: str = "sqlite+aiosqlite:///./starward.db"
    DB_ECHO: bool = False

    # JWT（P0.4 鉴权使用，此处先定义）
    # 开发默认占位，长度满足 HS256 推荐下限；生产须用强随机覆盖（见 .env.example）
    JWT_SECRET: str = _DEV_JWT_SECRET_DEFAULT
    JWT_ALGORITHM: str = "HS256"
    ACCESS_TOKEN_EXPIRE_MINUTES: int = 60 * 24 * 30  # 30 天

    # CORS：供浏览器类前端跨域联调使用（鸿蒙原生 App 实际不走 CORS，此项仅对 Web 前端生效）。
    # 此处为逗号分隔原始串——本版本 pydantic-settings 对 List 类型强制要求 JSON，
    # 故用 str 字段 + 显式 split 更契合 .env 书写习惯。
    # 默认开发态 localhost；生产须通过 .env 覆盖为真实前端域名，
    # 或显式置空（CORS_ORIGINS=）表示无需浏览器跨域。
    CORS_ORIGINS: str = "http://localhost:8000,http://127.0.0.1:8000"

    # 账号体系（F11）：华为一键登录 + 短信验证码登录。
    # 以下均为空字符串即「未配置」——后端进入 dev mock 模式（短信不发真实短信，
    # 华为登录直接返回明确未配置错误），便于无外部凭证时也能联调账号链路。
    HUAWEI_CLIENT_ID: str = ""
    HUAWEI_CLIENT_SECRET: str = ""
    # OAuth2 redirect_uri：Account Kit 标准登录授权码流程中，AGC 与后端换 token 必须一致。
    # App 内登录不会实际回调该 URL，但华为 OAuth 服务器会校验字符串匹配。
    HUAWEI_REDIRECT_URI: str = "https://com.starward.app/auth/callback"
    HUAWEI_TOKEN_URL: str = "https://oauth-login.cloud.huawei.com/oauth2/v3/token"
    SMS_API_KEY: str = ""
    SMS_API_SECRET: str = ""
    SMS_SIGN_NAME: str = ""
    SMS_TEMPLATE_CODE: str = ""
    SMS_ENDPOINT: str = ""

    @property
    def cors_origins(self) -> List[str]:
        """解析后的 CORS 来源列表，供 main.py 的 CORSMiddleware 使用。"""
        raw = (self.CORS_ORIGINS or "").strip()
        return [o.strip() for o in raw.split(",") if o.strip()]

    # 火山方舟（P0.6 接入 LLM）。API Key 不在此硬编码，请通过 .env 的
    # VOLCENGINE_API_KEY 注入；未配置时 available=False，调用会抛
    # ProviderUnavailableError，由路由层兜底返回友好提示。
    VOLCENGINE_API_KEY: str = ""
    VOLCENGINE_BASE_URL: str = "https://ark.cn-beijing.volces.com/api/v3"
    # 火山方舟模型/接入点 ID（doubao 系列，或你在方舟开通的 endpoint 如 ep-xxxx）。
    # 注意：不要填其他厂商模型名（如智谱 glm-*），方舟不认会导致调用失败。
    VOLCENGINE_MODEL: str = ""
    # 轻量模型（记忆抽取/摘要等旁路任务用，降成本）。留空则回退到 VOLCENGINE_MODEL。
    VOLCENGINE_LIGHTWEIGHT_MODEL: str = ""

    # LLM 厂商选择：volcengine（火山方舟，默认）/ deepseek（官方 API 直连）。
    # llm/__init__.py 的工厂按此值装配对应 Provider（见 get_provider）。
    LLM_PROVIDER: str = "volcengine"
    # DeepSeek 官方 API（直连，可选）。启用：LLM_PROVIDER=deepseek 并填入下方 key。
    # 主模型建议 deepseek-chat（V3，支持 Function Calling）；
    # deepseek-reasoner（R1）为推理模型，tool-use 可靠性弱于 V3、延迟高，
    # 且其 reasoning_content 流前端暂未渲染，不建议作主对话模型。
    DEEPSEEK_API_KEY: str = ""
    DEEPSEEK_BASE_URL: str = "https://api.deepseek.com"
    DEEPSEEK_MODEL: str = ""
    # 轻量模型（记忆抽取/摘要等旁路任务用，降成本）。留空则回退到 DEEPSEEK_MODEL。
    DEEPSEEK_LIGHTWEIGHT_MODEL: str = ""

    # 方案 1（LLM 扇出优化）：主流式合并能力意图，省去流后第二轮 Function Calling。
    # 默认关闭 —— 关闭时 chat_stream 行为与历史完全一致（流后仍由前端发 /api/chat/capabilities）。
    # 开启后：chat_stream 在主流式里透传 tools，流末直接 run_streaming 编排并下发 capabilities 块，
    # 前端不再发第二轮 HTTP + 第二轮 LLM。出问题秒切回（旧 /api/chat/capabilities 端点始终保留兜底）。
    LLM_MERGE_INTENT: bool = False

    # 上下文压缩（Q39，P0）：组装 LLM 上下文时按「估算 token」做确定性滑动窗口截断，
    # 防止长对话超出模型上下文窗口（爆窗 4xx）或无效烧钱。估算 token 超此阈值即压缩：
    # 保留 system + 一条「较早对话已省略」占位摘要 + 最近 6 轮(user/assistant) + 当前用户问题。
    # 仅作用于「发给 LLM 的上下文」，绝不改动持久化进 DB 的原始消息（历史完整性不受影响）。
    CHAT_CONTEXT_MAX_TOKENS: int = _DEFAULT_CHAT_CONTEXT_MAX_TOKENS

    @model_validator(mode="after")
    def _enforce_production_config(self) -> "Settings":
        """生产环境配置安全门禁（fail-fast）。

        开发/测试环境保持宽松（默认占位可用，便于无 .env 直接跑）；
        一旦 ENVIRONMENT=production，强制校验：
        1) JWT_SECRET 必须为强随机覆盖值，杜绝可预测开发密钥导致 token 伪造；
        2) CORS_ORIGINS 必须显式配置——不得仍是开发默认 localhost、
           不得含 '*'（与 allow_credentials=True 冲突，存在凭据泄露/CSRF 风险）、
           不得含 localhost/127.0.0.1/null/空串等开发或非法来源。
           若确无浏览器跨域需求（如纯鸿蒙原生 App），可显式置空（CORS_ORIGINS=）。
        """
        if self.ENVIRONMENT.strip().lower() != "production":
            return self

        # --- 1. JWT 密钥 ---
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

        # --- 2. CORS 来源限定 ---
        origins = self.cors_origins
        if origins == _DEV_CORS_DEFAULT:
            raise ValueError(
                "生产环境未配置 CORS_ORIGINS：仍使用开发默认 localhost。"
                "请在 .env 设置真实前端域名（逗号分隔），"
                "或显式置空（CORS_ORIGINS=）表示无浏览器跨域需求。"
            )
        for o in origins:
            if o == "*":
                raise ValueError(
                    "生产环境 CORS_ORIGINS 不能含 '*'（与 allow_credentials=True 冲突，存在凭据泄露/CSRF 风险）。"
                )
            if o == "null" or o.startswith("http://localhost") or o.startswith("http://127.0.0.1"):
                raise ValueError(f"生产环境 CORS_ORIGINS 含开发/非法来源：{o}")
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()


settings = get_settings()
