"""API 路由聚合。"""
from fastapi import APIRouter

from app.core.config import settings
from app.routes import alerts, auth, badges, board, chat, dev, goals, park, reminder

api_router = APIRouter()
api_router.include_router(auth.router)
api_router.include_router(board.router)
api_router.include_router(chat.router)
api_router.include_router(goals.router)
api_router.include_router(park.router)
api_router.include_router(alerts.router)
api_router.include_router(badges.router)
api_router.include_router(reminder.router)

# 用户数据管理端点（清空会话/目标）：生产也需开放，独立于 dev-only 路由
api_router.include_router(dev.user_data_router)

# 开发辅助路由：仅非生产环境挂载（/api/dev/seed 会写入 demo 数据）
if settings.ENVIRONMENT != "production":
    api_router.include_router(dev.router)
