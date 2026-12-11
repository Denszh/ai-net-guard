# 契约：连接分类器 (NetworkClassifier)

## 不变量
1. 六类结果：`proxyLock`、`shadowrocketTUN`、`aTrust`、`tailscale`、`localIPC`、`directLeak`；无法判定返回 `nil`，**不得猜**。
2. 走向判定以**系统路由表**为准；`198.18.x`（fake-ip）在没有 TUN 路由时不得判为内网（L-107，`39f3e7e`）。
3. 进程归属按进程树解析，以 Shell 边界截断，Electron Helper / Language Server 归入父应用。
4. 多播 / 广播地址（如 `224.0.0.251`）不判为直连泄漏。

## 守护测试
- `SelfTest.runClassifierTests`、`runRouteRoleTests`。
- Windows：`windows/internal/classifier/classifier_test.go` —— **夹具必须与 macOS 一致**（见 `windows-parity.md`）。

## 已知失败模式
- 代理内核以 root 运行时进程名 / 图标错误（`87ce601`）。
- Chrome `probeURL` 变化导致地区判定失效（`f43f827`）。
