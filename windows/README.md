# AI NetGuard (Windows 版)

面向 Windows 10/11 的 **AI 客户端出站网络观测、直连防漏与断网保护（Kill Switch）** 原生桌面应用。采用纯 Go + WebView2 + Win32 原生 API（零 CGO、支持 NSIS 安装包）构建，内置：

- **原生桌面窗口 + 系统托盘常驻 + 在线自动更新**（`AI-NetGuard.exe` 带独立图标与深色标题栏，支持 GitHub Releases 自动检出、SHA-256 校验与一键静默升级重启；NSIS 安装包 `AINetGuard-v1.3.13-windows-amd64-setup.exe`）
- **本地安全闸门（HTTP + SOCKS5）与 0 缓存实时核验（`127.0.0.1:18999`）**：同端口支持 HTTP 与 SOCKS5 混合协议，转发前核验真实出口 IP，发现漂移立即阻断新连接并断开已有会话；支持关闭 3 秒结果缓存实现每次新建连接实时核验，并可一键经安全闸门重启 Claude 桌面版
- **新手 3 步向导 & 已有住宅 IP 转 Clash 配置**（内置名词解释、可点击直达修复与 Clash 链式代理 YAML 生成）
- **纯 TUN 模式原生兼容**：完整支持 Surflare、WireGuard 等纯虚拟网卡模式（无需开启本地端口），同时新增 Crown（`crown-cli`）代理识别
- **交互式终端看板（TUI）**（`ai-netguard tui`）
- **无界面守护 / CLI 工具**（`ai-netguard status | audit | fix | setup claude | rules | dry-run | install-cli`）
- **MCP 2025 (`stdio`) Server**（`ai-netguard mcp`，支持 `claude` / `cursor` / `antigravity` 一键注册）

---

## 核心能力（与 macOS 版对齐）

| 能力 | Windows 实现 |
|---|---|
| **系统代理 & 本地端口发现** | 读取系统代理配置并自动探测常见代理端口（含 `7897`、`7890`、`10808`、`1235` 等），自动识别 Clash Verge / FlClash / Mihomo Party / v2rayN / Hiddify / NekoBox / sing-box / Crown |
| **VPN / TUN 虚拟网卡识别** | 自动识别 Wintun / Clash / sing-box / Surflare / WireGuard / Tailscale / 企业内网 VPN 隧道与 Fake-IP 段（`198.18.0.0/15`、`28.0.0.0/8`） |
| **进程树 & Socket 归属** | 穿透进程树与 IPv4/IPv6 连接归属（内置 Shell 边界防串台），精准定位真实出口路径 |
| **Kill Switch 断网保护** | 支持「温和冻结」保留对话上下文（代理恢复自动续传）或直接结束进程，支持 5/15/30 分钟临时暂停与唤醒复检 |
| **WebRTC / STUN & 1-RTT 探测** | 原生 UDP STUN 探针 + 真实 1-RTT 延迟测速 + 静态住宅 / 机房 IP 质量识别 |
| **7 项安全体检 & 7 种分流规则** | 本地代理、TUN 接管、零直连、WebRTC/UDP、出口基准与围栏、Claude CLI 锁定代理 (`%USERPROFILE%\.claude\settings.json`)、Windows Defender 防火墙 |

---

## 在 macOS / Linux 上交叉编译

```bash
cd windows
chmod +x build.sh
./build.sh
```

构建产物位于 `windows/dist/`（以及 `../dist/` 下的便携压缩包）：
- `AI-NetGuard.exe`：Windows 原生桌面主程序（带应用图标、WebView2 独立窗口 + 系统托盘）
- `cli/ai-netguard.exe`：命令行 CLI / TUI / MCP 工具
- `arm64/AI-NetGuard.exe`：Windows ARM64 桌面版
- 安装包：`makensis installer/installer.nsi` 生成 `AINetGuard-v1.3.13-windows-amd64-setup.exe`

---

## Windows 快速使用

```powershell
# 1. 安装 CLI 到 %LOCALAPPDATA%\AINetGuard\bin 并加入用户 PATH（使用 Setup 安装包则自动配置）
.\cli\ai-netguard.exe install-cli

# 2. 预检当前出口 ISP 质量并一键配置 Claude 防封环境
ai-netguard setup claude --dry-run
ai-netguard setup claude --yes --policy "PROXY"

# 3. 查看状态 / 安全体检 / 沙盒演练 / 自检
ai-netguard status
ai-netguard audit
ai-netguard dry-run
ai-netguard --self-test

# 4. 启动原生桌面窗口与系统托盘（或直接双击 AI-NetGuard.exe）
ai-netguard ui

# 5. 一键接入 MCP（Claude Code / Cursor / Antigravity）
ai-netguard mcp install --client claude
```
