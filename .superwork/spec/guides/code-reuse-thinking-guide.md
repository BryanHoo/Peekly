# 代码复用

- 截图选区、快捷键和媒体导出已有共享实现。分别从 [GeometryAndSampling.swift](../../../Sources/MSnipCore/GeometryAndSampling.swift)、[ShortcutModels.swift](../../../Sources/MSnipCore/ShortcutModels.swift) 和 [ImageExportOptions.swift](../../../Sources/MSnipCore/ImageExportOptions.swift) 查起，再沿调用方核对坐标、默认值和错误处理。
- 应用内复制和保存走现有的 [ClipboardAndSave.swift](../../../Sources/MSnip/System/ClipboardAndSave.swift)。调整输出时一并核对用户入口使用的格式和数据。
- 界面字符串沿用 `L(...)` 和 `MSnipL10n.Key`。改键或占位符时核对英文与繁体资源、语言回退和打包校验。见 [本地化实现](../../../Sources/MSnipCore/Localization.swift)。
