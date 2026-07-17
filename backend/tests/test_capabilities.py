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


def test_extract_goal_no_call_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse({"tool_calls": []}) is None
    assert cap.parse({}) is None


def test_extract_goal_invalid_json_returns_none():
    cap = get_capability("extract_goal")
    assert cap.parse(_fc("create_goal", "not-json")) is None


def test_delete_goal_parse():
    cap = get_capability("delete_goal")
    parsed = cap.parse(_fc("delete_goal", '{"goal_title": "每天晨跑3公里"}'))
    assert parsed["goal_title"] == "每天晨跑3公里"


def test_delete_goal_no_call_returns_none():
    cap = get_capability("delete_goal")
    assert cap.parse({"tool_calls": []}) is None
