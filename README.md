# AI NetGuard

[![macOS](https://img.shields.io/badge/macOS-14.0%2B%20(Liquid%20Glass%20on%2026%2F27%2B)-0F766E?logo=apple&logoColor=white)](https://github.com/Denszh/ai-net-guard/releases/latest)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B%20%2F%20Xcode%2026%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

> 面向 macOS 的 **AI 客户端出站网络观测、直连防漏与断网保护（Kill Switch）菜单栏工具**，基于原生 SwiftUI + AppKit 与 **Liquid Glass** 液态玻璃材质打造，零第三方依赖、免系统扩展权限，下载即可使用。

---

## 为什么做 AI NetGuard？

Claude、Antigravity、ChatGPT、Cursor、Windsurf、Grok 等桌面客户端与 CLI 工具对出口 IP 与地区高度敏感。日常使用中常见的翻车场景：
- 代理客户端重启、切换节点或 TUN 闪断瞬间，桌面端或子进程（Helper / Language Server）静默回退到本地直连；
- 以为开了全局代理，实际上某些 Electron 子进程或 CLI 并没有走本地代理端口；
- 不清楚当前每个 AI 应用究竟走的是 **显式代理**、**VPN TUN**、**企业内网 VPN** 还是 **公网直连**。

**AI NetGuard** 直接在 macOS 状态栏常驻运行，实时看清每个 AI 应用的进程树与网络出口，并在异常时第一时间告警或冻结防漏。

---

## 核心功能

- **实时监控看板**：查看当前代理出口 IP、地区/机房、延迟，全局 60 秒上下行流量趋势图，以及每个 AI 应用的进程数、实时速率、累计流量与主路由状态。
- **断网保护（Kill Switch）**：当受保护应用发生公网直连泄漏、地区/IP 围栏违规或代理端口离线时，支持：
  - **冻结防漏（`SIGSTOP`）**：暂停直连进程且保留会话上下文，代理恢复后自动 `SIGCONT` 解冻；
  - **自动退出（`SIGTERM`）**：直接终止危险直连进程；
  - **仅告警模式**：记录日志并发送 macOS 桌面通知；
  - 支持一键锁死 Claude CLI 代理配置（`~/.claude/settings.json`）以及桌面端 `--proxy-server` 安全重启。
- **会话与流量统计**：
  - 「**统计**」页记录最近 30 天安全率、直连告警次数、流量排行与本地 Claude / Codex 会话 Token 汇总；
  - 「**会话**」页按 `(应用, 远端目标)` 实时聚合连接列表，支持按应用和直连异常过滤。
- **安全工具箱（体检 · 规则 · 演练）**：
  - **6 项实时安全体检**（0–100 评分）：未达标项自带**分步修复指引**与一键动作（直接跳到对应设置页、查看泄漏会话、打开系统防火墙/代理设置或呼起代理客户端）；
  - **防风控规则生成器**：一键生成 **Shadowrocket / Clash (Mihomo) / Surge / Quantumult X** AI 域名锁死与 QUIC 拦截规则；点击复制或导出后自动展示分步配置指引，支持直达打开本机代理客户端或 Finder 定位文件；
  - **Kill Switch 沙盒演练**：使用无害临时空进程模拟泄漏与信号阻断，验证断网保护链路是否生效。
- **通用自动发现（开箱即用）**：
  - 自动探测系统代理（`scutil --proxy`）及常见本地代理端口（`1087`、`7897`、`7890`、`6152`、`1080` 等），并识别活跃 `utun` 隧道；
  - 自动扫描 `/Applications` 与 `~/Applications` 中已安装的 AI 应用，也支持手动添加任意本机 `.app` 或 CLI 进程关键词。
- **单色保护地球 & 原生 Liquid Glass 界面**：
  - 提供 5 种纯单色模板状态栏图标样式（极简静止地球、转动地球、地球 + 上下行速率、地球 + 出口地区、转动地球 + 地区与下行）；
  - 在 macOS 27+ 下使用原生透明 `GlassPanel` 两层液态玻璃渲染（支持深色玻璃 / 跟随系统 / 浅色玻璃与玻璃着色深度调节），设置窗口支持左侧分栏 / 单栏布局切换。

---

## 下载与安装

### 方式一：直接下载预编译版本（推荐，Apple Silicon）

1. 前往 [**Releases 最新版本页面**](https://github.com/Denszh/ai-net-guard/releases/latest) 下载最新的 `AINetGuard-v*-macos-arm64.zip` 压缩包（如 `AINetGuard-v1.1.0-macos-arm64.zip`）。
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

## 使用方式

1. **启动与查看状态**：运行后会在顶部菜单栏出现单色「受保护地球」图标；点击图标展开浮窗即可查看当前代理出口、实时速率和每个 AI 应用的路由标签（`代理锁死` / `VPN TUN` / `内网` / `直连泄漏!`）。
2. **锁定基准出口**：在「**看板**」顶部卡片点击 `测速` 确认当前出口 IP 与国家，点击 `锁IP`（或 `更新`）即可把当前出口设为基准，后续一旦漂移即刻标红告警。
3. **开启断网保护（Kill Switch）**：在「**看板**」顶部打开「**断网保护**」开关；可在右上角齿轮进入「**设置 → 断网保护**」选择触发动作（默认 `冻结防漏 SIGSTOP`，代理恢复后自动解冻）。
4. **配置单应用围栏与监控对象**：在「**设置 → 监控应用**」中可按应用独立开启置顶（⭐）、断网保护（🛡️）、严检显式代理（`严检`）或点击地球图标配置允许国家/IP 前缀（例如 `JP` 或 `!CN`），并可添加更多本机 `.app` 或 CLI 进程关键词。
5. **体检与规则导出**：切换到「**工具**」分页可一键运行 6 项安全体检、生成并导出代理规则文件到 `~/Downloads`，或运行 Kill Switch 演练。
6. **外观与图标定制**：在「**设置 → 状态栏 / 外观布局**」切换 5 种地球展示样式、左侧分栏/单栏设置页、深/浅液态玻璃主题与着色深度。
7. **让 AI Agent 自动帮你安装和修配置**：体检未满 100 分或生成规则后，直接点击 **`Agent 修复`** / **`复制给 Agent`**，即可把包含 CLI 安装指令、失败诊断项和推荐 `fix` 命令的提示词复制到剪贴板，粘贴给 Claude Code / Cursor / Antigravity 即可自动完成配置修改（状态栏会在 3 秒内热更新）。

---

## CLI 命令行与 MCP Server 接入

AI NetGuard 在同一个原生二进制内内置了无界面 **CLI** 与标准 **stdio MCP Server**，无需额外运行时环境：

### 1. 安装 CLI 到 PATH

在界面「**设置 → CLI / MCP → 一键安装 CLI**」，或终端运行：

```bash
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli
```

安装后即可直接使用 `ai-netguard` 命令：

```bash
ai-netguard status --json                                # 查看代理、隧道与各 AI 进程路由
ai-netguard audit --json                                 # 运行 6 项防漏体检与修复建议
ai-netguard fix claude-cli                               # 死绑 Claude Code CLI 代理 (~/.claude/settings.json)
ai-netguard fix kill-switch --on --action freeze         # 开启断网保护（冻结模式）
ai-netguard fix lock-exit                                # 锁定当前出口 IP 与国家基准
ai-netguard fix all                                      # 一键应用安全推荐项
ai-netguard rules --format clash --policy PROXY          # 输出防风控分流规则
ai-netguard dry-run --json                               # 运行 Kill Switch 沙盒演练
```

### 2. 接入 MCP Server（Claude Code / Cursor / Antigravity）

一行命令接入 Claude Code：

```bash
claude mcp add ai-netguard -- /Applications/AINetGuard.app/Contents/MacOS/AINetGuard mcp
```

或在任意支持标准 MCP（`stdio`）的客户端配置中加入（可在「**设置 → CLI / MCP**」一键复制）：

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

内置 7 个 MCP 工具：`get_network_status`、`run_health_audit`、`apply_fix`、`generate_proxy_rules`、`run_kill_switch_dry_run`、`get_config`、`get_traffic_stats`。

---

## 开发与自测命令

应用内置非破坏自检与实时快照 CLI 参数（退出码 `0` 表示全部通过）：

```bash
# 运行全部 19 项单元测试（CIDR 路由分类、地理围栏、规则生成、Kill Switch 演练）
~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --self-test

# 在终端打印当前进程与 Socket 实时采集快照
~/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --dump-snapshot
```

更多系统架构图与技术细节请参阅：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)。

---

## 致谢与许可

- 状态栏交互布局与原生 Liquid Glass 面板结构参考了开源项目 [Syrtis](https://github.com/Nanako0129/syrtis) 与 Magpie 的设计实践。
- 本项目基于 [MIT License](LICENSE) 开源。
