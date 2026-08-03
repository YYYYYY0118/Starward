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
        '"krs": [{"title": "连续跑5公里", "kr": {"targetValue": 5, "unit": "公里"}, '
        '"milestones": [{"title": "买跑鞋"}]}]}',
    )
    parsed = cap.parse(result)
    assert parsed["title"] == "每天晨跑3公里"
    assert parsed["type"] == "long"
    assert parsed["polaris"] == "健康"
    assert parsed["krs"][0]["title"] == "连续跑5公里"
    assert parsed["krs"][0]["milestones"][0]["title"] == "买跑鞋"


def test_extract_goal_parse_kr_and_dates():
    cap = get_capability("extract_goal")
    result = _fc(
        "create_goal",
        '{"title": "雅思7.0", "type": "long", "start_date": "2026-06-01", '
        '"end_date": "2026-12-31", '
        '"krs": [{"title": "总分", "kr": {"startValue": 6.5, "currentValue": 6.8, '
        '"targetValue": 7.0, "unit": "分"}, '
        '"milestones": [{"title": "报名考试", "status": "done"}]}]}',
    )
    parsed = cap.parse(result)
    assert parsed["start_date"] == "2026-06-01"
    assert parsed["end_date"] == "2026-12-31"
    assert len(parsed["krs"]) == 1
    assert parsed["krs"][0]["kr"]["targetValue"] == 7.0
    assert parsed["krs"][0]["milestones"][0]["status"] == "done"


def test_extract_goal_short_actions():
    cap = get_capability("extract_goal")
    result = _fc(
        "create_goal",
        '{"title": "写完周报", "type": "short", "dueDays": 3, '
        '"actions": [{"title": "列提纲"}, {"title": "写正文", "done": true}]}',
    )
    parsed = cap.parse(result)
    assert parsed["type"] == "short"
    assert len(parsed["actions"]) == 2
    assert parsed["actions"][1]["done"] is True


def test_extract_goal_no_call_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse({"tool_calls": []}) is None
    assert cap.parse({}) is None


def test_extract_goal_short_draft_uses_actions():
    """短期目标用 actions 行动清单；不产 krs/milestones。"""
    from app.capabilities import _side_effect_extract_goal

    args = {
        "title": "写完周报",
        "type": "short",
        "due_days": 3,
        "milestones": [{"title": "列提纲"}],
    }
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    assert actions[0].goal.type == "short"
    # 旧字段 milestones 被忽略，short 走 actions 兜底
    assert actions[0].goal.krs == []


def test_extract_goal_long_draft_keeps_krs():
    """长期目标应保留 krs 关键结果树。"""
    from app.capabilities import _side_effect_extract_goal

    args = {"title": "雅思7.0", "type": "long", "end_date": "2026-12-31",
            "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}]}
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    assert actions[0].goal.type == "long"
    assert actions[0].goal.krs[0].title == "总分"
    assert actions[0].goal.krs[0].milestones[0].title == "报名考试"


def test_extract_goal_invalid_json_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse(_fc("create_goal", "not-json")) is None


def test_default_dates_short_defaults_to_one_week():
    """short 目标未给时间 -> due_days 默认 7，start_date 默认今天。"""
    from app.capabilities.extract_goal import _default_dates
    from app.schemas.goal import GoalCreate
    from datetime import date

    goal = GoalCreate(title="写完周报", type="short")
    _default_dates(goal)
    assert goal.due_days == 7
    assert goal.start_date == date.today().isoformat()


def test_default_dates_long_defaults_to_one_month():
    """long 目标未给 end_date -> end_date 默认今天起一个月后。"""
    from app.capabilities.extract_goal import _default_dates, _add_one_month
    from app.schemas.goal import GoalCreate
    from datetime import date

    goal = GoalCreate(title="雅思7.0", type="long")
    _default_dates(goal)
    assert goal.end_date == _add_one_month(date.today()).isoformat()
    assert goal.start_date == date.today().isoformat()


def test_default_dates_keeps_explicit_time():
    """用户明确给的时间不被默认覆盖。"""
    from app.capabilities.extract_goal import _default_dates
    from app.schemas.goal import GoalCreate

    goal = GoalCreate(title="t", type="short", due_days=3, start_date="2026-01-01")
    _default_dates(goal)
    assert goal.due_days == 3
    assert goal.start_date == "2026-01-01"


def test_default_dates_short_end_date_derives_due_days():
    """short 只给绝对终点未给时长 -> 反推 due_days，保证卡片倒计时展示解析到的时间。"""
    from app.capabilities.extract_goal import _default_dates
    from app.schemas.goal import GoalCreate
    from datetime import date, timedelta

    # 用相对今天的未来日期作为起点，隔离「start 在过去 7 天内归正为今天」兜底，
    # 从而稳定验证「只给绝对终点 -> 反推 due_days」；不写死 2026-08-01（跨月即过期）。
    today = date.today()
    start = today + timedelta(days=30)
    end = start + timedelta(days=14)  # 两周
    goal = GoalCreate(title="t", type="short", start_date=start.isoformat(), end_date=end.isoformat())
    _default_dates(goal)
    assert goal.due_days == 14
    assert goal.start_date == start.isoformat()

    # 非法 end_date 不应崩，也不应误设 due_days
    bad = GoalCreate(title="t", type="short", end_date="not-a-date")
    _default_dates(bad)
    assert bad.due_days is None


def test_default_polaris_fills_when_missing():
    """北极星内核缺失 -> 兜底一句温暖默认；已有则不覆盖。"""
    from app.capabilities.extract_goal import _default_polaris
    from app.schemas.goal import GoalCreate

    empty = GoalCreate(title="t", type="short")
    _default_polaris(empty)
    assert empty.polaris and empty.polaris.strip()

    given = GoalCreate(title="t", type="short", polaris="想在清晨成为更有力量的人")
    _default_polaris(given)
    assert given.polaris == "想在清晨成为更有力量的人"


def test_side_effect_sufficient_no_clarifications():
    """信息充分（标题/类型/时间齐全）时不产出澄清，时间/北极星内核有默认兜底。"""
    from app.capabilities import _side_effect_extract_goal

    args = {"title": "写完周报", "type": "short", "due_days": 7}
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    # 信息充分：不出澄清、直接出卡
    assert actions[0].clarifications == []
    # 时间默认一周
    assert actions[0].goal.due_days == 7
    # 北极星内核兜底非空
    assert actions[0].goal.polaris and actions[0].goal.polaris.strip()
    # 卡片必须带默认行动清单供编辑（不空白）
    assert len(actions[0].goal.actions) >= 2


def test_default_actions_and_krs():
    """默认骨架：short 给 actions（≥2 条），long 给 krs（含关键步骤）。"""
    from app.capabilities.extract_goal import _default_actions, _default_krs
    from app.schemas.goal import GoalCreate

    acts = _default_actions(GoalCreate(title="t", type="short"))
    assert len(acts) >= 2
    assert all(not a.done for a in acts)

    krs = _default_krs(GoalCreate(title="雅思7.0", type="long"))
    # 长目标至少 2 个 KR（与 prompt 规则对齐，禁止兜底只给 1 个）
    assert len(krs) >= 2
    for kr in krs:
        assert len(kr.milestones) >= 2
    # 各 KR 不同质化（标题互不相同）
    assert len({kr.title for kr in krs}) == len(krs)


def test_default_milestones_anchored_to_kr():
    """单 KR 缺 milestones 的兜底须挂上所属 KR 标题（相关性，非通用套话）。"""
    from app.capabilities.extract_goal import _default_milestones

    ms = _default_milestones("掌握基础指法")
    assert len(ms) >= 2
    assert all("掌握基础指法" in m.title for m in ms)


def test_prompt_requires_multi_kr_and_relevant_milestones():
    """prompt 必须含「至少 2 个 KR、禁止只拆 1 个」与 milestone 相关性强指令。"""
    from app.capabilities.extract_goal import _CREATE_GOAL_TOOL, _EXTRACT_SYSTEM_PROMPT

    assert "1-4 个" in _EXTRACT_SYSTEM_PROMPT
    assert "milestones 相关性" in _EXTRACT_SYSTEM_PROMPT
    # 反例套话必须被明确禁止
    assert "制定学习计划" in _EXTRACT_SYSTEM_PROMPT
    # tool schema 描述同步强调
    desc: str = _CREATE_GOAL_TOOL["function"]["parameters"]["properties"]["krs"]["description"]
    assert "1-4 个" in desc


def test_side_effect_keeps_llm_actions():
    """LLM 已产出 actions 时不覆盖默认条目。"""
    from app.capabilities import _side_effect_extract_goal

    args = {
        "title": "写完周报",
        "type": "short",
        "due_days": 7,
        "actions": [{"title": "列提纲"}],
    }
    actions = _side_effect_extract_goal(args, ctx=None)
    assert [a.title for a in actions[0].goal.actions] == ["列提纲"]


def test_side_effect_long_krs_skip_default():
    """long 已有 krs 骨架时不再填默认。"""
    from app.capabilities import _side_effect_extract_goal

    args = {
        "title": "雅思7.0",
        "type": "long",
        "end_date": "2026-12-31",
        "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}],
    }
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions[0].goal.krs) == 1
    assert actions[0].goal.krs[0].milestones[0].title == "报名考试"


def test_side_effect_complete_goal_no_clarifications():
    """信息齐全的草稿不产出澄清。"""
    from app.capabilities import _side_effect_extract_goal

    args = {
        "title": "雅思7.0",
        "type": "long",
        "polaris": "出国读研",
        "end_date": "2026-12-31",
        "krs": [{"title": "总分", "milestones": [{"title": "报名考试"}]}],
    }
    actions = _side_effect_extract_goal(args, ctx=None)
    assert len(actions) == 1
    assert actions[0].clarifications == []


def test_extract_prompt_contains_multi_turn_rule():
    """多轮补全：抽取 prompt 必须含跨轮拼合指令（防止只看最后一条消息不出卡）。"""
    from app.capabilities.extract_goal import _EXTRACT_SYSTEM_PROMPT

    assert "跨轮拼合" in _EXTRACT_SYSTEM_PROMPT
    assert "不要只看最后一条消息" in _EXTRACT_SYSTEM_PROMPT


def test_extract_prompt_injects_existing_goal_titles():
    """防重：有已创建目标时运行时 prompt 注入清单；无目标时保持原样。"""
    from app.capabilities.base import CapabilityContext
    from app.capabilities.extract_goal import (
        _EXTRACT_SYSTEM_PROMPT,
        _build_extract_prompt,
    )

    cap = get_capability("extract_goal")
    empty_ctx = CapabilityContext(user_id=1)
    assert cap.build_system_prompt(empty_ctx) == _EXTRACT_SYSTEM_PROMPT

    ctx = CapabilityContext(user_id=1, goal_titles=["学会钢琴", "雅思7分"])
    prompt = _build_extract_prompt(ctx)
    assert "『学会钢琴』" in prompt
    assert "『雅思7分』" in prompt
    assert "已创建目标" in prompt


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
