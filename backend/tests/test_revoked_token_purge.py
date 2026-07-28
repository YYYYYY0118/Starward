"""Q7：已过期吊销 token 清理逻辑测试。

直接调用 ``purge_expired_revoked_tokens``（不依赖 lifespan 的后台循环），
验证三类记录的取舍：过期删除、未来保留、exp=NULL 的永久吊销保留。
"""
import asyncio
from datetime import datetime

from sqlalchemy import select
from sqlalchemy.ext.asyncio import async_sessionmaker

from app.api.deps import purge_expired_revoked_tokens
from app.models import RevokedToken


def test_purge_expired_revoked_tokens(db_engine):
    """过期删、未来留、NULL（永久吊销）留。"""
    Session = async_sessionmaker(db_engine, expire_on_commit=False)

    async def _run():
        async with Session() as db:
            db.add_all([
                # 已过期：应删
                RevokedToken(jti="expired_jti", exp=datetime(2020, 1, 1)),
                # 未过期：应留
                RevokedToken(jti="future_jti", exp=datetime(2030, 1, 1)),
                # 永久吊销（旧 token 无 exp）：应留
                RevokedToken(jti="permanent_jti", exp=None),
            ])
            await db.commit()
            deleted = await purge_expired_revoked_tokens(db)
            rows = (await db.execute(select(RevokedToken.jti))).scalars().all()
            return deleted, set(rows)

    deleted, remaining = asyncio.run(_run())
    assert deleted == 1
    assert remaining == {"future_jti", "permanent_jti"}


def test_purge_no_expired_returns_zero(db_engine):
    """无任何过期记录时删除数为 0，且现有记录全部保留。"""
    Session = async_sessionmaker(db_engine, expire_on_commit=False)

    async def _run():
        async with Session() as db:
            db.add(RevokedToken(jti="keep_jti", exp=datetime(2030, 1, 1)))
            await db.commit()
            deleted = await purge_expired_revoked_tokens(db)
            rows = (await db.execute(select(RevokedToken.jti))).scalars().all()
            return deleted, set(rows)

    deleted, remaining = asyncio.run(_run())
    assert deleted == 0
    assert remaining == {"keep_jti"}
