#!/usr/bin/env python3
"""夜间复盘 (nightly_review.py) —— 进化慢环。docs/code-standards.md STD-12, 设计见 docs/agent-environment.md

每日对过去 N 小时合入 main 的提交做四件事 (全部是机械可判定的, 不依赖模型):
  1. 返工打捞: fix 类提交改动了【修复前 2 天内】非 fix 提交改过的同一源码文件 → "当天发当天返工"; 修复前 24h 内同文件已 fix 过 → "二连修"。
  2. Seen 计数: fix commit 的 `Lesson: L-xxx` trailer → 给对应错题追加当天日期 (同一日期只记一次)。
  3. 三振晋升: 某错题在 ≥3 个不同日期复发且仍为 active → 列为"待晋升", 开 Issue 要求写成规范 + 自动化测试。
  4. 垃圾回收: 90 天未见复发且未晋升的错题 → 列为"降级 / 消融候选" (基座模型演进后约束可能已不需要)。

用法:
  python3 scripts/nightly_review.py                 # 只打印报告 (本地 / 调试)
  python3 scripts/nightly_review.py --apply         # CI: 更新 LESSONS.md Seen 计数 → 开 PR; 待晋升 → 开 Issue; 每日追踪 Issue
  python3 scripts/nightly_review.py --since 24h --dry-run
"""
from __future__ import annotations

import argparse
import datetime as dt
import os
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LESSONS = ROOT / "LESSONS.md"
PROMOTE_THRESHOLD = 3
GC_DAYS = 90
FIX_RE = re.compile(r"^(fix|hotfix|bugfix)(\(|:|\b)|^revert", re.I)
RELEASE_RE = re.compile(r"^chore\(release\)|^chore: bump version", re.I)
# 只有源码 / 测试文件的重叠才算返工；README、版本号、文档的重叠是发版副作用
NON_SOURCE_RE = re.compile(r"^(README|docs/|\.github/)|\.md$|^(build-app\.sh|windows/build\.sh|install\.sh|windows/go\.sum)$")
TRACK_LABEL = "nightly-review"
PROMOTE_LABEL = "lesson-promotion"


# ---------------------------------------------------------------- git

def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def load_commits(since: str) -> list[dict]:
    fmt = "%H%x1f%h%x1f%ad%x1f%s%x1f%b%x1e"
    out = git("log", f"--since={since}", "--date=short", f"--format={fmt}", "origin/main")
    commits = []
    for rec in out.split("\x1e"):
        rec = rec.strip("\n")
        if not rec:
            continue
        sha, short, date, subject, body = rec.split("\x1f")
        if RELEASE_RE.match(subject):
            continue
        files = [f for f in git("show", "--format=", "--name-only", sha).splitlines() if f]
        lessons = re.findall(r"^Lesson:\s*(\S+)", body, re.M)
        commits.append({"sha": sha, "short": short, "date": date, "subject": subject, "body": body,
                        "files": files, "is_fix": bool(FIX_RE.match(subject)), "lessons": lessons})
    return commits


# ---------------------------------------------------------------- LESSONS.md

LESSON_HEAD_RE = re.compile(r"^## (L-\d{3})\s+(.*)$", re.M)


def load_lessons() -> dict[str, dict]:
    text = LESSONS.read_text(encoding="utf-8") if LESSONS.exists() else ""
    heads = list(LESSON_HEAD_RE.finditer(text))
    lessons: dict[str, dict] = {}
    for i, m in enumerate(heads):
        end = heads[i + 1].start() if i + 1 < len(heads) else len(text)
        block = text[m.start():end]
        status = re.search(r"^- 状态:\s*(.+)$", block, re.M)
        seen = re.search(r"^- Seen (\d+)×\s*\(([^)]*)\)", block, re.M)
        lessons[m.group(1)] = {
            "title": m.group(2).strip(),
            "status": (status.group(1).strip() if status else "active"),
            "seen_dates": [d.strip() for d in seen.group(2).split(",") if d.strip()] if seen else [],
            "block_start": m.start(), "block_end": end,
        }
    return lessons


def bump_seen(lessons: dict[str, dict], lesson_id: str, date: str, text: str) -> str:
    """返回更新后的 LESSONS.md 文本 (把 date 追加到该错题的 Seen 行; 同日不重复)。"""
    L = lessons[lesson_id]
    if date in L["seen_dates"]:
        return text
    dates = sorted(set(L["seen_dates"] + [date]))
    new_line = f"- Seen {len(dates)}× ({', '.join(dates)})"
    block = text[L["block_start"]:L["block_end"]]
    if re.search(r"^- Seen \d+×", block, re.M):
        block2 = re.sub(r"^- Seen \d+×.*$", new_line, block, count=1, flags=re.M)
    else:
        block2 = re.sub(r"^(- 状态:.*)$", r"\1\n" + new_line, block, count=1, flags=re.M)
    delta = len(block2) - len(block)
    text = text[:L["block_start"]] + block2 + text[L["block_end"]:]
    L["seen_dates"] = dates
    L["block_end"] += delta
    for k, other in lessons.items():
        if other["block_start"] > L["block_start"]:
            other["block_start"] += delta
            other["block_end"] += delta
    return text


# ---------------------------------------------------------------- 分析

def src(c: dict) -> set[str]:
    return {f for f in c["files"] if not NON_SOURCE_RE.search(f)}


def analyze(commits: list[dict], lessons: dict[str, dict], today: str) -> tuple[str, str, list[str]]:
    """返回 (报告 markdown, 更新后的 LESSONS.md 文本, 待晋升错题 id 列表)。commits 按时间倒序 (新 → 旧)。"""
    rework, double_fix, unattributed, new_lessons = [], [], [], []
    seen_bumps: dict[str, set[str]] = defaultdict(set)

    for i, c in enumerate(commits):
        if not c["is_fix"]:
            continue
        if not c["lessons"]:
            unattributed.append(c)
        for lid in c["lessons"]:
            if lid in lessons:
                seen_bumps[lid].add(c["date"])
            elif lid == "new":
                new_lessons.append(c)
        cd = dt.date.fromisoformat(c["date"])
        older = commits[i + 1:]
        # 1a. 当天发当天返工: 修复之前 2 天内的非 fix 提交改过同一源码文件
        for target in older:
            if target["is_fix"]:
                continue
            td = dt.date.fromisoformat(target["date"])
            if 0 <= (cd - td).days <= 2 and src(target) & src(c):
                rework.append((c, target, sorted(src(target) & src(c))))
        # 1b. 二连修: 之前 24h 内同文件已经 fix 过一次
        for target in older:
            if not target["is_fix"]:
                continue
            td = dt.date.fromisoformat(target["date"])
            if 0 <= (cd - td).days <= 1 and src(target) & src(c):
                double_fix.append((target, c))

    text = LESSONS.read_text(encoding="utf-8") if LESSONS.exists() else ""
    for lid, dates in seen_bumps.items():
        for d in dates:
            text = bump_seen(lessons, lid, d, text)

    ready = []
    gc = []
    t = dt.date.fromisoformat(today)
    for lid, L in sorted(lessons.items()):
        if L["status"].startswith("active") and len(L["seen_dates"]) >= PROMOTE_THRESHOLD:
            ready.append(lid)
        if L["seen_dates"] and (t - dt.date.fromisoformat(max(L["seen_dates"]))).days > GC_DAYS and L["status"].startswith("active"):
            gc.append(lid)

    def short(c: dict) -> str:
        return f"`{c['short']}` {c['subject'][:70]}"

    lines = [f"# 夜间复盘 {today}", "",
             f"范围: 过去 {args.since} 合入 main 的 {len(commits)} 个提交 (其中 fix 类 {sum(c['is_fix'] for c in commits)} 个)。", ""]
    lines += ["## 1. 返工打捞", ""]
    if rework:
        lines += ["| 修复提交 | 返工的目标提交 | 重叠文件 |", "|---|---|---|"]
        for c, n, fs in rework:
            lines.append(f"| {short(c)} | {short(n)} | {', '.join(fs[:3])} |")
    else:
        lines.append("无。")
    lines += ["", "**二连修** (24h 内同文件再次 fix):", ""]
    lines += [f"- {short(a)} → {short(b)}" for a, b in double_fix] or ["无。"]
    lines += ["", "## 2. 错题 Seen 计数", ""]
    if seen_bumps:
        lines += [f"- {lid}: +{len(d)} 日期 → 现 {len(lessons[lid]['seen_dates'])}× ({', '.join(lessons[lid]['seen_dates'])})" for lid, d in sorted(seen_bumps.items())]
    else:
        lines.append("本周期没有 fix 提交标注 `Lesson: L-xxx`。")
    lines += ["", "`Lesson: new` (待归档为新错题, 需人工 / Agent 归纳规则与验收用例):", ""]
    lines += [f"- {short(c)}" for c in new_lessons] or ["无。"]
    lines += ["", "**未标注** 的 fix 提交 (违反 STD-10, 需补标注):", ""]
    lines += [f"- {short(c)}" for c in unattributed] or ["无。"]
    lines += ["", f"## 3. 三振晋升 (≥{PROMOTE_THRESHOLD} 个不同日期复发 → 应进入 docs/code-standards.md 并写成自动化测试)", ""]
    lines += [f"- **{lid}** {lessons[lid]['title']} — Seen {len(lessons[lid]['seen_dates'])}×" for lid in ready] or ["无。"]
    lines += ["", f"## 4. 垃圾回收 (>{GC_DAYS} 天未复发, 可考虑降级为软约束 / 消融验证)", ""]
    lines += [f"- {lid} {lessons[lid]['title']}" for lid in gc] or ["无。"]
    return "\n".join(lines) + "\n", text, ready


# ---------------------------------------------------------------- 副作用 (仅 --apply)

def gh(*a: str) -> str:
    return subprocess.run(["gh", *a], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def apply(text: str, report: str, ready: list[str], today: str) -> None:
    origin_text = LESSONS.read_text(encoding="utf-8") if LESSONS.exists() else ""
    if text != origin_text:
        br = f"nightly/lessons-{today}"
        git("checkout", "-q", "-B", br)
        LESSONS.write_text(text, encoding="utf-8")
        git("add", "LESSONS.md")
        git("-c", "user.name=github-actions[bot]", "-c", "user.email=41898282+github-actions[bot]@users.noreply.github.com",
            "commit", "-q", "-m", f"chore(lessons): update Seen counts for {today}\n\nLesson: none")
        git("push", "-q", "-f", "origin", br)
        body = report + "\n\n> 由 `.github/workflows/nightly-review.yml` 自动生成。合并前请核对 Seen 计数是否合理。"
        gh("pr", "create", "--base", "main", "--head", br, "--title", f"chore(lessons): nightly review {today}",
           "--body", body, "--label", TRACK_LABEL)
    else:
        print("LESSONS.md 无变化, 不开 PR。")
    lessons = load_lessons()
    for lid in ready:
        title = f"[晋升] {lid} {lessons[lid]['title']}"
        existing = gh("issue", "list", "--search", f'"{title}" in:title', "--state", "open", "--json", "number", "--jq", ".[].number")
        if existing.strip():
            continue
        body = (f"错题 **{lid}** 已在 {len(lessons[lid]['seen_dates'])} 个不同日期复发: {', '.join(lessons[lid]['seen_dates'])}。\n\n"
                f"按 docs/code-standards.md STD-12 三振晋升规则, 需要:\n"
                f"- [ ] 把规则写入 docs/code-standards.md (新 STD 条目)\n"
                f"- [ ] 尽可能写成机器检查 (scripts/repo_guards.py 新守卫 / SelfTest 断言 / Go test)\n"
                f"- [ ] 在 LESSONS.md 把该条状态改为 `promoted(STD-xx, {today})`\n\n"
                f"事故现场见 LESSONS.md 与本 Issue 关联的夜间复盘。")
        gh("issue", "create", "--title", title, "--body", body, "--label", PROMOTE_LABEL)
    # 每日追踪 issue: 同一天复用
    t = f"夜间复盘 {today}"
    existing = gh("issue", "list", "--search", f'"{t}" in:title', "--state", "open", "--json", "number", "--jq", ".[].number")
    if existing.strip():
        gh("issue", "comment", existing.split()[0], "--body", report)
    else:
        gh("issue", "create", "--title", t, "--body", report, "--label", TRACK_LABEL)
    git("checkout", "-q", "-")


# ---------------------------------------------------------------- main

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--since", default="24h")
    ap.add_argument("--apply", action="store_true", help="开 PR / 开 Issue (需要 gh 已登录)")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    today = git("log", "-1", "--format=%ad", "--date=short", "origin/main").strip() or dt.date.today().isoformat()
    subprocess.run(["git", "fetch", "-q", "origin", "main"], cwd=ROOT, check=False)
    commits = load_commits(args.since)
    lessons = load_lessons()
    report, text, ready = analyze(commits, lessons, today)
    print(report)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        Path(os.environ["GITHUB_STEP_SUMMARY"]).write_text(report, encoding="utf-8")
    if args.apply and not args.dry_run:
        apply(text, report, ready, today)
    sys.exit(0)
