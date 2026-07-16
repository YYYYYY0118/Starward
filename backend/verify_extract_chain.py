"""P2.4 目标链路验证（沙箱可跑，无需外网/真机/真 Key）。

Section 1 抽取链路（对话 -> LLM 抽取 -> 长/短归类 -> 结构化 GoalCreate）：
  A. 对话含明确短期目标 -> 端点返回结构化 goal(type/title/milestones/dueDays)
  B. 对话无明确目标     -> 端点返回 goal=null（兜底，不打断前端）
  C. 工具参数缺 title   -> 路由忽略该 tool_call，返回 goal=null（ValidationError 容错）

Section 2 添加链路（存为目标 -> 落库 -> 星图数据源命中）：
  D. POST /api/goals 落库(201) -> GET /api/goals 与 /api/board 均含该目标

实现：monkeypatch chat 模块的 get_provider 注入可控 fake provider，
override get_current_user 绕过鉴权依赖（避免连库/真 token）。
"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from fastapi.testclient import TestClient

# 先按正确顺序初始化整个应用（避免 app.api.__init__ 在 chat 完成前 include_router 的循环导入）
from app.main import app
import app.routes.chat as chat_module
from app.api.deps import get_current_user


class FakeUser:
    id = 1
    device_id = "verify-script"
    reminder_options = None


app.dependency_overrides[get_current_user] = lambda: FakeUser()


class FakeProvider:
    def __init__(self, tool_calls):
        self._tool_calls = tool_calls

    async def function_call(self, messages, tools):
        return {"tool_calls": self._tool_calls}


def _goal_call(payload: dict) -> dict:
    return {"function": {"name": "create_goal", "arguments": json.dumps(payload, ensure_ascii=False)}}


def run_case(name, tool_calls, expect_has_goal, expect_type=None, expect_due_days=None):
    chat_module.get_provider = lambda: FakeProvider(tool_calls)
    with TestClient(app) as client:
        resp = client.post(
            "/api/chat/extract-goal",
            json={"content": "我想每天晨跑3公里", "history": [], "persona": "gentle"},
        )
    assert resp.status_code == 200, f"{name}: status={resp.status_code} body={resp.text}"
    data = resp.json()
    goal = data.get("goal")
    if expect_has_goal:
        assert goal is not None, f"{name}: 期望有 goal，实际 null"
        if expect_type:
            assert goal["type"] == expect_type, f"{name}: type={goal['type']} 期望 {expect_type}"
        # 后端 BaseSchema 序列化输出 camelCase，故读取 dueDays（非 due_days）
        if expect_due_days is not None:
            assert goal.get("dueDays") == expect_due_days, \
                f"{name}: dueDays={goal.get('dueDays')} 期望 {expect_due_days}"
        print(f"  [OK] {name}: type={goal['type']!r} title={goal['title']!r} "
              f"milestones={len(goal.get('milestones', []))} dueDays={goal.get('dueDays')}")
    else:
        assert goal is None, f"{name}: 期望 null，实际 {goal}"
        print(f"  [OK] {name}: goal=null（兜底正确）")


def run_add_goal():
    """D. 添加目标 -> 落库 -> 星图数据源命中。对应前端『存为目标』按钮的写路径。"""
    with TestClient(app) as client:
        body = {
            "title": "读完《深度工作》",
            "type": "short",
            "polaris": "提升专注力",
            "milestones": [{"title": "每天读30页"}, {"title": "写读书笔记"}],
            "dueDays": 21,
            "currentActions": ["今晚读第一章"],
        }
        r1 = client.post("/api/goals", json=body)
        assert r1.status_code == 201, f"添加目标 status={r1.status_code} body={r1.text}"
        created = r1.json()
        assert created.get("id"), "返回 goal 缺少 id"
        print(f"  [OK] POST /api/goals -> 201 id={created['id']} "
              f"type={created['type']!r} title={created['title']!r} dueDays={created.get('dueDays')}")

        r2 = client.get("/api/goals")
        assert r2.status_code == 200, f"GET /api/goals status={r2.status_code}"
        ids = [g["id"] for g in r2.json()]
        assert created["id"] in ids, f"新建 goal {created['id']} 未出现在 /api/goals"
        print(f"  [OK] GET /api/goals 含该 goal（共 {len(ids)} 个）")

        r3 = client.get("/api/board")
        assert r3.status_code == 200, f"GET /api/board status={r3.status_code}"
        board_ids = [g["id"] for g in r3.json().get("goals", [])]
        assert created["id"] in board_ids, f"新建 goal {created['id']} 未出现在 /api/board"
        print(f"  [OK] GET /api/board 含该 goal（星图数据源命中，共 {len(board_ids)} 个）")


print("== P2.4 目标抽取链路验证（后端逻辑层）==")
run_case(
    "A. 含明确短期目标",
    [_goal_call({"title": "每天晨跑3公里", "type": "short", "polaris": "保持健康",
                 "milestones": [{"title": "买跑鞋"}, {"title": "制定计划"}], "due_days": 30})],
    expect_has_goal=True, expect_type="short", expect_due_days=30,
)
run_case("B. 无明确目标（纯闲聊）", [], expect_has_goal=False)
run_case("C. 工具参数缺 title（非法）", [_goal_call({"type": "long", "polaris": "x"})], expect_has_goal=False)
print("== P2.4 添加目标链路验证（落库 -> 星图数据源）==")
run_add_goal()
print("全部通过 ✅")
