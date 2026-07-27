"""Q39 上下文压缩（确定性滑动窗口）单元测试。

不依赖数据库 / LLM，直接验证纯函数 ``_estimate_tokens`` 与 ``_compress_messages``，
以及经 ``_build_messages`` 在真实 settings 阈值下对超长 history 的压缩行为。
"""
from app.routes.chat import (
    ChatHistoryItem,
    ChatRequest,
    _build_messages,
    _collapse_intra_repetition,
    _compress_messages,
    _estimate_tokens,
    _sanitize_history,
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
    # 用真实 settings.CHAT_CONTEXT_MAX_TOKENS（默认 3000）触发压缩。
    # 注意：内容需「多样」——若全为相同短串，会被 _sanitize_history 去刷屏折叠，
    # 反而不会触发窗口压缩。这里带下标保证内容各异。
    history = [ChatHistoryItem(role="user", content="x" * 80 + str(i)) for i in range(100)]
    req = ChatRequest(content="现在问什么", history=history, persona="gentle")
    out = _build_messages(req, "SYSTEM_PROMPT_TEXT")
    assert out[0]["role"] == "system"
    assert out[-1]["role"] == "user"
    assert out[-1]["content"] == "现在问什么"
    assert any(m["role"] == "system" and "已省略" in m["content"] for m in out)
    # 远少于原始的 102 条
    assert len(out) < 105


def test_collapse_intra_repetition():
    # 整条由同一短串整除重复 -> 折叠
    assert _collapse_intra_repetition("目标执行细节记录" * 50) == "目标执行细节记录（重复 50 次）"
    assert _collapse_intra_repetition("收到，已记录你的进展" * 25) == "收到，已记录你的进展（重复 25 次）"
    # 正常多句文本不误伤
    assert _collapse_intra_repetition("我想学钢琴，每天练一小时") == "我想学钢琴，每天练一小时"
    # 短串重复但 <3 次不折叠
    assert _collapse_intra_repetition("嗨" * 2) == "嗨嗨"
    # 空 / 极短
    assert _collapse_intra_repetition("") == ""
    assert _collapse_intra_repetition("你好") == "你好"


def test_sanitize_history_collapses_spam_turns():
    # 模拟日志里的刷屏：用户重复同句 + 助手回声，多轮交替
    spam_user = "目标执行细节记录" * 30
    echo_asst = "收到，已记录你的进展" * 10
    msgs = [_m("system", "SYS")]
    for _ in range(8):
        msgs.append(_m("user", spam_user))
        msgs.append(_m("assistant", echo_asst))
    msgs.append(_m("user", "现在呢"))  # 真实当前问题，应保留
    out = _sanitize_history(msgs)
    # 刷屏被折叠为 1 轮 + 标注；当前问题保留
    assert out[0] == _m("system", "SYS")
    user_turns = [m for m in out if m["role"] == "user"]
    # 当前问题「现在呢」独立保留，不并入折叠标注
    assert any(m["content"] == "现在呢" for m in out)
    # 折叠后的刷屏轮带标注且远少于原始 16 条历史
    assert any("用户重复发送相同内容" in m["content"] for m in out)
    assert len(out) < len(msgs)
    # 折叠后单条不再含巨量重复原文
    assert all("目标执行细节记录" * 30 not in m["content"] for m in out)


def test_sanitize_keeps_diverse_history():
    # 内容各异的正常对话不被折叠
    msgs = [_m("system", "SYS")]
    for i in range(10):
        msgs.append(_m("user", f"我第{i}个目标想学吉他"))
        msgs.append(_m("assistant", f"好的，帮你记下第{i}个目标"))
    out = _sanitize_history(msgs)
    assert len(out) == len(msgs)  # 无折叠
    assert all("用户重复发送相同内容" not in m["content"] for m in out)
