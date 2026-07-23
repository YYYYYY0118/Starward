"""目标路由测试（P1）：聚焦 SRS 契约——短期目标不含里程碑。

验证 POST /api/goals 对 milestones 的处理：
- short 目标：忽略越界传入的 milestones（DB 中不落里程碑）
- long 目标：正常落里程碑
"""
def test_create_short_goal_ignores_milestones(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "写完周报",
            "type": "short",
            "dueDays": 3,
            "milestones": [{"title": "列提纲"}],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["type"] == "short"
    assert body["milestones"] == []


def test_create_long_goal_keeps_milestones(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "雅思7.0",
            "type": "long",
            "milestones": [{"title": "报名考试"}],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["type"] == "long"
    assert len(body["milestones"]) == 1
    assert body["milestones"][0]["title"] == "报名考试"
