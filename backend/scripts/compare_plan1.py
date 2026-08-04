#!/usr/bin/env python3
"""方案1 前后效果 A/B 对比脚本（Starward 后端）。

同一后端进程、同一真实方舟 key，对固定测试集的每个 prompt 分别验证：
  · 旧链路 (force_merge=false)：chat_stream 纯文本 + 流后再发 /api/chat/capabilities 拿能力
  · 新链路 (force_merge=true) ：chat_stream 内合并编排，capabilities 块随流返回
对比维度：
  1) 能力识别一致性：drafts/intents 数量是否一致（真实 LLM 有抖动，数量一致即大概率等价）
  2) 首字延迟 TTFT：脚本侧从发请求到首个文本到达
  3) LLM 调用数：旧链路 2 次 / 新链路 1 次（见后端日志 [CHAT][plan1][metrics]）

用法：
  export STARWARD_TOKEN="<Bearer token>"          # 从 App 登录后抓取的 token
  export STARWARD_BASE="http://localhost:8000"     # 可选，默认 localhost:8000
  python backend/scripts/compare_plan1.py
依赖：httpx（后端 venv 已含；或 pip install httpx）
"""
import os
import sys
import json
import time
import asyncio

try:
    import httpx
except ImportError:
    sys.exit("需要 httpx：pip install httpx 或用后端 venv 运行本脚本")

BASE = os.environ.get("STARWARD_BASE", "http://localhost:8000").rstrip("/")
TOKEN = os.environ.get("STARWARD_TOKEN", "")
if not TOKEN:
    sys.exit("请先设置环境变量 STARWARD_TOKEN（App 登录后抓取的 Bearer token）")

STREAM_URL = f"{BASE}/api/chat/stream"
CAPS_URL = f"{BASE}/api/chat/capabilities"
HEADERS = {"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"}

# 固定测试集（覆盖 5 类 trigger）
TEST_CASES = [
    ("新建目标", "我想坚持每天跑步 30 分钟，三个月减 5 斤"),
    ("删除目标", "把'学英语'那个目标删掉"),
    ("日报复盘", "今天我完成了晨间冥想，但没去健身"),
    ("模糊/多意图", "最近想提升自己，又能多陪家人"),
    ("纯闲聊", "今天天气真不错"),
]


def _count_caps(caps):
    """返回 (drafts 数, intents 数)。"""
    if not caps:
        return 0, 0
    drafts = caps.get("drafts") or []
    intents = caps.get("intents") or []
    return len(drafts), len(intents)


def summarize_caps(caps):
    if not caps:
        return "无卡"
    d, i = _count_caps(caps)
    clar = len(caps.get("clarifications") or [])
    if d == 0 and i == 0 and clar == 0:
        return "空块(已处理)"
    parts = []
    if d:
        parts.append(f"drafts={d}")
    if i:
        parts.append(f"intents={i}")
    if clar:
        parts.append(f"clar={clar}")
    return " ".join(parts)


async def _stream_once(client, content, force_merge):
    """请求 chat_stream，返回 (text, caps_payload_or_None, ttft_ms)。

    force_merge=false 时流内不含 capabilities 块（caps=None，需另查 /capabilities）；
    force_merge=true 时 caps 随流返回。
    """
    body = {"content": content, "history": [], "force_merge": force_merge}
    text_parts = []
    caps = None
    ttft_ms = -1.0
    t0 = time.perf_counter()
    first = True
    async with client.stream("POST", STREAM_URL, headers=HEADERS, json=body, timeout=120) as resp:
        if resp.status_code != 200:
            return f"<HTTP {resp.status_code}>", None, -1.0
        async for line in resp.aiter_lines():
            if not line.startswith("data:"):
                continue
            raw = line[5:].strip()
            if raw == "[DONE]":
                break
            try:
                evt = json.loads(raw)
            except json.JSONDecodeError:
                continue
            if "choices" in evt:
                c = evt["choices"][0].get("delta", {}).get("content")
                if c:
                    if first:
                        ttft_ms = (time.perf_counter() - t0) * 1000
                        first = False
                    text_parts.append(c)
            elif evt.get("type") == "capabilities":
                caps = evt.get("payload")
    return "".join(text_parts), caps, ttft_ms


async def _caps_once(client, content):
    """旧链路：单独请求 /api/chat/capabilities 拿能力结果（trigger=STREAM_END）。"""
    body = {"content": content, "history": [], "trigger": "STREAM_END", "last_assistant": ""}
    try:
        r = await client.post(CAPS_URL, headers=HEADERS, json=body, timeout=120)
        if r.status_code != 200:
            return None
        return r.json()
    except Exception:
        return None


async def main():
    async with httpx.AsyncClient() as client:
        print(f"{'用例':<14}|{'链路':<5}|{'TTFT(ms)':>8}|{'能力':<16}| 回复摘要")
        print("-" * 92)
        for name, prompt in TEST_CASES:
            # 旧链路：stream(无卡) + 单独 capabilities
            old_text, _, old_ttft = await _stream_once(client, prompt, False)
            old_caps = await _caps_once(client, prompt)
            # 新链路：stream 内含 capabilities 块
            new_text, new_caps, new_ttft = await _stream_once(client, prompt, True)

            od, oi = _count_caps(old_caps)
            nd, ni = _count_caps(new_caps)
            match = "✅一致" if (od == nd and oi == ni) else "⚠️差异"

            print(f"{name:<14}|{'旧':<5}|{old_ttft:>7.0f}|{summarize_caps(old_caps):<16}| {old_text[:18]}")
            print(f"{'':<14}|{'新':<5}|{new_ttft:>7.0f}|{summarize_caps(new_caps):<16}| {new_text[:18]}  {match}")
            print("-" * 92)
        print("说明：真实 LLM 有自然抖动，drafts/intents 数量一致即大概率等价；若出现 ⚠️差异，")
        print("      查看后端 [CHAT][plan1][metrics] 日志并复核出卡内容结构，必要时多跑几轮取稳定结论。")


if __name__ == "__main__":
    asyncio.run(main())
