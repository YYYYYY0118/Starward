import os
import sys

# 让 `import app` 在 pytest 下可用：把 backend/ 加入 sys.path
_BACKEND = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if _BACKEND not in sys.path:
    sys.path.insert(0, _BACKEND)
