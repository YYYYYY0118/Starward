"""eval replay 回归（pytest 接入，CI 可跑，零 API Key）。"""
import asyncio

from run_eval import run


def test_eval_replay_runs_and_scores():
    results = asyncio.run(run("replay"))
    assert results, "golden dataset 为空"
    scored = [r for r in results if r[1] in ("OK", "FAIL")]
    assert scored, "replay 模式下没有任何可评分用例（检查 recorded_tool_calls）"
    # 至少 g1/g2 应通过（与 recorded 完全一致）
    by_id = {r[0]: r for r in results}
    assert by_id["g1-long-habit"][1] == "OK"
    assert by_id["g2-short-task"][1] == "OK"
