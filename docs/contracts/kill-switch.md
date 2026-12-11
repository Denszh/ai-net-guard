# 契约：Kill Switch 与出口漂移保护

## 不变量
1. 默认动作是 `freezeSIGSTOP`（冻结进程、保留会话现场）；代理恢复后必须 `SIGCONT` 解冻。`SIGTERM` 只在用户显式选择时使用。
2. 只对"被监控应用"发出的**公网直连**（`directLeak`）触发；内网 / IPC / TUN 内流量不得触发（见 `classifier.md`）。
3. 出口 IP 漂移：`freezeOnExitIPChange` 开启时，出口 IP 与 `expectedExitIP` 不一致 → 冻结；同国家内换 IP 是否冻结由 `killSwitchOnExitIPDrift` 决定。
4. 「演练」（`runKillSwitchDryRun` / Windows `audit` 的 dry-run）必须**无副作用**：只做分类判定与提示，不发信号、不改配置。演练用示例地址 `192.0.2.10`（L-101）。
5. 任何 `setup` / `fix` / `audit --fix` 写配置前先备份到 `~/Library/Application Support/AINetGuard/backups/`，`fix undo` 可撤销。

## 守护测试
- `SelfTest.runDryRunTests`：演练 3 步全过且不改状态。
- `SelfTest.runRouteAndGuardTests`、`runExitIPDriftTests`。
- Windows：`windows/internal/engine/engine_test.go`。

## 已知失败模式
- 对运行用户 / 安装路径做假设（L-106）。
- 用国家级兜底掩盖实测地理（L-109）。
- 修复不附测试（L-110，`2214e89`）。
