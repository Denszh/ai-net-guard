#!/usr/bin/env python3
"""STD-13：提交说明只用中文。

Conventional Commits 类型前缀、git trailer、路径、反引号代码和标识符
（含连字符、下划线、数字、全大写缩写）不算第二种语言。
除此之外，标题和正文必须有中文，且不能出现连续的英文句子。

用法:
  python3 scripts/commit_language.py <base> <head>     # 检查 base..head 里新增的非 merge 提交
  python3 scripts/commit_language.py --self-test
  PR_TITLE=... python3 scripts/commit_language.py ...  # squash 用的 PR 标题一并检查
"""
from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

PREFIX_RE = re.compile(
    r"^(?:feat|fix|perf|refactor|test|docs|chore|ci|build|revert|hotfix|bugfix)"
    r"(?:\([^)\n]+\))?!?:\s*"
)
TRAILER_RE = re.compile(
    r"^(?:Lesson|Co-authored-by|Signed-off-by|Change-Id|Fixes|Refs|Reviewed-by|Acked-by):"
)
CJK_RE = re.compile(r"[\u4e00-\u9fff]")
TOKEN_RE = re.compile(
    r"`[^`]*`"
    r"|https?://\S+"
    r"|(?<![A-Za-z])[A-Z][A-Z0-9]{1,}\b"
    r"|(?<![A-Za-z0-9])[A-Za-z0-9_./:+#\\-]*[0-9_\-./][A-Za-z0-9_./:+#\\-]*"
)
# 同一行里连续三个英文词算句子。换行隔开的单个标识符不算。
EN_RUN_RE = re.compile(r"(?:[A-Za-z]{2,})(?:[ \t]+[A-Za-z]{2,}){2,}")
WORD_RE = re.compile(r"[A-Za-z]{2,}")
# 单独成行时仍算进英文句子的虚词；普通标识符（Shadowrocket、direct）不算。
FUNCTION_WORDS = {
    "the", "and", "for", "with", "from", "into", "that", "this", "see", "also",
    "are", "was", "were", "not", "but", "when", "then", "than", "via", "per",
    "to", "of", "in", "on", "is", "at", "by", "as", "if", "or", "be", "it", "an",
    "we", "you",
}


def prose(message: str) -> str:
    lines: list[str] = []
    for i, raw in enumerate(message.splitlines()):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if TRAILER_RE.match(line):
            continue
        if i == 0:
            line = PREFIX_RE.sub("", line, count=1)
        lines.append(line)
    text = "\n".join(lines)
    return TOKEN_RE.sub(" ", text)


def has_english_sentence(text: str) -> bool:
    """同一行三个英文词，或一段连续的非中文行里既有虚词又凑满三个词。

    一行一个标识符（Shadowrocket / direct）以及并列的命令（git status / git diff）
    没有虚词，不当成英文句子。折行的英文说明几乎总会带 the/and/see 这类虚词。
    """
    if EN_RUN_RE.search(text):
        return True
    buf: list[str] = []

    def sentence(words: list[str]) -> bool:
        return len(words) >= 3 and any(w.lower() in FUNCTION_WORDS for w in words)

    for line in text.splitlines():
        if CJK_RE.search(line):
            if sentence(buf):
                return True
            buf.clear()
            continue
        buf.extend(WORD_RE.findall(line))
    return sentence(buf)


def violation(message: str) -> str | None:
    text = prose(message)
    if has_english_sentence(text):
        return "出现连续英文句子"
    if text.strip() and not CJK_RE.search(text):
        return "去掉前缀和标识符后没有中文"
    if not CJK_RE.search(message):
        return "整条提交说明没有中文"
    return None


def commits(base: str, head: str) -> list[tuple[str, str]]:
    out = subprocess.run(
        ["git", "log", "--no-merges", "--format=%H%x1f%B%x1e", f"{base}..{head}"],
        cwd=ROOT, check=True, capture_output=True, text=True,
    ).stdout
    found: list[tuple[str, str]] = []
    for chunk in out.split("\x1e"):
        chunk = chunk.strip("\n")
        if not chunk.strip():
            continue
        sha, _, body = chunk.partition("\x1f")
        found.append((sha.strip(), body.strip("\n")))
    return found


def self_test() -> int:
    ok = True

    def expect(label: str, message: str, bad: bool) -> None:
        nonlocal ok
        got = violation(message)
        if bad == (got is not None):
            print(f"PASS [commit-lang:{label}]")
        else:
            print(f"FAIL [commit-lang:{label}] got={got!r}")
            ok = False

    expect("chinese-subject", "ci: G003 同时匹配文档与源码两种写法的 Windows 用户路径\n\nLesson: none", False)
    expect("identifiers", "fix(dns-leak): CRLF 配置按行补 no-resolve，采样合并保留仅 EDNS 泄露\n\n- 补丁先去掉 CR\n\nLesson: L-113", False)
    expect("english-subject", "fix: keep resolver geo paired with resolver ip", True)
    expect("mixed-sentence", "fix: 修复 leak and keep the geo fields stable", True)
    expect("identifiers-across-lines", "ci: 调整调用\n\nShadowrocket\ndirect\nsystem\n", False)
    expect("english-on-own-line", "docs: 补充说明\n\nsee also the readme\n", True)
    expect("wrapped-english", "docs: 补充说明\n\nsee also\nthe readme\n", True)
    expect("one-word-wrap", "docs: 补充说明\n\nsee\nalso\nthe\nreadme\n", True)
    expect("command-lines", "ci: 补充命令\n\ngit status\ngit diff\n", False)
    expect("function-wrap", "docs: 补充说明\n\nto\nof\nthe\n", True)
    expect("ident-only", "ci: 调整标记\n\ndirect\nonly\nsystem\n", False)
    expect("empty-prefix", "chore: release", True)
    return 0 if ok else 1


def main(argv: list[str]) -> int:
    if argv[1:] == ["--self-test"]:
        return self_test()
    if len(argv) != 3:
        print("usage: commit_language.py <base> <head> | --self-test", file=sys.stderr)
        return 2
    failed = 0
    for sha, message in commits(argv[1], argv[2]):
        why = violation(message)
        if why:
            failed += 1
            subject = message.splitlines()[0] if message else "(empty)"
            print(f"FAIL {sha[:10]} {why}: {subject}")
    title = os.environ.get("PR_TITLE", "").strip()
    if title:
        why = violation(title)
        if why:
            failed += 1
            print(f"FAIL PR 标题 {why}: {title}")
    if failed:
        print(
            f"\n{failed} 条不符合 STD-13：提交说明只用中文。"
            "类型前缀 (fix:/docs:)、Lesson trailer、路径和标识符可以保留，"
            "标题和正文不要写英文句子，也不要中英混写。"
        )
        return 1
    print("PASS [commit-lang] 范围内的提交说明都是中文")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
