#!/usr/bin/env bash
# Starward QA 串联脚本
# ---------------------------------------------------------------------------
# 把「后端 pytest 单测」「前端 guardrail 静态守门员」「ArkTS codelinter 语义检查」
# 串成一条本地/CI 共用的门禁。
#
# 设计要点：
#   - 前端 .ets 没有鸿蒙 SDK、不能编译，但有华为官方 codelinter（Command Line Tools）
#     可做语义级静态复审（类型/性能/规范），能力远超 guardrail 的 grep 级。
#     codelinter 默认「有 warn 不阻塞、有 error 才非零退出」；未安装时本段自动跳过，
#     降级为仅 guardrail grep 级生效。
#   - pytest 部分测试需真实 API key / 外部服务（如真实火山方舟），统一打
#     @pytest.mark.integration；默认 -m "not integration" 排除，CI 里带 secrets 时
#     用 QA_INTEGRATION=1 才跑。
#   - pre-commit（--staged）：pytest 跳过（重，交 CI）；guardrail 只扫 staged；
#     codelinter 只扫 staged 的 .ets 文件。
#
# 用法：
#   ./scripts/qa.sh                 # 全量 QA（pytest 非 integration + guardrail G1-G7 + codelinter）
#   ./scripts/qa.sh --staged        # pre-commit：只扫 staged 文件（guardrail --staged + staged .ets）
#   QA_INTEGRATION=1 ./scripts/qa.sh  # 额外包含 integration 测试（需真实 key/secrets）
#   CODELINTER_BIN=/path/to/codelinter ./scripts/qa.sh  # 指定 codelinter 路径（默认 ~/Library/Huawei/...）
# ---------------------------------------------------------------------------
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT"

STAGED=0
for arg in "$@"; do
  case "$arg" in
    --staged) STAGED=1 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
done

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[0;33m'; NC='\033[0m'
section() { echo ""; echo -e "${YELLOW}=== $1 ===${NC}"; }

# pytest 优先用项目 venv，否则回退 python3
if [ -x "$ROOT/backend/.venv/bin/python" ]; then
  PY="$ROOT/backend/.venv/bin/python"
else
  PY="python3"
fi

EXIT=0

# ---------- 1. pytest（后端单元/集成测试）----------
section "1/3 pytest（后端测试；前端 .ets 无 SDK，仅静态复审）"
if [ "$STAGED" = "1" ]; then
  echo "pre-commit 模式：跳过 pytest（耗时长，交由 CI 全量跑）"
else
  PYTEST_CMD=("$PY" -m pytest backend/tests)
  if [ "${QA_INTEGRATION:-0}" = "1" ]; then
    PYTEST_CMD+=(-m integration)
  else
    PYTEST_CMD+=(-m "not integration")
  fi
  echo "执行: ${PYTEST_CMD[*]}"
  if ! "${PYTEST_CMD[@]}"; then
    EXIT=1
  fi
fi

# ---------- 2. guardrail 静态守门员（前端 .ets 静态复审 = 此处）----------
section "2/3 guardrail 静态守门员（G1-G7：client_id / @kit 误用 / hex8 / userinfo / 测试结构 / ArkTS 铁律）"
if [ "$STAGED" = "1" ]; then
  echo "执行: python3 scripts/guardrail_check.py --staged"
  if ! python3 scripts/guardrail_check.py --staged; then
    EXIT=1
  fi
else
  echo "执行: python3 scripts/guardrail_check.py"
  if ! python3 scripts/guardrail_check.py; then
    EXIT=1
  fi
fi

# ---------- 3. ArkTS codelinter（华为官方语义级静态检查）----------
section "3/3 ArkTS codelinter（官方语义检查：类型/性能/规范，替代 grep 级 G2-G7）"
CODELINTER_BIN="${CODELINTER_BIN:-$HOME/Library/Huawei/command-line-tools/bin/codelinter}"
if [ ! -x "$CODELINTER_BIN" ]; then
  CODELINTER_BIN="$(command -v codelinter 2>/dev/null || true)"
fi
if [ -z "$CODELINTER_BIN" ]; then
  echo -e "${YELLOW}跳过 codelinter：未安装 Command Line Tools（前端语义检查未执行，仅 guardrail grep 级生效）${NC}"
elif [ "$STAGED" = "1" ]; then
  STAGED_ETS=$(git diff --cached --name-only --diff-filter=ACM -- '*.ets' 2>/dev/null)
  if [ -z "$STAGED_ETS" ]; then
    echo "无 staged .ets 文件，跳过 codelinter"
  else
    echo "执行: $CODELINTER_BIN (staged .ets 文件)"
    if ! "$CODELINTER_BIN" $STAGED_ETS; then
      EXIT=1
    fi
  fi
else
  echo "执行: $CODELINTER_BIN harmonyos/entry/src/main/ets"
  if ! "$CODELINTER_BIN" harmonyos/entry/src/main/ets; then
    EXIT=1
  fi
fi

# ---------- 汇总 ----------
if [ "$EXIT" = "0" ]; then
  echo -e "\n${GREEN}QA 全部通过 ✓${NC}"
else
  echo -e "\n${RED}QA 存在失败项 ✗${NC}"
fi
exit $EXIT
