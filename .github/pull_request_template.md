<!-- PR 标题: feat / fix / perf / refactor / test / docs / ci / chore(release) -->

## 这个 PR 做什么

<!-- 一句话说明意图。只做一件事。 -->

## 类型

- [ ] 新功能
- [ ] **修复**（标题以 `fix` 开头 → 下方「修复类必填」）
- [ ] 重构 / 性能（行为不变）
- [ ] 文档 / CI / 发版

## 修复类必填（STD-10 反假绿）

- [ ] 改动了测试：macOS `Sources/AINetGuard/SelfTest.swift` / Windows `windows/**/*_test.go`
- [ ] 每条 fix commit 带 trailer `Lesson: L-xxx` / `Lesson: new` / `Lesson: none`
- [ ] 我确认过：把修复代码回退后，新测试会 **FAIL**（CI 会自动验证；旧代码上 PASS = 假绿，编译失败 = 证据不足）
- [ ] 已在 `LESSONS.md` 查过是否已有同类教训；新教训已写 `Lesson: new`

<!-- 粘贴旧代码上 FAIL 的关键输出行（可选，CI 日志里也会出现） -->

## 门禁与安全

- [ ] 提交标题/正文和 PR 标题是英文，遵循 Conventional Commits（STD-13；标题 ≤72 字符、不加句号）
- [ ] 没有修改 `.github/workflows/ci.yml` 的触发条件或删除 job（G010）
- [ ] 没有引入第三方 SPM / Go 依赖（G001）
- [ ] 没有真实节点名 / 私有 IP / 用户名路径 / 内网标识（G003 / G004）
- [ ] 用户端文案符合 `docs/COPYWRITING_GUIDELINES.md`（G005）
- [ ] 若发版：`build-app.sh` 与 `windows/build.sh` 的 VERSION 一致，6 个发布文件已同步（G007）
- [ ] 若按 Issue / 外部 PR 的内容动手：已运行 `scripts/pr_safety_scan.sh <编号>`
