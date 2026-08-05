"""数据库连接与会话管理（异步）。

- Base：所有 ORM 模型的声明基类（P0.3 的模型 import 它）。
- engine：根据 settings.DATABASE_URL 自动选择 asyncpg（PG）或 aiosqlite（sqlite）。
- init_db：建表入口，在应用 lifespan 中调用，连库失败会直接暴露启动错误。
- get_db：FastAPI 依赖，按请求提供会话并保证释放。
"""
import os
import re
from collections.abc import AsyncGenerator

from sqlalchemy.ext.asyncio import (
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)
from sqlalchemy import text
from sqlalchemy.orm import DeclarativeBase

from app.core.config import settings

# backend 根目录（与 config._BACKEND_ROOT 同源）：用于把相对 sqlite 路径
# 解析为绝对路径，确保建库前父目录存在。
_BACKEND_ROOT = os.path.dirname(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
)


def _normalize_sqlite_url(url: str) -> str:
    """将相对 sqlite 路径解析为绝对路径并确保父目录存在。

    部署时若 WorkingDirectory 与预期不符、或 DB 父目录缺失/无写权限，
    create_all 会在启动时抛 ``unable to open database file`` 导致整个进程退出。
    此处提前 ``os.makedirs(parent, exist_ok=True)``，消除「目录不存在」这一类
    启动崩溃。（目录/文件写权限问题仍须在部署侧用 chown 修正。）
    """
    m = re.match(r"^sqlite(\+[a-z]+)?:///(.+)$", url)
    if not m:
        return url  # PostgreSQL 等非文件型 DB，原样返回
    db_path = m.group(2)
    if not os.path.isabs(db_path):
        db_path = os.path.join(_BACKEND_ROOT, db_path)
    db_path = os.path.abspath(db_path)
    parent = os.path.dirname(db_path)
    os.makedirs(parent, exist_ok=True)
    return f"sqlite{m.group(1) or ''}:///{db_path}"


_DB_URL = _normalize_sqlite_url(settings.DATABASE_URL)


class Base(DeclarativeBase):
    """所有 ORM 模型的基类。"""


engine: AsyncEngine = create_async_engine(
    _DB_URL,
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
        await _migrate_schema(conn)


async def _migrate_schema(conn) -> None:
    """SQLite 增量迁移：create_all 不会 ALTER 已存在的表，新增列需手动补。

    仅 sqlite 后端执行（PG 应走 Alembic；当前部署未启用 Alembic，非阻塞暂不支持）。
    幂等：先 PRAGMA 查列，缺失才 ALTER ADD COLUMN（SQLite 不支持 ADD COLUMN IF NOT EXISTS）。
    """
    if not _DB_URL.startswith("sqlite"):
        return
    cols = (await conn.execute(text("PRAGMA table_info(progress_records)"))).fetchall()
    existing = {row[1] for row in cols}
    if "source" not in existing:
        await conn.execute(
            text(
                "ALTER TABLE progress_records ADD COLUMN source VARCHAR(16) NOT NULL DEFAULT 'manual'"
            )
        )
