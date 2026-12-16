# Peekly 项目规范

Peekly 是 macOS 14 及以上的原生菜单栏应用。仓库根目录只有一个 SwiftPM 包 `MSnip`，[Package.swift](../../../Package.swift) 声明了应用、核心库、测试和回放目标。

| 范围 | 规范 |
| --- | --- |
| AppKit 界面、系统权限和会话 | [应用层](../frontend/index.md) |
| 图像与媒体算法、共享模型、测试和回放 | [共享层](../shared/index.md) |
| 复用现有实现 | [代码复用](code-reuse-thinking-guide.md) |
| 应用与核心库间的契约 | [跨层契约](cross-layer-thinking-guide.md) |
| macOS、构建和分发 | [平台与工具链](cross-platform-thinking-guide.md) |

从仓库根目录执行 `swift build` 和 `swift run MSnipTests`。CI 还检查 `Sources/` 下每个 Swift 文件最多 800 行，并分别打包 Apple 芯片和 Intel 版本。见 [CI 配置](../../../.github/workflows/ci.yml)。
