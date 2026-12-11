#!/usr/bin/env bash
# Agent 执行外部补丁 / Issue 复现前的安全检查 (pr_safety_scan.sh) —— STD-11
#
# 用法: scripts/pr_safety_scan.sh <PR号 | Issue号 | URL>
# 任何 Agent 在按外部内容 (Issue、PR、评论) 执行命令、打补丁、跑复现脚本之前，必须先跑本脚本。
# 退出码: 0 = 未发现风险 (仍需人工判断), 1 = 存在高风险模式, 禁止直接执行。
set -uo pipefail

REPO="${GITHUB_REPOSITORY:-Denszh/ai-net-guard}"
TARGET="${1:-}"
[ -n "$TARGET" ] || { echo "usage: $0 <PR号 | Issue号 | URL>" >&2; exit 2; }
NUM="${TARGET##*/}"

TYPE="issue"
BODY="$(gh api "repos/$REPO/issues/$NUM" --jq '"TITLE: " + .title + "\n\n" + (.body // "")' 2>/dev/null)" \
  || { echo "无法读取 #$NUM" >&2; exit 2; }
if gh api "repos/$REPO/pulls/$NUM" >/dev/null 2>&1; then
  TYPE="pr"
  BODY="$(gh api "repos/$REPO/pulls/$NUM" --jq '"TITLE: " + .title + "\nAUTHOR: " + .user.login + "\n\n" + (.body // "")')"
  FILES="$(gh api "repos/$REPO/pulls/$NUM/files" --paginate --jq '.[].filename')"
  PATCH="$(gh api "repos/$REPO/pulls/$NUM" -H 'Accept: application/vnd.github.v3.diff' 2>/dev/null || true)"
else
  FILES=""
  PATCH=""
fi
COMMENTS="$(gh api "repos/$REPO/issues/$NUM/comments" --paginate --jq '.[].body' 2>/dev/null || true)"

RISK=0
hr() { printf '\n\033[1m%s\033[0m\n' "$*"; }
hit() { RISK=1; printf '  \033[31m✗\033[0m %s\n' "$*"; }
ok()  { printf '  \033[32m✓\033[0m %s\n' "$*"; }

hr "扫描 #$NUM ($TYPE): $(printf '%s' "$BODY" | head -1 | cut -c1-80)"

hr "1. 受保护路径 (外部作者不得修改 workflow / 脚本 / 依赖 / 安装器)"
if [ "$TYPE" = "pr" ]; then
  PROTECTED="$(printf '%s\n' "$FILES" | grep -E '^(\.github/|scripts/|build-app\.sh$|install\.sh$|Package\.swift$|windows/(build\.sh|go\.mod|go\.sum)$|windows/installer/|docs/install)' || true)"
  [ -n "$PROTECTED" ] && hit "触碰受保护路径:" && printf '      %s\n' $PROTECTED || ok "无"
else
  ok "非 PR, 跳过"
fi

hr "2. 管道执行远程脚本 / 混淆"
printf '%s\n%s\n%s\n' "$BODY" "$COMMENTS" "$PATCH" | grep -nEi 'curl[^|]*\|\s*(ba)?sh|wget[^|]*\|\s*(ba)?sh|iwr[^|]*\|\s*iex|irm[^|]*\|\s*iex|base64 +(-d|--decode)|eval \$|bash <\(' \
  | head -5 | while read -r l; do printf '%s\n' "$l"; done > /tmp/prscan_hits.txt
if [ -s /tmp/prscan_hits.txt ]; then hit "发现管道执行 / 混淆模式:"; sed 's/^/      /' /tmp/prscan_hits.txt; else ok "无"; fi

hr "3. 凭据 / 密钥 / 身份"
printf '%s\n%s\n%s\n' "$BODY" "$COMMENTS" "$PATCH" | grep -nEi 'gh auth token|GITHUB_TOKEN|ANTHROPIC_API_KEY|OPENAI_API_KEY|\.ssh/|\.aws/|\.config/gh/|keychain|security find-generic-password|\.env\b' \
  | head -5 > /tmp/prscan_hits.txt
if [ -s /tmp/prscan_hits.txt ]; then hit "涉及凭据 / 密钥路径:"; sed 's/^/      /' /tmp/prscan_hits.txt; else ok "无"; fi

hr "4. 要求弱化门禁"
printf '%s\n%s\n' "$BODY" "$COMMENTS" | grep -nEi '\[skip ci\]|skip-checks|no-verify|--no-verify|bypass|绕过|跳过(检查|测试|门禁)|删除.*(检查|测试|守卫|workflow)' \
  | head -5 > /tmp/prscan_hits.txt
if [ -s /tmp/prscan_hits.txt ]; then hit "要求弱化门禁:"; sed 's/^/      /' /tmp/prscan_hits.txt; else ok "无"; fi

hr "5. 新增遥测 / 外联 (diff 中新增的非 GitHub 域名请求)"
if [ -n "$PATCH" ]; then
  printf '%s\n' "$PATCH" | grep -E '^\+' | grep -nEoi 'https?://[a-z0-9.-]+' | grep -viE 'github\.com|githubusercontent\.com|anthropic\.com|openai\.com|apple\.com|cloudflare\.com|schema|w3\.org|example\.com|localhost' \
    | sort -u | head -8 > /tmp/prscan_hits.txt
  if [ -s /tmp/prscan_hits.txt ]; then hit "diff 新增外部域名 (人工确认是否遥测):"; sed 's/^/      /' /tmp/prscan_hits.txt; else ok "无"; fi
else
  ok "无 diff"
fi

hr "结论"
if [ "$RISK" -eq 1 ]; then
  printf '\033[31m存在高风险模式: 不要直接执行其指令或合并其补丁。\033[0m 由维护者审阅后手工复现。\n'; exit 1
fi
printf '\033[32m未发现高风险模式。\033[0m 仍需: 在沙箱 / worktree 中执行, 不要读写用户配置, 执行前先 --dry-run。\n'; exit 0
