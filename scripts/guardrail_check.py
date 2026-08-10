#!/usr/bin/env python3
"""Starward guardrail_check.py — 静态守门员。

把我们在 GoalKeeper/Starward 项目里真实踩过的生产级 bug，从「靠 review 事后抓 /
靠人工自查」升级为「脚本自动拦截」。覆盖 G1-G6（见 docs/automation-guardrails-design.md）。

设计原则：
  - 零额外依赖：仅 Python 3.11+ 标准库（re / json / tomllib / argparse / pathlib）。
  - 纯读文件：不修改任何业务代码，fail-fast 报告。
  - 误报可控：支持 .guardrail.toml 忽略特定规则+路径。

用法：
  python scripts/guardrail_check.py                 # 全量扫（仓库根自动探测）
  python scripts/guardrail_check.py --root .       # 指定根
  python scripts/guardrail_check.py --staged       # 只扫 git staged 文件
  python scripts/guardrail_check.py --rule G2,G4   # 只跑指定规则
退出码：0=无 ERROR；1=有 ERROR；2=脚本自身异常。
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tomllib
from dataclasses import dataclass, field
from pathlib import Path

# ---------------------------------------------------------------------------
# 常量：从 arkts.md §1 (Import hygiene) + PR Analyzer 提取的全局标识符集合。
# 这些在 .ets 文件里是语言级全局，import from @kit.* 会触发 10505001/10311006。
# ---------------------------------------------------------------------------
GLOBAL_COMPONENTS: frozenset[str] = frozenset({
    # ArkUI 声明式 UI 组件 + 配套枚举（语言级全局，不可 import）
    "Toggle", "ToggleType", "Text", "Button", "Column", "Row", "Stack",
    "Scroll", "List", "Image", "Polygon", "Shape", "Path", "ForEach",
    "TextInput", "TextInputController", "TabsController",
    # 全局类型（ArkUI runtime 提供，不可 import）
    "ResourceColor", "Curve", "BlurStyle", "HitTestMode", "TransitionEffect",
    "SwipeDirection", "GestureEvent", "Canvas", "CanvasRenderingContext2D",
    "RenderingContextSettings", "SizeOptions", "Scroller", "ListScroller",
    "GridScroller", "AppStorage", "AppStorageV2",
})

# GLOBAL_COMPONENTS 中的 ArkUI 声明式 UI 组件子集（区分「组件」vs「类型」）。
UI_COMPONENTS: frozenset[str] = frozenset({
    "Toggle", "ToggleType", "Text", "Button", "Column", "Row", "Stack",
    "Scroll", "List", "Image", "Polygon", "Shape", "Path", "ForEach",
    "TextInput", "TextInputController", "TabsController",
})

# G1 已知的错误旧值（误填会触发华为 1001502003）。
KNOWN_BAD_CLIENT_ID = "1999500496573875456"

# 合法的 8 位 hex（alpha=00 透明 / alpha=FF 不透明），不报噪声。
_HEX8_OK = frozenset({"#00000000", "#FFFFFFFF", "#ffffffff", "#FFFFFFff"})

# 扫描的源码扩展名。
SRC_EXTS = (".ets", ".ts")
ALL_EXTS = (".ets", ".ts", ".py")


# ---------------------------------------------------------------------------
# 报告
# ---------------------------------------------------------------------------
@dataclass
class Finding:
    level: str          # ERROR / WARN / INFO
    path: str
    line: int
    rule: str
    message: str

    def format(self) -> str:
        return f"[{self.level}] {self.path}:{self.line} | {self.rule} | {self.message}"


@dataclass
class Report:
    findings: list[Finding] = field(default_factory=list)

    def add(self, level: str, path: str, line: int, rule: str, message: str) -> None:
        self.findings.append(Finding(level, path, line, rule, message))

    def error(self, path: str, line: int, rule: str, message: str) -> None:
        self.add("ERROR", path, line, rule, message)

    def warn(self, path: str, line: int, rule: str, message: str) -> None:
        self.add("WARN", path, line, rule, message)

    def info(self, path: str, line: int, rule: str, message: str) -> None:
        self.add("INFO", path, line, rule, message)

    @property
    def has_error(self) -> bool:
        return any(f.level == "ERROR" for f in self.findings)

    def print(self) -> None:
        for f in sorted(self.findings, key=lambda x: (x.path, x.line)):
            print(f.format())
        errs = sum(1 for f in self.findings if f.level == "ERROR")
        warns = sum(1 for f in self.findings if f.level == "WARN")
        print(f"\n{'='*60}")
        print(f"总计: {errs} ERROR, {warns} WARN")
        print("退出码: 1 (有 ERROR)" if self.has_error else "退出码: 0 (无 ERROR)")


# ---------------------------------------------------------------------------
# 忽略配置 (.guardrail.toml)
# ---------------------------------------------------------------------------
def load_ignore(root: Path) -> set[str]:
    """读取 .guardrail.toml 的 [guardrail] ignore 列表。

    格式: ["G2:harmonyos/entry/src/.../Xxx.ets", ...]
    匹配 rule_id:path（path 相对 root，正/反斜杠通配）。
    """
    cfg = root / ".guardrail.toml"
    if not cfg.exists():
        return set()
    try:
        data = tomllib.loads(cfg.read_text(encoding="utf-8"))
        return set(data.get("guardrail", {}).get("ignore", []))
    except Exception:
        return set()


def is_ignored(rule: str, rel_path: str, ignore_set: set[str]) -> bool:
    """检查某条 finding 是否在忽略列表里。支持路径前缀通配。"""
    for item in ignore_set:
        if ":" not in item:
            continue
        r, p = item.split(":", 1)
        if r != rule:
            continue
        # 支持 * 通配与精确匹配。
        pat = p.replace("\\", "/")
        target = rel_path.replace("\\", "/")
        if "*" in pat:
            if re.fullmatch(pat.replace(".", r"\.").replace("*", ".*"), target):
                return True
        elif pat == target:
            return True
    return False


# ---------------------------------------------------------------------------
# 轻量解析工具（零依赖）
# ---------------------------------------------------------------------------
def parse_json5(text: str) -> dict:
    """去 // 行注释、/* */ 块注释、尾逗号，再 json.loads。

    注意：module.json5 里没有 URL 字符串，简单去 // 行注释是安全的。
    """
    # 去 /* */ 块注释
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.DOTALL)
    # 去 // 行注释（不匹配字符串内的 :// —— JSON5 值里极少 URL，且 module.json5 无）
    text = re.sub(r"//[^\n]*", "", text)
    # 去尾逗号（}, ] 前的逗号）
    text = re.sub(r",(\s*[}\]])", r"\1", text)
    return json.loads(text)


def parse_env(text: str) -> dict[str, str]:
    """逐行解析 KEY=VALUE，跳过 # 注释与空行。"""
    out: dict[str, str] = {}
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            continue
        k, _, v = line.partition("=")
        k = k.strip()
        v = v.strip().strip("'\"")
        out[k] = v
    return out


def read_lines(path: Path) -> list[str]:
    try:
        return path.read_text(encoding="utf-8").splitlines()
    except UnicodeDecodeError:
        return path.read_text(encoding="utf-8", errors="replace").splitlines()


# ---------------------------------------------------------------------------
# 文件发现
# ---------------------------------------------------------------------------
def collect_src_files(root: Path, staged: bool) -> list[Path]:
    """收集待扫描的源码文件。staged=True 时只取 git 暂存区文件。"""
    if staged:
        try:
            res = subprocess.run(
                ["git", "-C", str(root), "diff", "--cached", "--name-only",
                 "--diff-filter=ACMR"],
                capture_output=True, text=True, check=True,
            )
            files: list[Path] = []
            for name in res.stdout.splitlines():
                p = root / name
                if p.exists() and p.suffix in ALL_EXTS:
                    files.append(p)
            return files
        except (subprocess.CalledProcessError, FileNotFoundError):
            print("[WARN] git 不可用或无暂存文件，回退全量扫描", file=sys.stderr)
    # 全量扫描：排除 node_modules / build / .git 等
    excluded = {".git", "node_modules", "build", "oh_modules", ".cxx",
                ".hvigor", ".idea", ".preview"}
    files = []
    for p in root.rglob("*"):
        if p.is_file() and p.suffix in ALL_EXTS:
            if not any(part in excluded for part in p.parts):
                files.append(p)
    return files


# ---------------------------------------------------------------------------
# 规则 G1: client_id 一致性
# ---------------------------------------------------------------------------
def g1_client_id(root: Path, _files: list[Path], report: Report,
                 _ignore: set[str]) -> None:
    """比对 module.json5 的 client_id 与 backend/.env 的 HUAWEI_CLIENT_ID。"""
    mj = root / "harmonyos" / "entry" / "src" / "main" / "module.json5"
    if not mj.exists():
        report.warn(str(mj), 0, "G1", "module.json5 不存在，跳过 client_id 检查")
        return
    try:
        data = parse_json5(mj.read_text(encoding="utf-8"))
    except Exception as e:
        report.error(str(mj.relative_to(root)), 0, "G1", f"module.json5 解析失败: {e}")
        return
    metadata = data.get("module", {}).get("metadata", [])
    front_id = None
    for item in metadata:
        if item.get("name") == "client_id":
            front_id = item.get("value")
            break
    if not front_id:
        report.error(str(mj.relative_to(root)), 0, "G1",
                     "module.json5 缺少 metadata client_id（华为登录必需）")
        return

    # 已知错误旧值预警
    if front_id == KNOWN_BAD_CLIENT_ID:
        report.error(str(mj.relative_to(root)), 14, "G1",
                     f"client_id 是已知错误旧值 {KNOWN_BAD_CLIENT_ID}（应填 AGC APP ID "
                     f"6917611525006948349），会触发华为 1001502003")

    env = root / "backend" / ".env"
    if not env.exists():
        report.warn(str(env), 0, "G1",
                    "backend/.env 不存在（已 gitignore 属正常），无法比对 "
                    "HUAWEI_CLIENT_ID；部署前须配置且与 module.json5 一致")
        return
    env_vals = parse_env(env.read_text(encoding="utf-8"))
    back_id = env_vals.get("HUAWEI_CLIENT_ID", "")
    if not back_id:
        report.warn(str(env.relative_to(root)), 0, "G1",
                    ".env 缺少 HUAWEI_CLIENT_ID 或为空")
        return
    if back_id != front_id:
        report.error(str(mj.relative_to(root)), 14, "G1",
                     f"client_id 不一致: module.json5={front_id} vs .env={back_id} "
                     f"（不一致会触发华为 1001502003）")
    elif back_id == KNOWN_BAD_CLIENT_ID:
        report.error(str(env.relative_to(root)), 0, "G1",
                     f"HUAWEI_CLIENT_ID 是已知错误旧值 {KNOWN_BAD_CLIENT_ID}")
    else:
        report.info(str(mj.relative_to(root)), 14, "G1",
                    f"client_id 一致 ({front_id}) ✓")


# ---------------------------------------------------------------------------
# 规则 G2: @kit.ArkUI 误 import 全局组件
# ---------------------------------------------------------------------------
RE_KIT_IMPORT = re.compile(
    r"""import\s*\{([^}]*)\}\s*from\s*['"]@kit\.[A-Za-z0-9_.]+['"]""")


def g2_kit_global_import(root: Path, files: list[Path], report: Report,
                         ignore: set[str]) -> None:
    """扫 @kit.* import 语句，命中全局组件/类型名 → 报 ERROR。"""
    for f in files:
        if f.suffix not in SRC_EXTS:
            continue
        rel = f.relative_to(root).as_posix()
        for i, line in enumerate(read_lines(f), 1):
            m = RE_KIT_IMPORT.search(line)
            if not m:
                continue
            names = [n.strip() for n in m.group(1).split(",") if n.strip()]
            for name in names:
                # 去 'as 别名' 的别名部分
                name = name.split(" as ")[0].strip()
                if name in GLOBAL_COMPONENTS:
                    if is_ignored("G2", rel, ignore):
                        continue
                    kind = "组件" if name in UI_COMPONENTS else "类型"
                    report.error(rel, i, "G2",
                                 f"'{name}' 是 ArkUI 全局{kind}，不可从 @kit "
                                 f"import（会触发 10505001/10311006）；删除该 "
                                 f"import 项，直接用裸名")


# ---------------------------------------------------------------------------
# 规则 G3: @kit.* 默认导入
# ---------------------------------------------------------------------------
RE_DEFAULT_IMPORT = re.compile(
    r"""^\s*import\s+(\w+)\s+from\s*['"]@kit\.[A-Za-z0-9_.]+['"]""")


def g3_kit_default_import(root: Path, files: list[Path], report: Report,
                          ignore: set[str]) -> None:
    """@kit.* 模块用默认导入（非 named）→ 报 ERROR（触发 10505001 或 00308018）。"""
    for f in files:
        if f.suffix not in SRC_EXTS:
            continue
        rel = f.relative_to(root).as_posix()
        for i, line in enumerate(read_lines(f), 1):
            m = RE_DEFAULT_IMPORT.match(line)
            if m:
                name = m.group(1)
                if is_ignored("G3", rel, ignore):
                    continue
                report.error(rel, i, "G3",
                             f"'{name}' 用了 @kit 默认导入（应改为 named import: "
                             f"import {{ {name} }} from ...）；默认导入会触发 "
                             f"10505001 或 00308018 编译器崩溃")


# ---------------------------------------------------------------------------
# 规则 G4: 8 位 hex 颜色陷阱（#AARRGGBB 而非 #RRGGBBAA）
# ---------------------------------------------------------------------------
RE_HEX8 = re.compile(r"""#[0-9A-Fa-f]{8}\b""")


def g4_hex8(root: Path, files: list[Path], report: Report,
            ignore: set[str]) -> None:
    """8 位 hex 在 ArkUI 里按 #AARRGGBB 解析，写 #RRGGBBAA 会渲染错误 → WARN。"""
    for f in files:
        if f.suffix not in SRC_EXTS:
            continue
        rel = f.relative_to(root).as_posix()
        for i, line in enumerate(read_lines(f), 1):
            for m in RE_HEX8.finditer(line):
                hex_val = m.group(0)
                if hex_val in _HEX8_OK:
                    continue
                if is_ignored("G4", rel, ignore):
                    continue
                report.warn(rel, i, "G4",
                            f"8 位 hex '{hex_val}' 按 #AARRGGBB 解析；若意图是 "
                            f"#RRGGBBAA(alpha在后) 会渲染错误。建议改用 rgba() 或确认 "
                            f"alpha 在前两位")


# ---------------------------------------------------------------------------
# 规则 G5: 前端误调华为 userinfo REST
# ---------------------------------------------------------------------------
RE_USERINFO = re.compile(r"""userinfo""", re.IGNORECASE)


def g5_userinfo_rest(root: Path, files: list[Path], report: Report,
                     ignore: set[str]) -> None:
    """前端 .ets/.ts 出现 userinfo（华为 userinfo REST 实测 404）→ 报 ERROR。

    后端绝不调华为 userinfo REST，unionID 由 Account Kit 响应直给。
    """
    for f in files:
        if f.suffix not in SRC_EXTS:
            continue
        rel = f.relative_to(root).as_posix()
        for i, line in enumerate(read_lines(f), 1):
            stripped = line.lstrip()
            # 跳过注释行
            if stripped.startswith("//") or stripped.startswith("*"):
                continue
            if RE_USERINFO.search(line):
                if is_ignored("G5", rel, ignore):
                    continue
                report.error(rel, i, "G5",
                             "前端出现 'userinfo'：华为 userinfo REST 实测 404，"
                             "unionID 应由 Account Kit (AuthorizationWithHuaweiIDCredential) "
                             "响应直给；若为注释/文档请加 // 前缀忽略")


# ---------------------------------------------------------------------------
# 规则 G6: ohosTest 测试结构完整性
# ---------------------------------------------------------------------------
def g6_test_structure(root: Path, _files: list[Path], report: Report,
                      ignore: set[str]) -> None:
    """校验 ohosTest 目录结构：List.test.ets 聚合、icon.png 必填、describe/it 名 ASCII。"""
    test_root = root / "harmonyos" / "entry" / "src" / "ohosTest"
    if not test_root.exists():
        # 无测试目录不算错（可能未建测试），仅 INFO
        report.info(str(test_root.relative_to(root)), 0, "G6",
                    "ohosTest 目录不存在，跳过测试结构检查")
        return
    rel = lambda p: str(p.relative_to(root).as_posix())

    # G6a: List.test.ets 聚合文件
    list_test = test_root / "ets" / "test" / "List.test.ets"
    if not list_test.exists():
        report.error(rel(list_test), 0, "G6",
                     "缺少 List.test.ets（Hypium 聚合入口，DevEco 须手写聚合 "
                     "all test 文件）")
    else:
        # G6c: describe/it 名须 ASCII
        for tf in (test_root / "ets" / "test").rglob("*.test.ets"):
            trel = rel(tf)
            for i, line in enumerate(read_lines(tf), 1):
                for fn in ("describe", "it"):
                    m = re.search(rf"""{fn}\s*\(\s*['"]([^'"]+)['"]""", line)
                    if m and not m.group(1).isascii():
                        if is_ignored("G6", trel, ignore):
                            continue
                        report.warn(trel, i, "G6",
                                    f"{fn} 名 '{m.group(1)}' 含非 ASCII 字符 "
                                    f"（Hypium 须 ASCII 命名）")

    # G6d 先行：解析 module.json5，拿 type 与是否声明 abilities
    mj = test_root / "module.json5"
    has_abilities = False
    if mj.exists():
        try:
            data = parse_json5(mj.read_text(encoding="utf-8"))
            mtype = data.get("module", {}).get("type")
            if mtype != "feature":
                report.warn(rel(mj), 0, "G6",
                            f"ohosTest module.json5 type='{mtype}'，应为 'feature'")
            has_abilities = bool(data.get("module", {}).get("abilities"))
        except Exception as e:
            report.warn(rel(mj), 0, "G6", f"ohosTest module.json5 解析失败: {e}")

    # G6b: icon.png 仅当 module.json5 声明了 abilities 时才必填
    if has_abilities:
        icon = test_root / "resources" / "base" / "media" / "icon.png"
        if not icon.exists():
            report.error(rel(icon), 0, "G6",
                         "缺少 ohosTest/resources/base/media/icon.png "
                         "（abilities[].icon/startWindowIcon 硬校验，从 "
                         "main/resources/base/media/*.png cp 复用）")


# ---------------------------------------------------------------------------
# 规则 G7: ArkTS 铁律 grep（开发阶段自查自动化）
# ---------------------------------------------------------------------------
RE_BINDPOPOVER = re.compile(r"""\.bindPopover\s*\(""")
RE_KIT_PLACEMENT = re.compile(
    r"""import\s*\{[^}]*Placement[^}]*\}\s*from\s*['"]@kit\.[A-Za-z0-9_.]+['"]""")


def g7_arkts_dogma(root: Path, files: list[Path], report: Report,
                   ignore: set[str]) -> None:
    """ArkTS 开发阶段铁律 grep（对应 code-reviewer arkts.md Development-Phase Guardrails）。

    只覆盖「确定性高、零误报、会直接编译失败」的写法，避免门禁误阻现存可编译代码：
      - bindPopover 在 API13 已移除 → ERROR（必须改 bindPopup）
      - Placement 等全局枚举从 @kit import → ERROR（10605040 类，直接用裸名）
      - @Builder 函数体内声明 const/let → WARN（解耦反模式，应提为组件级状态/常规方法）

    注：`{} as X`（空对象类型断言）未纳入——项目里 `{} as Goal` 是 @State 初始值的
    普遍合法写法（ArkTS 对 interface 断言合规，可编译）；grep 无法区分合法 interface
    断言与误用 class 实例，一律判错会误阻现有代码。如需覆盖请提供具体触发样例。
    """
    for f in files:
        if f.suffix not in SRC_EXTS:
            continue
        rel = f.relative_to(root).as_posix()
        in_builder = False
        b_depth = 0
        for i, line in enumerate(read_lines(f), 1):
            stripped = line.lstrip()
            is_comment = stripped.startswith("//") or stripped.startswith("*")

            # 进入 @Builder 定义（用单词边界避免误命中 @BuilderParam）
            if not is_comment and re.search(r"@Builder\b", line):
                # 单行闭合且体内含 const/let：直接 warn 并结束该 builder
                if re.search(r"\{[^}]*(const|let)\s+\w+[^}]*\}", line):
                    if not is_ignored("G7", rel, ignore):
                        report.warn(rel, i, "G7",
                                    "@Builder 函数体内不应声明 const/let（应提为组件级 "
                                    "@State 或常规方法）；ArkTS 编译期可能报 10605092/"
                                    "解耦反模式")
                    in_builder = False
                    continue
                in_builder = True
                b_depth = line.count("{") - line.count("}")
                if b_depth > 0 and re.search(r"\b(const|let)\s+\w+", line):
                    if not is_ignored("G7", rel, ignore):
                        report.warn(rel, i, "G7",
                                    "@Builder 函数体内不应声明 const/let（应提为组件级 "
                                    "@State 或常规方法）")
                continue

            if in_builder:
                if not is_comment:
                    b_depth += line.count("{") - line.count("}")
                    if b_depth > 0 and re.search(r"^\s*(const|let)\s+\w+", line):
                        if not is_ignored("G7", rel, ignore):
                            report.warn(rel, i, "G7",
                                        "@Builder 函数体内不应声明 const/let（应提为组件级 "
                                        "@State 或常规方法）")
                    if b_depth <= 0:
                        in_builder = False
                continue

            # 普通区域：跳过注释行，避免注释里的示例误报
            if is_comment:
                continue
            if RE_BINDPOPOVER.search(line):
                if not is_ignored("G7", rel, ignore):
                    report.error(rel, i, "G7",
                                 "bindPopover 在 API13 已移除，会编译失败；改用 bindPopup")
            if RE_KIT_PLACEMENT.search(line):
                if not is_ignored("G7", rel, ignore):
                    report.error(rel, i, "G7",
                                 "Placement 是 ArkUI 全局枚举，不可从 @kit import"
                                 "（触发 10605040 类）；直接用裸名 Placement")


# ---------------------------------------------------------------------------
# 规则注册表
# ---------------------------------------------------------------------------
RULES: dict[str, callable] = {
    "G1": g1_client_id,
    "G2": g2_kit_global_import,
    "G3": g3_kit_default_import,
    "G4": g4_hex8,
    "G5": g5_userinfo_rest,
    "G6": g6_test_structure,
    "G7": g7_arkts_dogma,
}


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
def main() -> int:
    parser = argparse.ArgumentParser(
        description="Starward 静态守门员（G1-G7）")
    parser.add_argument("--root", default=None,
                        help="仓库根目录（默认脚本上级目录）")
    parser.add_argument("--staged", action="store_true",
                        help="只扫 git 暂存区文件（pre-commit 用）")
    parser.add_argument("--rule", default=None,
                        help="只跑指定规则，逗号分隔（如 G2,G4）")
    args = parser.parse_args()

    root = Path(args.root).resolve() if args.root else \
        Path(__file__).resolve().parents[1]
    if not root.exists():
        print(f"[ERROR] 根目录不存在: {root}", file=sys.stderr)
        return 2

    ignore = load_ignore(root)
    files = collect_src_files(root, args.staged)

    active_rules = (args.rule.split(",") if args.rule
                    else list(RULES.keys()))
    unknown = [r for r in active_rules if r not in RULES]
    if unknown:
        print(f"[ERROR] 未知规则: {unknown}；可用: {list(RULES)}", file=sys.stderr)
        return 2

    report = Report()
    for rid in active_rules:
        try:
            RULES[rid](root, files, report, ignore)
        except Exception as e:
            report.error(f"<{rid}>", 0, rid, f"规则执行异常: {e}")

    report.print()
    return 1 if report.has_error else 0


if __name__ == "__main__":
    sys.exit(main())
