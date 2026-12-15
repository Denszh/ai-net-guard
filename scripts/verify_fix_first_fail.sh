#!/usr/bin/env bash
# 反"假绿"验收 (verify_fix_first_fail.sh) —— docs/code-standards.md STD-10
#
# 思路 (来自 magpie 的做法)：修复类 PR 的新测试，必须在【旧代码】上打出明确的 FAIL。
# 做法：把 PR 里改动过的测试文件覆盖到 base 分支的干净 worktree 上，只跑测试：
#   - 旧代码 + 新测试  → 必须 FAIL   （证明测试真的能抓到这个 bug）
#   - 新代码 + 新测试  → 由 ci.yml 的常规测试保证 PASS
# 如果旧代码上测试也通过，说明测试是"形式主义"（假绿），阻断合并。
#
# 用法:
#   scripts/verify_fix_first_fail.sh --swift   # macOS runner: 构建 base + 新 SelfTest，跑 --self-test
#   scripts/verify_fix_first_fail.sh --go      # Windows/Linux runner: base + 新 *_test.go，跑 go test
#
# 环境变量 (CI 自动注入，本地可覆盖):
#   BASE_REF   默认 origin/main
#   HEAD_REF   默认 HEAD
#   PR_TITLE   PR 标题 (本地可用 --title 传)
#   PR_LABELS  逗号分隔 label
#   SKIP_LABEL 存在该 label 时跳过 (默认 skip-fix-verification；需维护者手动贴)
set -euo pipefail

MODE=""
TITLE="${PR_TITLE:-}"
LABELS="${PR_LABELS:-}"
BASE_REF="${BASE_REF:-origin/main}"
HEAD_REF="${HEAD_REF:-HEAD}"
SKIP_LABEL="${SKIP_LABEL:-skip-fix-verification}"

while [ $# -gt 0 ]; do
  case "$1" in
    --swift) MODE="swift" ;;
    --go) MODE="go" ;;
    --title) shift; TITLE="$1" ;;
    --base) shift; BASE_REF="$1" ;;
    --head) shift; HEAD_REF="$1" ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$MODE" ] || { echo "usage: $0 --swift|--go [--title T] [--base REF] [--head REF]" >&2; exit 2; }

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"
git fetch -q origin main 2>/dev/null || true

say()  { printf '\n\033[1;36m[fix-first-fail]\033[0m %s\n' "$*"; }
fail() { printf '\n\033[1;31m[fix-first-fail] FAIL:\033[0m %s\n' "$*"; exit 1; }
skip() { printf '\n\033[1;33m[fix-first-fail] SKIP:\033[0m %s\n' "$*"; exit 0; }

# ---------------------------------------------------------------- 1. 是否修复类 PR
is_fix=0
if printf '%s' "$TITLE" | grep -qiE '^(fix|hotfix|bugfix)(\(|:|\b)|^revert'; then is_fix=1; fi
if printf '%s,' "$LABELS" | grep -qiE '(^|,)fix(,|$)'; then is_fix=1; fi
if [ "$is_fix" -eq 0 ]; then
  skip "标题不是 fix/revert 且无 fix label，不做反假绿验收 (title='$TITLE')"
fi
say "识别为修复类 PR: $TITLE"

case ",$LABELS," in
  *",$SKIP_LABEL,"*) skip "带 label $SKIP_LABEL (维护者手动豁免)" ;;
esac

# ---------------------------------------------------------------- 2. 必须附带测试 + 标注错题
MERGE_BASE="$(git merge-base "$BASE_REF" "$HEAD_REF")"
CHANGED="$(git diff --name-only "$MERGE_BASE" "$HEAD_REF")"

# 先收齐再匹配。pipefail 下 git log | grep -q 会因为 grep 提前退出变成 SIGPIPE，把本来有的 Lesson 判成缺失。
LESSON_TRAILERS="$(git log --format='%(trailers:key=Lesson,valueonly)' "$MERGE_BASE..$HEAD_REF" | tr -d '\r')"
if [ "${LESSON_CHECK:-on}" = "on" ] && ! printf '%s\n' "$LESSON_TRAILERS" | grep -E '^(L-[0-9]{3}|new|none)$' >/dev/null; then
  fail "修复 commit 缺少错题标注。每条 fix commit 必须带 trailer:
      Lesson: L-101   (已有错题，见 LESSONS.md)
      Lesson: new     (新错题，合并后由夜间复盘归档)
      Lesson: none    (纯重构/文案，确实不属于行为教训)"
fi

if [ "$MODE" = "swift" ]; then
  PRODUCT_FILES="$(printf '%s\n' "$CHANGED" | grep -E '^(Sources/|Package\.swift$|build-app\.sh$)' | grep -v 'SelfTest\.swift' || true)"
  TEST_FILES="$(printf '%s\n' "$CHANGED" | grep -E '^Sources/.*/SelfTest\.swift$' || true)"
else
  PRODUCT_FILES="$(printf '%s\n' "$CHANGED" | grep -E '^windows/' | grep -vE '_test\.go$|/selftest\.go$' || true)"
  TEST_FILES="$(printf '%s\n' "$CHANGED" | grep -E '^windows/.*(_test\.go|/selftest\.go)$' || true)"
fi
if [ -z "$PRODUCT_FILES" ]; then
  skip "这次修复没有改 $MODE 的产品代码，这一侧不做反假绿"
fi
if [ -z "$TEST_FILES" ]; then
  fail "修复类 PR 没有改动任何测试文件。
    → 在 $( [ "$MODE" = swift ] && echo Sources/AINetGuard/SelfTest.swift || echo 'windows/**/*_test.go' ) 中补一条能复现该 bug 的断言。
    → 确实无法测试时，由维护者贴 label '$SKIP_LABEL' 并在 PR 里写明原因。"
fi
say "PR 改动的测试文件:"; printf '  %s\n' $TEST_FILES

# ---------------------------------------------------------------- 3. 旧代码 + 新测试 必须 FAIL
WORK="$(mktemp -d /tmp/ainetguard-base.XXXXXX)"
trap 'git worktree remove --force "$WORK" >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT
git worktree add -q "$WORK" "$MERGE_BASE"
while IFS= read -r f; do
  mkdir -p "$WORK/$(dirname "$f")"
  git show "$HEAD_REF:$f" > "$WORK/$f"
done <<< "$TEST_FILES"

# 与 build-app.sh 保持完全相同的构建参数，避免验收环境和真实构建不一致
# (DEVELOPER_DIR 尤其关键: 若 xcode-select 指向 CommandLineTools, SwiftUI 宏插件会缺失 → 误报编译失败 → L-104)
if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi
export TMPDIR=/tmp
export CLANG_MODULE_CACHE_PATH=/tmp/ainetguard-clang-cache
mkdir -p "$CLANG_MODULE_CACHE_PATH"
SWIFT_FLAGS=()
SDK_PATH="$(xcrun --show-sdk-path 2>/dev/null || true)"
if [ -n "$SDK_PATH" ] && grep -q "NSStatusItemExpandedInterfaceDelegate" "$SDK_PATH/System/Library/Frameworks/AppKit.framework/Headers/NSStatusItem.h" 2>/dev/null; then
  SWIFT_FLAGS+=(-Xswiftc -DHAS_MACOS27_SDK)
fi
export TMPDIR=/tmp

OUT="$(mktemp)"
set +e
if [ "$MODE" = "swift" ]; then
  ( cd "$WORK" && swift build -c release --disable-sandbox --scratch-path "$WORK/.build" --cache-path /tmp/ainetguard-spm-cache ${SWIFT_FLAGS[@]+"${SWIFT_FLAGS[@]}"} ) > "$OUT" 2>&1
  BUILD_RC=$?
  if [ "$BUILD_RC" -eq 0 ]; then
    ( cd "$WORK" && "$WORK/.build/release/AINetGuard" --self-test ) >> "$OUT" 2>&1
    RC=$?
  else
    RC=1
  fi
else
  ( cd "$WORK/windows" && go test ./... ) > "$OUT" 2>&1
  RC=$?
  BUILD_RC=0
fi
set -e

echo "----- 旧代码 + 新测试 输出 (失败行 + tail) -----"
grep -E 'FAIL|✗|❌|failed|--- FAIL|panic:' "$OUT" | head -15 | sed 's/^/  /'
echo "  ..."
tail -25 "$OUT" | sed 's/^/  /'
echo "---------------------------------------"

if [ "$RC" -eq 0 ]; then
  fail "假绿：新测试在【旧代码】上也全部通过，无法证明它能抓到这个 bug。
    → 检查断言是否真的针对修复点；修复代码回退后它必须 FAIL。"
fi

if [ "$MODE" = "swift" ] && [ "$BUILD_RC" -ne 0 ]; then
  fail "证据不足：新测试在旧代码上【编译失败】(引用了修复新增的 API)，这不算 FAIL。
    bug 存在于旧代码中，所以一定能用【旧有的公开 API】写出复现它的断言。
    → 改写测试：只调用旧 API、断言旧行为是错的；修复后同一断言变绿。
    → 若确实无法用旧 API 表达，由维护者贴 label '$SKIP_LABEL' 并在 PR 写明原因。"
fi

say "结果：新测试在旧代码上明确 FAIL ✔ 反假绿验收通过 (修复代码回退后测试能抓到 bug)。"
exit 0
