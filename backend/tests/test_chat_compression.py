"""Q39 上下文压缩（确定性滑动窗口）单元测试。

不依赖数据库 / LLM，直接验证纯函数 ``_estimate_tokens`` 与 ``_compress_messages``，
以及经 ``_build_messages`` 在真实 settings 阈值下对超长 history 的压缩行为。
"""
from app.routes.chat import (
    ChatHistoryItem,
    ChatRequest,
    _build_messages,
    _compress_messages,
    _estimate_tokens,
)


def _m(role: str, content: str) -> dict:
    return {"role": role, "content": content}


def test_estimate_tokens_positive():
    assert _estimate_tokens([_m("user", "你好世界测试")]) > 0


def test_no_compression_under_budget():
    msgs = [_m("system", "sys"), _m("user", "hi"), _m("assistant", "hello")]
    assert _compress_messages(msgs, max_tokens=1000) == msgs


def test_compression_keeps_system_and_tail():
    history = []
    for i in range(20):
        history.append(_m("user", "问题" + str(i) * 15))
        history.append(_m("assistant", "回答" + str(i) * 15))
    msgs = [_m("system", "sys")] + history + [_m("user", "当前问题")]
    out = _compress_messages(msgs, max_tokens=300, keep_recent_turns=6)
    # system 保留在首位
    assert out[0]["role"] == "system"
    # 含「已省略」占位摘要
    assert any(m["role"] == "system" and "已省略" in m["content"] for m in out)
    # 末条始终是当前用户问题
    assert out[-1]["role"] == "user"
    assert out[-1]["content"] == "当前问题"
    # 条数显著减少：system + summary + 最近6轮(12) + 当前(1) = 15
    assert len(out) == 15
    assert len(out) < len(msgs)


def test_compression_without_system_prefix():
    history = [_m("user", "u" + str(i) * 15) for i in range(20)]
    history += [_m("assistant", "a" + str(i) * 15) for i in range(20)]
    msgs = history + [_m("user", "最后")]
    out = _compress_messages(msgs, max_tokens=300, keep_recent_turns=4)
    assert out[-1]["content"] == "最后"
    assert len(out) < len(msgs)
    assert any(m["role"] == "system" and "已省略" in m["content"] for m in out)


def test_build_messages_compresses_long_history():
    # 用真实 settings.CHAT_CONTEXT_MAX_TOKENS（默认 3000）触发压缩
    history = [ChatHistoryItem(role="user", content="x" * 80) for _ in range(100)]
    req = ChatRequest(content="现在问什么", history=history, persona="gentle")
    out = _build_messages(req, "SYSTEM_PROMPT_TEXT")
    assert out[0]["role"] == "system"
    assert out[-1]["role"] == "user"
    assert out[-1]["content"] == "现在问什么"
    assert any(m["role"] == "system" and "已省略" in m["content"] for m in out)
    # 远少于原始的 102 条
    assert len(out) < 105
