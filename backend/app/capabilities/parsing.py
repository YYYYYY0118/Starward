"""LLM tool_call arguments 容错解析（拆包自原 capabilities.py，逻辑逐行等价）。

模型生成长 JSON 时极易出现截断（字符串未闭合）、多余括号、尾逗号等
瑕疵；此前用严格 json.loads，任何错误都静默 return None 导致草稿被丢弃、
目标卡永不出现且无日志。这里改为「尽力修复 + 打 warning」，把可恢复的
畸形输入转成合法 dict，救回大部分本应产出的草稿。
"""
import json
import logging
import re
from typing import Dict, List, Optional

logger = logging.getLogger(__name__)


def _extract_first_balanced(s: str) -> Optional[str]:
    """切出文本里第一个配平的大括号对象（处理多余括号/尾部残余）。

    从首个 '{' 起按括号深度走到 depth 归零，返回该子串；找不到配平对象返回 None。
    字符串内的括号/转义均会被正确忽略。
    """
    start = s.find('{')
    if start < 0:
        return None
    depth = 0
    in_str = False
    esc = False
    for i in range(start, len(s)):
        c = s[i]
        if esc:
            esc = False
            continue
        if c == '\\' and in_str:
            esc = True
            continue
        if c == '"':
            in_str = not in_str
            continue
        if in_str:
            continue
        if c == '{':
            depth += 1
        elif c == '}':
            depth -= 1
            if depth == 0:
                return s[start:i + 1]
    return None


def _close_brackets(s: str) -> str:
    """逆序闭合未闭合括号，并补闭合可能被截断的字符串、去掉尾逗号。"""
    s = re.sub(r',\s*$', '', s.strip())
    stack: List[str] = []
    in_str = False
    esc = False
    for c in s:
        if esc:
            esc = False
            continue
        if c == '\\' and in_str:
            esc = True
            continue
        if c == '"':
            in_str = not in_str
            continue
        if in_str:
            continue
        if c in '[{':
            stack.append(c)
        elif c in ']}':
            if stack:
                stack.pop()
    closing = ''
    if in_str:
        closing += '"'
    closing += ''.join(']' if b == '[' else '}' for b in reversed(stack))
    return s + closing


def _recover_truncated(s: str) -> Optional[str]:
    """尽力修复被截断的 JSON 文本（模型输出被 max_tokens/推理截断）。

    1) 仅缺闭合括号：直接逆序补上；
    2) 截断发生在某嵌套字段值中间：从右到左逐层在逗号处丢弃尾部，
       取首个能解析出合法 JSON 的片段——避免“只切一刀”漏掉更外层结构，
       导致内层字段残缺（如 plan 节点丢了 title 触发校验失败）；
    3) 退路：取首个配平对象。
    """
    s = s.strip()
    s = re.sub(r',\s*$', '', s)
    # 1) 仅缺闭合括号
    candidate = _close_brackets(s)
    try:
        json.loads(candidate)
        return candidate
    except json.JSONDecodeError:
        pass
    # 2) 截断发生在嵌套字段值中间：从右到左逐逗号尝试
    comma_positions = [m.start() for m in re.finditer(r',', s)]
    for pos in reversed(comma_positions):
        cand = _close_brackets(s[:pos])
        try:
            json.loads(cand)
            return cand
        except json.JSONDecodeError:
            continue
    # 3) 退路：首个配平对象
    return _extract_first_balanced(s)


def _safe_json_loads(raw: object) -> Optional[Dict]:
    """容错解析 tool_call arguments：严格 → 配平提取 → 截断修复。

    返回解析后的 dict；全失败返回 None（但会打 warning，不再静默）。
    raw 已是 dict 则原样返回；非字符串/空串返回 None。
    """
    if isinstance(raw, dict):
        return raw
    if not isinstance(raw, str) or raw.strip() == '':
        return None
    s = raw.strip()
    # 1) 严格解析
    try:
        return json.loads(s)
    except json.JSONDecodeError:
        pass
    # 2) 配平提取（处理多余括号 / 尾部残余）
    balanced = _extract_first_balanced(s)
    if balanced is not None and balanced != s:
        try:
            return json.loads(balanced)
        except json.JSONDecodeError:
            pass
    # 3) 截断修复（处理模型输出被截断）
    recovered = _recover_truncated(s)
    if recovered is not None:
        logger.warning(
            "能力抽取 arguments 经容错修复后解析成功（原 JSON 非法，可能模型输出截断）：%s",
            raw[:160],
        )
        return json.loads(recovered)
    logger.warning(
        "能力抽取 arguments JSON 解析失败，草稿被丢弃：%s", raw[:160]
    )
    return None
