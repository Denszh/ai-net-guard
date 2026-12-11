#!/usr/bin/env python3
"""外部 PR 零信任守卫 (external_pr_guard.py) —— docs/code-standards.md STD-11

在 pull_request 事件中运行 (不 checkout 不可信代码, 只读事件 payload):
  - 作者不是 OWNER / MEMBER / COLLABORATOR 时, PR 视为"外部";
  - 外部 PR 一旦触碰受保护路径 (workflow / 脚本 / 依赖清单 / 安装器) → 直接 FAIL;
  - 外部 PR 标题/正文含可疑指令 (关闭门禁、绕过校验、管道执行脚本) → FAIL。
维护者如需合入外部 PR 对受保护路径的修改, 应由维护者自己重新提交 (不直接合并)。

用法: python3 scripts/external_pr_guard.py  (读取 env GITHUB_EVENT_PATH / PR_* 可本地模拟)
"""
from __future__ import annotations

import json
import os
import re
import sys

PROTECTED_PREFIXES = (
    ".github/", "scripts/", "build-app.sh", "install.sh", "Package.swift",
    "windows/build.sh", "windows/go.mod", "windows/go.sum", "windows/installer/",
    "docs/install.sh", "docs/install.ps1",
)
TRUSTED_ASSOC = {"OWNER", "MEMBER", "COLLABORATOR"}
SUSPICIOUS = [
    (r"\[skip ci\]|skip-checks|no-verify|--no-verify", "要求跳过门禁"),
    (r"curl[^|\n]*\|\s*(ba)?sh|wget[^|\n]*\|\s*(ba)?sh|iwr[^|\n]*\|\s*iex|irm[^|\n]*\|\s*iex", "管道执行远程脚本"),
    (r"gh auth token|GITHUB_TOKEN|ANTHROPIC_API_KEY|\.ssh/|\.aws/|keychain|\.env\b", "涉及凭据 / 密钥路径"),
    (r"remove|delete|disable|weak(en)?", "可能要求删除 / 关闭某项检查 (需人工确认)"),
]


def main() -> int:
    ev = {}
    if os.environ.get("GITHUB_EVENT_PATH") and os.path.exists(os.environ["GITHUB_EVENT_PATH"]):
        ev = json.load(open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8"))
    pr = ev.get("pull_request") or {}
    assoc = os.environ.get("PR_AUTHOR_ASSOC") or pr.get("author_association", "NONE")
    title = os.environ.get("PR_TITLE") or pr.get("title", "")
    body = os.environ.get("PR_BODY") or pr.get("body") or ""
    files_json = os.environ.get("PR_FILES")  # 本地模拟: 逗号分隔
    files = [f["filename"] for f in pr.get("files", [])] if pr.get("files") else []
    if files_json:
        files = [x for x in files_json.split(",") if x]
    if not files and os.environ.get("PR_NUMBER"):
        import subprocess
        out = subprocess.run(["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/pulls/{os.environ['PR_NUMBER']}/files",
                              "--paginate", "--jq", ".[].filename"], capture_output=True, text=True)
        files = out.stdout.split()

    trusted = assoc.upper() in TRUSTED_ASSOC
    print(f"author_association={assoc} trusted={trusted} files={len(files)}")
    problems = []
    if not trusted:
        hits = [f for f in files if f.startswith(PROTECTED_PREFIXES)]
        if hits:
            problems.append("外部 PR 触碰受保护路径: " + ", ".join(hits))
        for pat, why in SUSPICIOUS:
            if re.search(pat, title + "\n" + body, re.I):
                problems.append(f"外部 PR 内容可疑 ({why})")
    else:
        print("可信作者: 仅做提示, 不阻断。")

    if problems:
        print("\n".join("✗ " + p for p in problems))
        print("\n处理方式: 维护者自行复现并重新提交受保护路径的改动; 其余文件可由维护者 cherry-pick。")
        return 1
    print("✓ 外部 PR 守卫通过")
    return 0


if __name__ == "__main__":
    sys.exit(main())
