"""长目标拆解质量闸门（方案 B 增量 1）：代码校验 + 定向重拆。"""
import asyncio
import json
from unittest.mock import patch

from app.capabilities.goal_quality import (
    ensure_plan_quality,
    refine_goal_plan,
    validate_goal_plan,
)
from app.schemas.goal import GoalCreate, KRItemCreate, KRMilestoneCreate


def _kr(title: str, milestones: list) -> KRItemCreate:
    return KRItemCreate(
        title=title,
        milestones=[KRMilestoneCreate(title=t) for t in milestones],
    )


def _good_goal() -> GoalCreate:
    """一份应通过校验的高质量拆解。"""
    return GoalCreate(
        title="学会钢琴",
        type="long",
        krs=[
            _kr("掌握基础指法与手型", ["完成哈农第1-10条指法练习", "C大调音阶双手同步不出错"]),
            _kr("完整演奏两首入门曲目", ["单手分谱练熟《欢乐颂》", "双手合奏录音自查节奏"]),
        ],
    )


# —— validate_goal_plan ——

def test_validate_passes_good_plan():
    assert validate_goal_plan(_good_goal()) == []


def test_validate_skips_short_and_empty():
    assert validate_goal_plan(GoalCreate(title="读3本书", type="short")) == []
    assert validate_goal_plan(GoalCreate(title="学钢琴", type="long")) == []


def test_validate_allows_single_kr():
    """KR 数量下限已放宽：单 KR 长期目标合法通过，不再因数量触发重拆。"""
    g = _good_goal()
    g.krs = g.krs[:1]
    assert validate_goal_plan(g) == []


def test_validate_rejects_generic_milestone():
    g = _good_goal()
    g.krs[0].milestones[0] = KRMilestoneCreate(title="制定学习计划")
    issues = validate_goal_plan(g)
    assert any("套话" in i for i in issues)


def test_validate_rejects_too_short_milestone():
    g = _good_goal()
    g.krs[0].milestones[0] = KRMilestoneCreate(title="练琴")
    issues = validate_goal_plan(g)
    assert any("太笼统" in i for i in issues)


def test_validate_rejects_too_few_milestones():
    g = _good_goal()
    g.krs[0].milestones = [KRMilestoneCreate(title="完成哈农第1-10条指法练习")]
    issues = validate_goal_plan(g)
    assert any("至少 2 条" in i for i in issues)


def test_validate_rejects_duplicate_kr_titles():
    g = _good_goal()
    g.krs[1].title = g.krs[0].title
    issues = validate_goal_plan(g)
    assert any("不同维度" in i for i in issues)


def test_default_skeleton_passes_validation():
    """extract_goal 的兜底骨架必须能过校验，否则每次兜底都白耗一次 LLM 重拆。"""
    from app.capabilities.extract_goal import _default_krs

    g = GoalCreate(title="学会钢琴", type="long")
    g.krs = _default_krs(g)
    assert validate_goal_plan(g) == []


# —— refine_goal_plan（mock LLM）——

class _FakeProvider:
    def __init__(self, reply: str) -> None:
        self._reply = reply
        self.called = False

    @property
    def model(self) -> str:
        return "fake"

    async def chat(self, messages, **kwargs) -> str:
        self.called = True
        return self._reply


def _refined_krs_json() -> str:
    return json.dumps({
        "krs": [
            {"title": "掌握基础指法与手型",
             "milestones": [{"title": "完成哈农第1-10条指法练习"},
                            {"title": "C大调音阶双手同步不出错"}]},
            {"title": "完整演奏两首入门曲目",
             "milestones": [{"title": "单手分谱练熟《欢乐颂》"},
                            {"title": "双手合奏录音自查节奏"}]},
        ]
    }, ensure_ascii=False)


def test_refine_replaces_krs_on_valid_reply():
    g = _good_goal()
    g.krs[0].title = "坚持练习"  # 制造不合格：套话 KR（单 KR 现已合法）
    issues = validate_goal_plan(g)
    fake = _FakeProvider(_refined_krs_json())
    with patch("app.services.llm.get_provider", return_value=fake):
        ok = asyncio.run(refine_goal_plan(g, issues))
    assert ok is True
    assert fake.called
    assert len(g.krs) == 2
    assert validate_goal_plan(g) == []


def test_refine_keeps_original_when_reply_still_bad():
    g = _good_goal()
    g.krs[0].title = "坚持练习"  # 套话 KR 触发不合格
    original = [k.title for k in g.krs]
    bad_reply = json.dumps({"krs": [{"title": "制定学习计划", "milestones": []}]})
    fake = _FakeProvider(bad_reply)
    with patch("app.services.llm.get_provider", return_value=fake):
        ok = asyncio.run(refine_goal_plan(g, validate_goal_plan(g)))
    assert ok is False
    assert [k.title for k in g.krs] == original  # 原稿未被污染


def test_refine_handles_code_fence_reply():
    g = _good_goal()
    g.krs[0].title = "坚持练习"  # 套话 KR 触发不合格
    fenced = "```json\n" + _refined_krs_json() + "\n```"
    fake = _FakeProvider(fenced)
    with patch("app.services.llm.get_provider", return_value=fake):
        ok = asyncio.run(refine_goal_plan(g, validate_goal_plan(g)))
    assert ok is True


def test_ensure_plan_quality_noop_when_valid():
    """合格拆解不触发 LLM 调用（正常路径零成本）。"""
    g = _good_goal()
    fake = _FakeProvider(_refined_krs_json())
    with patch("app.services.llm.get_provider", return_value=fake):
        asyncio.run(ensure_plan_quality(g))
    assert fake.called is False


def test_ensure_plan_quality_degrades_without_llm():
    """LLM 不可用时静默保留原稿，不抛异常、不阻塞出卡。"""
    from app.services.llm import ProviderUnavailableError

    def _raise():
        raise ProviderUnavailableError("no key")

    g = _good_goal()
    g.krs = g.krs[:1]
    with patch("app.services.llm.get_provider", side_effect=_raise):
        asyncio.run(ensure_plan_quality(g))
    assert len(g.krs) == 1  # 原稿保留
