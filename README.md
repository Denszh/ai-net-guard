<div align="center">

<img src="docs/promo-poster-en.jpg" alt="AI NetGuard" width="100%" />

**The macOS & Windows kill switch that stops AI apps from leaking direct traffic**

<p>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-macos-arm64.zip"><img src="https://img.shields.io/badge/macOS-Apple%20Silicon-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS Apple Silicon" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-macos-x64.zip"><img src="https://img.shields.io/badge/macOS-Intel-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download for macOS Intel" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-windows-amd64-setup.exe"><img src="https://img.shields.io/badge/Windows-Installer%20(x64)-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Download Windows Installer" /></a>
  <a href="https://denszh.github.io/ai-net-guard/"><img src="https://img.shields.io/badge/Website-denszh.github.io-0D9488?style=for-the-badge&logo=safari&logoColor=white" alt="Official Website" /></a>
  <a href="https://github.com/Denszh/ai-net-guard/releases/latest"><img src="https://img.shields.io/badge/Releases-v1.3.21-0F3A8A?style=for-the-badge&logo=github&logoColor=white" alt="Latest Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-3DA639?style=for-the-badge" alt="License MIT" /></a>
</p>

<p>
  <b>English</b> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

</div>

AI NetGuard is a native **macOS & Windows** network guard that watches the real egress of your AI apps and blocks accidental direct connections or IP drift before your accounts get flagged. Zero third-party dependencies, no kernel or system extensions, ready in seconds.

- **macOS**: Native SwiftUI + AppKit menu bar app with Liquid Glass UI, Developer ID signed and Apple notarized (direct open, auto panel pop-up, single-instance guard). Interface follows the system language automatically and can be switched in-app (English / 简体中文).
- **Windows 10/11**: Native Go + WebView2 desktop app (`AI-NetGuard.exe`) with System Tray, NSIS Setup Installer, portable x64/ARM64 builds, and full process/tunnel protection. Interface follows the system language automatically and can be switched in-app (English / 简体中文).

Ordinary proxy clients handle routing, not account protection. When a proxy client restarts, a node drops, an upstream IP rotates silently, an Electron helper ignores local ports, or your computer wakes from sleep a few seconds before your VPN reconnects, apps like Claude, Antigravity, Cursor, ChatGPT, and CLI tools silently fall back to your real ISP IP. AI NetGuard watches every process route live, verifies exit IP before forwarding through its local Guard Proxy, and freezes or blocks leaking apps the instant traffic steps out of line.

## Demo

https://github.com/user-attachments/assets/7f7f3adf-a135-4947-90ec-c2c5f5f0e6d0

- `00:00` **The Drop Risk** — How desktop helpers fall back to direct ISP traffic during proxy restarts or node switches.
- `00:08` **Live Per-App Exit** — Seeing every guarded AI process, exit IP, ISP purity, and 1-RTT latency in one glance.
- `00:14` **Instant Freeze & Auto-Resume** — Suspending leaking apps safely and resuming automatically once your proxy recovers.
- `00:20` **Health Audit & Rules** — 100-point safety audit, one-click proxy rules, and native CLI + MCP 2025 agent setup.

## Quick Start

AI NetGuard runs natively on **macOS 14.0+** and **Windows 10/11 (x64 & ARM64)**.

### 1. Install

Pick whichever fits your workflow.

**1.0 One-line terminal install (Recommended)**

- **macOS** (Apple Silicon & Intel, auto-installs `AINetGuard.app` + `ai-netguard` CLI):
  ```bash
  curl -fsSL https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.sh | bash
  ```
- **Windows 10/11** (x64 & ARM64, PowerShell):
  ```powershell
  irm https://raw.githubusercontent.com/Denszh/ai-net-guard/main/install.ps1 | iex
  ```

**1.1 Download the app**

<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-macos-arm64.zip"><img src="https://img.shields.io/badge/Apple%20Silicon-.zip%20(v1.3.21)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download Apple Silicon build" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-macos-x64.zip"><img src="https://img.shields.io/badge/Intel%20Mac-.zip%20(v1.3.21)-000000?style=for-the-badge&logo=apple&logoColor=white" alt="Download Intel Mac build" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-windows-amd64-setup.exe"><img src="https://img.shields.io/badge/Windows%20x64-Setup.exe%20(v1.3.21)-0078D6?style=for-the-badge&logo=windows&logoColor=white" alt="Download Windows x64 Installer" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-windows-amd64-portable.zip"><img src="https://img.shields.io/badge/Windows%20x64-Portable%20.zip-0F3A8A?style=for-the-badge&logo=windows&logoColor=white" alt="Download Windows x64 Portable" /></a>
<a href="https://github.com/Denszh/ai-net-guard/releases/download/v1.3.21/AINetGuard-v1.3.21-windows-arm64-portable.zip"><img src="https://img.shields.io/badge/Windows%20ARM64-Portable%20.zip-0F3A8A?style=for-the-badge&logo=windows&logoColor=white" alt="Download Windows ARM64 Portable" /></a>

- **macOS**: Signed with Apple Developer ID and notarized. Unzip, drag `AINetGuard.app` into `/Applications`, and double-click to launch directly (automatically opens the control panel and prevents duplicate instances).
- **Windows**: Run **`AINetGuard-v1.3.21-windows-amd64-setup.exe`** (automatically installs Desktop shortcut, WebView2 runtime if needed, and adds `ai-netguard` CLI to PATH), or download the portable `.zip` and double-click `AI-NetGuard.exe` (opens the native desktop window and minimizes to tray on close). CLI binary is in `cli\ai-netguard.exe`:

  ```powershell
  .\cli\ai-netguard.exe install-cli
  ```

**1.2 Build from source & install CLI**

- **macOS** (requires Xcode):

  ```bash
  git clone https://github.com/Denszh/ai-net-guard.git
  cd ai-net-guard
  ./build-app.sh --install             # Apple Silicon / current Mac
  ./build-app.sh --package-all         # Package both arm64 & Intel x64 .zip
  open ~/Applications/AINetGuard.app
  /Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli
  ```

- **Windows** (pure Go 1.22+, zero CGO — see [windows/README.md](windows/README.md)):

  ```bash
  cd ai-net-guard/windows
  ./build.sh
  ```

**1.3 Let your AI agent set it up**

Paste this into Claude Code, Cursor, or Antigravity:

```text
Set up AI NetGuard for me: https://github.com/Denszh/ai-net-guard

Read AGENTS.md, run `ai-netguard setup claude --dry-run` to inspect my exit IP purity first, then walk me through locking my baseline exit and proxy rules.
```

### 2. Run your first protection check

Once the app is running (or `ai-netguard` is installed in PATH), run a baseline setup and health audit:

```bash
ai-netguard                           # Open interactive terminal dashboard
ai-netguard setup claude --dry-run    # Check exit ISP purity and lock plan
ai-netguard audit                     # Run the 7-item 100-point security audit
```

Everything—process inspection, route classification, socket logs, and configuration backups—stays 100% locally on your machine with zero telemetry or analytics servers.

## Supported Proxy Clients

AI NetGuard automatically detects active system proxies, common local proxy ports, and virtual TUN interfaces, and exports AI-safe domain-lock + QUIC-block rules for major clients across macOS and Windows:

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

> Pure-TUN VPNs and additional clients such as **Surflare**, **WireGuard**, **Crown (`crown-cli`)**, **NekoBox**, and **Surfboard** are also automatically recognized via system proxy, local ports, or virtual tunnel interfaces.

## Highlights of AI NetGuard

| Feature | What it does |
|---|---|
| **Local Guard Proxy (HTTP + SOCKS5) & 0-Cache Real-Time Check (`127.0.0.1:18999`)** | Mixed HTTP & SOCKS5 local listener that verifies the real exit IP before forwarding AI traffic, cuts off active tunnels immediately on IP drift, supports optional per-connection 0-cache verification against silent upstream IP rotation, and launches Claude Desktop through the guard gate in one click. |
| **Gentle Freeze & Auto Quit Kill Switch** | Choose **Gentle Freeze** to suspend leaking apps while preserving active chats—then automatically resume the moment your proxy returns—or **Auto Quit** to exit immediately with zero background retries. |
| **3-Hop Live Route Topology & True 1-RTT Latency** | Draws every guarded AI app through your local proxy or TUN adapter to its resolved exit region and IP with live status paths. Click any app to highlight its full path, and measure true 1-RTT HTTP latency that strips cold TLS handshake overhead. |
| **Pure-TUN Native Support & Sleep/Wake Escort** | Works out of the box with pure-TUN VPNs (no local proxy port required), includes a 5/15/30-minute temporary pause timer with auto-resume, and shields transition windows when waking from sleep or switching Wi-Fi. |
| **100-Point Health Audit, Node Switch & Isolated Rules** | Audits 7 defenses including proxy/TUN reachability, zero direct leaks, WebRTC/STUN UDP probes, exit baseline fencing, Claude CLI proxy lock, and system firewall. Supports in-app node switching for Clash/Mihomo and single-app independent Shadowrocket modules. |
| **Menu Bar, Full Dashboard, Silent Auto-Update & CLI / MCP 2025** | Runs quietly in the menu bar or system tray, expands into a full Dashboard window, silently downloads & verifies SHA-256 updates in the background (ready to apply on restart or quit), includes an About panel with changelog & sanitized GitHub Issue feedback, plus TUI, CLI, and 12 MCP 2025 tools. |

## AI NetGuard vs existing setups

Most users start with a proxy client or shell env vars. The real question is what catches a 2-second proxy drop, an app ignoring local ports, or a silent exit IP rotation inside the same country.

| Capability | AI NetGuard | Proxy client alone | System VPN only | Manual `HTTP_PROXY` env |
|---|:---:|:---:|:---:|:---:|
| Pre-connect exit IP verification + 0-cache drift cutoff | Yes | — | — | — |
| Per-app process & child process route verification | Yes | — | — | — |
| Instant freeze on direct fallback + auto-resume | Yes | — | — | — |
| Same-country exit IP drift & datacenter fence alerts | Yes | — | — | — |
| WebRTC / STUN UDP leak probe | Yes | — | Partial | — |
| Pure-TUN & sleep/wake transition guard | Yes | — | Partial | — |
| Temporary 5 / 15 / 30 min pause countdown | Yes | — | — | — |
| In-app node switch & single-app isolated rule export | Yes | — | — | — |
| Native CLI + TUI + MCP 2025 automation | Yes | — | — | — |
| Zero third-party deps & local-only state | Yes | Varies | — | Yes |

## CLI & MCP Server

Install the CLI via **Settings -> CLI / MCP** in the app or run `/Applications/AINetGuard.app/Contents/MacOS/AINetGuard install-cli`, then run:

```bash
ai-netguard                                              # Launch fullscreen interactive TUI dashboard
ai-netguard setup claude [--dry-run] [--policy PROXY]    # Check ISP purity, lock IP baseline & enable guard
ai-netguard status [--json] [--no-probe]                 # Print active proxy, tunnels & per-app route status
ai-netguard audit [--fix] [--json]                       # Run 7-item audit with reversible auto-fixes
ai-netguard fix undo [--list]                            # Roll back config changes from backups/
ai-netguard rules --format clash --services claude,cursor
ai-netguard dry-run [--json]                             # Safe Kill Switch sandbox drill
ai-netguard update [--check] [--yes]                     # Check & apply SHA-256 verified release updates
ai-netguard mcp install --client claude                  # Register MCP 2025 Server (claude | cursor | antigravity)
```

Exposed MCP 2025 tools (12): `setup_claude_guard`, `get_network_status`, `run_health_audit`, `apply_fix`, `undo_last_fix`, `generate_proxy_rules`, `manage_app`, `verify_route`, `list_proxy_nodes`, `run_kill_switch_dry_run`, `get_config`, `get_traffic_stats`.

Run the built-in self-test suite or live snapshot dump directly from the app binary:

```bash
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --self-test
/Applications/AINetGuard.app/Contents/MacOS/AINetGuard --dump-snapshot
```

## Docs

- Interactive showcase, FAQ & live route simulator: [denszh.github.io/ai-net-guard](https://denszh.github.io/ai-net-guard/)
- Windows version guide & CLI reference: [windows/README.md](windows/README.md)
- Architecture & telemetry design: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
- AI agent operating playbook: [AGENTS.md](AGENTS.md)

## Star History

<a href="https://github.com/Denszh/ai-net-guard/stargazers">
<!-- star-history:start -->
<!-- Generated every 3 hours by .github/workflows/star-history.yml and published
     to the 'star-history' branch so main stays free of bot commits. -->
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Denszh/ai-net-guard/star-history/star-history-dark.svg">
  <img alt="Star History Chart" src="https://raw.githubusercontent.com/Denszh/ai-net-guard/star-history/star-history-light.svg">
</picture>
<!-- star-history:end -->
</a>

## License

Released under the [MIT License](LICENSE).
