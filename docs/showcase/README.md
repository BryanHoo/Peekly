# Peekly 操作实录 · Peekly in action

部分早期录屏仍可看到上游应用的界面与示例数据。 Some earlier recordings show the upstream app and its sample data.

## 吸附、标注、打码、翻译并直投终端 · Snap, annotate, redact, translate & paste into Terminal

按 **⌥A** 依次精准吸附代码块、`.env.local` 与报错卡并单击锁定整个诊断面板；快速画红框加箭头，点击「一键隐码」离线遮盖 API Key 与邮箱（保留变量名），点击「原位翻译」用 Apple 离线翻译就地译出报错内容，复制后在终端按 **⌘V** 直接贴出 PNG 文件路径供 `claude` 读取。

Press **⌥A** to snap across the code editor, `.env.local`, and error cards, then lock the diagnostics panel in one click. Mark the error with a box and arrow, click **Auto Redact** to mask the API key and email offline while keeping variable names readable, translate the error in place with Apple offline translation, copy, and press **⌘V** in Terminal to paste the PNG path directly into `claude`.

![精准吸附、快速标注、一键离线打码 Key、原位离线翻译并直投终端粘贴 PNG 路径 / Smart snap, fast markup, offline key redaction, in-place translation, and Terminal PNG path paste](hero.gif)

[中文首图](hero.png) · [English GIF](hero-en.gif) · [English screenshot](hero-en.png)

## 同屏多码识别与快捷水印 · Multi-QR & Quick Watermark

框选同时命中 GitHub 仓库与 Studio5G Wi-Fi 两张二维码，每张码正上方各自浮出 Apple 实况文本风格的极简微气泡（直达链接、一键复制 Wi-Fi 密码）；右侧三联胶囊实时开启圆角与平铺水印。

Select an area containing multiple QR codes to highlight each code in place with its own centered concentric micro-pill (open links directly or copy Wi-Fi passwords), while applying rounded corners and a live tiled watermark from the compact 3-button right pill.

[![同屏识别两张二维码并在每张码正上方浮出独立微气泡，右侧三联胶囊开启圆角与平铺水印 / Two QR codes detected simultaneously with centered micro-pills above each code and live tiled watermark](stills/multi-qr-watermark.png)](stills/multi-qr-watermark.png)

[English screenshot · Multi-QR & Quick Watermark](stills/multi-qr-watermark-en.png)

## 划词与截图翻译 · Selection and screenshot translation

这组步道指南实录使用 Apple 离线翻译。网页用 Chrome，文档用 macOS「文本编辑」。可以在两种应用里拖选一句话，松开鼠标，点光标旁的译标读译文。

These recordings use Apple offline translation. In Chrome or TextEdit, drag across a sentence and click the button that appears beside the pointer. The two TextEdit recordings show the same trail note translated in opposite directions.

![在 Chrome 拖选英文并点击译标，显示完整中文译文 / Select an English sentence in Chrome and click the floating button to read it in Chinese](selection-translate-browser.webp)

| 操作 / Workflow | 中文界面 · English → 中文 | English UI · 中文 → English |
| --- | --- | --- |
| 在文本编辑中划词，点击译标 / Translate selected text in TextEdit | [划词翻译](selection-translate.webp) | [Selection translation](selection-translate-en.webp) |
| 焦点输入框内按 **⌥⇧X**，零弹窗离线翻译并原地替换原文（保留 `⌘Z` 撤回） / Press **⌥⇧X** inside any focused input to translate & replace in place | [输入框原地替换](input-translate-replace.gif) | [Input translate & replace](input-translate-replace-en.gif) |
| 截图框选后按 **Y**，原位覆盖离线译文并按住对比原文 / Translate in place with **Y**, hold to compare | [原位翻译](translate-in-place.gif) | [In-place translation](translate-in-place-en.gif) |
| 截图框选后按 **⌥Y**，核对左边的原图与右边的原文、译文 / Compare the screenshot, recognized text and translation | [双栏对照](translate-side-by-side.gif) | [Side-by-side translation](translate-side-by-side-en.gif) |
| 多引擎并行对照（Apple 离线 + DeepSeek）与润色 / 纠错 / 解释 / Parallel multi-engine comparison & LLM polish/fix/explain | [并行对照](stills/parallel-translate.png) | [Parallel comparison](stills/parallel-translate-en.png) |
| 截完按 **P** 钉在桌面，直接划选复制图内文字，点顶部外侧浮条 `✎` 原位二次标注 / Pin above all windows with **P**, copy text via Live Text, and click `✎` to annotate in place | [桌面贴图](pin-window.gif) | [Pin to desktop](pin-window-en.gif) |

[下载 7 段独立 MP4 素材 / Download all 7 clips as individual MP4s (ZIP)](outputs/translation-clips.zip?raw=true)

截图演示从区域截图（默认 **⌥A**）开始。**Y** 使用「识字与翻译」里选的截图展示方式，**⌥Y** 临时切到另一种。初始设置是原位翻译。[悬浮译标设置与排查](../../README_ZH.md#selection-button-help)

Both screenshot workflows start with Capture Area (default **⌥A**). **Y** uses the screenshot display chosen in OCR & Translate, initially **In Place**. **⌥Y** switches to the other view for that capture. [Floating button settings and troubleshooting](../../README.md#selection-button-help)

## 从菜单栏到沿岸图册 · From the menu bar to a coastal atlas

暂存架与多图拼接已使用新版界面完整重录（侧栏按布局、样式、角标与水印、导出分组），四张沿岸地图从顶边暂存架多选直接进入拼图工作台并导出成品图册。

The Shelf and Collage clips are freshly recorded on the latest grouped-sidebar UI, following four coastal map cards from top-edge Shelf multi-select straight into Collage Studio and final export.

| 操作 / Workflow | 中文界面 | English UI | 成品 / Result |
| --- | --- | --- | --- |
| 从「划词 / 文本翻译」移到「最近截图」，查看缩略图 / Move from Translate Text / Selection to Recent Screenshots to see thumbnails | [菜单栏与最近截图](menu-bar.webp) | [Menu bar and recent screenshots](menu-bar-en.webp) | — |
| 鼠标碰顶滑出暂存架，按 ⌘ 依次点选四张图并打开拼图 / Slide down the Shelf from the top edge, ⌘-click four maps and open Collage Studio | [暂存架](top-shelf.gif) | [Top Shelf](top-shelf-en.gif) | — |
| 从横排切到 2×2 网格，套用渐变底色、序号角标与水印并复制 / Switch from a row to a 2×2 grid with gradient, step badges, watermark and copy | [多图拼接](collage.gif) | [Image collage](collage-en.gif) | [中文 PNG](outputs/coast-atlas.png) · [English PNG](outputs/coast-atlas-en.png) |

## 录屏测试卡 · Recording test card

解压测试页，用浏览器打开 `recording-test.html`。点「铜橙」和「靛蓝」切换色卡，录制时用画笔圈住色值。右上角可以切换中英文。[下载离线测试页 / Download the offline test page (ZIP)](recording-test.zip?raw=true) · [HTML 源文件 / HTML source](recording-test.html)

Open the HTML file in a browser and choose **English**. Record the change from Moss to Copper to Indigo, then use the recording pen to circle the hex code.

| 操作 / Workflow | 中文界面 | English UI |
| --- | --- | --- |
| 切换色卡，裁剪录屏首尾 / Switch swatches and trim both ends | [录制与裁剪](record-and-trim.webp) | [Record and trim](record-and-trim-en.webp) |
| 按住 ⇧ 圈出色值，回放成片 / Hold ⇧ to circle the hex code, then watch the export | [边录边画](recording-ink.webp) | [Draw while recording](recording-ink-en.webp) |
| 裁好的成片 / Trimmed export (8 s) | [中文 MP4](outputs/swatch-recording.mp4?raw=true) | [English MP4](outputs/swatch-recording-en.mp4?raw=true) |

![用录屏画笔圈出靛蓝的色值，再回放导出的 MP4 / Circle the Indigo hex code and see the stroke in the exported MP4](recording-ink.webp)

<a id="截图翻译--translate-in-place"></a>

## 多段落原位翻译 · Translate an API guide in place

框选 Shop API 的「List orders」标题，以及介绍订单排序和游标分页的两段正文。按 **Y**，Apple 离线翻译在原位显示中文。按住鼠标读原文，松开回到译文。下方的 `GET /v1/orders` 请求示例留在选区外。

Select the heading and both paragraphs in the Shop API guide, then press **Y**. Hold the mouse button to compare the translation with the original. In the Chinese-to-English clip, the English text expands into the space to the right of the source column.

![框选订单列表文档并按住对照原文 / Translate the List orders guide and hold to compare](translate.gif)

[反向翻译 · Chinese → English](translate-en.gif)

## 公式识别 · Copy an equation as LaTeX

框选机器学习笔记中的 softmax 公式，按 **⇧T** 交给视觉大模型识别。在结果窗对照左侧原图和右侧预览，核对分式、求和上下限与下标，再点「复制」取得带 `$$` 的 LaTeX 源码。

Select the softmax equation and press **⇧T** to recognize it with a vision model. Check the fraction, summation limits and subscripts against the original, then copy the LaTeX with its display-math delimiters.

![视觉大模型识别 softmax 公式，核对预览并复制源码 / Recognize the softmax equation, check its preview and copy the LaTeX](latex.gif)

[English UI · Softmax to LaTeX](latex-en.gif)

## 一键打码 · Redact a configuration file

在终端运行 `cat .env`，框选输出并点击「一键隐码」。密钥、邮箱和手机号三处都被遮住，变量名仍可读。开发者场景中的配置、代码和文档均为虚构示例。

One click masks the demo API key, email address and phone number while keeping their variable names readable. All developer examples use fictional data.

[![终端配置中三项敏感值已遮盖 / Three sensitive values masked in a terminal](stills/redaction.png)](stills/redaction.png)

[English screenshot · Redacted terminal](stills/redaction-en.png)

## 更多操作 · More workflows

![框选表格按 T 离线识字并一键复制 Markdown 表格 / Select a table and press T for offline OCR with one-click Copy Table](table-ocr.gif)

[English UI · Copy Table](table-ocr-en.gif) · [粘贴后的表格](outputs/field-notes.md) · [English Markdown result](outputs/field-notes-en.md)

![滚过 18 个站点，右侧预览逐步变长，最后显示导出的长图 / Live stitching through 18 stations and the exported PNG](scrolling-capture.webp)

[滚动拼接过程 / Live preview](stills/scroll-preview.png) · [完整长图 / Full stitched log](outputs/trail-log.png)

**北岭步道完整实录 · North Ridge tour (35 s)**

![北岭步道从截图标注到录屏裁剪 / Full North Ridge workflow from annotation to video trimming](north-ridge-tour.webp)

[下载 MP4 / Download MP4](tour.mp4?raw=true)

| 时间 / Time | 操作 / Workflow | 截图 / Still |
| --- | --- | --- |
| 0:06 | 将三站巡检表复制为 Markdown / Copy a survey table as Markdown | [表格识字 / Table OCR](stills/ocr-table.png) |
| 0:17 | 暂存架多选后送入拼图 / Select two captures on the Shelf | [暂存架 / Shelf](stills/shelf-selection.png) |
| 0:29 | 切换色卡、圈出色值并裁剪录屏 / Switch swatches, circle the hex code and trim the recording | [时间轴 / Timeline](stills/trim-timeline.png) |

[Project README](../../README.md) · [简体中文首页](../../README_ZH.md)
