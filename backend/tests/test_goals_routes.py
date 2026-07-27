"""目标路由测试（P1）：聚焦新结构契约——long 用 krs、short 用 actions。

验证 POST /api/goals 对 krs / actions 的处理：
- short 目标：用 actions 行动清单，不产 krs
- long 目标：用 krs 关键结果树
"""
def test_create_short_goal_uses_actions(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "写完周报",
            "type": "short",
            "dueDays": 3,
            "actions": [{"title": "列提纲"}, {"title": "写正文"}],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["type"] == "short"
    assert len(body["actions"]) == 2
    assert body["actions"][0]["title"] == "列提纲"
    assert body["krs"] == []


def test_create_long_goal_uses_krs(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "雅思7.0",
            "type": "long",
            "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}],
        },
    )
    assert resp.status_code == 201
    body = resp.json()
    assert body["type"] == "long"
    assert len(body["krs"]) == 1
    assert body["krs"][0]["title"] == "总分"
    assert body["krs"][0]["milestones"][0]["title"] == "报名考试"


def test_get_and_update_goal_krs(client, auth_headers):
    create = client.post(
        "/api/goals",
        headers=auth_headers,
        json={"title": "雅思7.0", "type": "long",
              "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}]},
    )
    gid = create.json()["id"]

    # GET 应正常返回（覆盖 _get_owned_goal 路径，无 milestones 关系预加载）
    got = client.get(f"/api/goals/{gid}", headers=auth_headers)
    assert got.status_code == 200
    assert got.json()["krs"][0]["title"] == "总分"

    # PUT 更新 krs
    upd = client.put(
        f"/api/goals/{gid}",
        headers=auth_headers,
        json={"krs": [{"title": "口语", "milestones": [{"title": "每日跟读"}]}]},
    )
    assert upd.status_code == 200
    body = upd.json()
    assert body["krs"][0]["title"] == "口语"
    assert body["krs"][0]["milestones"][0]["title"] == "每日跟读"
