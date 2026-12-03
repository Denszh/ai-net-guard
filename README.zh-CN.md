<div align="center">

<img src="docs/promo-poster.jpg" alt="AI NetGuard" width="100%" />

**macOS & Windows 双端支持 · 代理闪断那一秒，替你拦住 AI 账号直连**

<p>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-macos-arm64.zip"><img src="https://img.shields.io/badge/macOS-Apple%20Silicon-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 macOS Apple Silicon 版本" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-macos-x64.zip"><img src="https://img.shields.io/badge/macOS-Intel-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 macOS Intel 版本" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-windows-amd64-setup.exe"><img src="https://img.shields.io/badge/Windows-Setup%20安装包%20(x64)-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows 安装包" /></a>
  <a href="https://denszh.github.io/ai-net-guard/"><img src="https://img.shields.io/badge/官方网站-denszh.github.io-0D9488?style=for-the-badge&logo=safari&logoColor=white" alt="AI NetGuard 官网" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/latest"><img src="https://img.shields.io/badge/Releases-v1.3.10-0F3A8A?style=for-the-badge&logo=github&logoColor=white" alt="最新版本" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-3DA639?style=for-the-badge" alt="MIT 开源协议" /></a>
</p>

<p>
  <a href="README.md">English</a> ·
  <b>简体中文</b>
</p>

</div>

AI NetGuard 是一款原生 **macOS & Windows** AI 出站防漏守护工具，实时盯紧你电脑上每个 AI 应用的实际网络出口，在代理掉落、节点漂移或直连偷跑发生的那一秒自动拦截，保护账号安全。零第三方依赖、无需安装系统扩展，下载即可使用。

- **macOS**：原生 SwiftUI + AppKit 菜单栏应用，Liquid Glass 液态玻璃界面（`SIGSTOP` / `SIGCONT` 冻结恢复、`lsof` + `utun` + `NWPathMonitor`）。
- **Windows 10/11**：纯 Go + WebView2 原生桌面应用（`AI-NetGuard.exe` 独立窗口 + 系统托盘），提供标准 `Setup.exe` 安装向导、`NtSuspendProcess` / `NtResumeProcess` 冻结恢复、`GetExtendedTcpTable` / `GetExtendedUdpTable` Socket 归属及 Wintun/TUN 识别。

普通代理软件只负责转发流量，并不替你的账号兜底。当代理客户端重启、切换节点闪断、某些 Electron 子进程忽略本地代理端口，或者 Mac 合盖唤醒时 Wi-Fi 比代理早连上两三秒，Claude、Antigravity、Cursor、ChatGPT 等桌面端和 CLI 就会静默回退到本机真实公网直连。AI NetGuard 会实时穿透到进程树与 Socket 层盯紧实际出口，一旦异常立刻冻结或退出防漏。

## 演示

https://github.com/user-attachments/assets/d011cab7-342e-4dcb-9767-fc2742f6f4bf

- `00:00` **代理闪断隐患** — 切换节点或 TUN 抖动时，桌面端和子进程为什么会悄悄回退直连。
- `00:08` **每个 AI 出口一眼看清** — 菜单栏浮窗与 3 跳路径图实时区分代理锁死、VPN TUN、内网与直连告警。
- `00:14` **异常瞬间冻结与自动恢复** — 发现直连瞬间 `SIGSTOP` 冻结保住上下文，代理恢复后 `SIGCONT` 无感续传。
- `00:20` **一键安全体检与规则** — 100 分健康体检、7 大客户端防风控规则与 CLI / MCP 自动接入。

## 快速开始

AI NetGuard 原生支持 **macOS 14.0+**（在 macOS 26/27+ 上呈完整 Liquid Glass 液态玻璃效果）与 **Windows 10/11（x64 & ARM64）**。

### 1. 安装

选一种最顺手的方式即可。

**1.1 直接下载应用**

<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-macos-arm64.zip"><img src="https://img.shields.io/badge/Apple%20Silicon-.zip%20(v1.3.10)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Apple Silicon 预编译包" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-macos-x64.zip"><img src="https://img.shields.io/badge/Intel%20Mac-.zip%20(v1.3.10)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Intel Mac 预编译包" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-windows-amd64-setup.exe"><img src="https://img.shields.io/badge/Windows%20x64-Setup.exe%20安装包%20(v1.3.10)-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows x64 安装包" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-windows-amd64-portable.zip"><img src="https://img.shields.io/badge/Windows%20x64-便携绿色版%20.zip-0F3A8A?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows x64 便携绿色版" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.10/AINetGuard-v1.3.10-windows-arm64-portable.zip"><img src="https://img.shields.io/badge/Windows%20ARM64-便携绿色版%20.zip-0F3A8A?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows ARM64 便携绿色版" /></a>

- **macOS**：解压后将 `AINetGuard.app` 拖入 `/Applications`。开源版本采用本地 Ad-hoc 签名，首次打开前在终端执行一次隔离属性清理即可启动：

  ```bash
  xattr -dr com.apple.quarantine /Applications/AINetGuard.app
  open /Applications/AINetGuard.app
  ```

- **Windows**：推荐直接运行 **`AINetGuard-v1.3.10-windows-amd64-setup.exe`** 安装包（自动创建桌面图标、按需补全 WebView2 并配置好 `ai-netguard` 命令行）；也可下载便携绿色版 `.zip`，解压后直接双击 **`AI-NetGuard.exe`** 打开原生桌面窗口（关闭窗口自动最小化到右下角系统托盘），命令行工具位于 `cli\ai-netguard.exe`：

  ```powershell
  .\cli\ai-netguard.exe install-cli
  ```

**1.2 从源码编译并安装 CLI**

- **macOS**（需要本机已安装 Xcode）：

  ```bash
  git clone https://github.com/Denszh/ai-net-guard.git
  cd ai-net-guard
  ./build-app.sh --install             # 本机架构构建并安装
  ./build-app.sh --package-all         # 同时打包 Apple Silicon 与 Intel x64 .zip
  open ~/Applications/AINetGuard.app
  /Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli
  ```

- **Windows**（纯 Go 1.22+、零 CGO，详见 [windows/README.md](windows/README.md)）：

  ```bash
  cd ai-net-guard/windows
  ./build.sh
  ```

**1.3 让你的 AI Agent 帮你配好**

把下面这段直接发给 Claude Code、Cursor 或 Antigravity：

```text
帮我配置 AI NetGuard：https://github.com/Denszh/ai-net-guard

阅读 AGENTS.md，先运行 `ai-netguard setup claude --dry-run` 检查当前出口 IP 是否为纯净静态 ISP，再带我锁定基准出口并生成代理规则。
```

### 2. 十秒完成首次保护校验

启动应用（或安装 `ai-netguard` 到 PATH 后），运行一次预检与全面体检：

```bash
ai-netguard                           # 打开全屏实时交互终端看板
ai-netguard setup claude --dry-run    # 预检出口 ISP 纯度与 Claude 防封锁定方案
ai-netguard audit                     # 运行 7 项 100 分制安全体检
```

所有进程观测、路由分类、WebRTC 探测、会话日志和配置备份都在你自己的 Mac 本地完成，没有任何统计或遥测服务器。

## 兼容主流代理客户端

AI NetGuard 会自动识别系统代理（`scutil --proxy`）、常见本地代理端口（`1087`、`7897`、`7890`、`6152`、`1080`）及活跃 `utun` 隧道，并支持为 7 款主流代理工具一键生成防风控域名锁定与 QUIC 拦截规则：

<div align="center">

| <img src="docs/icons/shadowrocket.png" width="44" height="44" alt="Shadowrocket" /> | <img src="docs/icons/clash.png" width="44" height="44" alt="Clash / Mihomo" /> | <img src="docs/icons/surge.png" width="44" height="44" alt="Surge" /> | <img src="docs/icons/stash.png" width="44" height="44" alt="Stash" /> | <img src="docs/icons/quantumultx.png" width="44" height="44" alt="Quantumult X" /> | <img src="docs/icons/loon.png" width="44" height="44" alt="Loon" /> | <img src="docs/icons/singbox.png" width="44" height="44" alt="Sing-box" /> |
|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| **Shadowrocket** | **Clash / Mihomo** | **Surge** | **Stash** | **Quantumult X** | **Loon** | **Sing-box** |

</div>

## AI NetGuard 的亮点

| 特性 | 它能做什么 |
|---|---|
| **3 跳动态路线图与真实 1-RTT 延迟** | 用一条连贯曲线把左侧 AI 应用、中间本地代理客户端和右侧真实出口 IP 串起来；点一下任意应用整条高亮。采用真实单跳 HTTP 延迟计算，自动剥离首次 TLS 握手耗时，不会把冷握手误当成卡顿。 |
| **温和冻结 (`SIGSTOP`) 与自动退出双重防护** | 怕丢长对话上下文可选「**温和冻结**」，异常时立刻停住网络和发包、代理恢复后自动 `SIGCONT` 续传；需要极严格防线可选「**自动退出**」，直接终止目标进程不留后台重试。 |
| **临时暂停倒计时与休眠切网护航** | 切换节点或大文件下载前点一下「**暂停 5 / 15 / 30 分钟**」，到期自动恢复守护防忘记；Mac 合盖唤醒或切换 Wi-Fi 时由 `NWPathMonitor` 触发护航，等代理连稳再放行。 |
| **100 分实时健康体检与 WebRTC 防漏** | 一键覆盖 7 项核心防线：代理连通、无直连句柄、纯 Swift RFC 5389 STUN WebRTC 探测、UDP/QUIC 拦截、同区换 IP 围栏、Claude CLI 代理死绑及 macOS 防火墙，未满分项自带一键修复动作。 |
| **菜单栏轻看板、独立大窗口与原地自更新** | 平时作为单色状态栏地球图标安静守护；点右上角可弹出可自由缩放的独立 Dashboard 大窗口，内置基于 SHA-256 校验的 GitHub Releases 原地一键更新。 |
| **原生 CLI、全屏 TUI 与 MCP 2025 Server** | 同一个二进制内置零闪烁全屏终端看板、支持 `fix undo` 一键回滚的命令行工具，以及 9 个结构化 MCP 工具，可交给 Claude Code / Cursor / Antigravity 全自动代配。 |

## AI NetGuard 与常规方案对比

大多数人原本只开代理软件或配终端环境变量。真正拉开差距的地方在于：当代理闪断 2 秒、子进程不认端口或同国家节点悄悄换 IP 时，谁来替你的账号兜底。

| 能力对比 | AI NetGuard | 只开代理客户端 | 只开系统 VPN | 手动配 `HTTP_PROXY` |
|---|:---:|:---:|:---:|:---:|
| 穿透监控每个 AI 应用及子进程实际出口 | Yes | — | — | — |
| 检测到直连瞬间 `SIGSTOP` 冻结，恢复自动解冻 | Yes | — | — | — |
| 同国家换 IP 漂移告警与机房 IP 围栏拦截 | Yes | — | — | — |
| 原生 WebRTC / STUN UDP 防偷跑探测 | Yes | — | 部分 | — |
| 合盖唤醒与切换 Wi-Fi 空窗期自动护航 | Yes | — | 部分 | — |
| 切节点临时暂停 5 / 15 / 30 分钟自动恢复 | Yes | — | — | — |
| 按应用独立指定代理端口与 7 客户端规则导出 | Yes | — | — | — |
| 原生 CLI + 终端 TUI + MCP 2025 自动代配 | Yes | — | — | — |
| 零第三方依赖、纯本地运行零遥测上传 | Yes | 视客户端而定 | — | Yes |

## 命令行与 MCP 接入

可在应用内「**设置 -> CLI / MCP**」一键安装，或运行 `/Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli` 后直接使用：

```bash
ai-netguard                                              # 打开全屏交互式终端看板
ai-netguard setup claude [--dry-run] [--policy PROXY]    # 一键检测 ISP 纯度、锁基准 IP 并开启断网保护
ai-netguard status [--json] [--no-probe]                 # 查看代理端口、隧道与各 AI 进程路由状态
ai-netguard audit [--fix] [--json]                       # 运行 7 项安全体检并支持自动备份修复
ai-netguard fix undo [--list]                            # 从 backups/ 一键回滚历史配置变更
ai-netguard rules --format clash --services claude,cursor
ai-netguard dry-run [--json]                             # 运行无害沙盒断网演练
ai-netguard update [--check] [--yes]                     # 检查并执行 SHA-256 校验的原地更新
ai-netguard mcp install --client claude                  # 一键注册 MCP 2025 Server（支持 claude | cursor | antigravity）
```

内置 9 个 MCP 工具：`setup_claude_guard`、`get_network_status`、`run_health_audit`、`apply_fix`、`undo_last_fix`、`generate_proxy_rules`、`run_kill_switch_dry_run`、`get_config`、`get_traffic_stats`。

直接运行应用二进制的内置自检（43 项单元测试）与实时快照诊断命令：

```bash
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --self-test
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --dump-snapshot
```

## 文档

- 交互式官网、功能演示与常见问题：[denszh.github.io/ai-net-guard](https://denszh.github.io/ai-net-guard/)
- Windows 版本说明与 CLI 使用指南：[windows/README.md](windows/README.md)
- 系统架构设计与数据链路：[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- AI Agent 自动化协作规范：[AGENTS.md](AGENTS.md)

## Star 历史

<a href="https://github.com/Denszh/ai-net-guard/stargazers">
<!-- star-history:start -->
<!-- 由 .github/workflows/star-history.yml 每 3 小时自动生成并推送至
     'star-history' 分支，避免污染 main 分支提交历史。 -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Denszh/ai-net-guard/star-history/star-history-dark.svg">
  <img alt="Star 增长趋势" src="https://raw.githubusercontent.com/Denszh/ai-net-guard/star-history/star-history-light.svg">
</picture>
<!-- star-history:end -->
</a>

## 许可

本项目基于 [MIT License](LICENSE) 开源。
