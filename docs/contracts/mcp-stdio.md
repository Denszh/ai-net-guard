# 契约：MCP Server (stdio)

## 不变量
1. stdout **只**输出 JSON-RPC 2.0 报文（每行一条）。任何调试输出走 stderr。由 `repo_guards.py` G002 强制：Swift 端 `standardOutput` 只能出现一次，Go 端 `os.Stdout` 只能出现一次。
2. 工具集与 CLI 子命令一一对应（`get_network_status`、`get_config`、`setup_claude_guard`、`apply_fix`、`fix_all`、`manage_app`、`list_proxy_nodes`、`verify_route`、`undo_last_fix`、`generate_proxy_rules`、`bind_claude_cli` …）。新增 CLI 子命令时必须同步暴露为 MCP 工具。
3. 所有写操作都接受 `dry_run`，默认只读。
4. 失败时返回 JSON-RPC error，不得崩溃进程。

## 守护测试
- `SelfTest.runCLIMCPTests`；Windows `windows/internal/mcp/server_test.go`。

## 已知失败模式
- 向 stdout 打印 → 客户端解析失败，表现为 "MCP 无响应"（G002 为此存在）。
