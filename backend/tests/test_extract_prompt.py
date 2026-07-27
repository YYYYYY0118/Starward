"""extract_goal 软门 prompt 回归测试：last_assistant 不应再指令 LLM 自行回 drafts=[] 抑制出卡。"""
from app.capabilities.base import CapabilityContext
from app.capabilities.extract_goal import _build_extract_prompt


def test_soft_gate_no_longer_suppresses_on_question():
    # 上一条是温暖收尾句（真实误伤样本），prompt 必须：
    # ① 含「不据此抑制出卡」之类明确不抑制指引；② 不再含「则本轮回传 drafts=[]」旧抑制指令。
    last = (
        "慢慢来，用一年时间从容地培养手感，反而更容易爱上吉他呢～"
        "这个目标卡片会在信息齐全的时候自动生成，到时候记得回来看看，"
        "一起守护你的节奏。"
    )
    ctx = CapabilityContext(user_id=1, last_assistant=last)
    prompt = _build_extract_prompt(ctx)
    assert "不要据此抑制出卡" in prompt
    assert "则本轮回传 drafts=[]" not in prompt
    # 上一条原文应作为上下文注入，便于 LLM 理解对话流
    assert last in prompt
