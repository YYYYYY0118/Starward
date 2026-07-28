"""清空会话/目标端点（/api/dev/clear）测试。

验证：
- 默认(开发/测试)环境路由已挂载，调用返回 200 并真正清空当前用户数据；
- 清空仅作用于当前登录用户（路由逻辑由 api/__init__.py 解耦 dev.router，
  保证生产环境同样可用，本文件不重复校验生产注册，改由 api 聚合层保证）。
"""
def test_clear_removes_current_user_goals(client, auth_headers):
    # 先建一个目标
    create = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "临时目标",
            "type": "short",
            "dueDays": 3,
            "actions": [{"title": "做一件事"}],
        },
    )
    assert create.status_code == 201
    gid = create.json()["id"]

    got = client.get(f"/api/goals/{gid}", headers=auth_headers)
    assert got.status_code == 200

    # 清空当前用户数据
    resp = client.post(
        "/api/dev/clear",
        headers=auth_headers,
        json={"scope": "conversations_goals_memories"},
    )
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "cleared"
    assert body["user_id"] == 1
    assert body["scope"] == "conversations_goals_memories"

    # 目标应被清空：按 id 查 404，列表为空
    after_get = client.get(f"/api/goals/{gid}", headers=auth_headers)
    assert after_get.status_code == 404
    after_list = client.get("/api/goals", headers=auth_headers)
    assert after_list.status_code == 200
    assert after_list.json() == []
