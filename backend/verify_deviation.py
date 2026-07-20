"""B 防偏离引擎验证（沙箱可跑，无需外网/真机/真 Key）。

验证 deviation_detect 规则引擎：
  - short 目标过半程 + 无打卡 -> 返回 lag + stagnant
  - long 目标 end_date 临近 + 无打卡 -> 返回 lag + starving
  - GET /api/chat/deviations 触发扫描并落 Alert（去重），返回 DeviationOut[]

实现：复用 app + dependency_overrides 绕过鉴权；deviation 是规则引擎，不调 LLM，
故无需 monkeypatch get_provider。直接用 TestClient 预置目标 + 打扫描端点。
"""
import os
import sys
from datetime import date, timedelta

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from fastapi.testclient import TestClient

from app.main import app
from app.api.deps import get_current_user


class FakeUser:
    id = 1
    device_id = "verify-deviation"
    reminder_options = None


app.dependency_overrides[get_current_user] = lambda: FakeUser()


def setup_goals():
    """预置会触发偏离的目标。"""
    with TestClient(app) as client:
        start = (date.today() - timedelta(days=10)).isoformat()
        body = {
            "title": "准备软考",
            "type": "short",
            "polaris": "提升竞争力",
            "dueDays": 10,
            "startDate": start,
            "progress": 10,
        }
        r = client.post("/api/goals", json=body)
        assert r.status_code == 201, f"建 short 目标失败 {r.status_code} {r.text}"
        print(f"  [OK] 建 short 目标 startDate={start} dueDays=10 progress=10")

        end = (date.today() + timedelta(days=3)).isoformat()
        lstart = (date.today() - timedelta(days=40)).isoformat()
        body2 = {
            "title": "坚持阅读",
            "type": "long",
            "polaris": "终身学习",
            "startDate": lstart,
            "endDate": end,
            "progress": 20,
        }
        r2 = client.post("/api/goals", json=body2)
        assert r2.status_code == 201, f"建 long 目标失败 {r2.status_code} {r2.text}"
        print(f"  [OK] 建 long 目标 endDate={end} progress=20")


def run_scan(expect_types):
    with TestClient(app) as client:
        resp = client.get("/api/chat/deviations")
        assert resp.status_code == 200, f"status={resp.status_code} {resp.text}"
        data = resp.json()
        got = {d["deviationType"] for d in data}
        print(f"  [OK] /api/chat/deviations 返回 {len(data)} 条：{sorted(got)}")
        for t in expect_types:
            assert t in got, f"期望含 {t}，实际 {sorted(got)}"
        # severity 合法性
        for d in data:
            assert d["severity"] in ("low", "mid", "high"), f"severity 异常 {d}"
            assert d["goalId"] > 0, f"goalId 异常 {d}"
        print(f"  [OK] 偏离类型/严重度/goalId 均合法")


if __name__ == "__main__":
    print("== B 防偏离引擎验证（deviation_detect 规则扫描）==")
    setup_goals()
    run_scan(["lag", "stagnant", "starving"])
    print("全部通过 ✅")
