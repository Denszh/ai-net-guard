# 契约：macOS ↔ Windows 行为对齐

## 不变量
1. 分类器、Kill Switch 演练、更新器、MCP 工具集在两端**语义一致**；同一夹具在两端应得到同一结果。
2. Windows 自检入口 `ai-netguard --self-test`（`windows/internal/cli/selftest.go`）与 macOS `--self-test`（`SelfTest.swift`）覆盖同一组场景，命名前缀一致（`classifier:`、`dryRun:` …）。
3. 用户端文案两端同步修改（G005 同时扫描两端）。
4. Windows 特有：WebView2 UI 线程、NSIS 静默升级、注册表 / Program Files 之外的安装路径（L-106）。

## 守护测试
- 两端测试文件成对出现；PR 只改一端行为时，另一端必须有对应条目或明确说明。

## 已知失败模式
- 一端修了另一端没修（例如 `172.16.12.40` 演练地址在两端各一份）。
- 测试依赖真实时钟（`4baf0a7`，L-105）。
