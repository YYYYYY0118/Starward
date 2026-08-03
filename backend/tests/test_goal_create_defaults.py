"""create_goal 路由（/api/goals）的时间兜底测试。

验证：路由内复用 _default_dates，即使前端草稿带来未归一化的相对时间
（如「年底前」）或缺失时间，落库后 start/end 也为确定性绝对 ISO，
不再残留字面量（如「年底前」）或 null。
"""
import calendar

from datetime import date, timedelta


def _created(client, auth_headers, payload: dict) -> dict:
    r = client.post("/api/goals", headers=auth_headers, json=payload)
    assert r.status_code == 201, r.text
    return r.json()


def test_long_goal_relative_end_normalized(client, auth_headers):
    # 长目标，end_date 用相对「年底前」——曾经残留字面量、详情页显示成「目标 年底前」
    body = _created(
        client,
        auth_headers,
        {
            "title": "学会钢琴",
            "type": "long",
            "startDate": "今天",
            "endDate": "年底前",
            "krs": [{"title": "基础指法", "milestones": [{"title": "哈农前10条"}]}],
        },
    )
    assert body["startDate"] == date.today().isoformat()
    assert body["endDate"] == f"{date.today().year}-12-31"
    assert "年底前" not in (body["endDate"] or "")


def test_long_goal_missing_end_gets_default(client, auth_headers):
    # 长目标完全漏填 end_date：路由兜底补「今天起一个月后」，绝不为 null
    body = _created(
        client,
        auth_headers,
        {
            "title": "长期习惯",
            "type": "long",
            "krs": [{"title": "k1", "milestones": [{"title": "m1"}]}],
        },
    )
    assert body["startDate"] == date.today().isoformat()
    expected_end = date.today() + timedelta(days=31)
    assert body["endDate"] is not None
    assert body["endDate"][:7] == expected_end.strftime("%Y-%m")


def test_long_goal_month_end_normalized(client, auth_headers):
    # 「下个月底」应解析为下个月最后一天，而非下个月同日
    body = _created(
        client,
        auth_headers,
        {
            "title": "季度冲刺",
            "type": "long",
            "startDate": "今天",
            "endDate": "下个月底",
            "krs": [{"title": "k1", "milestones": [{"title": "m1"}]}],
        },
    )
    # 动态计算「下个月底」：相对今天，而非写死月份（避免跨月运行测试时断言漂移）
    today = date.today()
    if today.month < 12:
        ny, nm = today.year, today.month + 1
    else:
        ny, nm = today.year + 1, 1
    expected = f"{ny:04d}-{nm:02d}-{calendar.monthrange(ny, nm)[1]:02d}"
    assert body["endDate"] == expected
    # 绝不可能是「下个月同日」（今天 + 31 天那种同日偏移，如 09-03）
    assert body["endDate"] != (today + timedelta(days=31)).isoformat()
