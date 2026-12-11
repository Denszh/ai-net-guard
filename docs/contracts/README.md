# 子系统契约 (docs/contracts/)

每个文件描述一个子系统的**不变量**、守护它的测试、以及已知失败模式。Agent 按需只加载与自己任务相关的一份（见 `AGENTS.md` 路由表），不要整仓库通读。

| 契约 | 覆盖代码 | 守护测试 |
|---|---|---|
| `kill-switch.md` | `MonitorEngine.swift`、`HealthAuditEngine.swift`、`windows/internal/engine` | `runDryRunTests`、`runRouteAndGuardTests`、`runExitIPDriftTests`、`engine_test.go` |
| `classifier.md` | `NetworkClassifier.swift`、`windows/internal/classifier` | `runClassifierTests`、`runRouteRoleTests`、`classifier_test.go` |
| `guard-proxy.md` | `GuardProxyServer.swift`、`windows/internal/guardproxy` | `runGuardProxyTests`、`proxy_test.go` |
| `mcp-stdio.md` | `MCPServer.swift`、`windows/internal/mcp` | `runCLIMCPTests`、`server_test.go`、G002 |
| `rule-generator.md` | `RuleGenerator.swift`、`windows/internal/rules` | `runRuleGeneratorTests`、`rules_test.go` |
| `updater.md` | `UpdateManager.swift`、`windows/internal/updater` | `runUpdaterTests`、`updater_test.go`、G005 |
| `windows-parity.md` | 跨平台 | 全部 |
