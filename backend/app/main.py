"""Starward 后端入口。

P0.5：挂载 /api 完整数据路由（鉴权 + 看板 + goals/park/alerts/badges/reminder + dev），
保留 /health 与 /db-check。
"""
import asyncio
import contextlib
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text

from app.api import api_router
from app.api.deps import _revoked_token_purge_loop
from app.core.config import settings
from app.core.db import engine, init_db
from app.agents.memory_agent import get_memory_agent
from app.services.llm import warmup_providers

# [CAP] 调试横幅：重启 uvicorn 时若看到此行，说明已加载带 timing 探针的新代码（调试期可删）。
print(">>> Starward backend loaded — [CAP] timing probes ACTIVE", flush=True)


@asynccontextmanager
async def lifespan(app: FastAPI):
    # 启动时连库并建表（失败会直接暴露，便于提前发现问题）
    await init_db()
    # 启动期 LLM 鉴权探测：失效 key 直接标记不可用，后续请求走友好兜底
    await warmup_providers()
    # 启动 Memory Agent 消费者：进程内队列后台消费记忆沉淀任务，不阻塞主请求
    get_memory_agent().start_consumer()
    # Q7：后台周期清理已过期吊销 token，避免 revoked_tokens 表无限增长
    purge_task = asyncio.create_task(_revoked_token_purge_loop())
    yield
    # 关闭时停止清理循环，避免悬挂后台任务
    purge_task.cancel()
    with contextlib.suppress(asyncio.CancelledError):
        await purge_task
    await get_memory_agent().stop_consumer()


app = FastAPI(
    title=settings.PROJECT_NAME,
    version="0.5.0",
    description="AI 原生个人目标守护应用 · 后端服务",
    lifespan=lifespan,
)

# 生产环境收紧 CORS：methods/headers 不再全开，仅放行实际使用的能力。
_is_prod = settings.ENVIRONMENT.strip().lower() == "production"
_cors_methods = ["*"] if not _is_prod else ["GET", "POST", "PUT", "DELETE", "OPTIONS"]
_cors_headers = ["*"] if not _is_prod else ["Authorization", "Content-Type"]

app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_credentials=True,
    allow_methods=_cors_methods,
    allow_headers=_cors_headers,
)


@app.get("/health", tags=["meta"])
async def health() -> dict:
    """存活探针：供本地联调与未来健康检查使用。"""
    return {"status": "ok", "version": "0.5.0"}


# 开发期连库校验端点：仅非生产环境注册（暴露 DB scheme，生产应移除）
if settings.ENVIRONMENT != "production":
    @app.get("/db-check", tags=["meta"])
    async def db_check() -> dict:
        """开发期连库校验：执行 SELECT 1，验证数据库可达。"""
        async with engine.connect() as conn:
            await conn.execute(text("SELECT 1"))
        scheme = settings.DATABASE_URL.split("://")[0]
        return {"db": "connected", "scheme": scheme}


app.include_router(api_router, prefix=settings.API_V1_PREFIX)
