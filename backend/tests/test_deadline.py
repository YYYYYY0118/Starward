"""normalize_deadline 单元测试：覆盖相对/绝对/中文数字/闰年裁剪等。"""
import pytest
from datetime import date, timedelta

from app.utils.deadline import normalize_deadline

BASE = date(2026, 7, 24)


@pytest.mark.parametrize("expr,expected", [
    ("一年", "2027-07-24"),
    ("三个月", "2026-10-24"),
    ("半年", "2027-01-24"),
    ("100天", "2026-11-01"),
    ("两周", "2026-08-07"),
    ("明年3月", "2027-03-01"),
    ("后年", "2028-07-24"),
    ("下个月", "2026-08-24"),
    ("Q1", "2026-03-01"),
    ("Q3", "2026-09-01"),
    ("一季度", "2026-10-24"),
    ("2027年7月24日", "2027-07-24"),
    ("2027-07-24", "2027-07-24"),
    ("7月24日", "2026-07-24"),
])
def test_normalize_relative_and_absolute(expr, expected):
    assert normalize_deadline(expr, BASE) == expected


def test_none_and_invalid():
    assert normalize_deadline(None, BASE) is None
    assert normalize_deadline("", BASE) is None
    assert normalize_deadline("hello", BASE) is None
    assert normalize_deadline("随便说说的", BASE) is None


def test_month_end_clamp_leap():
    # 1月31日 + 1个月 → 2月29日（闰年月末裁剪）
    assert normalize_deadline("1个月", date(2024, 1, 31)) == "2024-02-29"


def test_leap_feb29_plus_year():
    # 闰年 2024-02-29 + 1年 → 2025-02-28（平年裁剪，不能 29）
    assert normalize_deadline("一年", date(2024, 2, 29)) == "2025-02-28"


def test_today_anchors_return_today():
    # 「今天/现在/today」等以当前为基准 → 返回真实今天（与传入 base 无关）
    today_iso = date.today().isoformat()
    assert normalize_deadline("今天", BASE) == today_iso
    assert normalize_deadline("现在", BASE) == today_iso
    assert normalize_deadline("today", BASE) == today_iso
    assert normalize_deadline("从今天开始", BASE) == today_iso


def test_today_prefix_with_duration_uses_duration():
    # Q3 修复：含「今天/现在」类词但还有时长信号时，应按时长推算，而非早返回今天。
    assert normalize_deadline("从今天起三个月后", BASE) == "2026-10-24"
    assert normalize_deadline("现在开始两周后", BASE) == "2026-08-07"
    assert normalize_deadline("今天起一年后", BASE) == "2027-07-24"


def test_tomorrow_and_day_after():
    t = date.today()
    assert normalize_deadline("明天", BASE) == (t + timedelta(days=1)).isoformat()
    assert normalize_deadline("后天", BASE) == (t + timedelta(days=2)).isoformat()


def test_next_weekday():
    t = date.today()
    res = normalize_deadline("下周一", BASE)
    d = date.fromisoformat(res)
    assert d.weekday() == 0 and d > t
    # 本周一：结果仍为周一（今天即周一则该顺延到下周，星期仍是 0）
    res2 = normalize_deadline("本周一", BASE)
    assert date.fromisoformat(res2).weekday() == 0

