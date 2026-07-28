"""进度记录路由测试（Task #98）：POST upsert + GET 历史 + 校验。

覆盖：
- 创建 / 同日同键 upsert 覆盖（同 id、库内仅一条）
- 目标级（无 kr/m）与里程碑级（不同 kr）互不覆盖
- progress 越界 → 422；坏日期 → 400；未知目标 → 404
- GET 按日期区间过滤
"""
from datetime import date


def _create_long_goal(client, auth_headers):
    resp = client.post(
        "/api/goals",
        headers=auth_headers,
        json={
            "title": "雅思7.0",
            "type": "long",
            "krs": [{"title": "总分", "milestones": [{"title": "报名"}]}],
        },
    )
    return resp.json()["id"]


def test_record_progress_creates(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 0, "milestoneIndex": 0, "progress": 40, "note": "今天跟读了"},
    )
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["progress"] == 40
    assert body["krIndex"] == 0
    assert body["milestoneIndex"] == 0
    assert body["note"] == "今天跟读了"
    assert body["date"] == date.today().isoformat()


def test_record_progress_upsert_same_day(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    r1 = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 0, "milestoneIndex": 0, "progress": 30},
    )
    assert r1.status_code == 201
    r2 = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 0, "milestoneIndex": 0, "progress": 70},
    )
    assert r2.status_code == 201
    # 同日同键 upsert → 同 id，库内仅一条
    assert r2.json()["id"] == r1.json()["id"]
    assert r2.json()["progress"] == 70
    lst = client.get(f"/api/goals/{gid}/progress", headers=auth_headers)
    assert len(lst.json()) == 1


def test_record_progress_goal_level_and_milestone_separate(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    goal_lvl = client.post(
        f"/api/goals/{gid}/progress", headers=auth_headers, json={"progress": 10}
    )
    assert goal_lvl.status_code == 201
    assert goal_lvl.json()["krIndex"] is None
    # 不同 kr 索引不互相覆盖
    client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 1, "progress": 50},
    )
    lst = client.get(f"/api/goals/{gid}/progress", headers=auth_headers)
    assert len(lst.json()) == 2


def test_record_progress_validation_range(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    bad = client.post(
        f"/api/goals/{gid}/progress", headers=auth_headers, json={"progress": 150}
    )
    assert bad.status_code == 422
    missing = client.post(f"/api/goals/{gid}/progress", headers=auth_headers, json={})
    assert missing.status_code == 422


def test_record_progress_bad_date(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"progress": 50, "date": "2026/07/28"},
    )
    assert resp.status_code == 400


def test_record_progress_negative_index(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": -1, "progress": 50},
    )
    assert resp.status_code == 400


def test_record_progress_unknown_goal_404(client, auth_headers):
    resp = client.post(
        "/api/goals/99999/progress", headers=auth_headers, json={"progress": 50}
    )
    assert resp.status_code == 404


def test_list_progress_filters_by_date(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"progress": 30, "date": "2026-07-20"},
    )
    client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"progress": 60, "date": "2026-07-28"},
    )
    recent = client.get(
        f"/api/goals/{gid}/progress?dateFrom=2026-07-25", headers=auth_headers
    )
    assert recent.status_code == 200
    rows = recent.json()
    assert len(rows) == 1
    assert rows[0]["progress"] == 60
