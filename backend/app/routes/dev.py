"""开发期端点（P0.5 起）：种子数据 + LLM provider 诊断。

属开发辅助，受 api/__init__.py 的 ENVIRONMENT 开关控制（生产环境不挂载）。
"""
from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.db import get_db
from app.core.seed import seed_demo_data
from app.models import User
from app.services.llm import get_provider

router = APIRouter(prefix="/dev", tags=["dev"])


@router.post("/seed")
async def seed(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
):
    return await seed_demo_data(current_user, db)


@router.get("/llm-status")
async def llm_status(current_user: User = Depends(get_current_user)):
    """诊断当前生效的 LLM provider 装配（mock / volcengine）。"""
    p = get_provider()
    return {"provider": p.name, "model": p.model, "available": p.available}
