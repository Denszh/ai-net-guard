#!/usr/bin/env python3
"""夜间复盘 · LLM 归纳步骤（本机运行，经 magpie gateway）—— STD-12

GitHub Actions 的 nightly-review.yml 负责机械部分（返工打捞 / Seen 计数 / 晋升 / GC），不依赖模型。
本脚本在你的 Mac 上由 launchd 每天触发，读最近 24h 的修复提交，让 magpie 里的模型把
`Lesson: new` 与未标注的修复归纳成错题草稿（**只输出 JSON**），校验后追加到 LESSONS.md 并开 PR。
模型不直接编辑仓库文件；每条草稿必须有「规则 + 事故现场 + 验收用例」，缺一不可。

用法:
  python3 scripts/nightly_llm_local.py                # 归纳 + 开 PR
  python3 scripts/nightly_llm_local.py --dry-run      # 只打印草稿
  python3 scripts/nightly_llm_local.py --model minimax-cn/MiniMax-M4

环境: MAGPIE_GATEWAY (默认 http://127.0.0.1:3425/v1)  MAGPIE_MODEL (默认 workbuddy/glm-5.4)
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LESSONS = ROOT / "LESSONS.md"
sys.path.insert(0, str(ROOT / "scripts"))
import nightly_review as nr  # noqa: E402

GATEWAY = os.environ.get("MAGPIE_GATEWAY", "http://127.0.0.1:3425/v1")
MODEL = os.environ.get("MAGPIE_MODEL", "workbuddy/glm-5.4")


def git(*a: str) -> str:
    return subprocess.run(["git", *a], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def gh(*a: str) -> str:
    return subprocess.run(["gh", *a], cwd=ROOT, check=True, capture_output=True, text=True).stdout


def chat(messages: list[dict], temperature: float = 0.2) -> str:
    req = urllib.request.Request(
        f"{GATEWAY}/chat/completions",
        data=json.dumps({"model": MODEL, "messages": messages, "temperature": temperature}).encode(),
        headers={"content-type": "application/json"}, method="POST")
    with urllib.request.urlopen(req, timeout=180) as r:
        return json.load(r)["choices"][0]["message"]["content"]


def extract_json(text: str) -> list:
    m = re.search(r"\[.*\]", text, re.S)
    if not m:
        raise ValueError("模型没有输出 JSON 数组:\n" + text[:500])
    return json.loads(m.group(0))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--model")
    ap.add_argument("--since", default="24 hours ago")
    a = ap.parse_args()
    global MODEL, ROOT, LESSONS
    MODEL = a.model or MODEL

    git("fetch", "-q", "origin", "main")
    # 在专用 worktree 里工作，不碰主工作区（那里可能有未提交改动）
    work = ROOT.parent / ".ainetguard-nightly"
    today = dt.date.today().isoformat()
    br = f"nightly/llm-lessons-{today}"
    subprocess.run(["git", "fetch", "-q", "origin", br], cwd=ROOT, capture_output=True)  # 当天首次运行分支不存在，忽略错误
    on_day_branch = subprocess.run(["git", "rev-parse", "-q", "--verify", f"origin/{br}"], cwd=ROOT, capture_output=True).returncode == 0
    if not (work / ".git").exists():
        git("worktree", "add", "-q", "--detach", str(work), "origin/main")
    if on_day_branch:
        git("-C", str(work), "checkout", "-q", "-B", br, f"origin/{br}")
    else:
        git("-C", str(work), "checkout", "-q", "--detach", "origin/main")
    ROOT, LESSONS = work, work / "LESSONS.md"
    nr.ROOT, nr.LESSONS = work, work / "LESSONS.md"  # load_commits / load_lessons 都读 worktree，不读主检出

    commits = nr.load_commits(a.since)
    targets = [c for c in commits if c["is_fix"] and (not c["lessons"] or "new" in c["lessons"])]
    if not targets:
        print("最近 24h 没有 Lesson: new / 未标注 的修复，无需归纳。"); return 0
    lessons = nr.load_lessons()
    next_no = max(int(k[2:]) for k in lessons) + 1 if lessons else 101

    prompts = []
    for c in targets:
        diff = git("show", "--format=", "--unified=3", c["sha"])
        prompts.append(f"### commit {c['short']} ({c['date']}) {c['subject']}\n```diff\n{diff[:12000]}\n```")
    system = (
        "你是 AI NetGuard 仓库的夜间复盘助手。只做归纳，不改代码。对下面每个修复提交，判断它是否包含一条"
        "**可复用的工程教训**（关于 Agent / 人在这个仓库里容易犯的错）。没有教训的（纯重构、文案、依赖升级）返回空数组。"
        "每条教训必须三要素齐全：rule（规则，一句话，可执行）、incident（事故现场：commit 短哈希 + 一句话描述）、"
        "acceptance（验收用例：怎样机器验证这条规则被遵守；写不出就写 '待写'）。"
        "只输出 JSON 数组，不要任何其他文字。字段：title(≤20字,中文), rule, incident, acceptance, source(lesson 类别: 测试|文案|环境假设|架构|流程|安全|其他)。"
    )
    print(f"归纳 {len(targets)} 个修复提交，模型 {MODEL} …")
    drafts = extract_json(chat([{"role": "system", "content": system},
                                {"role": "user", "content": "\n\n".join(prompts)}]))
    valid = [d for d in drafts if all(d.get(k) for k in ("title", "rule", "incident", "acceptance"))]
    if not valid:
        print("模型没有给出有效的错题草稿。"); return 0
    for i, d in enumerate(valid):
        print(f"  + L-{next_no+i:03d} {d['title']}")

    if a.dry_run:
        print(json.dumps(valid, ensure_ascii=False, indent=2)); return 0

    text = LESSONS.read_text(encoding="utf-8")
    table_rows = "".join(f"| L-{next_no+i:03d} | {d['title']} | active | 0× |\n" for i, d in enumerate(valid))
    text = re.sub(r"(\| L-\d{3} \|.*\|\n)(?=\n---)", lambda m: m.group(1) + table_rows + "\n", text, count=1)
    body = ""
    for i, d in enumerate(valid):
        body += (f"\n## L-{next_no+i:03d} {d['title']}\n- 规则: {d['rule']}\n- 状态: active (草稿，待人工确认)\n"
                 f"- 事故现场: {d['incident']}\n- 验收用例: {d['acceptance']}\n- 类别: {d.get('source','其他')}\n")
    LESSONS.write_text(text.rstrip("\n") + "\n" + body, encoding="utf-8")

    if not on_day_branch:
        git("checkout", "-q", "-b", br)
    git("add", "LESSONS.md")
    git("commit", "-q", "-m", f"docs(lessons): 夜间 LLM 归纳 {today}（{MODEL}）\n\nLesson: new")
    git("push", "-q", "-u", "origin", br)
    existing = gh("pr", "list", "--head", br, "--state", "open", "--json", "number", "--jq", ".[].number").strip()
    if existing:
        git("checkout", "-q", "--detach"); print(f"已追加到现有 PR #{existing}"); return 0
    gh("pr", "create", "--base", "main", "--head", br, "--title", f"docs(lessons): 夜间 LLM 归纳 {today}",
       "--body", "由 `scripts/nightly_llm_local.py` 经 magpie gateway 生成。每条为草稿，合并前请人工确认规则与验收用例。\n"
       + "\n".join(f"- L-{next_no+i:03d} {d['title']}" for i, d in enumerate(valid)), "--label", "nightly-review")
    print(f"已开 PR：{br}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
