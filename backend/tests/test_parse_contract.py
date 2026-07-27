"""parse 层契约测试（纯函数，不调 LLM、不需要 API Key）。

覆盖 extract_goal / delete_goal 两种能力的 parse 行为：
- 正常 tool_calls -> 返回解析后的 dict
- arguments 为 JSON 字符串 / 已是 dict
- 畸形 JSON -> None
- 无 tool_calls / 错误 function name -> None
- 多个 tool_calls 时挑正确的那个
- 解析结果满足 GoalCreate 校验（真实场景）
"""
import json

from app.capabilities import get_capability
from app.schemas.goal import GoalCreate


def _tc(fn_name: str, arguments) -> dict:
    return {"function": {"name": fn_name, "arguments": arguments}}


def _result(tool_calls) -> dict:
    return {"content": None, "tool_calls": tool_calls, "usage": None}


# ——— extract_goal ———
def test_extract_valid_json_string():
    cap = get_capability("extract_goal")
    args = {"title": "每天晨跑3公里", "type": "long", "due_days": None}
    res = cap.parse(_result([_tc("create_goal", json.dumps(args, ensure_ascii=False))]))
    assert res == args


def test_extract_arguments_already_dict():
    cap = get_capability("extract_goal")
    args = {"title": "x", "type": "short"}
    res = cap.parse(_result([_tc("create_goal", args)]))
    assert res == args


def test_extract_malformed_json_returns_none():
    cap = get_capability("extract_goal")
    res = cap.parse(_result([_tc("create_goal", "{not valid json")]))
    assert res is None


def test_extract_no_tool_calls_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse(_result([])) is None


def test_extract_wrong_function_name_returns_none():
    cap = get_capability("extract_goal")
    res = cap.parse(_result([_tc("delete_goal", json.dumps({"goal_title": "x"}))]))
    assert res is None


def test_extract_picks_correct_tool_among_many():
    cap = get_capability("extract_goal")
    good = {"title": "正确目标", "type": "long"}
    res = cap.parse(_result([
        _tc("delete_goal", json.dumps({"goal_title": "其他"})),
        _tc("create_goal", json.dumps(good)),
    ]))
    assert res == good


def test_extract_missing_required_fields_still_parses():
    # parse 不做 schema 校验（那是路由 GoalCreate 的职责），
    # 这里验证畸形但合法 JSON 也能原样返回，由上层校验兜底。
    cap = get_capability("extract_goal")
    partial = {"title": "只有标题"}
    res = cap.parse(_result([_tc("create_goal", json.dumps(partial))]))
    assert res == partial


def test_extract_parse_satisfies_goalcreate():
    cap = get_capability("extract_goal")
    args = {
        "title": "每天读书半小时",
        "type": "long",
        "polaris": "提升自我成长",
        "krs": [{"title": "选书并固定时段", "milestones": [{"title": "选书"}, {"title": "固定时段"}]}],
    }
    parsed = cap.parse(_result([_tc("create_goal", json.dumps(args, ensure_ascii=False))]))
    goal = GoalCreate(**parsed)  # 不应抛异常
    assert goal.title == "每天读书半小时"
    assert goal.type == "long"
    assert len(goal.krs) == 1
    assert len(goal.krs[0].milestones) == 2


# ——— delete_goal ———
def test_delete_valid():
    cap = get_capability("delete_goal")
    args = {"goal_title": "每天晨跑3公里"}
    res = cap.parse(_result([_tc("delete_goal", json.dumps(args, ensure_ascii=False))]))
    assert res == args


def test_delete_wrong_function_returns_none():
    cap = get_capability("delete_goal")
    res = cap.parse(_result([_tc("create_goal", json.dumps({"title": "x"}))]))
    assert res is None


def test_delete_malformed_json_returns_none():
    cap = get_capability("delete_goal")
    res = cap.parse(_result([_tc("delete_goal", "{bad")]))
    assert res is None


def test_unregistered_capability_returns_none():
    assert get_capability("nonexistent") is None
