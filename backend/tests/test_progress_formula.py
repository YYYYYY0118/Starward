"""进度公式单测：m 并进进度（镜像前端 goalLogic.krProgress）。

覆盖：
- 有 milestones → mean(m.progress)
- milestones 无 progress → 由 status 派生(done=100/active=50/todo=0)
- 无 m 有 kr 量化值 → 值进度
- 同时有 m 和 kr 值 → m 优先（避免双重计算）
- 短期目标 → 行动完成率
- 无骨架 → 回退 goal.progress
"""
from types import SimpleNamespace

from app.capabilities.deviation import _compute_plan_progress


def _long(krs, progress=0):
    return SimpleNamespace(type="long", krs=krs, actions=None, progress=progress)


def _short(actions, progress=0):
    return SimpleNamespace(type="short", krs=None, actions=actions, progress=progress)


def test_milestones_mean_progress():
    g = _long([{"title": "KR1", "milestones": [{"title": "m1", "progress": 100}, {"title": "m2", "progress": 0}]}])
    assert _compute_plan_progress(g) == 50


def test_milestones_status_derived_when_no_progress():
    # 旧数据:只有 status 没有 progress,应派生 done=100/active=50/todo=0 → 均值 50
    g = _long([{"title": "KR1", "milestones": [
        {"title": "m1", "status": "done"},
        {"title": "m2", "status": "active"},
        {"title": "m3", "status": "todo"},
    ]}])
    assert _compute_plan_progress(g) == 50


def test_quantitative_kr_value_progress():
    g = _long([{"title": "KR1", "kr": {"start_value": 0, "current_value": 50, "target_value": 100}}])
    assert _compute_plan_progress(g) == 50


def test_milestones_take_precedence_over_kr_values():
    # KR 同时有 m 和 kr 值 → 只看 m 均值(100/0 → 50),忽略 kr 值(应得 80)
    g = _long([{"title": "KR1", "kr": {"start_value": 0, "current_value": 80, "target_value": 100},
                "milestones": [{"title": "m1", "progress": 100}, {"title": "m2", "progress": 0}]}])
    assert _compute_plan_progress(g) == 50


def test_multiple_krs_average():
    g = _long([
        {"title": "KR1", "milestones": [{"title": "m", "progress": 100}]},
        {"title": "KR2", "milestones": [{"title": "m", "progress": 0}]},
    ])
    assert _compute_plan_progress(g) == 50


def test_short_goal_action_completion():
    g = _short([{"title": "a", "done": True}, {"title": "b", "done": False}, {"title": "c", "done": True}])
    assert _compute_plan_progress(g) == 67  # round(2/3*100)=67


def test_long_no_krs_falls_back():
    g = _long(None, progress=42)
    assert _compute_plan_progress(g) == 42


def test_short_no_actions_falls_back():
    g = _short(None, progress=33)
    assert _compute_plan_progress(g) == 33
