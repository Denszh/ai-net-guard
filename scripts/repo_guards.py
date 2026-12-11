#!/usr/bin/env python3
"""仓库静态守卫 (repo_guards.py) —— 把 docs/code-standards.md 里的规则下沉成机器检查。

每条守卫都标注了对应的规范条目 (STD-xxx) 与错题 (L-xxx)，规则本身见 docs/code-standards.md。
退出码: 0 = 全部通过 (允许 warn), 1 = 存在 error。

用法:
  python3 scripts/repo_guards.py            # 扫全仓库
  python3 scripts/repo_guards.py --changed  # 只扫 git diff --name-only origin/main...HEAD 的文件 (PR 用)
"""
from __future__ import annotations

import json
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# ---------------------------------------------------------------- 规则定义


@dataclass
class Rule:
    id: str
    std: str          # docs/code-standards.md 条目
    lesson: str       # LESSONS.md 条目 (可为 "—" 表示尚无事故)
    severity: str     # "error" | "warn"
    desc: str


RULES = {
    "G001": Rule("G001", "STD-01 零第三方依赖", "—", "error",
                 "Package.swift 不得引入任何 SPM 依赖"),
    "G002": Rule("G002", "STD-02 MCP stdout 纯 JSON-RPC", "—", "error",
                 "MCP Server 的 stdout 只允许唯一出口写 JSON-RPC，禁止 print / fmt.Print"),
    "G003": Rule("G003", "STD-03 零个人硬编码", "L-101", "error",
                 "源码与文档中不得出现真实用户名路径 (/Users/<name>, C:\\Users\\<name>)"),
    "G004": Rule("G004", "STD-03 零个人硬编码", "L-101", "error",
                 "源码 (非测试) 中不得出现内网样主机地址 (RFC1918 / CGNAT / 链路本地)"),
    "G005": Rule("G005", "STD-04 用户端文案规范", "L-102", "error",
                 "应用内更新清单的字符串不得包含元描述 / 内部术语 (docs/COPYWRITING_GUIDELINES.md)"),
    "G006": Rule("G006", "STD-04 用户端文案规范", "L-102", "warn",
                 "CLI / TUI 文案包含内部术语 (告警，不阻断)"),
    "G007": Rule("G007", "STD-05 版本号单一真源", "L-103", "error",
                 "build-app.sh 与 windows/build.sh 的 VERSION 必须一致，且任何发布文件不得出现更新的版本"),
    "G008": Rule("G008", "STD-06 零明文凭据", "—", "error",
                 "仓库中不得出现 token / 私钥 / 凭据模式"),
    "G009": Rule("G009", "STD-07 供应链钉死", "—", "warn",
                 "GitHub Actions 应钉死到 commit SHA 而非浮动 tag"),
    "G010": Rule("G010", "STD-08 门禁完整性", "—", "error",
                 "workflow 文件不得弱化 ci.yml 的触发条件或删除必跑 job"),
}

ALLOWLIST_FILE = ROOT / "scripts" / "guards.allowlist"

# ---- G003
PATH_USER_RE = re.compile(r"/Users/([A-Za-z0-9._-]+)|C:\\+Users\\+([A-Za-z0-9._-]+)|/home/([A-Za-z0-9._-]+)")
PATH_USER_ALLOW = {"x", "test", "example", "user", "username", "you", "foo", "sample", "demo", "alice", "bob"}

# ---- G004: 非测试源码中不得出现 RFC1918 / CGNAT / 链路本地 的裸主机地址 (掩码/CIDR 写法放行)
#      测试夹具 (SelfTest.swift / *_test.go / selftest.go) 豁免；公共 DNS / anycast 常量不在此列。
IPV4_HOST_RE = re.compile(r"(?<![\d.])(\d{1,3}(?:\.\d{1,3}){3})(?![\d.])")
IPV4_PRIVATE_PREFIX_RE = re.compile(r"^(?:10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.|169\.254\.|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.)")
TEST_FILE_RE = re.compile(r"(^|/)SelfTest\.swift$|(^|/)selftest\.go$|_test\.go$")

# ---- G005 / G006
COPY_TOKENS = [
    "通俗白话", "白话", "人话版", "给用户看的", "精简文案", "优化文案", "后台 Agent",
    "死绑", "宁断不漏", "SIGSTOP", "SIGTERM", "NtSuspendProcess", "Named Pipe", "scutil", "lsof",
    "singleflight", "0-byte", "自动拉取排查", "自动打标入队列",
]
CHANGELOG_FILES = [
    "Sources/AINetGuard/UpdateManager.swift",
    "Sources/AINetGuard/Views/UpdateChangelogSheet.swift",
    "windows/internal/updater/updater.go",
    "windows/internal/web/server.go",
]
CLI_FILES = [
    "Sources/AINetGuard/CLIRunner.swift",
    "Sources/AINetGuard/InteractiveTUI.swift",
    "Sources/AINetGuard/TerminalUI.swift",
    "windows/internal/cli/runner.go",
    "windows/internal/cli/terminal.go",
    "windows/internal/tui/tui.go",
]

# ---- G007
RELEASE_FILES = ["README.md", "README.zh-CN.md", "docs/index.html", "install.sh", "docs/install.sh"]

# ---- G008
SECRET_PATTERNS = [
    re.compile(r"\bgh[pousr]_[A-Za-z0-9]{20,}"),
    re.compile(r"\bsk-ant-[A-Za-z0-9_-]{20,}"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA )?PRIVATE KEY-----"),
    re.compile(r"x-access-token:[A-Za-z0-9_]{20,}"),
    re.compile(r"glpat-[A-Za-z0-9_-]{20,}"),
]

# ---------------------------------------------------------------- 工具


def load_allowlist() -> set[str]:
    if not ALLOWLIST_FILE.exists():
        return set()
    out = set()
    for line in ALLOWLIST_FILE.read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if line:
            out.add(line)
    return out


ALLOWLIST = load_allowlist()


def git_changed_files() -> list[str]:
    base = "origin/main"
    try:
        subprocess.run(["git", "merge-base", "HEAD", base], check=True, capture_output=True, cwd=ROOT)
    except subprocess.CalledProcessError:
        try:
            subprocess.run(["git", "fetch", "-q", base], check=True, cwd=ROOT)
        except subprocess.CalledProcessError:
            return []
    out = subprocess.run(["git", "diff", "--name-only", f"{base}...HEAD"], check=True,
                         capture_output=True, text=True, cwd=ROOT).stdout
    return [l for l in out.splitlines() if l]


def tracked_files() -> list[str]:
    out = subprocess.run(["git", "ls-files"], check=True, capture_output=True, text=True, cwd=ROOT).stdout
    return [l for l in out.splitlines() if l]


def string_literals(text: str) -> list[str]:
    """粗略抽取 Swift / Go 的双引号字符串字面量内容 (不含三引号与注释里的引号)。"""
    out = []
    for m in re.finditer(r'"((?:[^"\\\n]|\\.)*)"', text):
        out.append(m.group(1))
    return out


def strip_comments(text: str, go: bool) -> str:
    if go:
        text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
        return re.sub(r"(?m)^\s*//.*$|//[^\"'\n]*$", "", text)
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    return re.sub(r"(?m)^\s*//.*$", "", text)


class Report:
    def __init__(self) -> None:
        self.items: list[tuple[Rule, str, str]] = []

    def add(self, rule: Rule, where: str, msg: str) -> None:
        self.items.append((rule, where, msg))

    def dump(self) -> int:
        errors = [i for i in self.items if i[0].severity == "error"]
        warns = [i for i in self.items if i[0].severity == "warn"]
        for rule, where, msg in sorted(self.items, key=lambda i: (i[0].id, i[1])):
            print(f"[{rule.severity.upper():5}] {rule.id} {where}: {msg}")
            print(f"        ↳ {rule.desc}  ({rule.std}; {rule.lesson})")
        print(f"\nrepo_guards: {len(errors)} error(s), {len(warns)} warning(s)")
        if "--json" in sys.argv:
            print(json.dumps([{"id": r.id, "severity": r.severity, "where": w, "msg": m} for r, w, m in self.items],
                             ensure_ascii=False, indent=2))
        return 1 if errors else 0


# ---------------------------------------------------------------- 各条守卫


def guard_g001(report: Report, files: set[str]) -> None:
    p = ROOT / "Package.swift"
    if "Package.swift" not in files:
        return
    text = p.read_text(encoding="utf-8")
    if re.search(r"\.package\(|dependencies\s*:", text):
        report.add(RULES["G001"], "Package.swift", "检测到第三方依赖声明")


def guard_g002(report: Report, files: set[str]) -> None:
    swift = "Sources/AINetGuard/MCPServer.swift"
    if swift in files:
        text = (ROOT / swift).read_text(encoding="utf-8")
        code = strip_comments(text, go=False)
        if re.search(r"\bprint\(", code):
            report.add(RULES["G002"], swift, "存在 print( 调用；MCP 模式 stdout 只能是 JSON-RPC")
        n = len(re.findall(r"standardOutput", code))
        if n != 1:
            report.add(RULES["G002"], swift, f"standardOutput 出现 {n} 次，必须收敛为唯一出口 writeLine()")
    go = "windows/internal/mcp/server.go"
    if go in files:
        text = (ROOT / go).read_text(encoding="utf-8")
        code = strip_comments(text, go=True)
        if re.search(r"\bfmt\.Print(f|ln)?\(|fmt\.Fprint(f|ln)?\(\s*os\.Stdout", code):
            report.add(RULES["G002"], go, "存在 fmt.Print* 到 stdout；MCP 模式 stdout 只能是 JSON-RPC")
        n = len(re.findall(r"os\.Stdout", code))
        if n != 1:
            report.add(RULES["G002"], go, f"os.Stdout 出现 {n} 次，必须只在 RunLoopWithIO(os.Stdin, os.Stdout) 处出现")


def guard_g003(report: Report, files: set[str]) -> None:
    for rel in sorted(files):
        # 源码 + 文档都扫：规则写进文档里同样会泄露本机用户名 (L-101 第二次: /Users/dd 出现在 LESSONS.md)
        if not (rel.startswith(("Sources/", "windows/", "docs/")) or rel in ("AGENTS.md", "LESSONS.md", "README.md", "README.zh-CN.md")):
            continue
        if not rel.endswith((".swift", ".go", ".md")) or TEST_FILE_RE.search(rel):  # 测试夹具可用假用户名
            continue
        for i, line in enumerate((ROOT / rel).read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if f"{rel}:{i}" in ALLOWLIST or line.strip() in ALLOWLIST:
                continue
            for m in PATH_USER_RE.finditer(line):
                user = next(g for g in m.groups() if g)
                if user not in PATH_USER_ALLOW:
                    report.add(RULES["G003"], f"{rel}:{i}", f"疑似真实用户路径 {m.group(0)!r}")


def guard_g004(report: Report, files: set[str]) -> None:
    for rel in sorted(files):
        if not (rel.startswith("Sources/") or rel.startswith("windows/")):
            continue
        if not rel.endswith((".swift", ".go")) or TEST_FILE_RE.search(rel):
            continue
        for i, line in enumerate((ROOT / rel).read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            if line.strip().startswith("//") or f"{rel}:{i}" in ALLOWLIST:
                continue
            for m in IPV4_HOST_RE.finditer(line):
                ip = m.group(1)
                if not IPV4_PRIVATE_PREFIX_RE.match(ip):
                    continue
                # 掩码 / CIDR 写法放行 (例如 100.64.0.0/10)
                if line[m.end(): m.end() + 3].startswith("/"):
                    continue
                report.add(RULES["G004"], f"{rel}:{i}", f"内网样主机地址 {ip} (示例请用 192.0.2.x 文档段)")


def _copy_hits(rel: str) -> list[tuple[int, str, str]]:
    text = (ROOT / rel).read_text(encoding="utf-8", errors="replace")
    hits = []
    for i, line in enumerate(text.splitlines(), 1):
        if line.strip().startswith("//"):
            continue
        for s in string_literals(line):
            for tok in COPY_TOKENS:
                if tok in s:
                    hits.append((i, tok, s.strip()[:80]))
    return hits


def guard_g005_g006(report: Report, files: set[str]) -> None:
    for rel in CHANGELOG_FILES:
        if rel in files:
            for i, tok, s in _copy_hits(rel):
                if f"{rel}:{i}" in ALLOWLIST:
                    continue
                report.add(RULES["G005"], f"{rel}:{i}", f"更新清单文案含禁用词「{tok}」: {s}…")
    for rel in CLI_FILES:
        if rel in files:
            for i, tok, s in _copy_hits(rel):
                if f"{rel}:{i}" in ALLOWLIST:
                    continue
                report.add(RULES["G006"], f"{rel}:{i}", f"CLI 文案含内部术语「{tok}」: {s}…")


def _version_of(script: str) -> str | None:
    p = ROOT / script
    if not p.exists():
        return None
    m = re.search(r'^VERSION="([0-9]+\.[0-9]+\.[0-9]+)"', p.read_text(encoding="utf-8"), re.M)
    return m.group(1) if m else None


def _vtuple(v: str) -> tuple[int, int, int]:
    return tuple(int(x) for x in v.split("."))  # type: ignore[return-value]


def guard_g007(report: Report, files: set[str]) -> None:
    a, b = _version_of("build-app.sh"), _version_of("windows/build.sh")
    if not a or not b:
        report.add(RULES["G007"], "build scripts", f"无法解析 VERSION (mac={a}, win={b})")
        return
    if a != b:
        report.add(RULES["G007"], "build-app.sh vs windows/build.sh", f"VERSION 不一致: {a} vs {b}")
    latest = max(_vtuple(a), _vtuple(b))
    for rel in RELEASE_FILES:
        if rel not in files:
            continue
        text = (ROOT / rel).read_text(encoding="utf-8", errors="replace")
        for m in re.finditer(r"\bv(\d+\.\d+\.\d+)\b", text):
            v = m.group(1)
            if _vtuple(v) > latest:
                report.add(RULES["G007"], rel, f"出现比构建脚本更新的版本 {v} (构建脚本 {latest})")


def guard_g008(report: Report, files: set[str]) -> None:
    for rel in sorted(files):
        p = ROOT / rel
        if not p.is_file() or p.stat().st_size > 2_000_000:
            continue
        try:
            text = p.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for pat in SECRET_PATTERNS:
            m = pat.search(text)
            if m:
                report.add(RULES["G008"], rel, f"疑似凭据模式 {pat.pattern[:30]}… → {m.group(0)[:12]}…")


def guard_g009(report: Report, files: set[str]) -> None:
    for rel in sorted(files):
        if not (rel.startswith(".github/workflows/") and rel.endswith((".yml", ".yaml"))):
            continue
        text = (ROOT / rel).read_text(encoding="utf-8")
        for i, line in enumerate(text.splitlines(), 1):
            m = re.search(r"uses:\s*([^\s#]+)", line)
            if not m:
                continue
            ref = m.group(1).split("@")[-1]
            if not re.fullmatch(r"[0-9a-f]{40}", ref) and not m.group(1).startswith("./"):
                report.add(RULES["G009"], f"{rel}:{i}", f"action 未钉死到 SHA: {m.group(1)}")


def guard_g010(report: Report, files: set[str]) -> None:
    ci = ".github/workflows/ci.yml"
    if ci not in files:
        return
    text = (ROOT / ci).read_text(encoding="utf-8")
    required_jobs = ["macos", "windows", "repo-guards"]
    for job in required_jobs:
        if not re.search(rf"(?m)^  {re.escape(job)}:\s*$", text):
            report.add(RULES["G010"], ci, f"必跑 job `{job}` 被删除")
    if not (re.search(r"(?m)^on:", text) and re.search(r"(?m)^\s+push:", text)
            and re.search(r"(?m)^\s+pull_request:", text) and re.search(r"branches:\s*\[?\s*main", text)):
        report.add(RULES["G010"], ci, "触发条件被弱化 (必须同时包含 push 与 pull_request→main)")


# ---------------------------------------------------------------- main


def main() -> int:
    files = set(git_changed_files() if "--changed" in sys.argv else tracked_files())
    if "--changed" in sys.argv:
        files.update({"Package.swift", "build-app.sh", "windows/build.sh", ".github/workflows/ci.yml",
                      "Sources/AINetGuard/MCPServer.swift", "windows/internal/mcp/server.go"})
    report = Report()
    guard_g001(report, files)
    guard_g002(report, files)
    guard_g003(report, files)
    guard_g004(report, files)
    guard_g005_g006(report, files)
    guard_g007(report, files)
    guard_g008(report, files)
    guard_g009(report, files)
    guard_g010(report, files)
    return report.dump()


if __name__ == "__main__":
    sys.exit(main())
