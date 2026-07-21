"""短信验证码（dev mock 模式）。

未配置短信商（SMS_API_KEY 为空）时，验证码走进程内内存字典发码/校验，并把验证码打印到
服务端日志，便于本地联调账号链路——**验证码绝不返回给前端、真实环境不应打印**。

配置 SMS_API_KEY 后，应在此接入真实短信商（阿里云/腾讯云等）发送，并在 verify_code 中
调用短信商的校验回执接口；当前真实发送/校验未实现（见 TODO），保留 mock 兜底避免阻塞联调。
"""
import logging
import random
from typing import Dict

from app.core.config import settings

logger = logging.getLogger("goalkeeper.sms")

# dev mock：手机号 -> 验证码（仅未配置真实短信商时使用，进程内有效）
_dev_codes: Dict[str, str] = {}


async def send_code(phone: str) -> None:
    """发送验证码。未配置短信商则走 dev mock（生成 6 位码存内存 + 打印日志）。"""
    code: str = f"{random.randint(100000, 999999)}"
    if settings.SMS_API_KEY:
        # TODO: 接入真实短信商：用 SMS_ENDPOINT / SMS_SIGN_NAME / SMS_TEMPLATE_CODE / SMS_API_SECRET
        #       发送 code 到 phone，并调用短信商校验回执实现 verify_code。接入后删除下方 mock 分支。
        pass
    _dev_codes[phone] = code
    # 开发期打印验证码到日志便于联调；真实环境（已配置 SMS_API_KEY）不应打印验证码。
    if not settings.SMS_API_KEY:
        logger.warning("[dev mock] 短信验证码 phone=%s code=%s", phone, code)


async def verify_code(phone: str, code: str) -> bool:
    """校验验证码（dev mock 比对内存；配置真实短信商后应改调短信商校验回执）。"""
    expected: Optional[str] = _dev_codes.get(phone)
    if expected is None or expected != code:
        return False
    _dev_codes.pop(phone, None)
    return True
