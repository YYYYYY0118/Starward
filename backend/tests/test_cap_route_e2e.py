import sys
import os
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import pytest


class FakeProvider:
    available = True
    model = "fake-model"

    def __init__(self, arguments: str):
        self._arguments = arguments

    async def function_call(self, messages, tools):
        return {
            "content": "",
            "tool_calls": [
                {
                    "index": 0,
                    "id": "call_x",
                    "type": "function",
                    "function": {
                        "name": "create_goal",
                        "arguments": self._arguments,
                    },
                }
            ],
            "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2},
        }


VALID_ARGS = (
    '{"title": "学习钢琴", "type": "long", "polaris": "掌握一门乐器", '
    '"start_date": "2025-07-18", "end_date": "2026-12-31", "krs": [{"title": "每日练习", '
    '"milestones": [{"title": "每日练习30分钟"}]}]}'
)

# 用户真实踩到的场景：DeepSeek 推理模型输出被截断，arguments 以
# 未闭合字符串结尾（"s…），严格 json.loads 会直接失败。
TRUNCATED_ARGS = (
    '{"title": "学钢琴", "type": "long", "end_date": "2026-12-31", '
    '"polaris": "用音乐表达自我，培养一项可以陪伴终身的艺术技能", '
    '"krs": [{"title": "选定乐器"}, {"title": "找到老师"}, '
    '{"title": "掌握指法"}, {"title": "弹奏第一曲"}], "s'
)

# 用户 2026-07-23 真实复现：krs 节点 title 本身被截断
# （"找到合适的琴或练 后缺失闭合引号）。旧容错只切最后 1 个逗号，
# 得到 {"title":...} 缺值 → GoalCreate 校验失败 → 静默丢草稿。
# 修复：从右到左逐逗号尝试截断，切到 title 之间即可保住前面内容。
TRUNCATED_PLAN_ARGS = (
    '{"title": "学习弹钢琴", "type": "long", "end_date": "2026-12-31", '
    '"krs": [{"title": "准备乐器与学习资源"}, {"title": "掌握基础识谱与指法"}, '
    '{"title": "完成第一首完整曲目"}], "start_date": "2025-07-10", '
    '"krs_extra": [{"title": "找到合适的琴或练'
)


@pytest.mark.parametrize("args,expect_title", [
    (VALID_ARGS, "学习钢琴"),
    (TRUNCATED_ARGS, "学钢琴"),
    (TRUNCATED_PLAN_ARGS, "学习弹钢琴"),
])
def test_cap_route_recovers_draft(client, auth_headers, monkeypatch, args, expect_title):
    """端到端：合法 / 截断 arguments 都应产出目标草稿（容错解析）。"""
    from app.services.llm import get_provider as _real

    fake = FakeProvider(args)
    monkeypatch.setattr("app.routes.chat.get_provider", lambda: fake)
    monkeypatch.setattr("app.services.llm.get_provider", lambda: fake)
    monkeypatch.setattr("app.services.llm.get_lightweight_provider", lambda: fake)

    resp = client.post(
        "/api/chat/capabilities",
        headers=auth_headers,
        json={"content": "我要学钢琴", "history": [], "persona": "default", "trigger": "STREAM_END"},
    )
    assert resp.status_code == 200, resp.text
    data = resp.json()
    assert isinstance(data.get("drafts"), list)
    assert len(data["drafts"]) >= 1, f"drafts 为空！body={resp.text}"
    assert data["drafts"][0].get("title") == expect_title
