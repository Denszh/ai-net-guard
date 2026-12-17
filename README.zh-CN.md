<div align="center">

<img src="docs/promo-poster.jpg" alt="AI NetGuard" width="100%" />

**macOS & Windows 双端支持 · 代理闪断或换 IP 那一秒，替你拦住 AI 账号漏连**

<p>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-macos-arm64.zip"><img src="https://img.shields.io/badge/macOS-Apple%20Silicon-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 macOS Apple Silicon 版本" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-macos-x64.zip"><img src="https://img.shields.io/badge/macOS-Intel-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 macOS Intel 版本" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-windows-amd64-setup.exe"><img src="https://img.shields.io/badge/Windows-Setup%20安装包%20(x64)-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows 安装包" /></a>
  <a href="https://denszh.github.io/ai-net-guard/"><img src="https://img.shields.io/badge/官方网站-denszh.github.io-0D9488?style=for-the-badge&logo=safari&logoColor=white" alt="AI NetGuard 官网" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/latest"><img src="https://img.shields.io/badge/Releases-v1.3.20-0F3A8A?style=for-the-badge&logo=github&logoColor=white" alt="最新版本" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-3DA639?style=for-the-badge" alt="MIT 开源协议" /></a>
</p>

<p>
  <a href="README.md">English</a> ·
  <b>简体中文</b>
</p>

</div>

AI NetGuard 是一款原生 **macOS & Windows** AI 出站防漏守护工具，实时盯紧电脑上每个 AI 应用的实际网络出口，在代理掉落、节点后台换 IP 或直连偷跑发生的那一秒自动拦截，保护账号安全。零第三方依赖、无需安装系统扩展，下载即可使用。

- **macOS**：原生 SwiftUI + AppKit 菜单栏应用，支持 Liquid Glass 液态玻璃界面，已接入 Apple Developer ID 签名与公证（下载后可直接双击打开，启动即弹控制面板并防止重复多开）。界面默认跟随系统语言，也可在应用内切换中文 / English。
- **Windows 10/11**：纯 Go + WebView2 原生桌面应用（`AI-NetGuard.exe` 独立窗口 + 系统托盘），提供标准 `Setup.exe` 安装向导、便携版（x64 / ARM64）以及完整进程与虚拟网卡防护。界面默认跟随系统语言，也可在应用内切换中文 / English。

普通代理软件只负责转发流量，并不替你的账号兜底。当代理重启、节点切换闪断、上游在后台悄悄换 IP、某些桌面子进程忽略本地代理端口，或者电脑休眠唤醒时 Wi-Fi 比代理早连上几秒，Claude、Antigravity、Cursor、ChatGPT 等桌面端和 CLI 就会静默回退到本机真实公网直连。AI NetGuard 会实时监测每个进程的实际出口，在安全闸门转发前实时核验出口 IP，一旦发现异常立刻冻结或阻断。

## 演示

https://github.com/user-attachments/assets/d011cab7-342e-4dcb-9767-fc2742f6f4bf

- `00:00` **代理闪断隐患** — 切换节点或隧道抖动时，桌面端和子进程为什么会悄悄回退直连。
- `00:08` **每个 AI 出口一眼看清** — 3 跳路径图实时区分代理通道、VPN TUN、内网与直连告警。
- `00:14` **异常瞬间冻结与自动恢复** — 发现直连瞬间冻结进程保住对话上下文，代理恢复后自动放行。
- `00:20` **一键安全体检与规则** — 100 分健康体检、主流客户端防风控规则与 CLI / MCP 自动接入。

## 快速开始

AI NetGuard 原生支持 **macOS 14.0+** 与 **Windows 10/11（x64 & ARM64）**。

### 1. 安装

选一种最顺手的方式即可。

**1.0 终端一行命令安装（推荐）**

- **macOS**（Apple Silicon & Intel，自动安装 `AINetGuard.app` 与 `ai-netguard` 命令行工具）：
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.sh | bash
  ```
- **Windows 10/11**（x64 & ARM64，PowerShell）：
  ```powershell
  irm https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.ps1 | iex
  ```

**1.1 直接下载应用**

<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-macos-arm64.zip"><img src="https://img.shields.io/badge/Apple%20Silicon-.zip%20(v1.3.20)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Apple Silicon 预编译包" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-macos-x64.zip"><img src="https://img.shields.io/badge/Intel%20Mac-.zip%20(v1.3.20)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="下载 Intel Mac 预编译包" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-windows-amd64-setup.exe"><img src="https://img.shields.io/badge/Windows%20x64-Setup.exe%20安装包%20(v1.3.20)-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows x64 安装包" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-windows-amd64-portable.zip"><img src="https://img.shields.io/badge/Windows%20x64-便携绿色版%20.zip-0F3A8A?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows x64 便携绿色版" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.20/AINetGuard-v1.3.20-windows-arm64-portable.zip"><img src="https://img.shields.io/badge/Windows%20ARM64-便携绿色版%20.zip-0F3A8A?style=for-the-badge&logo=windows&logoColor=white" alt="下载 Windows ARM64 便携绿色版" /></a>

- **macOS**：已使用 Apple Developer ID 正式签名并通过公证，下载解压后拖入 `/Applications`，**直接双击即可打开**（启动后自动弹出面板，并防止重复启动多个实例）。
- **Windows**：推荐直接运行 **`AINetGuard-v1.3.20-windows-amd64-setup.exe`** 安装包（自动创建桌面图标、按需补全 WebView2 并配置好 `ai-netguard` 命令行）；也可下载便携绿色版 `.zip`，解压后直接双击 **`AI-NetGuard.exe`** 打开原生桌面窗口（关闭窗口自动最小化到右下角系统托盘），命令行工具位于 `cli\ai-netguard.exe`：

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

所有进程观测、路由分类、WebRTC 探测、会话日志和配置备份都在你自己的电脑本地完成，没有任何统计或遥测服务器。

## 兼容主流代理客户端

AI NetGuard 会自动识别系统代理、常见本地代理端口及活跃虚拟网卡隧道，并为 macOS 与 Windows 主流客户端提供规则生成与节点切换支持：

<div align="center">

#### macOS

| <img src="docs/icons/clash-verge.png" width="44" height="44" alt="Clash Verge" /> | <img src="docs/icons/flclash.png" width="44" height="44" alt="FlClash" /> | <img src="docs/icons/shadowrocket.png" width="44" height="44" alt="Shadowrocket" /> | <img src="docs/icons/surge.png" width="44" height="44" alt="Surge" /> | <img src="docs/icons/stash.png" width="44" height="44" alt="Stash" /> | <img src="docs/icons/quantumultx.png" width="44" height="44" alt="Quantumult X" /> | <img src="docs/icons/loon.png" width="44" height="44" alt="Loon" /> | <img src="docs/icons/singbox.png" width="44" height="44" alt="Sing-box" /> |
|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| **Clash Verge** | **FlClash** | **Shadowrocket** | **Surge** | **Stash** | **Quantumult X** | **Loon** | **Sing-box** |

#### Windows

| <img src="docs/icons/clash-verge.png" width="44" height="44" alt="Clash Verge" /> | <img src="docs/icons/flclash.png" width="44" height="44" alt="FlClash" /> | <img src="docs/icons/mihomo-party.png" width="44" height="44" alt="Mihomo Party" /> | <img src="docs/icons/v2rayn.png" width="44" height="44" alt="v2rayN" /> | <img src="docs/icons/hiddify.png" width="44" height="44" alt="Hiddify" /> | <img src="docs/icons/singbox.png" width="44" height="44" alt="Sing-box" /> |
|:---:|:---:|:---:|:---:|:---:|:---:|
| **Clash Verge** | **FlClash** | **Mihomo Party** | **v2rayN** | **Hiddify** | **Sing-box** |

</div>

> 同样自动兼容 **Surflare**、**WireGuard** 等纯 TUN 客户端，以及 **Crown (`crown-cli`)**、**NekoBox**、**Surfboard** 等系统代理 / 本地端口工具。

## AI NetGuard 的亮点

| 特性 | 它能做什么 |
|---|---|
| **本地安全闸门（HTTP + SOCKS5）与 0 缓存实时核验（`127.0.0.1:18999`）** | 同端口支持 HTTP 与 SOCKS5 混合协议，转发请求前先核验真实出口 IP，节点发生 IP 漂移时立即拒连并切断已有长连接；支持开启「每次新建连接实时核验 (0 缓存)」防止代理商后台秒换 IP 漏检，并可一键经闸门重启 Claude 桌面版。 |
| **温和冻结与自动退出双重防护** | 怕丢长对话上下文可选「**温和冻结**」，异常时立刻停住网络和发包、代理恢复后自动续传；需要极严格防线可选「**自动退出**」，直接结束目标进程不留后台重试。 |
| **3 跳动态路线图与真实 1-RTT 延迟** | 用一条连贯曲线把左侧 AI 应用、中间本地代理/隧道和右侧真实出口 IP 串起来，点一下任意应用整条高亮；采用单跳延迟测量，自动剥离冷握手耗时。 |
| **原生支持纯 TUN 模式与休眠切网护航** | 兼容纯 TUN 代理客户端（无需手动开本地端口）；支持临时暂停 5 / 15 / 30 分钟到期自动恢复，并在电脑休眠唤醒或切换 Wi-Fi 时自动护航等待代理稳态。 |
| **100 分健康体检、应用内换节点与独立分流模块** | 覆盖 7 项防线（代理与 TUN 在线、无直连泄漏、WebRTC/UDP 探测、出口基准围栏、Claude CLI 锁定、系统防火墙）；支持 Clash/Mihomo 应用内热切节点，Shadowrocket 采用单应用独立模块不改主配置。 |
| **菜单栏轻看板、独立大窗口、静默自更新与 CLI / MCP** | 平时安静驻留菜单栏或系统托盘，可随时展开完整 Dashboard；内置后台静默下载与 SHA-256 校验更新（重启或退出时自动生效）、独立「关于」与版本清单及脱敏反馈入口，并提供 TUI、CLI 与 12 个 MCP 2025 工具。 |

## AI NetGuard 与常规方案对比

大多数人原本只开代理软件或配终端环境变量。真正拉开差距的地方在于：当代理闪断 2 秒、子进程不认端口或同国家节点悄悄换 IP 时，谁来替你的账号兜底。

| 能力对比 | AI NetGuard | 只开代理客户端 | 只开系统 VPN | 手动配 `HTTP_PROXY` |
|---|:---:|:---:|:---:|:---:|
| 请求转发前实时校验出口 IP（支持 0 缓存断开旧连接） | Yes | — | — | — |
| 穿透监控每个 AI 应用及子进程实际出口 | Yes | — | — | — |
| 检测到直连瞬间温和冻结，代理恢复自动解冻 | Yes | — | — | — |
| 同国家换 IP 漂移告警与机房 IP 围栏拦截 | Yes | — | — | — |
| 原生 WebRTC / STUN UDP 防偷跑探测 | Yes | — | 部分 | — |
| 纯 TUN 与休眠/切网空窗期自动护航 | Yes | — | 部分 | — |
| 切节点临时暂停 5 / 15 / 30 分钟自动恢复 | Yes | — | — | — |
| 应用内快捷换节点与独立单应用分流规则导出 | Yes | — | — | — |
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

内置 12 个 MCP 工具：`setup_claude_guard`、`get_network_status`、`run_health_audit`、`apply_fix`、`undo_last_fix`、`generate_proxy_rules`、`manage_app`、`verify_route`、`list_proxy_nodes`、`run_kill_switch_dry_run`、`get_config`、`get_traffic_stats`。

直接运行应用二进制的内置自检与实时快照诊断命令：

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
