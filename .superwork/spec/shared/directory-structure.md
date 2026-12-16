# 目录与目标

| SwiftPM 目标 | 路径 | 职责 |
| --- | --- | --- |
| `MSnip` | [Sources/MSnip](../../../Sources/MSnip) | AppKit 应用、系统接入和会话 |
| `MSnipCore` | [Sources/MSnipCore](../../../Sources/MSnipCore) | 共享模型、标注、拼接、本地化和媒体处理 |
| `MSnipTests` | [Sources/MSnipTests](../../../Sources/MSnipTests) | 使用 `MSnipCore` 的可执行断言套件 |
| `Replay` | [scripts/longshot-replay](../../../scripts/longshot-replay) | 使用 `MSnipCore` 的长截图回放和像素比对工具 |

应用、测试和回放都依赖核心库。打包资源位于 [Resources](../../../Resources)。
