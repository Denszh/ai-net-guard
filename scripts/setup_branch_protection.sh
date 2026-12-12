#!/usr/bin/env bash
# 配置 main 分支保护（STD-09）。幂等，可重复执行。需要 gh 已登录且有 admin 权限。
#
#   scripts/setup_branch_protection.sh          # 开启
#   scripts/setup_branch_protection.sh --off    # 临时关闭（紧急发版用），事后务必重新开启
#
# 开启后：main 只能通过 PR 进入（直接 push 被 required checks 拒绝；已知边界见下方注释）；三个门禁 job 全绿；分支必须与 main 同步；
# 禁止 force push / 删除；评审对话必须全部解决；管理员也不例外（关闭"在 main 上也挂"这个后门）。
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-Denszh/ai-net-guard}"
BRANCH="${BRANCH:-main}"
OFF=0
[ "${1:-}" = "--off" ] && OFF=1

for l in "fix:D93F0B:修复类 PR（触发反假绿验收）" \
         "skip-fix-verification:EDEDED:维护者手动豁免反假绿验收，PR 里必须写明原因" \
         "external:FBCA04:来自非协作者的 PR，合并前必须人工审阅" \
         "nightly-review:C5DEF5:夜间复盘自动创建" \
         "lesson-promotion:D93F0B:错题三振，待晋升为规范 + 自动化检查"; do
  IFS=: read -r name color desc <<<"$l"
  gh label create "$name" --repo "$REPO" --color "$color" --description "$desc" >/dev/null 2>&1 || true
done
echo "labels ready"

if [ "$OFF" -eq 1 ]; then
  gh api -X DELETE "repos/$REPO/branches/$BRANCH/protection" >/dev/null 2>&1 || true
  echo "✗ 已关闭 $BRANCH 分支保护。修完请重新运行本脚本（不带参数）恢复。"
  exit 0
fi

# 个人仓库的两条限制：required_approving_review_count=0 仍会 BLOCK；旁路名单 (bypass allowances) 只支持组织仓库。
# 可靠做法：不设评审要求，只靠 required status checks + enforce_admins —— 直接 push 的 commit 不可能带有通过的检查，
# 因此同样被拒 (GH006)。已实测。
# 已知边界 (GitHub 个人仓库无法再收紧)：一个已经全绿的 PR 头提交可以被 fast-forward 直接推到 main，
# 绕过"对话须解决"。这是所有者权限才能做的事；Agent 不得使用这种方式，发现即按 STD-09 违规处理。
BODY=$(cat <<JSON
{
  "required_status_checks": { "strict": true, "contexts": ["macos", "windows", "repo-guards", "commit-lang"] },
  "enforce_admins": true,
  "required_pull_request_reviews": null,
  "restrictions": null,
  "required_linear_history": false,
  "allow_force_pushes": false,
  "allow_deletion": false,
  "required_conversation_resolution": true
}
JSON
)
gh api -X PUT "repos/$REPO/branches/$BRANCH/protection" --input - <<<"$BODY" >/dev/null

gh api "repos/$REPO/branches/$BRANCH/protection" --jq '
  "✓ 分支保护已开启: required checks = " + (.required_status_checks.contexts | join(", ")) +
  " | strict = " + (.required_status_checks.strict|tostring) +
  " | enforce_admins = " + (.enforce_admins.enabled|tostring) +
  " | approvals = " + (.required_pull_request_reviews.required_approving_review_count|tostring)'
