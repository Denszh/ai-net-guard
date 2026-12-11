#!/usr/bin/env bash
# 配置 main 分支保护（STD-09）。幂等，可重复执行。需要 gh 已登录且有 admin 权限。
#
#   scripts/setup_branch_protection.sh          # 开启
#   scripts/setup_branch_protection.sh --off    # 临时关闭（紧急发版用），事后务必重新开启
#
# 开启后：main 只能通过 PR 进入；三个门禁 job 全绿；分支必须与 main 同步；禁止 force push / 删除；
# 评审对话必须全部解决；管理员也不例外（关闭"在 main 上也挂"这个后门）。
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

# 先尝试"要求 PR 但不要求批准数"（单人仓库无法批准自己的 PR）
BODY=$(cat <<JSON
{
  "required_status_checks": { "strict": true, "contexts": ["macos", "windows", "repo-guards"] },
  "enforce_admins": true,
  "required_pull_request_reviews": { "required_approving_review_count": 0, "dismiss_stale_reviews": true },
  "restrictions": null,
  "required_linear_history": false,
  "allow_force_pushes": false,
  "allow_deletion": false,
  "required_conversation_resolution": true
}
JSON
)
if ! gh api -X PUT "repos/$REPO/branches/$BRANCH/protection" --input - <<<"$BODY" >/dev/null 2>/tmp/bp_err.txt; then
  echo "(0 批准数不被接受，改为 1 + 所有者旁路名单: $(head -c 200 /tmp/bp_err.txt))"
  OWNER_LOGIN="$(gh api "repos/$REPO" --jq .owner.login)"
  BODY=$(cat <<JSON
{
  "required_status_checks": { "strict": true, "contexts": ["macos", "windows", "repo-guards"] },
  "enforce_admins": true,
  "required_pull_request_reviews": { "required_approving_review_count": 1, "dismiss_stale_reviews": true,
    "bypass_pull_request_allowances": { "users": ["$OWNER_LOGIN"] } },
  "restrictions": null,
  "required_linear_history": false,
  "allow_force_pushes": false,
  "allow_deletion": false,
  "required_conversation_resolution": true
}
JSON
)
  gh api -X PUT "repos/$REPO/branches/$BRANCH/protection" --input - <<<"$BODY" >/dev/null
fi

gh api "repos/$REPO/branches/$BRANCH/protection" --jq '
  "✓ 分支保护已开启: required checks = " + (.required_status_checks.contexts | join(", ")) +
  " | strict = " + (.required_status_checks.strict|tostring) +
  " | enforce_admins = " + (.enforce_admins.enabled|tostring) +
  " | approvals = " + (.required_pull_request_reviews.required_approving_review_count|tostring)'
