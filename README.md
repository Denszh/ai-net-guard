# AI NetGuard

[![macOS](https://img.shields.io/badge/macOS-14.0%2B%20(Liquid%20Glass%20on%2026%2F27%2B)-0F766E?logo=apple&logoColor=white)](https://github.com/Denszh/ai-net-guard/releases/latest)
[![Website](https://img.shields.io/badge/官网-denszh.github.io%2Fai--net--guard-1A6BFF?logo=safari&logoColor=white)](https://denszh.github.io/ai-net-guard/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B%20%2F%20Xcode%2026%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> 官方网站：[**denszh.github.io/ai-net-guard**](https://denszh.github.io/ai-net-guard/) · 面向 macOS 的 **AI 客户端出站网络观测、直连防漏与断网保护（Kill Switch）菜单栏工具**，基于原生 SwiftUI + AppKit 与 **Liquid Glass** 液态玻璃材质打造，零第三方依赖、免系统扩展权限，下载即可使用。

---

## 为什么做 AI NetGuard？

Claude、Antigravity、ChatGPT、Cursor、Windsurf、Grok 等桌面客户端与 CLI 工具对出口 IP 与地区高度敏感。日常使用中常见的翻车场景：
- 代理客户端重启、切换节点或 TUN 闪断瞬间，桌面端或子进程（Helper / Language Server）静默回退到本地直连；
- 以为开了全局代理，实际上某些 Electron 子进程或 CLI 并没有走本地代理端口；
- 不清楚当前每个 AI 应用究竟走的是 **显式代理**、**VPN TUN**、**企业内网 VPN** 还是 **公网直连**。

**AI NetGuard** 直接在 macOS 状态栏常驻运行，实时看清每个 AI 应用的进程树与网络出口，并在异常时第一时间告警或冻结防漏。

---

## 核心功能

- **动态多路网络路线图 & 实时监控看板**：
  - 支持将多个星标应用（如 Claude、Antigravity、ChatGPT 等）并排展示在同一张 **3 跳拓扑路线图** 中：应用实机图标 → `0.9pt` 极细贝塞尔流光汇聚至本地代理客户端（Shadowrocket / FlClash / Surge 等图标）→ 扇出至各独立出口地区国旗与 IP；点击任意应用/出口可整条高亮聚焦追踪。
  - 查看真实 **1-RTT 端到端出口延迟**（自动剔除冷启动 TLS 握手耗时，分档展示 `流畅` / `一般` / `偏慢`）、支持 **上下行 / 代理直连对比** 与峰值统计的平滑流量曲线，以及每个应用的进程数、速率与主路由状态。
- **WebRTC / STUN UDP 防泄漏监控**：
  - 实时扫描被监控应用直连 STUN/TURN 端口（`3478/5349/19302` 等）及非 DNS/NTP 公网 UDP 套接字，并在探测时主动发起纯 Swift RFC 5389 STUN Binding 请求核验是否与已知代理出口一致，纳入 7 项体检评分与实时告警。
- **断网保护（Kill Switch）与临时暂停 / 休眠切网护航**：
  - 当受保护应用发生公网直连泄漏、WebRTC 直连、地区/IP 围栏违规、同区换 IP 漂移或代理端口离线时，支持：
    - **冻结防漏（`SIGSTOP`）**：暂停直连进程且保留会话上下文，代理恢复后自动 `SIGCONT` 解冻；
    - **自动退出（`SIGTERM`）**：直接终止危险直连进程；
    - **仅告警模式**：记录日志并发送 macOS 桌面通知；
    - 支持一键锁死 Claude CLI 代理配置（`~/.claude/settings.json`）以及桌面端 `--proxy-server` 安全重启。
  - **临时暂停倒计时（5 / 15 / 30 分钟）**：在切换代理节点时一键短暂暂停拦截，到期自动恢复并复检，避免切节点误杀；
  - **休眠与切网自动护航**：监听 `didWakeNotification` 与 `NWPathMonitor`，系统唤醒或网络切换瞬间自动高频复检代理与出口。
- **独立大看板控制台窗口**：
  - 支持从浮窗右上角一键弹出可自由缩放的控制台大窗口，提供左侧导航栏、安全保护横幅、宽屏多路分流拓扑、3 列 KPI 卡片、大尺寸流量趋势图与底部核心防线自检条。
- **会话与流量统计**：
  - 「**统计**」页记录最近 30 天安全率、直连告警次数、流量排行与本地 Claude / Codex 会话 Token 汇总；
  - 「**会话**」页按 `(应用, 远端目标)` 实时聚合连接列表，支持按应用和直连异常过滤。
- **安全工具箱（7 项体检 · 7 种规则 · 演练）**：
  - **7 项实时安全体检**（0–100 评分，含本地代理、VPN TUN、公网零直连、WebRTC/UDP 防泄漏、出口基准与围栏、Claude CLI 死绑、macOS 防火墙）：未达标项自带**分步修复指引**与一键动作（跳设置、看泄漏会话、开系统设置或呼起代理客户端）；
  - **防风控规则生成器**：一键生成 **Shadowrocket / Clash (FlClash · Stash) / Surge / Quantumult X / Loon / Surfboard / sing-box (V2Ray)** AI 域名锁死与 QUIC 拦截规则，支持按应用绑定不同策略组/节点；点击复制或导出后自动展示分步生效指引（针对 Shadowrocket 无导入按钮也提供纯文本粘贴步骤），支持直达打开本机代理客户端或 Finder 定位文件；
  - **Kill Switch 沙盒演练**：使用无害临时空进程模拟泄漏与信号阻断，验证断网保护链路是否生效。
- **通用自动发现 & 带图标搜索添加**：
  - 自动探测系统代理（`scutil --proxy`）及常见本地代理端口（`1087`、`7897`、`7890`、`6152`、`1080` 等），识别并优先显示活跃 `SR / VPN` 隧道；
  - 自动扫描 `/Applications`、`~/Applications`、Setapp 与 Safari，设置页支持**带实机图标的实时搜索添加**（AI/开发应用优先推荐）与 CLI 快捷预填（Codex / Gemini / OpenCode）；
  - **单应用独立代理与智能探测**：支持按应用绑定独立本地代理端口、独立策略/节点名以及自动内置单应用出口探测（无需手填探测接口），规则复制与配置修改全程平滑联动。
- **单色保护地球 & 原生 Liquid Glass 界面 + 原生自更新**：
  - 提供 5 种纯单色模板状态栏图标样式（极简静止地球、转动地球、地球 + 上下行速率、地球 + 出口地区、转动地球 + 地区与下行）；
  - 原生透明 `GlassPanel` 两层液态玻璃渲染，**自动识别截屏保持显示且针对单窗口截图优化对比度**，右上角提供 📌 图钉固定开关，设置窗口支持左侧分栏 / 单栏布局切换；
  - **原生零依赖 GitHub Releases 自动更新**：后台静默检查（每 6 小时）+ 面板底栏高对比度一键更新按钮 + 设置页 Pre-release 通道 + SHA-256 校验原子替换重启。

---

## 下载与安装

### 方式一：直接下载预编译版本（推荐，Apple Silicon）

1. 前往 [**Releases 最新版本页面**](https://github.com/Denszh/ai-net-guard/releases/latest) 下载最新的 `AINetGuard-v*-macos-arm64.zip` 压缩包（如 `AINetGuard-v1.3.0-macos-arm64.zip`）。
2. 解压后将 `AINetGuard.app` 拖入 `/Applications`（或 `~/Applications`）目录。
3. 由于发布包采用本地 Ad-hoc 签名、暂未经过 Apple Developer ID 公证，**首次打开前请在终端执行一次隔离属性清理**（或在「系统设置 → 隐私与安全性」中点击「仍要打开」）：

```bash
xattr -dr com.apple.quarantine /Applications/AINetGuard.app
open /Applications/AINetGuard.app
```

> 系统要求：**macOS 14.0+**（建议 macOS 26/27+ 以体验完整原生 Liquid Glass 折射效果）。

### 方式二：从源码一键编译安装

需已安装 **Xcode**（推荐包含 macOS 26/27 SDK 的 Xcode，以启用完整 Liquid Glass API）：

```bash
git clone https://github.com/Denszh/ai-net-guard.git
cd ai-net-guard
./build-app.sh --install
open ~/Applications/AINetGuard.app
```

编译脚本会自动完成 SwiftPM Release 构建、CoreGraphics 应用图标（`.icns`）生成、Ad-hoc 签名，并安装至 `~/Applications/AINetGuard.app`。

---

## 快速上手：一键配置 Claude 防封环境（用户 & Agent）

> **为什么需要？** Claude 对出口 IP 稳定性与归属类型极度敏感：机房 IP 易触发风控，同国家频繁切换 IP 或代理闪断回退直连也容易封号。AI NetGuard 为首次使用者与 AI Agent 提供了开箱即用的一键引导。

### 方式一：菜单栏「一键配置」或交由你的 Agent 代配
1. 启动 `AINetGuard.app` 后，顶部「**看板**」会显示 **「Claude 防封环境引导」** 卡片：
   - 点击 **「一键配置 Claude 防封」**：自动探测当前代理出口 IP 与 ASN/ISP 归属（若发现机房 IP 或不支持地区会即时告警提示更换静态 ISP 节点）、锁定基准出口、启用换 IP 自动冻结与断网保护，并死绑 Claude CLI 代理。
   - 点击 **「复制给 Agent 代配」**：将完整引导提示词复制到剪贴板，发给 Claude Code / Cursor / Antigravity 即可由 Agent 先检测 ISP 质量、询问你的固定节点名与跨应用分流需求，再全自动配好。

### 方式二：终端 / Agent 一键命令（支持 `setup claude` & 全屏交互看板）
```bash
# 1. 安装 CLI（完成后终端直接敲 `ai-netguard` 即可进入全屏交互终端看板）
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli

# 2. 预检当前出口是否为纯净静态 ISP IP，再一键配好 Claude 防封环境
ai-netguard setup claude --dry-run
ai-netguard setup claude --yes --policy "PROXY"

# 3. 验证体检评分（支持交互式修复与随时回滚）
ai-netguard audit
ai-netguard dry-run
```

> 仓库内置了标准操作规范 [AGENTS.md](AGENTS.md)：把项目交给任意 AI Agent 时，它会自动按照「ISP 预检 → 确认静态节点/分流 → 一键配置 → 规则导出 → 复检」流程执行。

---

## 使用方式

1. **启动与查看状态**：运行后会在顶部菜单栏出现单色「受保护地球」图标；点击图标展开浮窗即可查看路线图、实时速率、WebRTC 状态与每个 AI 应用的路由标签（`代理锁死` / `VPN TUN` / `内网` / `WebRTC泄漏!` / `直连泄漏!`），点击路线图应用或右上角放大图标可高亮追踪或打开独立控制台大窗口。
2. **固定出口 IP**：在「**看板**」顶部点击 `测速` 确认当前出口 IP 与国家，点击 `固定IP`（或 `换固定IP`）记住当前出口，后续切节点或 IP 突然变动即刻告警/拦截。
3. **开启断网保护（Kill Switch）与临时暂停**：在「**看板**」顶部打开「**断网保护**」开关；需要临时换节点时可点右侧 **`暂停`** 选择 `5 / 15 / 30 分钟` 倒计时暂停，到期自动恢复并复检。
4. **单应用独立配置与搜索添加**：在「**设置 → 监控应用**」支持按名称实时搜索本机应用（带图标）或预填 CLI 进程，也可按应用独立开启优先展示（⭐）、断网拦截（🛡️）、**`锁IP`（防同区换 IP，Claude 默认开启）**、严检（`严检`），删除应用自带二次确认弹窗防误删。
5. **体检与规则导出**：切换到「**工具**」分页可一键运行 7 项安全体检、生成 7 种主流客户端分流规则（支持「分应用节点」差异化分流），或运行 Kill Switch 演练。
6. **外观定制与软件更新**：底栏常驻检查/一键更新按钮（有新版本高亮蓝色 `更新 x.y.z`），「**设置 → 通用数据**」支持开关每 6 小时自动检查、Pre-release 通道及立即下载更新。
7. **让 AI Agent 自动帮你安装和修配置**：体检未满 100 分或生成规则后，直接点击 **`Agent 修复`** / **`复制给 Agent`**，即可把包含 CLI 安装指令、失败诊断项和推荐 `fix` 命令的提示词复制到剪贴板，粘贴给 Claude Code / Cursor / Antigravity 即可自动完成配置修改（状态栏会在 3 秒内热更新）。

---

## CLI 命令行与 MCP Server 接入

AI NetGuard 在同一个原生二进制内内置了零闪烁全屏 **交互式终端 TUI**、无界面 **CLI** 与 **MCP 2025 (`stdio`) Server**，所有修改命令均会在 `~/Library/Application Support/AINetGuard/backups/` 自动备份并支持 `fix undo` 撤销：

### 1. 安装 CLI 到 PATH

在界面「**设置 → CLI / MCP → 一键安装 CLI**」，或终端运行：

```bash
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli
```

安装后即可直接使用 `ai-netguard` 命令：

```bash
ai-netguard                                              # 打开全屏实时交互看板（支持 1-4 切视图、方向键、快捷键修复）
ai-netguard setup claude [--dry-run] [--policy PROXY]    # 首次一键配置 Claude 防封环境（校验静态 ISP + 锁IP + 断网保护）
ai-netguard status [--json] [--no-probe]                 # 查看代理、隧道与各 AI 进程表格/JSON
ai-netguard audit [--fix] [--json]                       # 运行 7 项分级体检（支持交互式一键修复并自动备份）
ai-netguard fix undo [--list]                            # 撤销最近一次配置变更或查看备份历史
ai-netguard fix app-proxy --app antigravity --clear --policy "US-Node"
ai-netguard rules --format clash --services claude,gemini --service-policy claude=JP-ISP,gemini=US-Node
ai-netguard update [--check] [--yes] [--prerelease]      # 检查 GitHub Releases 并一键校验自更新
ai-netguard dry-run [--json]                             # 运行 Kill Switch 沙盒演练
```

### 2. 一键接入 MCP Server（Claude Code / Cursor / Antigravity）

```bash
ai-netguard mcp install --client claude        # 也支持 --client cursor | antigravity
# 或使用 Claude CLI 原生命令：
claude mcp add ai-netguard -- /Applications/AINetGuard.app/Contents/MacOS/AINetGuard mcp
```

或将以下 JSON 写入支持标准 MCP（`stdio`）的客户端配置中：

```json
{
  "mcpServers": {
    "ai-netguard": {
      "command": "/Applications/AINetGuard.app/Contents/MacOS/AINetGuard",
      "args": ["mcp"]
    }
  }
}
```

内置 9 个 MCP 工具（带 `instructions`、工具 `annotations` 与 `structuredContent` 结构化输出）：`setup_claude_guard`、`get_network_status`、`run_health_audit`、`apply_fix`、`undo_last_fix`、`generate_proxy_rules`、`run_kill_switch_dry_run`、`get_config`、`get_traffic_stats`。

---

## 开发与自测命令

应用内置非破坏自检与实时快照 CLI 参数（退出码 `0` 表示全部通过）：

```bash
# 运行全部 43 项内置单元测试（CIDR 路由分类、WebRTC/STUN 编解码、延迟口径、地理围栏、IP 漂移、ISP 识别、SemVer 自更新解析、7 种规则生成、终端对齐、备份回滚、MCP 协议）
~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --self-test

# 在终端打印当前进程与 Socket 实时采集快照
~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --dump-snapshot
```

更多系统架构图与技术细节请参阅：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 许可

- 本项目基于 [MIT License](LICENSE) 开源。
