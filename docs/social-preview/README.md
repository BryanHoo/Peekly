# 社交预览图 · Social preview

GitHub 仓库 Settings › General › Social preview 使用的图片（分享仓库链接时显示的卡片）。

- `social-preview.png`：可上传的成图，1280×640，需小于 1 MB。
- `social-preview.html`：源文件。首屏截图引用 `../showcase/hero-en.png`，图标引用 `../peekly-icon.png`。
- `translation-frame.png`：双栏翻译窗口，取自 `showcase/outputs/translation-clips.zip` 中 `en/03-screenshot-side-by-side.mp4` 第 7 秒，并裁去四周背景。

修改 HTML 后重新渲染：

```bash
cd docs/social-preview
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars \
  --window-size=1280,640 \
  --screenshot="$PWD/social-preview.png" "file://$PWD/social-preview.html"
```

渲染后到仓库设置页重新上传。
