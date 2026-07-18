"""A0 能力聚合链路验证（沙箱可跑，无需外网/真机/真 Key）。

Section 1 抽取链路（对话 -> 单次聚合 FC -> 长/短归类 -> 结构化 GoalCreate）：
  A. 对话含明确短期目标 -> 端点返回 drafts[0]（type/title/milestones/dueDays）
  B. 对话无明确目标     -> 端点返回 drafts=[]（兜底，不打断前端）
  C. 工具参数缺 title   -> side_effect 校验失败，drafts=[]（ValidationError 容错）

Section 1.5 删除意图链路（直接驱动 CapabilityOrchestrator，绕过 DB 拉标题）：
  D. 含删除意图 + 有目标标题 -> intents[0].goal_title 命中精确标题
  E. 含删除意图但 precondition 不满足（无目标标题）-> intents=[]

Section 1.7 A1 能力链路（daily_review + progress_quant，只产结果不落库）：
  G. 含当日进展描述 -> reviews[0] 产出（mood/progress_text）；无进度量化时 progress_suggestions=[]
  H. 含某目标推进描述 + 有目标标题 -> progress_suggestions[0] 产出（goal_title/progress/reason）
  I. progress_quant 但 precondition 不满足（无目标标题）-> progress_suggestions=[]（跳过，省调用）

Section 2 添加链路（存为目标 -> 落库 -> 星图数据源命中）：
  F. POST /api/goals 落库(201) -> GET /api/goals 与 /api/board 均含该目标

实现：monkeypatch app.services.llm.get_provider 注入可控 fake provider，
override get_current_user 绕过鉴权依赖（避免连库/真 token）。
"""
import asyncio
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from fastapi.testclient import TestClient

# 先按正确顺序初始化整个应用（避免 app.api.__init__ 在 chat 完成前 include_router 的循环导入）
from app.main import app
import app.services.llm as llm_module
from app.api.deps import get_current_user
from app.capabilities import CapabilityOrchestrator, CapabilityContext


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


def _delete_call(payload: dict) -> dict:
    return {"function": {"name": "delete_goal", "arguments": json.dumps(payload, ensure_ascii=False)}}


def _review_call(payload: dict) -> dict:
    return {"function": {"name": "daily_review", "arguments": json.dumps(payload, ensure_ascii=False)}}


def _quant_call(payload: dict) -> dict:
    return {"function": {"name": "quantify_progress", "arguments": json.dumps(payload, ensure_ascii=False)}}


def run_case(name, tool_calls, expect_has_goal, expect_type=None, expect_due_days=None):
    llm_module.get_provider = lambda: FakeProvider(tool_calls)
    with TestClient(app) as client:
        resp = client.post(
            "/api/chat/capabilities",
            json={"content": "我想每天晨跑3公里", "history": [], "persona": "gentle",
                  "trigger": "STREAM_END"},
        )
    assert resp.status_code == 200, f"{name}: status={resp.status_code} body={resp.text}"
    data = resp.json()
    drafts = data.get("drafts") or []
    goal = drafts[0] if drafts else None
    if expect_has_goal:
        assert goal is not None, f"{name}: 期望有 draft，实际 drafts 为空"
        if expect_type:
            assert goal["type"] == expect_type, f"{name}: type={goal['type']} 期望 {expect_type}"
        # 后端 BaseSchema 序列化输出 camelCase，故读取 dueDays（非 due_days）
        if expect_due_days is not None:
            assert goal.get("dueDays") == expect_due_days, \
                f"{name}: dueDays={goal.get('dueDays')} 期望 {expect_due_days}"
        print(f"  [OK] {name}: type={goal['type']!r} title={goal['title']!r} "
              f"milestones={len(goal.get('milestones', []))} dueDays={goal.get('dueDays')}")
    else:
        assert goal is None, f"{name}: 期望 drafts 空，实际 {goal}"
        print(f"  [OK] {name}: drafts=[]（兜底正确）")


async def run_orchestrator_case(name, tool_calls, ctx, expect_intents):
    llm_module.get_provider = lambda: FakeProvider(tool_calls)
    orch = CapabilityOrchestrator()
    result = await orch.run(
        trigger="STREAM_END",
        content="我想把每天晨跑3公里删掉",
        history=[],
        ctx=ctx,
    )
    assert len(result.intents) == expect_intents, \
        f"{name}: intents 期望 {expect_intents} 条，实际 {len(result.intents)}"
    if expect_intents == 1:
        assert result.intents[0].goal_title == "每天晨跑3公里", \
            f"{name}: goal_title={result.intents[0].goal_title!r}"
        print(f"  [OK] {name}: intents[0].goal_title={result.intents[0].goal_title!r}")
    else:
        print(f"  [OK] {name}: intents=[]（precondition 跳过，省一次 LLM 调用）")


async def run_a1_case(name, tool_calls, ctx, expect_reviews, expect_progress):
    llm_module.get_provider = lambda: FakeProvider(tool_calls)
    orch = CapabilityOrchestrator()
    result = await orch.run(
        trigger="STREAM_END",
        content="今天我读完了第三章",
        history=[],
        ctx=ctx,
    )
    assert len(result.reviews) == expect_reviews, \
        f"{name}: reviews 期望 {expect_reviews} 条，实际 {len(result.reviews)}"
    assert len(result.progress_suggestions) == expect_progress, \
        f"{name}: progress_suggestions 期望 {expect_progress} 条，实际 {len(result.progress_suggestions)}"
    if expect_reviews == 1:
        r = result.reviews[0]
        assert isinstance(r.progress_text, str) and r.progress_text, f"{name}: progress_text 空"
        print(f"  [OK] {name}: reviews[0] mood={r.mood!r} progress_text={r.progress_text!r}")
    if expect_progress == 1:
        p = result.progress_suggestions[0]
        assert 0 <= p.progress <= 100, f"{name}: progress 越界 {p.progress}"
        print(f"  [OK] {name}: progress[0] goal={p.goal_title!r} progress={p.progress} reason={p.reason!r}")
    if expect_reviews == 0 and expect_progress == 0:
        print(f"  [OK] {name}: reviews=[] 且 progress_suggestions=[]（无产出）")


def run_add_goal():
    """F. 添加目标 -> 落库 -> 星图数据源命中。对应前端『存为目标』按钮的写路径。"""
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


print("== A0 能力聚合链路验证（后端逻辑层）==")
run_case(
    "A. 含明确短期目标",
    [_goal_call({"title": "每天晨跑3公里", "type": "short", "polaris": "保持健康",
                 "milestones": [{"title": "买跑鞋"}, {"title": "制定计划"}], "due_days": 30})],
    expect_has_goal=True, expect_type="short", expect_due_days=30,
)
run_case("B. 无明确目标（纯闲聊）", [], expect_has_goal=False)
run_case("C. 工具参数缺 title（非法）", [_goal_call({"type": "long", "polaris": "x"})], expect_has_goal=False)

print("== A0 删除意图链路（直接驱动 Orchestrator）==")
asyncio.run(run_orchestrator_case(
    "D. 含删除意图 + 有目标标题",
    [_delete_call({"goal_title": "每天晨跑3公里"})],
    CapabilityContext(user_id=1, goal_titles=["每天晨跑3公里", "读完《深度工作》"]),
    expect_intents=1,
))
asyncio.run(run_orchestrator_case(
    "E. 含删除意图但无目标标题（precondition 跳过）",
    [_delete_call({"goal_title": "每天晨跑3公里"})],
    CapabilityContext(user_id=1, goal_titles=[]),
    expect_intents=0,
))

print("== A1 能力链路验证（daily_review + progress_quant，只产结果不落库）==")
asyncio.run(run_a1_case(
    "G. 含当日进展描述",
    [_review_call({"progress_text": "今天把方案文档写完了", "mood": "good", "blockers": ""})],
    CapabilityContext(user_id=1, goal_titles=["每天晨跑3公里"]),
    expect_reviews=1,
    expect_progress=0,
))
asyncio.run(run_a1_case(
    "H. 含目标推进描述 + 有目标标题",
    [_quant_call({"goal_title": "每天晨跑3公里", "progress": 60, "reason": "已坚持两周"})],
    CapabilityContext(user_id=1, goal_titles=["每天晨跑3公里", "读完《深度工作》"]),
    expect_reviews=0,
    expect_progress=1,
))
asyncio.run(run_a1_case(
    "I. progress_quant 但无目标标题（precondition 跳过）",
    [_quant_call({"goal_title": "每天晨跑3公里", "progress": 60, "reason": "已坚持两周"})],
    CapabilityContext(user_id=1, goal_titles=[]),
    expect_reviews=0,
    expect_progress=0,
))

print("== P2.4 添加目标链路验证（落库 -> 星图数据源）==")
run_add_goal()
print("全部通过 ✅")
