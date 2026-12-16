# 更新日志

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
