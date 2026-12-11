# 契约：分流规则生成 (RuleGenerator)

## 不变量
1. 支持 Clash / Mihomo、Surge、Quantumult X、Loon、Surfboard、sing-box、Shadowrocket。
2. `config-file` 类客户端（Clash Verge / FlClash / Mihomo / Surge / sing-box）可直接写入覆写并触发重载。
3. **Shadowrocket 红线**（L-108）：
   - 单应用分流只生成独立模块（`#!name=AI NetGuard · <应用名>`），**严禁**改写用户主 `.conf`；
   - 严禁修改 `~/Library/Mobile Documents/` 下 iCloud 托管的 `.db`；
   - 严禁依赖 `shadowrocket://install?module=`（不持久化）；
   - 必须生成 `FINAL,PROXY`，**严禁** `FINAL,,PROXY`。
4. 规则只包含 AI 服务的域名，不含用户私有域名；`NO_PROXY` 保留内网段。

## 守护测试
- `SelfTest.runRuleGeneratorTests`（含 `FINAL,,PROXY` → `FINAL,PROXY` 修正断言）；Windows `rules_test.go`。

## 已知失败模式
- 模块改了但实测仍走旧节点：主 `.conf` 或其他已勾选模块残留同域名旧规则（主配置优先命中）。
