# 跨层契约

- 应用层负责屏幕取景、窗口与会话，核心库负责帧定位和拼接。调整长截图时核对采集范围、定位范围和导出选区的坐标，以及横向输入在导出时的方向。见 [长截图维护与复测](../../../docs/LONGSHOT_REFACTOR_HANDOFF.md)。
- 修改共享接口时沿应用、`MSnipTests` 和 `Replay` 检查调用方。涉及存储时用旧数据核对默认值和解码兼容性，例如 [翻译配置](../../../Sources/MSnipCore/TranslationConfigStore.swift)。
