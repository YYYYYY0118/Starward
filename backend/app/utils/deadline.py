"""自然语言目标时限 → 精确 ISO 日期（确定性规则，不依赖 LLM）。

为什么需要：extract_goal 让 LLM 用 function_call 直接填 end_date/start_date，
相对/自然语言时间（「一年」「三个月」「明年3月」「Q3」「半年」）LLM 极易算错
（跨年/闰年、基准日、格式）。这里在落库前用规则归一化，不再靠模型硬填日期。

normalize_deadline(expr, base_date) -> ISO(YYYY-MM-DD) | None
- 已是合法 ISO → 原样返回（格式化）。
- 相对/绝对自然语言 → 基于 base_date 推算。
- 无法解析 → 返回 None（调用方保留原值或转主对话追问）。
"""
from __future__ import annotations

import calendar
import re
from datetime import date, timedelta

# 中文数字 → 阿拉伯（仅当后接量词时才替换，避免误伤「下个月」「明年」等结构）
_NUM_MAP = {
    "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5,
    "六": 6, "七": 7, "八": 8, "九": 9, "十": 10,
}


def _preprocess(s: str) -> str:
    """把「三个月 / 半年 / 一季度 / 两周」等中文数字表达转成阿拉伯数字，便于后续正则。"""
    out = s
    out = re.sub(r"半\s*(年|个?月)", r"0.5\1", out)
    for cn, num in _NUM_MAP.items():
        out = re.sub(rf"{cn}\s*(年|个?月|个?周|个?天|季度)", rf"{num}\1", out)
    return out


def _clamp(y: int, m: int, d: int) -> str | None:
    """构造 ISO，月末裁剪 + 容错；非法返回 None。"""
    if m < 1 or m > 12:
        return None
    last = calendar.monthrange(y, m)[1]
    try:
        return date(y, m, min(d, last)).isoformat()
    except ValueError:
        return None


def _add_months(d: date, months: int) -> str:
    total = d.month - 1 + months
    y = d.year + total // 12
    m = total % 12 + 1
    return _clamp(y, m, d.day) or d.isoformat()


def normalize_deadline(expr: str | None, base_date: date | None = None) -> str | None:
    """把时限表达解析为 ISO(YYYY-MM-DD)；无法解析返回 None。"""
    if not expr or not str(expr).strip():
        return None
    s = _preprocess(str(expr).strip())
    base = base_date or date.today()

    # 1) 已是 ISO：YYYY-MM-DD / YYYY/MM/DD
    m = re.fullmatch(r"(\d{4})[-/](\d{1,2})[-/](\d{1,2})", s)
    if m:
        return _clamp(int(m.group(1)), int(m.group(2)), int(m.group(3)))

    # 2) 中文绝对：2027年7月24日 / 2027年7月
    m = re.search(r"(\d{4})\s*年\s*(\d{1,2})\s*月(?:\s*(\d{1,2})\s*日?)?", s)
    if m:
        d = int(m.group(3)) if m.group(3) else 1
        return _clamp(int(m.group(1)), int(m.group(2)), d)

    # 2.5) 注意：今天/现在类词不再做早返回——否则「从今天起三个月后」会被截成今天。
    #       仅当全句其它日期信号（绝对日期/年月周日/时长）都未命中，才在末尾兜底退回今天（见 11 段之后）。
    # 2.6) 明天 / 后天
    if "后天" in s:
        return (date.today() + timedelta(days=2)).isoformat()
    if "明天" in s:
        return (date.today() + timedelta(days=1)).isoformat()
    # 2.7) 本周X / 下周X（周一到周日）
    wm = re.search(r"(本|下)\s*周\s*([一二三四五六日天1234567])", s)
    if wm:
        wmap = {"一": 0, "二": 1, "三": 2, "四": 3, "五": 4, "六": 5, "日": 6, "天": 6,
                "1": 0, "2": 1, "3": 2, "4": 3, "5": 4, "6": 5, "7": 6}
        target = wmap[wm.group(2)]
        days_ahead = (target - date.today().weekday()) % 7
        if wm.group(1) == "下":
            days_ahead = days_ahead if days_ahead > 0 else days_ahead + 7
        elif days_ahead == 0:
            days_ahead = 7  # 本周X 已过（就是今天）→ 顺延一周，避免回退到过去
        return (date.today() + timedelta(days=days_ahead)).isoformat()

    # 2.75) 年 + 数字月 + 底/末：明年3月底 → 次年3月最后一天（须先于 2.8，避免被「3月底」误吞年份）
    ym = re.search(r"(今|本|明|后)?\s*年\s*(\d{1,2})\s*月\s*[底末]", s)
    if ym:
        mod = ym.group(1) or "今"
        y = base.year
        if mod == "明":
            y += 1
        elif mod == "后":
            y += 2
        mo = int(ym.group(2))
        if 1 <= mo <= 12:
            return _clamp(y, mo, 31)

    # 2.8) 数字月 + 底/末：10月底 → 当年 10 月最后一天（须先于 2.85 规则，避免被「月」前缀误吞）
    dm = re.search(r"(\d{1,2})\s*月\s*[底末]", s)
    if dm:
        mo = int(dm.group(1))
        if 1 <= mo <= 12:
            return _clamp(base.year, mo, 31)

    # 2.85) 本/下/次 月 + 底/末（前缀可省略，省略即当月）：下个月底 → 下个月最后一天；月底 → 当月最后一天
    # 须置于「下个月」(#10) 之前，否则「下个月底」会被当成「下个月同日」截走。
    me = re.search(r"(本|这个|这|下|次)?\s*个?\s*月\s*[底末]", s)
    if me:
        mod = me.group(1) or ""
        y, m = base.year, base.month
        if mod in ("下", "次"):
            y2, m2 = (y, m + 1) if m < 12 else (y + 1, 1)
            return _clamp(y2, m2, 31)
        return _clamp(y, m, 31)  # 本/这个/这/空 → 当月最后一天

    # 2.9) 年尾：年底/年末/年底前/明年底/后年底 → 该年 12-31（须先于「明年」#9 规则）
    ym = re.search(r"(今|本|明|后)?\s*年\s*(底|末)", s)
    if ym:
        mod = ym.group(1) or "今"
        y = base.year
        if mod == "明":
            y += 1
        elif mod == "后":
            y += 2
        return _clamp(y, 12, 31)

    # 3) 相对：N 年
    m = re.search(r"(\d+(?:\.\d+)?)\s*年", s)
    if m:
        return _add_months(base, int(round(float(m.group(1)) * 12)))

    # 4) 相对：N 个月（带「个」）
    m = re.search(r"(\d+(?:\.\d+)?)\s*个\s*月", s)
    if m:
        return _add_months(base, int(round(float(m.group(1)))))

    # 5) 相对：N 周
    m = re.search(r"(\d+(?:\.\d+)?)\s*个?\s*周", s)
    if m:
        return (base + timedelta(weeks=float(m.group(1)))).isoformat()

    # 6) 相对：N 天
    m = re.search(r"(\d+(?:\.\d+)?)\s*个?\s*天", s)
    if m:
        return (base + timedelta(days=float(m.group(1)))).isoformat()

    # 7) 半年
    if "0.5年" in s or "半年" in s:
        return _add_months(base, 6)

    # 8) 季度：Q1-Q4 / 一个季度
    mq = re.search(r"Q\s*([1-4])", s, re.IGNORECASE)
    if mq:
        return _clamp(base.year, int(mq.group(1)) * 3, 1)
    if "季度" in s:
        return _add_months(base, 3)

    # 9) 明年 / 后年（可带月份）
    if "后年" in s:
        return _add_months(base, 24)
    if "明年" in s:
        mm = re.search(r"(\d{1,2})\s*月", s)
        mo = int(mm.group(1)) if mm else 1
        return _clamp(base.year + 1, mo, 1)

    # 10) 下个月 / 下季度
    if re.search(r"下\s*个?\s*月", s):
        return _add_months(base, 1)
    if "下季度" in s:
        return _add_months(base, 3)

    # 11) 绝对：M月D日（今年）
    m = re.search(r"(\d{1,2})\s*月\s*(\d{1,2})\s*日?", s)
    if m:
        return _clamp(base.year, int(m.group(1)), int(m.group(2)))

    # 2.5) 兜底：仅当全句无任何其它日期信号、且含「当前」类词时才退回今天。
    # 用真实今天（与「明天/后天」分支一致，锚定系统当前），保持「今天」相对当前的原语义；
    # 删去的早返回是为了让「从今天起三个月后」能走到时长分支而非被截成今天。
    if re.search(r"(今天|今日|现在|此刻|当前|马上|立即|立刻|today|now)", s, re.IGNORECASE):
        return date.today().isoformat()
    return None
