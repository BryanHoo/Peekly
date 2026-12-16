# 共享层验证清单

- 用 `swift run MSnipTests` 执行断言套件。新增核心行为用对应的 `*Tests.swift` 覆盖，并从 [测试入口](../../../Sources/MSnipTests/main.swift) 调用。
- 长截图算法改动优先复用现有拼接与布局回归。修改回放判定器时可执行 `swift run -c release Replay --self-test`。完整网页回放使用仓库外的录制素材，步骤见 [长截图维护与复测](../../../docs/LONGSHOT_REFACTOR_HANDOFF.md)。
- 修改本地化键、格式参数或回退时查阅 [LocalizationTests.swift](../../../Sources/MSnipTests/LocalizationTests.swift)。发布包的压缩词表由 [打包脚本](../../../scripts/bundle.sh) 单独生成和校验。
