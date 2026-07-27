"""L3 语义记忆抽取 + 落库逻辑（从 chat.py 物理搬出，归 Memory Agent 所有）。

职责：把“本轮对话”抽成结构化记忆片段，并与已有记忆语义比对
（冲突→update / 重复→skip / 全新→add），落库后于下一次召回注入 system。

全程异常在调用方（``MemoryAgent._run_job``）降级，这里只做解析/抽取的容错。
"""
from __future__ import annotations

import json
import logging
import re
from datetime import datetime, timezone
from typing import Dict, List, Optional

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.agents.memory_agent.prompts import MEMORY_EXTRACTION_PROMPT
from app.models import Memory
from app.services.llm.tracing import span

logger = logging.getLogger("starward.memory_agent")

# 新事实信号词（命中即视为值得抽取记忆）；L3 降频前置过滤用，纯规则零成本。
_SIGNAL_WORDS = (
    "喜欢", "讨厌", "反感", "不爱", "习惯", "每天", "每周", "工作日", "周末",
    "记住", "记着", "我的目标", "我的计划", "我定下", "我决定", "我打算",
    "我计划", "我准备", "我开始了", "戒", "开始", "截止", "到期", "日期",
    "生日", "家住", "工作", "公司", "城市", "老家", "名字叫", "我叫", "我姓",
    "称呼我", "偏好", "最讨厌", "最怕", "目标是", "想", "希望", "打算",
)

# 硬事实正则（高置信结构化事实，零 LLM 成本直接抽）：日期 / 时间 / 数量单位。
_HARD_FACT_PATTERNS = [
    re.compile(r"\d{4}年\d{1,2}月\d{1,2}日"),
    re.compile(r"\d{1,2}月\d{1,2}日"),
    re.compile(r"\d{1,2}[:：]\d{2}"),
    re.compile(r"\d+(?:\.\d+)?\s*(?:kg|公斤|斤|公里|km|小时|分钟|天|周|个月)"),
]


def should_extract_memory(user_text: str, assistant_text: str) -> bool:
    """L3 降频前置过滤：仅当本轮对话「看起来有新事实」才投递 LLM 抽取。

    命中信号词或用户文本足够长（≥20 字）→ True；超短闲聊/确认 → False。
    纯规则、零 LLM 成本，避免对「好的」「谢谢」这类对话无效调用模型。
    """
    if not user_text or not assistant_text:
        return False
    u = user_text.strip()
    if any(w in u for w in _SIGNAL_WORDS):
        return True
    # 较长文本大概率含信息，仍投递；过短且无信号视为闲聊
    return len(u) >= 20


def extract_hard_facts(text: str) -> List[str]:
    """规则 NER：从用户文本抽高置信结构化硬事实（日期/时间/数量），零 LLM 成本。

    去重后返回；这些事实作为 add 项直接落库，与 LLM 抽到的软事实合并。
    """
    if not text:
        return []
    facts: List[str] = []
    for pat in _HARD_FACT_PATTERNS:
        for m in pat.findall(text):
            fact = m.strip()
            if fact and fact not in facts:
                facts.append(fact)
    return facts


def parse_json_array(raw: str) -> Optional[list]:
    """容错解析 LLM 返回的 JSON 数组：先整体解析，失败再尝试从 ```json 围栏/裸数组提取。"""
    try:
        data = json.loads(raw)
        if isinstance(data, list):
            return data
    except (json.JSONDecodeError, TypeError):
        pass
    m = re.search(r"\[.*\]", raw, re.DOTALL)
    if not m:
        return None
    try:
        data = json.loads(m.group(0))
    except Exception:
        return None
    return data if isinstance(data, list) else None


def normalize_item(item: object) -> Optional[Dict]:
    """校验单个 LLM 输出项并归一化字段；非法/无价值返回 None（丢弃）。"""
    if not isinstance(item, dict):
        return None
    action = item.get("action")
    if action == "skip":
        return {"action": "skip"}
    if action not in ("add", "update"):
        return None
    content = (item.get("content") or "").strip()
    if not content:
        return None
    cat = item.get("category", "context")
    if cat not in ("preference", "habit", "context", "constraint"):
        cat = "context"
    imp = item.get("importance", 2)
    if not isinstance(imp, int) or imp < 1 or imp > 3:
        imp = 2
    return {
        "action": action,
        "memory_id": item.get("memory_id"),
        "content": content,
        "category": cat,
        "importance": imp,
    }


def _merge_hard_facts(parsed: List[Dict], hard_facts: List[str]) -> List[Dict]:
    """把规则抽到的硬事实作为 add 项并入；与已有结果按字符串包含去重，避免重复落库。"""
    seen = {p.get("content") for p in parsed if p.get("content")}
    for fact in hard_facts:
        if any(fact in c or c in fact for c in seen):
            continue
        parsed.append(
            {
                "action": "add",
                "content": fact,
                "category": "context",
                "importance": 2,
            }
        )
        seen.add(fact)
    return parsed


async def extract_memories(
    provider,
    user_text: str,
    assistant_text: str,
    existing: List[Memory],
    user_id: Optional[int] = None,
    conversation_id: Optional[int] = None,
) -> List[Dict]:
    """抽取本轮记忆：先规则硬事实（零 LLM 成本），再 LLM 软事实，合并去重。

    硬事实（日期/时间/数量）经正则直接抽出，不消耗 LLM token；软事实交 LLM
    结构化抽取。两者合并时按字符串包含去重，避免重复落库。
    """
    # 1) 规则硬事实（不调 LLM）
    hard_facts = extract_hard_facts(user_text)
    # 2) LLM 抽软事实
    existing_block = "\n".join(
        f"{i + 1}. [id={m.id}] ({m.category},{m.importance}) {m.content}"
        for i, m in enumerate(existing)
    ) or "（无）"
    system = MEMORY_EXTRACTION_PROMPT.format(existing_block=existing_block)
    messages = [
        {"role": "system", "content": system},
        {"role": "user", "content": f"用户：{user_text}\n助手：{assistant_text}"},
    ]
    try:
        async with span(name="memory_extract", kind="memory", user_id=user_id, model=provider.model, conversation_id=conversation_id) as s:
            s.set_input(messages=messages)
            raw = await provider.chat(messages)
            s.set_output(content=raw[:500] if raw else "")
    except Exception:
        logger.warning("memory extraction LLM call failed", exc_info=True)
        raw = "[]"
    data = parse_json_array(raw)
    parsed = [
        norm for item in (data or []) if (norm := normalize_item(item)) is not None
    ]
    # 3) 合并硬事实（规则抽到的结构化事实，避免与 LLM 结果重复）
    return _merge_hard_facts(parsed, hard_facts)


async def apply_extractions(
    db: AsyncSession,
    user_id: int,
    conversation_id: Optional[int],
    parsed: List[Dict],
) -> None:
    """把 LLM 解析的结构化结果落库：add→新增 / update→刷新已有 / skip→忽略。"""
    now = datetime.now(timezone.utc)
    for item in parsed:
        action = item["action"]
        if action == "skip":
            continue
        if action == "update":
            mid = item.get("memory_id")
            if mid is not None:
                mem = await db.get(Memory, mid)
                if mem is not None and mem.user_id == user_id:
                    mem.content = item["content"]
                    mem.category = item["category"]
                    mem.importance = item["importance"]
                    mem.last_reinforced_at = now
                    db.add(mem)
            continue
        # add
        db.add(
            Memory(
                user_id=user_id,
                content=item["content"],
                category=item["category"],
                importance=item["importance"],
                source_conversation_id=conversation_id,
            )
        )
