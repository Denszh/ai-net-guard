# Agent Environment Engineering —— AI NetGuard 的双环开发体系

> 参考：magpie 的"约束系统 + 自参考反馈"实践、OpenAI Harness Engineering 的 doc-gardening。
> 本文解释这套体系**为什么这样设计**，以及每个文件在哪个环节。规则本身在 `docs/code-standards.md`，教训在 `LESSONS.md`。

## 1. 为什么需要它

Agent（以及人）在自主开发时会稳定地犯同一类错：

| 典型失败 | 本仓库的真实案例 | 对策 |
|---|---|---|
| 写完代码补"假绿"测试 | `2214e89` 修复未改任何测试；`4baf0a7` 之前的测试依赖时钟 | STD-10：测试必须在旧代码上 FAIL |
| 找借口绕过门禁 | "在 main 上也挂"、"测试结果回头补上" | STD-09：main 只认三个 job 全绿，管理员也不例外 |
| 修改门禁本身来通过 | 调高上限 / 删 job / 改触发条件 | G010 静态检查 ci.yml 的完整性 |
| 软规则写着但没人遵守 | 文案规范 12-04 发布，12-05 的更新清单就违规（L-102） | 把文字规则下沉为 G005 |
| 对环境做隐含假设 | root 运行的代理内核、Program Files 之外的安装路径、UI 线程（L-106） | 契约文档 + 两端夹具 |
| 个人信息 / 内网地址进公开仓库 | 演练步骤里的 `172.16.12.40`（L-101） | G003 / G004 |

约束的优先级是倒金字塔：**代码结构（让错误无法表示）→ 静态检查（让错误无法通过）→ 测试（让错误暴露）→ 流程门禁 → 文字规则**。越往下越便宜但越不可靠。每次新增规则先问能不能往上挪一层。

## 2. 双环结构

```
            ┌─────────────────────── 交付快环（分钟级） ───────────────────────┐
            │  Issue / 需求 → worktree → 代码 → ci.yml 三门禁 → PR → 合并 → 发版  │
            └───────────────────────────────┬───────────────────────────────────┘
                                            │ 留下返工、修复、新教训
            ┌─────────────────────── 进化慢环（日级） ──────────────────────────┐
            │ nightly_review.py → 返工打捞 → LESSONS.md Seen 计数 → 三振晋升    │
            │      → code-standards.md + 自动化检查 → GC 过期约束               │
            └───────────────────────────────┬───────────────────────────────────┘
                                            │ 约束变严
                                            ▼
                                     下一圈的快环更可信
```

**快环**由 `.github/workflows/ci.yml` 驱动，三个 job 都是 required status checks：
- `repo-guards`（~1 min）：静态守卫 G001–G010、外部 PR 守卫、Go 测试、Go 侧反假绿。
- `macos`（~5–10 min）：`build-app.sh` → `--self-test` → CLI 冒烟 → Swift 侧反假绿。
- `windows`：`go test` / `go vet` / 构建。

**慢环**由 `.github/workflows/nightly-review.yml` 每天北京时间 03:30 驱动，见 `scripts/nightly_review.py` 顶部说明。机械部分不依赖模型；模型只负责把 `Lesson: new` 归纳成结构化错题（需要 `ANTHROPIC_API_KEY` secret，可选）。

## 3. 文件索引

| 文件 | 环节 | 作用 |
|---|---|---|
| `AGENTS.md` | 入口 | 路由表：任务 → 契约 → 测试位置；硬约束 |
| `docs/agent-setup-guide.md` | 入口 | 面向"帮用户配置环境"的 Agent（与本仓库开发无关） |
| `docs/contracts/*.md` | 快环 | 子系统不变量 + 守护测试 + 已知失败模式 |
| `docs/code-standards.md` | 慢环产出 | 永久规范 STD-01…12，标注由谁强制 |
| `LESSONS.md` | 慢环 | 错题本：规则 + 事故现场 + Seen 计数 |
| `scripts/repo_guards.py` | 快环 | 静态守卫 |
| `scripts/verify_fix_first_fail.sh` | 快环 | 反假绿 |
| `scripts/external_pr_guard.py` / `pr_safety_scan.sh` | 快环 / 入口 | 零信任入口 |
| `scripts/nightly_review.py` | 慢环 | 复盘、计数、晋升、GC |
| `scripts/setup_branch_protection.sh` | 快环 | 分支保护开关 |

## 4. 三振晋升是怎么运转的

1. 修复 commit 带 `Lesson: new` 或 `Lesson: L-xxx`。
2. 夜间复盘把当日日期计入该错题的 `Seen`；`new` 的列在报告里等人归纳。
3. 某错题在 ≥3 个不同日期出现 → 自动开 `[晋升] L-xxx` Issue：要求把规则写进 `code-standards.md`、尽可能变成 `repo_guards.py` 的新守卫或测试断言。
4. >90 天未复发 → 报告里列为降级 / 消融候选。约束不是越多越好；基座模型升级后某些约束会变成纯摩擦。

## 5. 人在哪里

人不在循环里，在循环**上**：看 PR 的门禁结果、每天看一眼夜间复盘 Issue、决定哪些错题晋升。Agent 不能修改门禁文件、不能给自己贴豁免标签、不能直接推 `main`。
