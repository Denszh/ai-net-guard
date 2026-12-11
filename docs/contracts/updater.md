# 契约：应用内更新 (UpdateManager / windows updater)

## 不变量
1. 更新源为 GitHub Releases；请求带自定义 `User-Agent`；403 / 限流时有备用路径（L-111）。
2. 下载包必须校验 SHA-256 后才安装；Windows 走静默 NSIS 升级，升级器启动必须回到 UI 线程（`b2b5f61`）。
3. 内置更新清单（`UpdateManager.swift` 与 `windows/internal/updater/updater.go`）是**用户端文案**，受 `COPYWRITING_GUIDELINES.md` 与 G005 约束；两端同一版本的条目必须一致。
4. 更新清单只写用户可感知的「新功能 / 改进 / 修复」，不写 CI、重构、测试。

## 守护测试
- `SelfTest.runUpdaterTests`；Windows `updater_test.go`；G005 / G007。

## 已知失败模式
- 文案混入元描述（L-102）。
- 版本号半截 bump（L-103）。
