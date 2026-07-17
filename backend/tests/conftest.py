import os
import sys

# 防 .env 误设 production 导致 import app 阶段即触发 fail-fast 门禁而崩溃
os.environ["ENVIRONMENT"] = "test"

# 让 `import app` 在 pytest 下可用：把 backend/ 加入 sys.path
_BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if _BACKEND not in sys.path:
    sys.path.insert(0, _BACKEND)


# ——— 以下为 A 方案测试地基（2026-07-17 新增）——
# 仅补充 fixture，不改动上方既有 sys.path 注入逻辑。
import asyncio
import pytest

from contextlib import asynccontextmanager

from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.ext.asyncio import create_async_engine, async_sessionmaker

from app.core.db import Base, get_db
from app.main import app
from app.core.security import create_access_token

# 跳过 lifespan 的真实 DB 连接（init_db 会连默认库），保持测试纯隔离
@asynccontextmanager
async def _noop_lifespan(app):
    yield


app.router.lifespan_context = _noop_lifespan


def _build_db(tmp_path):
    """同步引擎建表到临时文件库（表结构与 async 引擎通用），返回 async 连接串。"""
    db_file = tmp_path / "_test_goalkeeper.db"
    url = f"sqlite:///{db_file}"
    sync_engine = create_engine(url)
    Base.metadata.create_all(sync_engine)
    sync_engine.dispose()
    return f"sqlite+aiosqlite:///{db_file}"


@pytest.fixture
def db_engine(tmp_path):
    url = _build_db(tmp_path)
    engine = create_async_engine(url)
    yield engine
    asyncio.run(engine.dispose())


@pytest.fixture
def client(db_engine):
    """注入带 seed 用户的 async 测试 session，返回同步 TestClient。"""

    async def _override_get_db():
        Session = async_sessionmaker(db_engine, expire_on_commit=False)
        async with Session() as session:
            from app.models import User

            user = await session.get(User, 1)
            if user is None:
                session.add(User(id=1, device_id="test-device-001"))
                await session.commit()
            yield session

    app.dependency_overrides[get_db] = _override_get_db
    with TestClient(app) as c:
        yield c
    app.dependency_overrides.clear()


@pytest.fixture
def auth_headers():
    """为 id=1 的测试用户签发合法 Bearer token。"""
    token = create_access_token(user_id=1, device_id="test-device-001")
    return {"Authorization": f"Bearer {token}"}
