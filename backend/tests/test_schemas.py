"""目标域 DTO 校验测试（P1）。

注意：GoalCreate.type 是纯 str（无 Literal/Enum 约束），因此只校验必填 title、
默认值与可选结构，不伪造枚举校验。
"""
import pytest
from pydantic import ValidationError

from app.schemas.goal import GoalCreate, GoalUpdate


def test_goal_create_minimal():
    g = GoalCreate(title="学会游泳", type="short")
    assert g.title == "学会游泳"
    assert g.type == "short"
    assert g.polaris is None
    assert g.milestones == []


def test_goal_create_requires_title():
    with pytest.raises(ValidationError):
        GoalCreate(type="long")


def test_goal_create_default_type_long():
    g = GoalCreate(title="读书")
    assert g.type == "long"


def test_goal_create_accepts_milestones():
    g = GoalCreate(title="x", milestones=[{"title": "a"}, {"title": "b"}])
    assert len(g.milestones) == 2
    assert g.milestones[0].title == "a"


def test_goal_create_accepts_plan_and_dates():
    g = GoalCreate(
        title="雅思7.0",
        type="long",
        start_date="2026-06-01",
        end_date="2026-12-31",
        plan=[
            {"kind": "kr", "title": "总分", "weight": 0.6,
             "start_value": 6.5, "current_value": 6.8, "target_value": 7.0, "unit": "分"},
            {"kind": "milestone", "title": "报名考试", "weight": 0.4, "done": True},
        ],
    )
    assert g.start_date == "2026-06-01"
    assert g.end_date == "2026-12-31"
    assert len(g.plan) == 2
    assert g.plan[0].kind == "kr"
    assert g.plan[0].target_value == 7.0
    assert g.plan[1].done is True
    # 缺 id 时回退默认（落库路由会补）
    assert g.plan[0].id is None


def test_goal_update_accepts_plan():
    u = GoalUpdate(plan=[{"kind": "cadence", "title": "每周训练", "freq_per_week": 3}])
    assert u.plan is not None
    assert u.plan[0].kind == "cadence"
    assert u.plan[0].freq_per_week == 3


def test_goal_update_all_optional():
    u = GoalUpdate()
    assert u.title is None
    assert u.archived is None
    assert u.progress is None
