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
    rec = body["record"]
    assert rec["progress"] == 40
    assert rec["krIndex"] == 0
    assert rec["milestoneIndex"] == 0
    assert rec["note"] == "今天跟读了"
    assert rec["date"] == date.today().isoformat()
    # 方案 Y：默认 source=manual，响应回带更新后的 goal 供前端写回即拿真相
    assert rec["source"] == "manual"
    assert body["goal"]["id"] == gid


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
    assert r2.json()["record"]["id"] == r1.json()["record"]["id"]
    assert r2.json()["record"]["progress"] == 70
    lst = client.get(f"/api/goals/{gid}/progress", headers=auth_headers)
    assert len(lst.json()) == 1


def test_record_progress_goal_level_and_milestone_separate(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    goal_lvl = client.post(
        f"/api/goals/{gid}/progress", headers=auth_headers, json={"progress": 10}
    )
    assert goal_lvl.status_code == 201
    assert goal_lvl.json()["record"]["krIndex"] is None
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


def test_record_progress_writes_back_to_goal_krs(client, auth_headers):
    """Task#101：里程碑级写入回写 Goal.krs，重拉目标时拖动值不丢（不再被旧 JSON 覆盖）。"""
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 0, "milestoneIndex": 0, "progress": 68},
    )
    assert resp.status_code == 201, resp.text

    got = client.get(f"/api/goals/{gid}", headers=auth_headers)
    assert got.status_code == 200
    body = got.json()
    m0 = body["krs"][0]["milestones"][0]
    assert m0["progress"] == 68
    assert m0["status"] == "active"
    # 单一里程碑：整体进度 = 该里程碑进度（与前端 computePlanProgress 口径一致）
    assert body["progress"] == 68


def test_record_progress_100_sets_done_and_full(client, auth_headers):
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 0, "milestoneIndex": 0, "progress": 100},
    )
    assert resp.status_code == 201, resp.text
    got = client.get(f"/api/goals/{gid}", headers=auth_headers)
    m0 = got.json()["krs"][0]["milestones"][0]
    assert m0["progress"] == 100
    assert m0["status"] == "done"
    assert got.json()["progress"] == 100


def test_record_progress_goal_level_does_not_mutate_milestone(client, auth_headers):
    """目标级写入（无 kr/m）只落 ProgressRecord，不得污染里程碑当前进度。"""
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress", headers=auth_headers, json={"progress": 10}
    )
    assert resp.status_code == 201
    got = client.get(f"/api/goals/{gid}", headers=auth_headers)
    # 里程碑进度仍为空（未被 10 污染）；status 保持创建时的默认 todo
    m0 = got.json()["krs"][0]["milestones"][0]
    assert m0.get("progress") is None
    assert m0["status"] == "todo"


def test_record_progress_source_checkin_and_goal_echo(client, auth_headers):
    """方案 Y：source 标记进度来源并落库；响应携带回写后的 goal（含 krs 进度）。

    前端据此用服务端确认值直接回填本地，根治「乐观改本地 + 重拉快照覆盖」回退（#131）。
    """
    gid = _create_long_goal(client, auth_headers)
    resp = client.post(
        f"/api/goals/{gid}/progress",
        headers=auth_headers,
        json={"krIndex": 0, "milestoneIndex": 0, "progress": 68, "source": "checkin"},
    )
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["record"]["source"] == "checkin"
    # 响应 goal 已含回写的里程碑进度（前端直接回填，不再依赖二次拉取）
    m0 = body["goal"]["krs"][0]["milestones"][0]
    assert m0["progress"] == 68
    assert m0["status"] == "active"
    assert body["goal"]["progress"] == 68
