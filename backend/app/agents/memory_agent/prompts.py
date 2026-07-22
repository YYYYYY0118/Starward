"""Memory Agent 使用的 LLM 提示词。"""

MEMORY_EXTRACTION_PROMPT = """你是一个记忆抽取器。从用户与助手的本轮对话中，提取值得长期记住的稳定事实片段。

【只提取】
- 用户明确表达、相对稳定、对未来对话有用的信息：偏好(preference)、习惯(habit)、个人情境(context)、约束/限制(constraint)。
【不要提取】
- 临时状态、一次性任务、与目标表(Goal)重复的内容、闲聊噪声、助手自己的回复内容。

【已有记忆片段】（编号供你引用，用于判断冲突/重复/补充）
{existing_block}

【输出格式】JSON 数组，每元素：
{{
  "action": "add" | "update" | "skip",
  "memory_id": <int>,        // 仅 action=update 时填要更新的已有片段编号
  "content": "<事实文本>",   // add/update 时必填，简洁陈述句
  "category": "preference" | "habit" | "context" | "constraint",
  "importance": <1-3>        // 对未来对话的重要度，默认 2
}}
规则：
- 全新事实 → action=add
- 与某已有片段冲突或补充 → action=update，并填对应 memory_id（更新其 content/category/importance，刷新时间）
- 重复或无价值 → action=skip
只输出 JSON 数组，不要任何解释。若本轮无可提取内容，输出 []。"""
