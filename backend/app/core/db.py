"""数据库连接与会话管理（异步）。

- Base：所有 ORM 模型的声明基类（P0.3 的模型 import 它）。
- engine：根据 settings.DATABASE_URL 自动选择 asyncpg（PG）或 aiosqlite（sqlite）。
- init_db：建表入口，在应用 lifespan 中调用，连库失败会直接暴露启动错误。
- get_db：FastAPI 依赖，按请求提供会话并保证释放。
"""
from collections.abc import AsyncGenerator

from sqlalchemy.ext.asyncio import (
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)
from sqlalchemy.orm import DeclarativeBase

from app.core.config import settings


class Base(DeclarativeBase):
    """所有 ORM 模型的基类。"""


engine: AsyncEngine = create_async_engine(
    settings.DATABASE_URL,
    echo=settings.DB_ECHO,
    future=True,
    pool_pre_ping=True,
)

SessionLocal: async_sessionmaker[AsyncSession] = async_sessionmaker(
    engine,
    class_=AsyncSession,
    expire_on_commit=False,
    autoflush=False,
)


async def get_db() -> AsyncGenerator[AsyncSession, None]:
    """FastAPI 依赖：按请求提供会话，退出时自动关闭。"""
    async with SessionLocal() as session:
        yield session


async def init_db() -> None:
    """建表入口。

    延迟导入模型，确保它们在 create_all 之前注册到 Base.metadata
    （避免在模块顶层与 models 形成循环导入）。
    """
    from app import models  # noqa: F401

    async with engine.begin() as conn:
        await conn.run_sync(Base.metadata.create_all)
