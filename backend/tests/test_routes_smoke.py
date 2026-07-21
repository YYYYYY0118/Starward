"""路由冒烟测试（P1）：受保护路由的鉴权拦截 + 一条 happy path。

验证：/api/board 未带 token -> 401；带合法 token -> 200 且返回结构对齐
前端 GoalRepository 契约（camelCase 顶层字段）。
"""
def test_board_requires_auth(client):
    resp = client.get("/api/board")
    assert resp.status_code == 401


def test_board_with_auth_returns_contract(client, auth_headers):
    resp = client.get("/api/board", headers=auth_headers)
    assert resp.status_code == 200
    body = resp.json()
    # GoalBoardSchema 顶层字段（camelCase 序列化）
    assert body["goals"] == []
    assert body["parkItems"] == []
    assert body["alerts"] == []
    assert body["allBadges"] == []
    assert body["reminderOptions"] == []


def test_weekly_review_requires_auth(client):
    resp = client.post("/api/chat/weekly-review")
    assert resp.status_code == 401


def test_weekly_review_generates_and_fallback(client, auth_headers):
    """无 LLM key 时走降级：基于真实（空）目标数据合成周报并落库，不造数。"""
    resp = client.post("/api/chat/weekly-review", headers=auth_headers)
    assert resp.status_code == 200
    body = resp.json()
    assert "id" in body and isinstance(body["id"], str)  # 项目约定：id 统一序列化为字符串
    assert body["weekStart"]  # 本周一 ISO 日期（camelCase 序列化）
    assert body["completionRate"] == 0.0  # 无目标，降级均值 0
    assert "目标" in body["summary"]


def test_get_weekly_report_after_generate(client, auth_headers):
    gen = client.post("/api/chat/weekly-review", headers=auth_headers)
    assert gen.status_code == 200
    rid = gen.json()["id"]
    resp = client.get("/api/chat/weekly-report", headers=auth_headers)
    assert resp.status_code == 200
    assert resp.json()["id"] == rid


def test_get_weekly_report_when_none(client, auth_headers):
    """未生成过周报时返回 null（空 body），前端据此判断是否展示。"""
    resp = client.get("/api/chat/weekly-report", headers=auth_headers)
    assert resp.status_code == 200
    assert resp.json() is None
