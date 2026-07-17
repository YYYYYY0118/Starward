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


def test_goal_update_all_optional():
    u = GoalUpdate()
    assert u.title is None
    assert u.archived is None
    assert u.progress is None
