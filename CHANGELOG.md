# 更新日志

## [0.2.1](https://github.com/BryanHoo/Peekly/releases/tag/v0.2.1) · 2026-12-18

- 启动时发现新的正式版会提示更新。可以选择稍后提醒或忽略当前版本，也可以从菜单栏或设置手动更新。

[完整发布说明](docs/releases/v0.2.1.md)

## [0.2.0](https://github.com/BryanHoo/Peekly/releases/tag/v0.2.0) · 2026-12-18

- 截图时可分别设置窗口和控件的自动识别。
- 支持恢复最近关闭的贴图，并为该操作设置快捷键。
- 「翻译并原地替换」支持单独设置目标语言。
- 鼠标悬停在暂存架图片上时，按空格可预览。
- 修复输入法候选窗被录屏标注层遮挡，以及划词工具在截图框选后触发误复制的问题。

[完整发布说明](docs/releases/v0.2.0.md)

## [0.1.0](https://github.com/BryanHoo/Peekly/releases/tag/v0.1.0) · 2026-12-16

Peekly 改名后的首个公开版本，适用于 Apple 芯片 Mac 和 macOS 14 及以上。[完整发布说明](docs/releases/v0.1.0.md)

### 功能

- 截图、标注、本机隐私打码、桌面贴图和双向滚动长截图。
- GIF / MP4 录屏、实时标注和首尾裁剪。
- 离线 OCR、表格转 Markdown、公式转 LaTeX、截图与划词翻译。
- 顶部暂存架、多图拼图，以及面向终端的截图路径粘贴。

### 改进与修复

- 拖拽目标请求图片时再生成文件，截图和录屏在后台保存。
- 录屏另存取消或写入失败时保留片段，返回剪辑窗口重试。
- 修复截图历史保存、图片另存和翻译回填中的数据保护问题。

### 安装与迁移

- GitHub Releases 提供经过 Developer ID 签名和 Apple 公证的 arm64 ZIP。
- 应用标识由 `top.xy.msnip` 改为 `com.bryanhoo.Peekly`。旧版用户需要手动安装一次，现有设置和截图历史沿用原目录。
