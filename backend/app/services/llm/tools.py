"""AI 编排所需的 Function Calling 工具定义（P0.6 起草，P2 实现 handler）。

对应需求 F1 拆解 / F2 检视 / F3 对齐。每个工具为 OpenAI 兼容的 JSON Schema，
供 ``VolcengineProvider.function_call`` 使用；P2 在编排层注册对应处理函数。

设计原则（来自需求「AI 质量」约束）：
- 判定类工具必须带 ``confidence`` 字段（0~1），低于阈值时编排层应追问而非武断。
- 纠偏类工具（align_check）要求给出「可解释」的 suggestion 与明确 root_cause，
  禁止模型凭空编造。
"""
from typing import Dict, List

DECOMPOSE_GOAL: Dict = {
    "type": "function",
    "function": {
        "name": "decompose_goal",
        "description": (
            "将用户一句话目标拆解为结构化计划。长期目标产出北极星指标+里程碑+首周行动；"
            "短期目标产出行动清单+截止倒计时。"
        ),
        "parameters": {
            "type": "object",
            "properties": {
                "goal_type": {
                    "type": "string",
                    "enum": ["long", "short"],
                    "description": "long=长期(北极星+里程碑)，short=短期(行动清单+截止)",
                },
                "title": {"type": "string", "description": "目标标题"},
                "north_star": {
                    "type": "string",
                    "description": "长期目标的北极星指标（尽量可量化）",
                },
                "milestones": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "长期目标的里程碑列表",
                },
                "first_week_actions": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "首周行动项",
                },
                "actions": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "短期目标的行动清单",
                },
                "deadline_days": {
                    "type": "integer",
                    "description": "短期目标截止天数",
                },
                "confidence": {
                    "type": "number",
                    "minimum": 0,
                    "maximum": 1,
                    "description": "拆解置信度；低于 0.6 应追问澄清而非武断",
                },
            },
            "required": ["goal_type", "title"],
        },
    },
}

DAILY_REVIEW: Dict = {
    "type": "function",
    "function": {
        "name": "daily_review",
        "description": "日检视收星：记录当日进展与心情，产出当日结语。",
        "parameters": {
            "type": "object",
            "properties": {
                "progress_text": {"type": "string", "description": "用户今日进展描述"},
                "mood": {"type": "string", "enum": ["good", "ok", "low"]},
                "blockers": {"type": "string", "description": "卡点，可选"},
                "confidence": {
                    "type": "number",
                    "minimum": 0,
                    "maximum": 1,
                },
            },
            "required": ["progress_text", "mood"],
        },
    },
}

WEEKLY_REVIEW: Dict = {
    "type": "function",
    "function": {
        "name": "weekly_review",
        "description": "周深检视：基于本周完成率与投入趋势，产出下周计划调整建议。",
        "parameters": {
            "type": "object",
            "properties": {
                "week_summary": {"type": "string", "description": "本周概览"},
                "completion_rate": {
                    "type": "number",
                    "minimum": 0,
                    "maximum": 1,
                },
                "adjustments": {
                    "type": "array",
                    "items": {"type": "string"},
                },
                "confidence": {
                    "type": "number",
                    "minimum": 0,
                    "maximum": 1,
                },
            },
            "required": ["week_summary"],
        },
    },
}

ALIGN_CHECK: Dict = {
    "type": "function",
    "function": {
        "name": "align_check",
        "description": (
            "行动对齐检查（核心差异化）：判定当前行动是否仍服务于目标，"
            "区分偏离类型与根因，给出可解释纠偏建议。"
        ),
        "parameters": {
            "type": "object",
            "properties": {
                "current_action": {
                    "type": "string",
                    "description": "用户当前在做的事",
                },
                "deviation_type": {
                    "type": "string",
                    "enum": ["none", "conscious", "unconscious"],
                    "description": "none=对齐，conscious=有意识偏离，unconscious=无意识偏离",
                },
                "root_cause": {
                    "type": "string",
                    "enum": ["plan", "motivation", "irrelevant"],
                    "description": "plan=计划不合理需重拆解，motivation=动力不足，irrelevant=目标已不重要",
                },
                "suggestion": {
                    "type": "string",
                    "description": "可解释的纠偏建议（禁止凭空编造）",
                },
                "confidence": {
                    "type": "number",
                    "minimum": 0,
                    "maximum": 1,
                    "description": "判定置信度；低于 0.6 应追问而非武断",
                },
            },
            "required": ["current_action", "deviation_type", "root_cause", "suggestion"],
        },
    },
}

INVITE_WITNESS: Dict = {
    "type": "function",
    "function": {
        "name": "invite_witness",
        "description": "拆解确认后提议邀请见证人（F10.2），用户可一句话跳过。",
        "parameters": {
            "type": "object",
            "properties": {
                "suggest": {
                    "type": "boolean",
                    "description": "是否提议邀请见证人",
                },
                "note": {"type": "string", "description": "邀请话术提示"},
            },
            "required": ["suggest"],
        },
    },
}

# 编排层按场景选择工具集
F1_TOOLS: List[Dict] = [DECOMPOSE_GOAL, INVITE_WITNESS]
F2_TOOLS: List[Dict] = [DAILY_REVIEW, WEEKLY_REVIEW]
F3_TOOLS: List[Dict] = [ALIGN_CHECK]
ALL_TOOLS: List[Dict] = [
    DECOMPOSE_GOAL,
    DAILY_REVIEW,
    WEEKLY_REVIEW,
    ALIGN_CHECK,
    INVITE_WITNESS,
]
