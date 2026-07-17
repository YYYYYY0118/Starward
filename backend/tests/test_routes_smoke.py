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
