# AI NetGuard 架构与产品设计文档

## 1. 产品定位与目的

**AI NetGuard** 是一款面向 macOS 用户的**AI 客户端出站出口可观测性与防漏保护（Kill Switch）状态栏应用**。

它解决的核心痛点是：
- AI 工具（Claude、Antigravity、ChatGPT、Cursor、Windsurf、Muse、Grok Bot、Perplexity、Codex CLI 等）对出口 IP 与地区高度敏感；一旦代理切换、TUN 断开或网络闪断回退到本地直连，极易触发封号风控。
- 传统系统代理工具只管理全局开关，无法回答**「此时此刻具体哪个 AI 进程走了哪条隧道、真实出口 IP/地区是多少、有没有偷偷直连」**。

### 核心能力
1. **断网防漏保护（Kill Switch）**：检测到直连泄漏、地区/IP 围栏违规或代理离线时，自动 `SIGSTOP` 冻结进程（不丢当前上下文，代理恢复后自动 `SIGCONT` 解冻）或 `SIGTERM` 退出；支持一键死绑 Claude CLI 代理（`~/.claude/settings.json`）及 `--proxy-server` 安全重启桌面端。
2. **实时进程树与 Socket 监控**：按进程树（含 Electron Helper / Language Server，Shell 边界防串台）解析 `TCP/UDP` 连接归属。
3. **6 类路由精准判别**：区分显式代理锁死（`proxyLock`）、VPN TUN 隧道（`shadowrocketTUN`）、企业内网 VPN（`aTrust`）、Mesh/Tailscale（`tailscale`）、本地 IPC（`localIPC`）与公网直连泄漏（`directLeak`）。
4. **独立统计与 AI 会话扫描**：30 天持久化安全率、流量与延迟统计（`stats.json`），以及本地 Claude / Codex 会话与 Token 消费扫描。
5. **工具箱（体检 · 规则 · 演练）**：6 项实时安全体检（0–100 评分 + 一键修复）、Shadowrocket / Clash / Surge / Quantumult X 规则一键生成与导出、无破坏 Kill Switch 沙盒演练。
6. **状态栏单色地球与 Liquid Glass UI**：5 种纯单色地球菜单栏显示模式（含转动地球、实时上下行速率、出口地区），并在 macOS 27+ 下使用原生无边框透明 `GlassPanel` 两层液态玻璃渲染。

---

## 2. 系统架构图

```mermaid
flowchart TB
    subgraph UI["1. AppKit + SwiftUI 原生状态栏层 (Liquid Glass)"]
        SI["StatusItemController\n5 种单色保护地球样式 · Combine 增量刷新"]
        GP["GlassPanelPresenter / NSPopover\nmacOS 27+ 无边框 .regular 液态玻璃浮窗 (16pt 圆角)"]
        TABS["5 大主分页\n看板 · 统计 · 会话 · 工具 · 告警"]
        SET["SettingsWindowController\n独立居中设置窗 (左侧分栏 / 单栏 · 玻璃着色深度)"]
        SI --> GP --> TABS
        GP -->|自动收起浮窗并唤起| SET
    end

    subgraph Engine["2. MonitorEngine 调度与保护引擎"]
        FAST["快循环 (2s / 3s / 5s)\n并发采集 + Δt 速率 + 60 点实时曲线"]
        SLOW["慢循环 (30s / 代理恢复即触发)\n出口 IP 探针 + 地理围栏 + 健康体检 + 会话扫描"]
        STAT["StatsStore / 告警冷却\n30 天每日聚合 + 60 秒同目标告警去重"]
        KS["KillSwitch 保护器\nSIGSTOP 冻结 / SIGTERM 退出 / 代理恢复自动 SIGCONT"]
    end

    subgraph Core["3. 通用采集与安全核心 (零个人硬编码)"]
        PROXY["detectActiveProxy\nscutil --proxy + 常见本地代理端口自动识别"]
        TUN["collectTunnelHealth\nifconfig + netstat 默认路由识别 utun"]
        PS["collectProcessMap\nps 进程树 + Shell 边界截断"]
        LSOF["collectConnections\nlsof -nP -a -p PIDs 精准 Socket"]
        NET["collectNettopBytes\nnettop 每进程收发字节"]
        CLS["NetworkClassifier & GeoFence\nIPv4/IPv6 CIDR 路由与国家/IP 围栏裁决"]
        AUDIT["HealthAuditEngine & RuleGenerator\n6 项体检 · 多客户端防漏规则 · 沙盒演练"]
    end

    TABS & SET -->|配置变更| Engine
    Engine -->|@Published 驱动| UI
    FAST --> PROXY & TUN & PS & NET
    PS --> LSOF
    TUN & LSOF --> CLS
    CLS --> STAT & KS
    SLOW --> AUDIT
```

---

## 3. 通用化设计与发行路线

| 能力维度 | 当前 v1（免特权、即装即用） | 未来演进 |
|---|---|---|
| **代理与隧道发现** | 自动读取 `scutil --proxy`、常见本地端口（`1087/7897/7890/6152/1080`）与 `netstat` 默认路由 `utun`，开箱兼容 Shadowrocket / Clash / Mihomo / Surge / V2Ray | 支持自定义多代理策略组映射 |
| **监控应用列表** | 内置通用 AI 客户端目录，首次启动自动扫描 `/Applications` 与 `~/Applications`，支持添加任意本机 `.app` 或 CLI 进程关键词 | 支持社区规则集导入/导出 |
| **断网保护（Kill Switch）** | 进程级信号拦截（`SIGSTOP` 冻结 / `SIGTERM` 退出）+ CLI 环境锁死 + `--proxy-server` 安全启动 | 可选搭配 `NetworkExtension`（`NEFilterDataProvider`）内核态首包硬拦截 |
| **构建与分发** | SwiftPM 零第三方依赖编译为 `.app`（GitHub Releases 提供 Apple Silicon 预编译压缩包） | Apple Developer ID 公证与 Sparkle 自动更新 |
