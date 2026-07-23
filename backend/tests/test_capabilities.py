"""能力抽象层 parse 测试（P0）。

capabilities.parse 是纯函数（喂模拟的 function_call 结果 -> 出 dict），
不依赖 LLM provider，最适合首批覆盖。
"""
from app.capabilities import get_capability


def _fc(name: str, args: str) -> dict:
    """构造模拟的 provider function_call 结果。"""
    return {"tool_calls": [{"function": {"name": name, "arguments": args}}]}


def test_registry_has_both_capabilities():
    assert get_capability("extract_goal") is not None
    assert get_capability("delete_goal") is not None
    assert get_capability("nonexistent") is None


def test_extract_goal_parse_full():
    cap = get_capability("extract_goal")
    result = _fc(
        "create_goal",
        '{"title": "每天晨跑3公里", "type": "long", "polaris": "健康", '
        '"milestones": [{"title": "买跑鞋"}]}',
    )
    parsed = cap.parse(result)
    assert parsed["title"] == "每天晨跑3公里"
    assert parsed["type"] == "long"
    assert parsed["polaris"] == "健康"
    assert parsed["milestones"][0]["title"] == "买跑鞋"


def test_extract_goal_parse_plan_and_dates():
    cap = get_capability("extract_goal")
    result = _fc(
        "create_goal",
        '{"title": "雅思7.0", "type": "long", "start_date": "2026-06-01", '
        '"end_date": "2026-12-31", '
        '"plan": [{"kind": "kr", "title": "总分", "weight": 0.6, '
        '"start_value": 6.5, "current_value": 6.8, "target_value": 7.0, "unit": "分"}, '
        '{"kind": "milestone", "title": "报名考试", "done": true}]}',
    )
    parsed = cap.parse(result)
    assert parsed["start_date"] == "2026-06-01"
    assert parsed["end_date"] == "2026-12-31"
    assert len(parsed["plan"]) == 2
    assert parsed["plan"][0]["kind"] == "kr"
    assert parsed["plan"][0]["target_value"] == 7.0
    assert parsed["plan"][1]["kind"] == "milestone"
    assert parsed["plan"][1]["done"] is True


def test_extract_goal_no_call_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse({"tool_calls": []}) is None
    assert cap.parse({}) is None


def test_extract_goal_short_draft_strips_milestones():
    """SRS：短期目标不含里程碑。即使 LLM 产出 short+milestones，草稿也应剥离。"""
    from app.capabilities import _side_effect_extract_goal

    args = {
        "title": "写完周报",
        "type": "short",
        "dueDays": 3,
        "milestones": [{"title": "列提纲"}],
    }
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    assert actions[0].goal.type == "short"
    assert actions[0].goal.milestones == []


def test_extract_goal_long_draft_keeps_milestones():
    """长期目标应保留里程碑。"""
    from app.capabilities import _side_effect_extract_goal

    args = {"title": "雅思7.0", "type": "long", "milestones": [{"title": "报名考试"}]}
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    assert actions[0].goal.type == "long"
    assert actions[0].goal.milestones[0].title == "报名考试"


def test_extract_goal_invalid_json_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse(_fc("create_goal", "not-json")) is None


def test_validate_slots_short_missing_all():
    """short 目标缺 polaris/时间/行动 -> 三条澄清。"""
    from app.capabilities import _validate_goal_slots
    from app.schemas.goal import GoalCreate

    goal = GoalCreate(title="写完周报", type="short")
    missing = _validate_goal_slots(goal)
    fields = {c.field for c in missing}
    assert fields == {"polaris", "due_days", "plan"}


def test_validate_slots_input_type_hints():
    """每条澄清应携带正确的 input_type，供前端渲染对应控件。"""
    from app.capabilities import _validate_goal_slots
    from app.schemas.goal import GoalCreate

    goal = GoalCreate(title="写完周报", type="short")
    by_field = {c.field: c.input_type for c in _validate_goal_slots(goal)}
    assert by_field["polaris"] == "textarea"
    assert by_field["due_days"] == "number"
    assert by_field["plan"] == "textarea"

    long_goal = GoalCreate(title="雅思7.0", type="long")
    long_by_field = {c.field: c.input_type for c in _validate_goal_slots(long_goal)}
    assert long_by_field["end_date"] == "date"
    assert long_by_field["milestones"] == "textarea"


def test_validate_slots_short_complete_no_clarifications():
    """short 目标信息齐全（polaris + due_days + plan）-> 无澄清。"""
    from app.capabilities import _validate_goal_slots
    from app.schemas.goal import GoalCreate

    goal = GoalCreate(
        title="写完周报",
        type="short",
        polaris="向上级同步进展",
        due_days=3,
        plan=[{"kind": "milestone", "title": "列提纲"}],
    )
    assert _validate_goal_slots(goal) == []


def test_validate_slots_long_missing_end_and_skeleton():
    """long 目标缺 end_date 与 plan/milestones -> polaris/end_date/milestones 三条。"""
    from app.capabilities import _validate_goal_slots
    from app.schemas.goal import GoalCreate

    goal = GoalCreate(title="雅思7.0", type="long")
    missing = _validate_goal_slots(goal)
    fields = {c.field for c in missing}
    assert fields == {"polaris", "end_date", "milestones"}


def test_validate_slots_long_milestones_satisfy_skeleton():
    """long 有 milestones 即满足骨架，不再要求 plan。"""
    from app.capabilities import _validate_goal_slots
    from app.schemas.goal import GoalCreate

    goal = GoalCreate(
        title="雅思7.0",
        type="long",
        polaris="出国读研",
        end_date="2026-12-31",
        milestones=[{"title": "报名考试"}],
    )
    assert _validate_goal_slots(goal) == []


def test_side_effect_attaches_clarifications():
    """side_effect 产出的草稿应带上槽位校验澄清清单。"""
    from app.capabilities import _side_effect_extract_goal

    args = {"title": "写完周报", "type": "short"}
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    fields = {c.field for c in actions[0].clarifications}
    assert fields == {"polaris", "due_days", "plan"}


def test_side_effect_complete_goal_no_clarifications():
    """信息齐全的草稿不产出澄清。"""
    from app.capabilities import _side_effect_extract_goal

    args = {
        "title": "雅思7.0",
        "type": "long",
        "polaris": "出国读研",
        "end_date": "2026-12-31",
        "milestones": [{"title": "报名考试"}],
    }
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    assert actions[0].clarifications == []


def test_delete_goal_parse():
    cap = get_capability("delete_goal")
    parsed = cap.parse(_fc("delete_goal", '{"goal_title": "每天晨跑3公里"}'))
    assert parsed["goal_title"] == "每天晨跑3公里"


def test_delete_goal_no_call_returns_none():
    cap = get_capability("delete_goal")
    assert cap.parse({"tool_calls": []}) is None


def test_weekly_review_registered_and_user_initiated():
    cap = get_capability("weekly_review")
    assert cap is not None
    assert cap.trigger == "USER_INITIATED"
    assert cap.is_llm is True  # 突破 A1 的 LLM 能力，可落库


def test_weekly_review_parse_full():
    cap = get_capability("weekly_review")
    parsed = cap.parse(
        _fc(
            "weekly_review",
            '{"completion_rate": 75, "summary": "本周稳步推进", '
            '"gaps": "", "next_week_plan": "继续推进各目标"}',
        )
    )
    assert parsed["completion_rate"] == 75
    assert parsed["summary"] == "本周稳步推进"
    assert parsed["next_week_plan"] == "继续推进各目标"


def test_weekly_review_no_call_returns_none():
    cap = get_capability("weekly_review")
    assert cap.parse({"tool_calls": []}) is None
