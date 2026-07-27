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
    assert g.krs == []
    assert g.actions == []


def test_goal_create_requires_title():
    with pytest.raises(ValidationError):
        GoalCreate(type="long")


def test_goal_create_default_type_long():
    g = GoalCreate(title="读书")
    assert g.type == "long"


def test_goal_create_accepts_krs():
    g = GoalCreate(title="x", krs=[
        {"title": "总分", "kr": {"startValue": 6.5, "currentValue": 6.8, "targetValue": 7.0, "unit": "分"},
         "milestones": [{"title": "报名考试"}]},
    ])
    assert len(g.krs) == 1
    assert g.krs[0].title == "总分"
    assert g.krs[0].kr.target_value == 7.0
    assert g.krs[0].milestones[0].title == "报名考试"


def test_goal_create_accepts_actions_and_dates():
    g = GoalCreate(
        title="雅思7.0",
        type="short",
        start_date="2026-06-01",
        end_date="2026-12-31",
        actions=[{"title": "列提纲"}, {"title": "写正文", "done": True}],
    )
    assert g.start_date == "2026-06-01"
    assert g.end_date == "2026-12-31"
    assert len(g.actions) == 2
    assert g.actions[0].done is False
    assert g.actions[1].done is True


def test_goal_update_accepts_krs():
    u = GoalUpdate(krs=[{"title": "每周训练", "milestones": [{"title": "约教练"}]}])
    assert u.krs is not None
    assert u.krs[0].title == "每周训练"
    assert u.krs[0].milestones[0].title == "约教练"


def test_goal_update_all_optional():
    u = GoalUpdate()
    assert u.title is None
    assert u.archived is None
    assert u.progress is None


def test_krvalues_normalizes_nulls():
    """LLM 抽取可能给部分 null；kr 对象存在时数值字段必须归一化为安全数字，
    否则前端 null.toString() 闪退（2026-07-24 真机事故回归锁）。"""
    g = GoalCreate(title="学钢琴", krs=[
        {"title": "指法基础", "kr": {"startValue": None, "currentValue": None, "targetValue": None},
         "milestones": [{"title": "找老师"}]},
    ])
    kr = g.krs[0].kr
    assert kr.start_value == 0.0
    assert kr.current_value == 0.0
    assert kr.target_value == 1.0


def test_krvalues_current_defaults_to_start():
    g = GoalCreate(title="雅思", krs=[
        {"title": "总分", "kr": {"startValue": 6.5, "targetValue": 7.0, "unit": "分"}},
    ])
    kr = g.krs[0].kr
    assert kr.start_value == 6.5
    assert kr.current_value == 6.5  # current 缺省跟随 start
    assert kr.target_value == 7.0


def test_krvalues_explicit_values_untouched():
    g = GoalCreate(title="x", krs=[
        {"title": "t", "kr": {"startValue": 1, "currentValue": 2, "targetValue": 3, "unit": "次"}},
    ])
    kr = g.krs[0].kr
    assert kr.start_value == 1.0
    assert kr.current_value == 2.0
    assert kr.target_value == 3.0
    assert kr.unit == "次"
