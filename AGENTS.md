# AGENTS.md — AI NetGuard 首次配置与 Agent 协作指南

> 本文件供首次接入本仓库或协助用户配置网络防封环境的 AI Agent（Claude Code / Cursor / Antigravity / Codex 等）阅读执行。

---

## 0. Claude 网络环境硬性原则

协助用户配置 Claude（Desktop / CLI）出站防封环境时，必须满足以下 4 条约束：
1. **静态住宅 / ISP IP**：出口 IP 必须位于 Claude 支持地区（如 `JP` / `US` / `SG` / `UK`），优先静态住宅或原生 ISP 线路，避免数据中心机房 IP 高频风控。
2. **禁止频繁变动出口 IP**：开启「同国家出口 IP 变动断网锁」（`freezeOnExitIPChange = true` + `killSwitchOnExitIPDrift = true`），并锁定当前静态基准 IP（`expectedExitIP`）。
3. **显式本地代理 + Kill Switch 防回退**：开启 `killSwitchEnabled`（默认 `freezeSIGSTOP` 保留会话现场），并将 `~/.claude/settings.json` 死绑至本地代理端口。
4. **可回滚原则**：所有 `setup`、`fix`、`audit --fix`、`mcp install` 在修改配置前都会自动备份至 `~/Library/Application Support/AINetGuard/backups/`，可用 `ai-netguard fix undo`（或 MCP `undo_last_fix`）随时撤销。

---

## 1. 一键安装 CLI 与 MCP（若尚未安装）

```bash
# 优先从应用包安装 CLI 软链到 ~/.local/bin/ai-netguard
if [ -x /Applications/AINetGuard.app/Contents/MacOS/AINetGuard ]; then
  APP=/Applications/AINetGuard.app/Contents/MacOS/AINetGuard
elif [ -x ~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard ]; then
  APP=~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard
else
  ./build-app.sh --install
  APP=~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard
fi

"$APP" install-cli
ai-netguard mcp install --client claude   # 可选: cursor | antigravity
```

---

## 2. Claude 防封环境标准执行流（推荐按此顺序）

### 第 1 步：只读预检当前代理与出口 ISP 质量
- **CLI**：`ai-netguard setup claude --dry-run --json`
- **MCP**：调用 `setup_claude_guard(dry_run: true)`

检查返回的 `ispQuality` 与 `proxy` 字段：
- 若 `proxy.portOpen == false`：提示用户先启动代理软件（Shadowrocket / Clash / FlClash / Surge / Quantumult X / Loon / Surfboard / sing-box）并确认端口在线。
- 若 `ispQuality.isUnsupported == true` 或 `ispQuality.isDatacenter == true`：**先暂停**，提醒用户在代理客户端切换到**支持的静态住宅 / ISP 节点**后再继续（不要直接锁定机房/高危节点）。

### 第 2 步：向用户确认节点名与跨应用分流需求
在写入配置或生成分流规则前，确认两件事：
1. Claude 长期固定使用的代理客户端**静态 ISP 节点 / 策略组名**（例如 `PROXY`、`JP-ISP`）。
2. 其他 AI 工具（如 `Antigravity`、`Cursor`、`ChatGPT`、`Grok`）是否需要分流到不同国家/节点（例如 Antigravity 走 `US-Node` 且允许动态换 IP 不冻结）。

### 第 3 步：一键应用 Claude 防封配置
- **CLI**：
  ```bash
  ai-netguard setup claude --yes --policy "<节点名>"
  ```
- **MCP**：调用 `setup_claude_guard(dry_run: false, policy: "<节点名>")`

该命令会自动完成：
- 开启断网保护（`freezeSIGSTOP`）与出口 IP 漂移联动（10s 探测一次）
- 为 Claude 开启 `requireExplicitProxy` + `freezeOnExitIPChange` + 地理围栏
- 锁定当前静态出口 IP 与国家基准
- 死绑 `~/.claude/settings.json` 本地代理环境变量（自动保留内网 `NO_PROXY`）

### 第 4 步：按需为其他应用或新增应用配分流（一步完成 + 强制实测）
```bash
# 0) 探测节点真实出口（警示：节点显示名 ≠ 真实地理，务必以实测 country/colo 为准）
ai-netguard nodes --probe --json

# 1) 一步新增任意应用（如 Google Chrome）并分流到美国节点（自动匹配 .app + 预填域名 + 开启断网锁）
ai-netguard app route --app "Google Chrome" --policy "US-Node" --countries US --verify

# 2) 让已有应用（如 Antigravity）走不同节点，且允许同地区/跨节点换 IP 不冻结
ai-netguard fix ip-lock --app antigravity --off
ai-netguard fix app-proxy --app antigravity --clear --policy "US-Node"

# 3) 生成防风控分流规则（Clash 等客户端用 --include-apps；Shadowrocket 用 --app 生成单应用独立模块）
ai-netguard rules --format clash --policy "<默认兜底节点>" --include-apps
ai-netguard rules --format shadowrocket --app "Google Chrome"

# 4) 写完必须实测确认规则已生效（区分"写入磁盘"与"客户端内存已加载"）
ai-netguard verify --app "Google Chrome" --countries US
```
> **客户端能力矩阵与 Shadowrocket 红线**：
> - `config-file` 客户端（Clash Verge / FlClash / Mihomo / Surge / sing-box）：可直接写入覆写规则并触发重载。
> - `url-scheme` / 模块化客户端（**Shadowrocket**）：
>   1. **严禁直接修改、覆盖或替换用户当前启用的主配置文件（`.conf`，不论其文件名是什么）**，也**禁止**为单应用分流运行 `ai-netguard shadowrocket add`（该命令仅用于从零生成一份全新完整 `.conf`；把单应用规则写进主 `.conf` 会覆盖模块且日后难以撤回）。
>   2. **单应用分流必须走独立模块**：使用 `ai-netguard rules --format shadowrocket --app "<应用名>"` 生成带 `#!name=AI NetGuard · <应用名>` 的纯文本模块，引导用户在 Shadowrocket「配置 → 模块」新建或覆盖同名模块（未来取消分流只需取消勾选 `✓` 即可 1 秒生效）。
>   3. **严禁直接修改 `~/Library/Mobile Documents/` 下的 iCloud 托管 `.db`**（会被 iCloud 回滚或截断成 0 字节），**勿用 `shadowrocket://install?module=`**（仅下载不持久化落地），**禁止生成 `FINAL,,PROXY`**（必须用 `FINAL,PROXY`）。
>   4. 若模块修改后实测仍走旧节点，提醒用户检查当前启用的主 `.conf` 与其他已勾选重复模块中是否残留同域名旧规则（主 `.conf` 优先命中；仅重启隧道也不会重载内存配置）。
> - 若 MCP 已接入，可直接使用 `manage_app(action: "route", ..., verify: true)`、`list_proxy_nodes` 与 `verify_route`；同一客户端操作失败 2 次即停下来向用户汇报，不要盲目重建整份配置。

### 第 5 步：复检验证
```bash
ai-netguard audit --json
ai-netguard dry-run --json
```
确认 `score == 100`（或明确告知用户剩余需在系统设置/VPN 客户端手动开启的项，如 macOS 防火墙或 TUN 模式）。

---

## 3. 代码维护约束（开发此仓库时遵守）
- 纯原生 Swift / SwiftUI / AppKit，**禁止引入第三方 SPM 包**。
- `ai-netguard mcp` 模式下，`stdout` 严格只输出纯 JSON-RPC 2.0 报文，禁止向 `stdout` 打印调试信息。
- 构建与自检命令：
  - `./build-app.sh`（Sandbox 构建）
  - `~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --self-test`（全量内置测试）
- **严禁提交个人真实节点名、私有 IP、本机用户名路径或公司内网标识到仓库**。
- **用户端文案与更新日志规范**：编写界面文案、弹窗提示、GitHub Release Notes 及应用内更新清单前，必须遵守 [docs/COPYWRITING_GUIDELINES.md](docs/COPYWRITING_GUIDELINES.md)（严禁出现「通俗白话」「白话版」「后台 Agent」等元描述或内部实现细节）。
