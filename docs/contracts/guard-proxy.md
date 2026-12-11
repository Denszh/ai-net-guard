# 契约：安全闸门本地代理 (GuardProxyServer)

## 不变量
1. 本地 HTTP CONNECT + SOCKS5 混合监听，只监听回环地址；端口被占用（回环冲突）必须给出明确提示而不是静默失败。
2. 每个新连接在转发前核验上游出口 IP（"0 缓存"模式）；漂移时拦截新请求并断开旧连接。
3. 与 TUN 共存时不得抢走系统代理，只接管显式指向它的应用。
4. 演练模式通过 `X-AINetGuard-Drill` 头识别，演练流量不出站。

## 守护测试
- `SelfTest.runGuardProxyTests`（含 `CONNECT api.anthropic.com:443` 演练）。
- Windows：`windows/internal/guardproxy/proxy_test.go`。

## 已知失败模式
- 纯 TUN 模式（Surflare / WireGuard）下没有本地代理端口，需走 TUN 兜底路径（v1.3.11 起）。
