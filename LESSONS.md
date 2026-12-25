# LESSONS.md —— 错题本

> 这个仓库的 Agent / 人在开发中**真实犯过**的错。每条 = 一条规则 + 事故现场 + 复发计数。
> 规则来源分两层：`docs/code-standards.md` 是永久规范（已晋升、机器可执行或必须遵守），这里是**尚在观察期**的教训。
>
> **三振晋升**：同一错题在 ≥3 个不同日期复发（`Seen N×`）→ 必须晋升进 `docs/code-standards.md`，并尽可能写成自动化检查
> （`scripts/repo_guards.py` 新守卫 / `SelfTest.swift` 断言 / Go test），然后把状态改为 `promoted(STD-xx, 日期)`。
> **垃圾回收**：>90 天未复发且未晋升 → 可降级为软约束或删除（基座模型演进后约束可能已不需要）。
>
> 计数由 `scripts/nightly_review.py` 自动维护：fix 类 commit 带 trailer `Lesson: L-xxx` 即计入当日 Seen。
> 新错题先在 commit 里写 `Lesson: new`，由夜间复盘列出后人工/Agent 归纳成新条目（必须成对记录：**触发任务、失败轨迹、验收用例**）。

| ID | 标题 | 状态 | Seen |
|---|---|---|---|
| L-101 | 个人信息 / 内网样地址硬编码 | active | 1× |
| L-102 | 用户端文案混入元描述与内部术语 | active | 1× |
| L-103 | 版本号多文件散落、同日多次发版 | active | 2× |
| L-104 | 构建环境差异导致"假编译失败" | active | 1× |
| L-105 | 测试依赖真实时钟 → 偶发失败 | active | 1× |
| L-106 | 对运行环境做隐含假设（安装路径 / 运行用户 / 线程） | active | 2× |
| L-107 | 连接走向按地址判定而非路由表 | active | 1× |
| L-108 | Shadowrocket 分流写进主配置 | active | 1× |
| L-109 | 用国家级兜底掩盖实测地理 | active | 1× |
| L-110 | 修复不附测试（无法反证） | active | 1× |
| L-111 | 更新清单拉取无备用路径（GitHub 403） | active | 1× |
| L-112 | 把 CLI 的"发现问题"退出码当成崩溃 | active | 1× |
| L-113 | DNS 预解析泄露归因到 GEOIP | active | 1× |
| L-114 | 追加型日志必须增量读取 | active | 0× |


---

## L-101 个人信息 / 内网样地址硬编码
- 规则: 源码中不得出现真实用户名路径、真实主机 IP、内网样地址、公司内网标识。示例地址用 RFC 5737 文档段 `192.0.2.x` / `198.51.100.x`；测试夹具可用 `198.18.x`、`100.64/10` 等保留段。
- 来源: AGENTS.md §3 原有软规则 → 本次下沉为 `repo_guards.py` G003 / G004。
- 状态: active
- Seen 1× (2026-12-11)
- 事故现场: `HealthAuditEngine.swift` / `windows/internal/audit/audit.go` 的演练步骤使用 `172.16.12.40` 作为"模拟本机 IP"（公开仓库里的内网样地址），2026-12-11 改为 `192.0.2.10`。`SelfTest.swift` 使用 `/Users/x/` 夹具（合规）。
- 验收用例: G003 命中 `/Users/<真实用户名>` → error；G004 命中非测试文件的 `10.x.x.x` → error；`192.0.2.10` 不报。

## L-102 用户端文案混入元描述与内部术语
- 规则: 应用内更新清单、弹窗、Release Notes 不得出现「白话 / 通俗白话 / 人话版 / 后台 Agent」等元标签，也不得出现 `SIGSTOP`、`scutil`、「死绑」「宁断不漏」等内部术语。详见 `docs/COPYWRITING_GUIDELINES.md`。
- 来源: 2026-12-04 已发布文案规范（纯文字），但 12-05 发版 v1.3.12 的内置更新清单仍写出「白话更新清单」「退出宁断不漏」——**说明纯文字约束会失效**，因此下沉为 G005。
- 状态: active
- Seen 1× (2026-12-11)
- 事故现场: `UpdateManager.swift` 内置清单 1.3.11 / 1.3.12 两条；`windows/internal/updater/updater.go` 同步清单 1.3.12 一条。2026-12-11 修正。
- 验收用例: 在 `UpdateManager.swift` 的清单字符串里加入「白话」→ G005 error。

## L-103 版本号多文件散落、同日多次发版
- 规则: 版本号唯一真源 = `build-app.sh` / `windows/build.sh` 的 `VERSION`；发版前所有发布文件（README×2、`docs/index.html`、`install.sh`、`docs/install.sh`）同步到同一版本；一天内不连续 bump 两次以上（先合并完再打 tag）。
- 状态: active
- Seen 2× (2026-12-03, 2026-12-04)
- 事故现场: 2026-12-03 `v1.3.9` → 同日 `v1.3.10`；2026-12-04 `v1.3.11` → 同日 `v1.3.12`。版本出现在 6 个文件共 70+ 处。
- 验收用例: G007 —— 两脚本 VERSION 不一致 → error；发布文件出现比脚本更新的版本 → error。

## L-104 构建环境差异导致"假编译失败"
- 规则: 任何构建 Swift 的脚本 / CI 必须复用 `build-app.sh` 的环境设置：`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`（若存在）、`-DHAS_MACOS27_SDK` 按 SDK 探测、独立的 scratch / cache 路径。禁止用裸 `swift build` 判断"代码是否可编译"。
- 状态: active
- Seen 1× (2026-12-11)
- 事故现场: 2026-12-11 编写 `verify_fix_first_fail.sh` 时，裸 `swift build` 在 `xcode-select` 指向 CommandLineTools 的机器上报 `SwiftUIMacros` 插件缺失，差点被误判为"新测试引用新 API 导致编译失败"；另外共享的 `/tmp/ainetguard-spm-cache` 被不同工具链污染后也会报错。
- 验收用例: `verify_fix_first_fail.sh --swift` 在 CLT-only 机器上仍能正确构建基线。

## L-105 测试依赖真实时钟 → 偶发失败
- 规则: 断言中禁止直接依赖 `Date()` / `time.Now()` 的当前值；把时钟作为参数注入，或把输入时间写成相对固定基准的偏移。偶发失败的测试等于没有测试，还会训练 Agent 忽略红灯。
- 状态: active
- Seen 1× (2026-12-10)
- 事故现场: `4baf0a7 test(windows): make session scanner tests clock-independent`。
- 验收用例: 待写 AST 守卫：`*_test.go` / `SelfTest.swift` 内出现 `time.Now()` / `Date()` 作为断言输入 → error（三振后晋升）。

## L-106 对运行环境做隐含假设（安装路径 / 运行用户 / 线程）
- 规则: 平台采集不得假设应用安装在标准目录、代理内核以当前用户运行；UI 对象的销毁 / 退出必须回到 UI 线程。每新增一个"常见路径"就要有一个"非标准路径"的测试夹具。
- 状态: active
- Seen 2× (2026-12-01, 2026-12-03)
- 事故现场: `87ce601 fix(proxy): 识别以 root 运行的代理内核`；`dce466e fix(windows): detect running proxy GUI outside standard Program Files`；`b2b5f61 fix(windows): dispatch WebView2 Quit on UI thread`。
- 验收用例: `SelfTest.runProxyControllerTests`、`windows/internal/platform/platform_test.go` 覆盖非标准路径。

## L-107 连接走向按地址判定而非路由表
- 规则: 判定一条连接走 TUN / 内网 / 直连，必须以**系统路由表**为准，不能只看地址段（Clash TUN 的 fake-ip 段 `198.18.x` 会被误判为内网）。
- 状态: active
- Seen 1× (2026-12-01)
- 事故现场: `39f3e7e fix(classifier): 按路由表判断连接走向，修复 Clash TUN 被误判为内网`；`f43f827 fix: auto-migrate Google Chrome probeURL and render region-only route exits`。
- 验收用例: `SelfTest.runClassifierTests` 与 `windows/internal/classifier/classifier_test.go` 使用同一组夹具（见 `docs/contracts/windows-parity.md`）。

## L-108 Shadowrocket 分流写进主配置
- 规则: Shadowrocket 单应用分流只能生成**独立模块**（`#!name=AI NetGuard · <应用名>`），严禁改写用户主 `.conf`、严禁改 iCloud 托管的 `.db`、严禁用 `shadowrocket://install?module=`（不落地）、严禁生成 `FINAL,,PROXY`。详见 `AGENTS.md`「Shadowrocket 红线」。
- 状态: active
- Seen 1× (2026-12-03)
- 事故现场: `cc354dc`（Shadowrocket config/add）→ `0709dfe` 改为单应用独立模块。
- 验收用例: `SelfTest.runRuleGeneratorTests`：合并结果必须含 `FINAL,PROXY` 且不含 `FINAL,,PROXY`。

## L-109 用国家级兜底掩盖实测地理
- 规则: 出口地区 / 节点地理一律显示**实测值**（country / colo）；不允许"识别失败就显示 JP"之类的国家级兜底，宁可显示「未知」并提示用户重新探测。节点显示名 ≠ 真实地理。
- 状态: active
- Seen 1× (2026-12-03)
- 事故现场: `aeed7d7 fix(v1.3.7): remove JP fallback and add confirmation dialog for safe app restart`。

## L-110 修复不附测试（无法反证）
- 规则: 每个修复类 PR 必须附带一条能在**旧代码上 FAIL** 的测试（STD-10）。没有测试的修复无法区分"修好了"与"碰巧没复现"。
- 状态: active
- Seen 1× (2026-12-08)
- 事故现场: `2214e89 fix(macos): dismiss status bar panel reliably when opening Settings` —— 未改动任何测试文件。
- 验收用例: `scripts/verify_fix_first_fail.sh` 对 fix 类 PR 生效。

## L-111 更新清单拉取无备用路径（GitHub 403）
- 规则: 所有对 GitHub Releases 的运行时请求必须带自定义 `User-Agent`，并对 403 / 限流准备备用下载路径；更新包必须校验 SHA-256。
- 状态: active
- Seen 1× (2026-12-03)
- 事故现场: `0709dfe feat(cross-platform): … updater 403 fallback`。
- 验收用例: `SelfTest.runUpdaterTests`、`windows/internal/updater/updater_test.go`。

## L-112 把 CLI 的"发现问题"退出码当成崩溃
- 规则: `ai-netguard audit` 的退出码契约是 `0 = 全部通过`、`2 = 体检发现问题`；只有信号退出 / `1` 才是崩溃或用法错误。CI 冒烟与 Agent 判断都要按这个契约解读，不要把 2 当失败重试。
- 状态: active
- Seen 1× (2026-12-11)
- 事故现场: 2026-12-11 `ci.yml` 的 CLI 冒烟步骤最初断言"退出码必须为 0"，在没有代理的干净 runner 上 `audit --json` 正确返回 2，被误判为失败。
- 验收用例: `ci.yml` macos job 的冒烟步骤：`rc <= 2` 且输出为合法 JSON 对象。

## L-113 DNS 预解析泄露归因到 GEOIP
- 规则: Shadowrocket 规则分流下，国外域名的 DNS 泄露根因是**未带 no-resolve 的 IP 规则**（IP-CIDR / IP-CIDR6 / GEOIP / IP-ASN）触发本地预解析，不一定是 GEOIP——实测某订阅 5088 条 IP-CIDR 中仅 1188 条带 no-resolve，而 GEOIP 本身已带。归因文案与修复动作都要指向"给整份配置补 no-resolve"，不要只提示 "GEOIP,CN"。另外：`dns-direct-system = true` 会让所有直连域名绕过 `direct-dns-server` 直接用系统 DNS（企业网里是明文内网 DNS）；企业网里 8.8.8.8 / 1.1.1.1 的 53 端口常被封锁、海外 DoH 不可用，"改用海外加密 DNS"的建议在这类网络会把 DNS 搞挂，应建议国内 DoH。
- 状态: active
- Seen 1× (2026-12-11)
- 事故现场: `fix/dns-leak-attribution-noreolve`（归因文案 ×6、guidance、`patchNoResolve` / `PatchNoResolve` 修复动作、采样 3 次、scutil 回退降级为 splitRouting）。
- 验收用例: `SelfTest.runPatchNoResolveTests`、`windows/internal/rules/rules_test.go TestPatchNoResolve`（样例 changedCount = 2，行数不变，[General] 原样）；`runDryRunTests`/`audit_test.go` 断言 guidance 含 `dns-direct-system`、`国内 DoH`、`8.8.8.8/1.1.1.1 常被封锁`。

## L-114 追加型日志必须增量读取
- 规则: 轮询扫描追加型（append-only）日志文件时，必须持久化每个文件的读取偏移与指纹（size+mtime），未变化的文件只做 stat 不读内容，增长的部分只读新增字节，严禁每轮全量读入解析。
- 状态: active
- 事故现场: 0e59607 旧实现每 15 秒把所有近期 .jsonl 整文件读入并逐行 split+JSON 解析，86 MB 的 Codex rollout 日志每轮消耗 5.4 秒 CPU 和 180 MB 峰值内存。
- 验收用例: 运行 SelfTest.runSessionScannerTests：断言（1）文件未变化时 bytesRead==0 且 parsedLines==0；（2）仅追加写入时 bytesRead 约等于新增字节数；（3）截断重写后全量重扫结果与冷扫描一致；可用 SessionScanDebug 的 bytesRead/skipped 字段机器验证。
- 类别: 架构

## L-115 macOS 发布包漏做 Apple 公证
- 规则: 发布 macOS 包必须走 notarytool 公证并 staple 后再上传，打包脚本默认公证（`--package` 时自动提交，无 Developer ID 身份才跳过；只有显式 `--no-notarize` 才不做）。发布前用 `spctl -a -vvv -t exec` 复验已上传的包，必须显示 `source=Notarized Developer ID`。
- 状态: active
- Seen 1× (2026-12-15)
- 事故现场: v1.3.15 ~ v1.3.18 打包时都没带 `--notarize`，而脚本默认不公证，结果这四个版本下载后被 Gatekeeper 拒绝（`rejected / Unnotarized Developer ID`）；v1.3.11 ~ v1.3.14 的 `notarytool history` 里都有 Accepted 记录。
- 验收用例: `build-app.sh` 默认 `DO_NOTARIZE=1`，新增 `--no-notarize` 显式关闭；从 Release 下载 zip 解压后 `spctl` 输出 `accepted` / `source=Notarized Developer ID`。
- 类别: 发布

## L-116 长阻塞连接勿占共享GCD池
- 规则: 任何会长时间阻塞的 socket 读写（代理 relay、隧道 pump）必须用 Thread.detachNewThread 并以信号量限流，禁止 async 到共享的 concurrent DispatchQueue 上。
- 状态: active (草稿，待人工确认)
- 事故现场: f44412c 长连接的 pump 任务占满共享 workerQueue，导致新接入的客户端请求排队超时，闸门在负载下假死。
- 验收用例: 运行 guard-proxy 自测，输出中 concurrentRelay=true 且整体 PASS；静态检查 Sources/AINetGuard/GuardProxyServer.swift 中不存在对 handleClient/pump 的共享 concurrent 队列 async 调用。
- 类别: 架构

## L-117 重启需换新限流名额
- 规则: 服务 stop/start 重启时必须重新创建限流信号量（或等效名额），确保上一轮残留连接归还名额时不会占用新一轮启动的配额。
- 状态: active (草稿，待人工确认)
- 事故现场: f44412c 若复用同一信号量，stop 后仍在收尾的旧连接会与新启动的连接争抢同一批名额，可能让重启后的服务立即拒绝接入。
- 验收用例: 待写
- 类别: 架构

## L-118 测试桩也不得占GCD工作线程
- 规则: 自测中的 mock 上游/回显服务器也必须用独立线程处理连接，避免测试桩自身耗尽 dispatch 工作线程，污染被测的并发行为。
- 状态: active (草稿，待人工确认)
- 事故现场: f44412c SelfTest.swift 中 mock 上游原本通过共享队列 q.async 处理连接，会与被测服务争抢同一 GCD 池，使并发中继测试结果失真。
- 验收用例: 静态检查 SelfTest.swift 中处理阻塞 socket 的连接循环均使用 Thread.detachNewThread，不存在 q.async 包裹 recv/send 循环。
- 类别: 测试

## L-119 系统API返回值语义要先核实
- 规则: 调用不熟悉的系统 C API 时，必须查阅头文件/文档确认返回值语义（个数 vs 字节数），并写一个对照真实环境的自测用例验证语义理解正确。
- 状态: active (草稿，待人工确认)
- 事故现场: 1413917: proc_listallpids 返回的是 pid 个数，代码却当成字节数除以 4，导致进程映射漏掉约 3/4 的 pid，早期用户守护进程匹配全部失效。
- 验收用例: 运行 SelfTest 中 process-map-finds-early-user-daemon 用例，验证含 cfprefsd/loginwindow 等必存进程的 pattern 能在进程映射中命中；若语义再次理解错误该用例应失败。
- 类别: 环境假设

## L-120 映射类解析要防越界
- 规则: 用 C API 返回的数量切分/索引 Swift 数组时，必须用 min(count, buffer.count) 夹紧，不得默认 API 返回值不超过缓冲区容量。
- 状态: active (草稿，待人工确认)
- 事故现场: 1413917: proc_listallpids 的返回值若超过预分配缓冲区容量，直接用作 count 会越界，修复时加了 min(pidCount, pids.count)。
- 验收用例: 待写
- 类别: 安全
