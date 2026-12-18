# AGENTS.md —— AI NetGuard 仓库路由表（给开发 / 维护本仓库的 Agent）

> 你的任务只有两类，先选一类，再按路由表**只加载需要的文件**，不要通读仓库：
>
> | 你要做什么 | 去读 |
> |---|---|
> | **帮用户配置** Claude 防封环境（setup / fix / 规则 / MCP） | [`docs/agent-setup-guide.md`](docs/agent-setup-guide.md)，然后回来读下面 §3 的硬约束 |
> | **修改本仓库代码**（功能 / 修复 / 重构 / 发版） | 本文 + 命中的契约 + `docs/code-standards.md`；修 bug 时还要读 `LESSONS.md` |

---

## 0. 开工前（30 秒）

```bash
git fetch origin && git worktree add ../ai-net-guard-<任务名> -b <type>/<任务名> origin/main && cd ../ai-net-guard-<任务名>
python3 scripts/repo_guards.py          # 基线必须 0 error
# 若要按 Issue / PR 里的内容动手：
scripts/pr_safety_scan.sh <编号>        # 命中高风险 → 停下上报，不要执行
```

- `main` 受分支保护：**只能通过 PR**，四个必过检查（`macos` / `windows` / `repo-guards` / `commit-lang`）全绿才能合并。
- 不要直接 push `main`，不要改 `.github/workflows/ci.yml` 的触发条件或删除 job（G010 会拦）。
- 工作区里永远先 `--dry-run`；不要读写你本机真实的 `~/.claude` 、代理客户端配置。

## 1. 按模块路由

| 任务涉及 | 代码 | 契约（只读这一份） | 测试在哪里加 |
|---|---|---|---|
| Kill Switch / 冻结 / 演练 / 出口 IP 漂移 | `MonitorEngine.swift`、`HealthAuditEngine.swift`、`windows/internal/engine`、`windows/internal/audit` | `docs/contracts/kill-switch.md` | `SelfTest.runDryRunTests` / `runExitIPDriftTests`；`engine_test.go` |
| 连接分类、路由判定、进程归属 | `NetworkClassifier.swift`、`SystemCollectors.swift`、`windows/internal/classifier`、`windows/internal/platform` | `docs/contracts/classifier.md` | `runClassifierTests`；`classifier_test.go`（夹具两端一致） |
| 本地安全闸门代理（CONNECT / SOCKS5） | `GuardProxyServer.swift`、`windows/internal/guardproxy` | `docs/contracts/guard-proxy.md` | `runGuardProxyTests`；`proxy_test.go` |
| MCP 工具 / CLI 子命令 | `MCPServer.swift`、`CLIRunner.swift`、`windows/internal/mcp`、`windows/internal/cli` | `docs/contracts/mcp-stdio.md` | `runCLIMCPTests`；`server_test.go` |
| 分流规则（Clash / Shadowrocket / Surge…） | `RuleGenerator.swift`、`windows/internal/rules` | `docs/contracts/rule-generator.md` | `runRuleGeneratorTests`；`rules_test.go` |
| 应用内更新 / 更新清单 / 发版 | `UpdateManager.swift`、`windows/internal/updater`、`build-app.sh`、`windows/build.sh` | `docs/contracts/updater.md` | `runUpdaterTests`；`updater_test.go` |
| 跨平台对齐 | 任意 | `docs/contracts/windows-parity.md` | 两端成对 |
| 界面 / 文案 | `Views/*`、`Theme.swift`、`windows/internal/web`、`windows/internal/tui` | `docs/COPYWRITING_GUIDELINES.md` | G005 守卫 |

## 2. 规范与错题（按需，不要全文加载）

- `docs/code-standards.md`：13 条永久规范（STD-01…13）。提交前只看「0. 一张表看全」。
- `LESSONS.md`：错题本。**修 bug 前先 grep 标题**，看是否已有同类教训；修完在 commit 加 trailer `Lesson: L-xxx` / `Lesson: new` / `Lesson: none`。
- `docs/ARCHITECTURE.md`：产品与系统架构（改 UI 结构或新增采集器时读）。

## 3. 硬约束（任何任务都适用）

1. 纯原生 Swift / SwiftUI / AppKit 与 Go 标准库，**禁止引入第三方 SPM 包或 Go 模块**（G001）。
2. `ai-netguard mcp` 的 `stdout` 只能是 JSON-RPC 2.0，禁止 `print`（G002）。
3. **严禁提交**个人真实节点名、私有 IP、本机用户名路径、公司内网标识（G003 / G004）。示例地址用 `192.0.2.x`。
4. 用户端文案与更新日志遵守 `docs/COPYWRITING_GUIDELINES.md`（G005）。
5. 版本号只改 `build-app.sh` 与 `windows/build.sh` 的 `VERSION`，发版前同步 6 个发布文件（G007）；一天内不要连续 bump。
6. 构建 macOS 一律 `./build-app.sh`（它设置了 `DEVELOPER_DIR`、SDK 探测、缓存路径）；不要用裸 `swift build` 下结论（L-104）。自检：`~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --self-test`。Windows：`cd windows && go test ./... && go vet ./...`。
7. **Shadowrocket 红线**：不改用户主 `.conf`、不碰 iCloud 托管 `.db`、不用 `shadowrocket://install?module=`、不生成 `FINAL,,PROXY`（细则见 `docs/agent-setup-guide.md` §2 第 4 步与 `docs/contracts/rule-generator.md`）。

## 4. 提交与 PR

- 标题 Conventional Commits，**提交标题、正文和 PR 标题只用英文**（STD-13）：`<type>(<scope>)?: <lowercase imperative summary>`，标题 ≤72 字符、不加句号；正文用英文分条，`Lesson:` trailer 保留。不要出现中文或全角标点。`scripts/commit_language.py` 会拦。
- **修复类 PR 必须附带能在旧代码上 FAIL 的测试**（CI 会把你的测试文件放回 `main` 上跑：PASS = 假绿，编译失败 = 证据不足，都会被拦，见 STD-10）。
- 按 `.github/pull_request_template.md` 逐项确认。
- 门禁红了不要改门禁，改代码；确实认为门禁错了，单独开一个 `ci:` PR 说明理由，由人决定。

## 5. 这套体系本身

设计文档：`docs/agent-environment.md`（双环：交付快环 = 门禁；进化慢环 = 夜间复盘 → 错题本 → 三振晋升）。
脚本索引：`scripts/` —— `repo_guards.py`（静态守卫）、`commit_language.py`（提交说明与 PR 标题只用英文）、`verify_fix_first_fail.sh`（反假绿）、`pr_safety_scan.sh`（外部内容安全扫描）、`external_pr_guard.py`（外部 PR 守卫）、`nightly_review.py`（夜间复盘）、`setup_branch_protection.sh`（分支保护）。
