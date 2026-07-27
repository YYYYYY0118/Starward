"""Pydantic 响应/请求模型（DTO 层）。

对齐前端 models.ts 的字段命名：通过 alias_generator 统一输出 camelCase，
使鸿蒙端 HttpGoalRepository 替换 MockGoalRepository 时页面零改。
"""
from pydantic import BaseModel, ConfigDict, field_serializer
from pydantic.alias_generators import to_camel


class BaseSchema(BaseModel):
    """所有 DTO 基类：序列化时字段名转 camelCase，同时允许按原名读入。"""

    model_config = ConfigDict(
        alias_generator=to_camel,
        populate_by_name=True,
        validate_by_name=True,
        from_attributes=True,
    )

    @field_serializer("id", when_used="json", check_fields=False)
    def _serialize_id_as_str(self, value):
        # 前端 Goal/KRItem/ActionItem/ParkItem/AlertItem 的 id 均为 string，
        # 后端 ORM 主键是 int。统一输出字符串，避免 ArkTS 严格类型报错，
        # 也规避大数精度问题。仅 JSON 序列化时转换，不影响 Python 对象态。
        return str(value) if value is not None else value
