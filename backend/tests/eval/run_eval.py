"""extract_goal 离线评测骨架（P1）。

两种模式：
- replay（默认，零 API Key）：使用 golden_dataset.json 里的 recorded_tool_calls
  （即你用 tracer 抓到的真实模型输出，或人工编写的"理想输出"），
  跑一遍 parse + 打分。用于回归测试 parse 与评分逻辑本身。
- live（需 VOLCENGINE_API_KEY）：调用真实 VolcengineProvider，
  让模型真实抽取，再 parse + 打分。这才是真正的"抽取质量"评测。

打分维度（字段级）：
- title  归一后完全匹配
- type   匹配（默认 long）
- due_days 精确匹配（含 None vs int）
- polaris 存在且非空（软指标，expected 无则不计入）
- krs 关键结果标题集合匹配（归一后），含其下 milestones 标题集合

用法：
    python tests/eval/run_eval.py            # replay 模式
    python tests/eval/run_eval.py --mode live
"""
import argparse
import asyncio
import json
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from app.capabilities import get_capability
from app.services.llm import get_provider


def _norm(s: Any) -> str:
    return (s or "").strip()


def score_case(parsed: Optional[Dict], expected: Optional[Dict]) -> Dict:
    """返回 {ok, fields:{name:bool}}。"""
    if expected is None:
        return {"ok": parsed is None, "fields": {"expected_none": parsed is None}}
    if parsed is None:
        return {"ok": False, "fields": {"parsed_none": True}}
    fields: Dict[str, bool] = {}
    fields["title"] = _norm(parsed.get("title")) == _norm(expected.get("title"))
    fields["type"] = (parsed.get("type") or "long") == (expected.get("type") or "long")
    fields["due_days"] = parsed.get("due_days") == expected.get("due_days")
    if expected.get("polaris"):
        fields["polaris"] = bool(_norm(parsed.get("polaris")))

    def _kr_titles(krs):
        titles = set()
        for kr in (krs or []):
            titles.add(_norm(kr.get("title")))
            for m in (kr.get("milestones") or []):
                titles.add(_norm(m.get("title")))
        return titles

    exp_kr = _kr_titles(expected.get("krs"))
    got_kr = _kr_titles(parsed.get("krs"))
    if exp_kr:
        fields["krs"] = exp_kr == got_kr
    return {"ok": all(fields.values()), "fields": fields}


class ReplayProvider:
    """复刻 VolcengineProvider.function_call 接口，返回预录的 tool_calls。"""

    name = "replay"
    model = "replay"
    available = True

    def __init__(self, tool_calls: List[Dict]) -> None:
        self._tc = tool_calls

    async def function_call(self, messages, tools, **kwargs) -> Dict:
        return {"content": None, "tool_calls": self._tc, "usage": None}


async def run(mode: str = "replay") -> List[Tuple[str, str, Optional[Dict], Optional[str]]]:
    cap = get_capability("extract_goal")
    assert cap is not None
    data_path = Path(__file__).with_name("golden_dataset.json")
    dataset: List[Dict] = json.loads(data_path.read_text(encoding="utf-8"))

    provider = get_provider() if mode == "live" else None
    results: List[Tuple[str, str, Optional[Dict], Optional[str]]] = []

    for case in dataset:
        cid = case["id"]
        rec = case.get("recorded_tool_calls")
        if mode == "replay":
            if rec is None:  # 仅当 dataset 中缺 recorded_tool_calls 字段才跳（live 才有）
                results.append((cid, "SKIP", None, "no recorded_tool_calls (needs --mode live)"))
                continue
            # [] 是合法 replay：表示模型主动不调用工具（如 g3 无明确目标）
            prov = ReplayProvider(rec)
        else:  # live
            if not provider or not provider.available:
                results.append((cid, "SKIP", None, "provider unavailable (set VOLCENGINE_API_KEY)"))
                continue
            prov = provider
        result = await prov.function_call(
            [{"role": "user", "content": case["utterance"]}], [cap.tool_schema]
        )
        parsed = cap.parse(result)
        sc = score_case(parsed, case.get("expected"))
        results.append((cid, "OK" if sc["ok"] else "FAIL", sc, None))
    return results


def _print(results: List[Tuple[str, str, Optional[Dict], Optional[str]]]) -> None:
    print("\n=== extract_goal 离线评测 ===")
    total_fields = 0
    passed_fields = 0
    scored = 0
    for cid, status, sc, note in results:
        if status in ("OK", "FAIL"):
            scored += 1
            total_fields += len(sc["fields"])
            passed_fields += sum(1 for v in sc["fields"].values() if v)
            detail = " ".join(f"{k}:{'ok' if v else 'NO'}" for k, v in sc["fields"].items())
            print(f"[{status}] {cid:14s} {detail}")
        else:
            print(f"[{status}] {cid:14s} {note}")
    if scored:
        rate = passed_fields / total_fields * 100 if total_fields else 0
        print(f"\n字段匹配率: {passed_fields}/{total_fields} = {rate:.1f}%  (评分用例 {scored} 个)")
    else:
        print("\n无评分用例（replay 模式需每个 case 带 recorded_tool_calls）")


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--mode", choices=["replay", "live"], default="replay")
    args = p.parse_args()
    results = asyncio.run(run(args.mode))
    _print(results)


if __name__ == "__main__":
    main()
