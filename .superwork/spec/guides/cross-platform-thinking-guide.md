# 平台与工具链

- [SwiftPM 清单](../../../Package.swift) 声明 Swift tools 5.9 和 macOS 14 部署目标。调用较新系统 API 时沿用现有的可用性检查和回退路径。
- 打包检查可按 CI 执行 `bash scripts/bundle.sh --arch arm64` 和 `bash scripts/bundle.sh --arch x86_64`。脚本会校验本地化和应用体积，并写入 `dist/`。见 [打包脚本](../../../scripts/bundle.sh)。
- Developer ID 签名与公证使用独立的发布流程。见 [发版文档](../../../docs/RELEASING.md)。
