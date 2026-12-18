#!/usr/bin/env python3
"""STD-13: commit messages and PR titles use English Conventional Commits.

Enforced rules:
- Header must use a Conventional Commits prefix, optional scope, optional `!`,
  then `: ` and a non-empty English description.
- Header is at most 72 characters and does not end with a period.
- The whole message must be English: no CJK characters or full-width punctuation.
- `Lesson:` and other git trailers remain allowed.

Usage:
  python3 scripts/commit_language.py <base> <head>     # check non-merge commits in base..head
  python3 scripts/commit_language.py --self-test
  PR_TITLE=... python3 scripts/commit_language.py ...  # also check the squash PR title
"""
from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

HEADER_RE = re.compile(
    r"^(?P<type>feat|fix|perf|refactor|test|docs|chore|ci|build|revert)"
    r"(?:\([^()\r\n]+\))?!?:[ \t]+(?P<desc>\S.*)$"
)
CJK_RE = re.compile(r"[\u3000-\u303f\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uff00-\uffef]")
LETTER_RE = re.compile(r"[A-Za-z]")
MAX_HEADER = 72


def violation(message: str) -> str | None:
    if not message.strip():
        return "empty commit message"
    if CJK_RE.search(message):
        return "contains CJK text; use English only"
    lines = message.splitlines()
    subject = lines[0].strip() if lines else ""
    if len(subject) > MAX_HEADER:
        return f"header is {len(subject)} chars (max {MAX_HEADER})"
    match = HEADER_RE.match(subject)
    if not match:
        return "missing Conventional Commits prefix or description"
    desc = match.group("desc")
    if desc.endswith("."):
        return "header description must not end with a period"
    if not LETTER_RE.search(desc):
        return "header description must contain English words"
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

    expect(
        "english-subject",
        "ci: match Windows user paths in docs and source\n\nLesson: none",
        False,
    )
    expect(
        "english-scope",
        "fix(dns-leak): patch no-resolve per line and keep EDNS samples paired\n\n"
        "- Strip CR before appending\n\nLesson: L-113",
        False,
    )
    expect("release-subject", "chore(release): v1.3.22", False)
    expect("breaking-change", "feat(api)!: drop legacy endpoint", False)
    expect("chinese-subject", "fix: 修复 DNS 泄露", True)
    expect("mixed-sentence", "fix: 修复 DNS leak and keep fields stable", True)
    expect("chinese-body", "docs: update commit rules\n\n补充说明", True)
    expect("fullwidth-punctuation", "fix: update rules（beta）", True)
    expect("missing-prefix", "update commit rules", True)
    expect("uppercase-prefix", "Fix: update commit rules", True)
    expect("trailing-period", "fix: keep resolver geo paired.", True)
    expect("too-long", "fix: " + "keep resolver geolocation paired " * 3, True)
    expect("no-description", "fix:", True)
    expect("empty", "", True)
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
            print(f"FAIL PR title {why}: {title}")
    if failed:
        print(
            f"\n{failed} message(s) violate STD-13: commit messages and PR titles must use "
            "English Conventional Commits.\n"
            "Use `<type>(<scope>)?: <lowercase imperative summary>` (max 72 chars, no trailing period), "
            "English body text, and keep `Lesson:` trailers."
        )
        return 1
    print("PASS [commit-lang] commit messages and PR title are English Conventional Commits")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
