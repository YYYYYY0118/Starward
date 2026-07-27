"""追问判定兜底的单测：_looks_like_question 决定「AI 还在提问时是否抑制出卡」。

偏精确（误判追问会压住该出的卡，代价更高）：问号结尾 / 句末「吗」/ 高置信疑问词 → True；
中性陈述（含「呢/需要/你想」等常见非疑问用法）→ False。
"""
from app.routes.chat import _looks_like_question


def test_question_mark_tail():
    assert _looks_like_question("你想好用多久了吗？")
    assert _looks_like_question("大概想学几个月?")


def test_question_particles():
    # 不以问号结尾、但含高置信疑问词，仍判为追问
    assert _looks_like_question("你想达到什么水平呢")
    assert _looks_like_question("需要我帮你制定计划吗")
    assert _looks_like_question("要不要先定个短期目标")
    assert _looks_like_question("多久能学会")


def test_neutral_not_question():
    assert not _looks_like_question("好的，我帮你记下了")
    assert not _looks_like_question("信息够了，我帮你整理成目标卡片")
    assert not _looks_like_question("钢琴是很棒的选择，加油")


def test_false_positive_statements():
    # 此前误判为追问的「非疑问」陈述：含 呢 / 需要 / 你想 等常见非疑问用法，应为 False
    assert not _looks_like_question("这个计划需要每天练习30分钟呢")
    assert not _looks_like_question("你想好之后随时告诉我")
    assert not _looks_like_question("接下来需要制定具体的里程碑")
    assert not _looks_like_question("这个北极星目标很有意义呢")
    assert not _looks_like_question("没什么，你做得已经很好了")
    assert not _looks_like_question("我没什么特别想说的")


def test_warm_closing_not_a_question():
    # 真实误伤样本：AI 用「呢～」「记得回来看看」等温暖收尾/邀请回顾，并非追问，必须判 False
    msg = (
        "慢慢来，用一年时间从容地培养手感，反而更容易爱上吉他呢～"
        "这个目标卡片会在信息齐全的时候自动生成，到时候记得回来看看，"
        "一起守护你的节奏。"
    )
    assert not _looks_like_question(msg)


def test_warm_closing_rhetorical_question_word():
    # 真实误伤样本（日志复现）：温暖收尾含修辞性完成态「练到哪儿了」，
    # 无问号，并非阻塞式追问，必须判 False（否则会压住本该出的卡）。
    msg = (
        "一年慢慢练，节奏很舒服呢～享受指尖出茧、和弦渐渐变流畅的过程就好。"
        "我会陪你一点点加起来，随时聊聊练到哪儿了🎸"
    )
    assert not _looks_like_question(msg)


def test_real_question_with_question_word_still_true():
    # 无问号但确属真追问（修辞豁免只对「哪X了」，不影响其它疑问词兜底）
    assert _looks_like_question("你想达到什么水平呢")
    assert _looks_like_question("多久能学会")
    assert _looks_like_question("要不要先定个短期目标")
    # 带问号的「到哪儿了？」是真追问（第 1 条兜底），不受修辞豁免影响
    assert _looks_like_question("你现在弹到哪儿了？")


def test_empty_and_none():
    assert not _looks_like_question("")
    assert not _looks_like_question(None)
    assert not _looks_like_question("   ")
