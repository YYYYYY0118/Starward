"""_default_dates 单元测试：自然语言 start_date（今天/明天/下周一）不再崩溃，且回退为真实 ISO。"""
from datetime import date, timedelta

from app.schemas.goal import GoalCreate
from app.capabilities.extract_goal import _default_dates


def _mk(**kw) -> GoalCreate:
    base = {"title": "学会钢琴", "type": "long"}
    base.update(kw)
    return GoalCreate(**base)


def test_start_date_today_literal_no_crash():
    # 复现线上崩溃：LLM 把字面「今天」填进 start_date
    g = _mk(start_date="今天")
    _default_dates(g)  # 不应抛 ValueError
    assert g.start_date == date.today().isoformat()


def test_start_date_tomorrow_and_next_monday():
    t = date.today()
    g1 = _mk(start_date="明天")
    _default_dates(g1)
    assert g1.start_date == (t + timedelta(days=1)).isoformat()

    g2 = _mk(start_date="下周一")
    _default_dates(g2)
    d = date.fromisoformat(g2.start_date)
    assert d.weekday() == 0 and d > t


def test_start_date_garbage_falls_back_to_today():
    # 归一化仍无法识别的原话 → 安全回退今天，不留脏数据
    g = _mk(start_date="从某个吉祥的日子开始")
    _default_dates(g)
    assert g.start_date == date.today().isoformat()


def test_end_date_relative_with_today_start():
    # start_date 为今天、end_date 为相对「一年后」→ 正确推算且不崩溃
    from app.utils.deadline import normalize_deadline
    g = _mk(start_date="今天", end_date="一年后")
    _default_dates(g)
    assert g.start_date == date.today().isoformat()
    assert g.end_date == normalize_deadline("一年后", date.today())


def test_end_date_relative_based_on_today_not_wrong_start():
    # 复现线上 bug：LLM 把 start 错抽成近期过去日期（2026-07-23，非今天），
    # end「一年后」必须基于今天推算，不能基于错误的 start
    # （否则会算出 2027-07-23 而非正确的 2027-07-27）。
    from app.utils.deadline import normalize_deadline
    wrong_start = (date.today() - timedelta(days=4)).isoformat()
    g = _mk(start_date=wrong_start, end_date="一年后")
    _default_dates(g)
    assert g.end_date == normalize_deadline("一年后", date.today())
    # start 也应被兜底归正为今天（近期过去 → 今天）
    assert g.start_date == date.today().isoformat()


def test_start_date_recent_past_normalized_to_today():
    # LLM 误把 start 抽成今天前 4 天 → 归正为今天（避免目标从过去开始）
    past = (date.today() - timedelta(days=4)).isoformat()
    g = _mk(start_date=past, end_date="一年后")
    _default_dates(g)
    assert g.start_date == date.today().isoformat()
