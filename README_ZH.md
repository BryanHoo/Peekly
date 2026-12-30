<div align="center">

<img src="docs/peekly-icon.png" width="96" alt="Peekly 图标">

# Peekly

**约 3 MB 的纯原生 Swift 截图与翻译工具（零第三方依赖）**

**≈ Snipaste 截图贴图 + Bob 划词与原位翻译 + 双向长截图、录屏标注与离线识字**<br/>
经典 / 磨砂 / macOS 26–27 原生液态玻璃 · 0% 闲置 CPU · 截图默认不出本机 · 源码公开，个人免费

<p>
  <a href="https://github.com/BryanHoo/Peekly/releases"><img alt="Release" src="https://img.shields.io/github/v/release/BryanHoo/Peekly?style=flat-square&label=release&color=0C6EF3"></a>
  <a href="https://github.com/BryanHoo/Peekly/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/BryanHoo/Peekly/ci.yml?style=flat-square&label=CI"></a>
  <a href="#和常见截图工具比较"><img alt="Swift 0 Deps" src="https://img.shields.io/badge/Swift-0_Deps-F05138?style=flat-square&logo=swift&logoColor=white"></a>
  <a href="#和常见截图工具比较"><img alt="体积约 3 MB" src="https://img.shields.io/badge/size-~3_MB-16A34A?style=flat-square"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-PolyForm_Noncommercial-D97706?style=flat-square"></a>
  <a href="https://linux.do/"><img alt="LINUX DO" src="https://img.shields.io/badge/LINUX_DO-Community-1677FF?style=flat-square"></a>
</p>

[**GitHub**](https://github.com/BryanHoo/Peekly) · [**⬇️ 快速安装**](#快速安装) · [功能对比](#和常见截图工具比较) · [产品全览](#操作实录) · [核心功能](#核心功能) · [常见问题](#常见问题) · [English](README.md)

</div>

<br/>

[![按 ⌥A 精准吸附代码与诊断面板，快速红框箭头标注、一键离线打码 API Key 与邮箱、原位离线翻译报错，复制后在终端按 ⌘V 直接贴出 PNG 文件路径](docs/showcase/hero.gif)](docs/showcase/README.md)

<p align="center"><sub>8 秒一镜到底：<code>⌥A</code> 智能吸附面板 → 标注 → 本机一键打码 API Key 与邮箱 → 原位离线翻译报错 → 终端按 <code>⌘V</code> 直接贴出 PNG 路径供 Claude Code / Codex 读取（聊天与文档里自动贴原图）。</sub></p>

<a id="快速安装"></a>
## 快速安装

适用于运行 macOS 14 或更新版本的 Apple 芯片 Mac。下载 ZIP 后解压，将 **Peekly.app** 拖入「应用程序」。[下载最新版](https://github.com/BryanHoo/Peekly/releases/latest) · [更新日志](CHANGELOG.md)

Peekly 0.6.0 支持测试并启用无需 API 密钥的自定义翻译接口。[发布说明](docs/releases/v0.6.0.md)

从源码安装时，先安装 Xcode 命令行工具（`xcode-select --install`），再运行以下命令。

```bash
git clone https://github.com/BryanHoo/Peekly.git
cd Peekly
bash scripts/install.sh --rebuild
```

若 MSnip 正在运行，请先退出。详见[升级与权限说明](#安装)。

<a id="和常见截图工具比较"></a>
## 功能与性能对比

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/footprint-zh-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/footprint-zh-light.svg" />
  <img src="docs/showcase/footprint-zh-light.svg" width="100%" alt="Peekly 约 3 MB 体积对比、内部文件占比与常驻性能实测" />
</picture>

只调用 macOS 自带框架（AppKit、ScreenCaptureKit、Vision、VideoToolbox、Accelerate、Translation），不打包 Electron、Qt、ONNX 或 `ffmpeg`。刚启动约 15 MB 内存（日常截图后约 23 MB，闲置 0% CPU，0 泄漏）；离线 Vision 识字与扫码跑在独立子进程里，闲置 25 秒自动退出把内存全部还给系统（[完整内存实测](docs/MEMORY_ZH.md)）。

| | macOS 自带 | Shottr | Snipaste | CleanShot X | PixPin | **Peekly** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **价格** | 免费 | 免费 / $12 | 免费 / Pro $8.99 起 | $35（含 1 年更新） | 免费 / 会员 ¥80/年 | **个人免费** |
| **体积与技术栈** | 系统内置 | ~2–3 MB · Swift | ~37 MB · Qt | ~70 MB · Swift | ~280 MB · Qt / ONNX | **约 3 MB · 原生 Swift（0 依赖）** |
| **待机与识字内存** | 系统托管 | 系统 Vision | 内置模型 | 含云服务 · Vision | 内置 ONNX | **启动 15 MB · 截图后 23 MB · 0% CPU · 识字 25s 释放** |
| **滚动长截图** | — | ✓ | — | ✓ 纵 + 横 | ✓ | **✓ 纵 + 横（双向拼接）** |
| **录屏** | ✓ 视频 | — | — | ✓ 视频 + GIF | ✓ 视频 + GIF | **✓ H.264 MP4 + LZ4 GIF，边录边画与裁剪** |
| **文字识别（OCR）** | 用「预览」打开后可用 | ✓ | ✓ Pro | ✓ | ✓ | **✓ 离线，支持表格转 Markdown / 云与视觉模型** |
| **二维码 / 条码** | — | ✓ | — | — | ✓ | **✓ 同屏多码气泡 + Wi-Fi 密码提取** |
| **截图与划词翻译** | 用「预览」打开后可用 | — | — | — | ✓ 会员（截图） | **✓ 离线原位 / 双栏 / 划词 / 多引擎并行 / 回填** |
| **公式转 LaTeX** | — | — | — | — | ✓ 会员 | **✓ 离线基础 + 云与视觉模型** |
| **自动识别并打码** | — | — | — | — | ✓ | **✓ 本机离线一键打码** |
| **终端粘贴图片路径** | — | — | — | — | — | **✓** |

<sub>整理自 2026 年 12 月各官网与公开安装包（按原价），「—」表示未提及或不支持。</sub>

<a id="操作实录"></a>
## 产品全览

<a href="docs/showcase/README.md"><img src="docs/showcase/bento-zh.png" width="100%" alt="Peekly 产品全览：截图原位覆盖翻译、划词与多引擎并行对照、双向滚动长截图、同屏多二维码与快捷水印" /></a>

<p align="center"><sub><a href="docs/showcase/README.md">完整双语实录图库</a></sub></p>

<details>
<summary><b>展开各项交互动图实录（14 组：原位翻译 · 输入框直译 · 贴图 · 长截图 · 录屏 · 表格 OCR · 公式 · 暂存架拼图）</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="原位翻译"></a>
      <b>截图原位翻译</b><br/>
      <sub>框住外文按 <code>Y</code>，Apple 离线译文自动匹配原底色覆盖在原位，按住对比原文；按 <code>⌥Y</code> 切到<a href="docs/showcase/translate-side-by-side.gif">双栏对照</a>。</sub><br/><br/>
      <a href="docs/showcase/translate-in-place.gif"><img src="docs/showcase/translate-in-place.gif" width="100%" alt="截图原位覆盖翻译"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="输入框原地翻译"></a>
      <b>输入框原地翻译并替换</b><br/>
      <sub>在 GitHub、Slack 或邮件输入框写完中文按 <code>⌥⇧X</code>，零弹窗原地替换成英文，保留 <code>⌘Z</code> 撤回。</sub><br/><br/>
      <a href="docs/showcase/input-translate-replace.gif"><img src="docs/showcase/input-translate-replace.gif" width="100%" alt="输入框原地翻译替换"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="划词翻译"></a><a id="文档划词"></a>
      <b>网页划词悬浮译标</b><br/>
      <sub>拖选句子光标旁自动浮出译标，点击即读离线译文并支持 <code>⌥↩</code> 回填。<a href="#selection-button-help">没看到译标？</a></sub><br/><br/>
      <a href="docs/showcase/selection-translate-browser.gif"><img src="docs/showcase/selection-translate-browser.gif" width="100%" alt="网页划词悬浮译标"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多引擎并行翻译"></a>
      <b>多引擎并行对照与润色</b><br/>
      <sub>并排对比 Apple 离线（38 ms）与大模型译文，支持固定窗位、拖拽排序、会话缓存与润色/纠错/解释。</sub><br/><br/>
      <a href="docs/showcase/stills/parallel-translate.png"><img src="docs/showcase/stills/parallel-translate.png" width="100%" alt="多引擎并行对照翻译"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="桌面贴图"></a>
      <b>桌面悬浮贴图（实况划词 + 二次修改）</b><br/>
      <sub>按 <code>P</code> 置顶贴图：直接划选复制图内文字、点 <code>✎</code> 原位二次标注、滚轮缩放、穿透与 <code>⌘</code> 拖出 PNG。</sub><br/><br/>
      <a href="docs/showcase/pin-window.gif"><img src="docs/showcase/pin-window.gif" width="100%" alt="桌面悬浮贴图"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="滚动长截图"></a>
      <b>双向滚动长截图</b><br/>
      <sub>按 <code>⌥F</code> 框选，支持纵横双向拼接与自动滚动随时手动接管。<a href="docs/showcase/outputs/trail-log.png">查看完整长图</a></sub><br/><br/>
      <a href="docs/showcase/scrolling-capture.gif"><img src="docs/showcase/scrolling-capture.gif" width="100%" alt="双向滚动长截图"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="边录边画"></a><a id="录屏与裁剪"></a>
      <b>录屏实时标注与无损裁剪</b><br/>
      <sub>硬件 H.264 MP4 与 LZ4 GIF，支持 8 种边录边画工具（常驻或 2.6s 渐隐）与首尾裁剪。<a href="docs/showcase/record-and-trim.gif">裁剪演示</a></sub><br/><br/>
      <a href="docs/showcase/recording-ink.gif"><img src="docs/showcase/recording-ink.gif" width="100%" alt="录屏边录边画"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="顶部暂存架"></a><a id="从菜单栏打开暂存架"></a><a id="多图拼接"></a>
      <b>顶部暂存架与多图拼图</b><br/>
      <sub>碰顶边滑出暂存架（自动避让刘海/灵动岛），<code>⌘</code> 多选一键进拼图工作台。<a href="docs/showcase/collage.gif">拼图演示</a></sub><br/><br/>
      <a href="docs/showcase/top-shelf.gif"><img src="docs/showcase/top-shelf.gif" width="100%" alt="顶部暂存架与拼图"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="一键打码"></a>
      <b>本机一键隐私打码</b><br/>
      <sub>本机自动识别并遮住 API Key、邮箱、手机号与卡号，保留变量名清晰可读（<code>⌘Z</code> 撤回）。</sub><br/><br/>
      <a href="docs/showcase/stills/redaction.png"><img src="docs/showcase/stills/redaction.png" width="100%" alt="一键隐私打码"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="多码识别与水印"></a>
      <b>多码识别与快捷水印</b><br/>
      <sub>同屏识别多张二维码各自浮出气泡，支持提取 Wi-Fi 密码、调圆角与平铺/角标水印。</sub><br/><br/>
      <a href="docs/showcase/stills/multi-qr-watermark.png"><img src="docs/showcase/stills/multi-qr-watermark.png" width="100%" alt="多码识别与水印"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="表格识字"></a>
      <b>表格识字转 Markdown</b><br/>
      <sub>框住表格按 <code>T</code> 离线识别，一键复制为保留行列结构的 Markdown 或 TSV。</sub><br/><br/>
      <a href="docs/showcase/table-ocr.gif"><img src="docs/showcase/table-ocr.gif" width="100%" alt="表格识字转 Markdown"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="公式识别"></a>
      <b>公式识别转 LaTeX</b><br/>
      <sub>框选公式按 <code>⇧T</code>，左原图、右实时渲染预览与 LaTeX 源码。</sub><br/><br/>
      <a href="docs/showcase/latex.gif"><img src="docs/showcase/latex.gif" width="100%" alt="公式转 LaTeX"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="多段落原位翻译"></a><a id="截图双栏翻译"></a>
      <b>多段落原位与双栏对照</b><br/>
      <sub>多段文档原位翻译并保留代码块不误译，或按 <code>⌥Y</code> 打开<a href="docs/showcase/translate-side-by-side.gif">双栏对照窗口</a>。</sub><br/><br/>
      <a href="docs/showcase/translate.gif"><img src="docs/showcase/translate.gif" width="100%" alt="多段落原位翻译"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="从菜单栏找回最近截图"></a><a id="菜单栏入口"></a>
      <b>菜单栏最近截图历史</b><br/>
      <sub>悬停菜单栏「最近截图」预览缩略图、时间与尺寸，单击直接复制回剪贴板。</sub><br/><br/>
      <a href="docs/showcase/menu-bar.gif"><img src="docs/showcase/menu-bar.gif" width="100%" alt="菜单栏最近截图"/></a>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>展开设置窗口预览（通用 · 快捷键 · 识字与翻译 · 模型与服务）</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="peekly-settings-general"></a>
      <b>通用</b> · 系统权限、外观与保存位置<br/><br/>
      <img src="docs/peekly-settings.png" width="100%" alt="通用设置"/>
    </td>
    <td width="50%" valign="top">
      <a id="peekly-settings-shortcuts"></a>
      <b>快捷键</b> · 预设、录键与冲突体检<br/><br/>
      <img src="docs/peekly-settings-shortcuts.png" width="100%" alt="快捷键设置"/>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="peekly-settings-ocr"></a>
      <b>识字与翻译</b> · 展示方式与窗口位置<br/><br/>
      <img src="docs/peekly-settings-ocr.png" width="100%" alt="识字与翻译设置"/>
    </td>
    <td width="50%" valign="top">
      <a id="peekly-settings-services"></a>
      <b>模型与服务</b> · Apple 离线、大模型与云接口<br/><br/>
      <img src="docs/peekly-settings-services.png" width="100%" alt="模型与服务设置"/>
    </td>
  </tr>
</table>
</details>

<a id="核心功能"></a>
## 核心功能

- **终端智能粘贴图片路径**：复制截图后，在 Claude Code、Codex、Cursor、Ghostty、iTerm2 及编辑器内置终端按 `⌘V` 自动贴出临时 PNG 路径；在微信、飞书、浏览器与访达中正常粘贴图片或文件。
- **智能截图、12 种标注与一键打码**：控件/窗口/区域精准吸附（`⌥A`）、带透明阴影的单窗抓拍（`⇧↩`）、1–60 秒延时（`⌥W`）、圆角（`B`）与快捷水印（`J`）；12 种可二次编辑标注工具与 100 步撤销，并支持本机离线一键遮盖 API Key、邮箱、手机号与卡号。
- **原位、划词与多引擎翻译**：截图按 `Y` 原位覆盖译文，输入框写完母语按 `⌥⇧X` 零弹窗原地替换；划词小窗（`⌥X` / 悬浮译标）支持**固定窗位记忆**、**多引擎拖拽排序**、切换「翻译 / 润色 / 纠错 / 解释」会话缓存、系统词典与神经语音朗读；支持 Apple 离线翻译（macOS 15+）、免 Key Google、DeepL、百度、腾讯、有道以及 OpenAI / Anthropic / Gemini / Ollama 大模型。
- **双向滚动长截图（`⌥F`）**：统一页面画布支持上下/左右双向拼接与折返续拼，滚前可调选区、自动借用同窗上下文、触控板回弹自动裁齐，自动滚动时随时可手动滚轮接管。
- **边录边画录屏（`⌥R`）**：硬件 H.264 60fps MP4（支持系统内录声与麦克风旁白）与 LZ4 磁盘流式长 GIF，内置 8 种实时标注工具（常驻或 2.6 秒激光渐隐）、点击波纹、按键角标与无损首尾裁剪。
- **贴图、暂存架、拼图与离线 OCR / LaTeX**：置顶贴图（`P`）支持实况文本直接划词、原位二次标注与 `⌘` 拖出 PNG；刘海/灵动岛避让顶部暂存架（`⌥Q`）与多图拼图工作台；Apple 离线识字（表格一键转 Markdown）、同屏多二维码提取与公式转 LaTeX 实时预览。
- **纯原生体验**：支持经典 / 磨砂 / macOS 26–27 原生液态玻璃三档外观、可隐藏菜单栏图标、4 套快捷键预设与冲突扫描接管，提供简体中文 / 繁體中文 / English 三语界面。

<a id="安装"></a>
## 直接下载与系统权限

**从旧版升级**　Peekly 的应用标识已从 `top.xy.msnip` 改为 `com.bryanhoo.Peekly`。请退出旧版后手动安装一次，旧版更新器无法安装新标识的应用。首次打开请按系统提示重新授权，并检查登录项，避免同时启动旧版。

**本地数据**　配置和暂存架数据保存在 `~/Library/Application Support/Peekly/` 下的 JSON 文件中，截图历史和日志分别存放在该目录的 `History/` 和 `Logs/` 子目录。旧目录中的数据原样保留，不会自动迁移。原先保存在旧位置的设置和密钥需要重新配置。

前往 [GitHub Releases](https://github.com/BryanHoo/Peekly/releases) 下载适用于 Apple 芯片（M1 及以上）的 `Peekly-v*-macOS-arm64.zip`。

安装包已使用 Developer ID 签名并通过 Apple 公证，解压后拖入「应用程序」即可打开。后续可在应用内一键下载、校验签名并自动重启升级。启动时发现新版本会弹窗提醒。选择「稍后提醒」会在下次启动时再次提示，选择「忽略此版本」后仍可从菜单或设置手动更新，下一版发布时恢复提醒。

> [!IMPORTANT]
> 官方安装包通过 GitHub Releases 发布。Peekly 对个人免费，如在别处付费购买请申请退款。

**系统与权限**：支持 macOS 14 Sonoma 及以上（Apple 离线翻译需 macOS 15+）。仅**屏幕录制**为必需权限；**辅助功能**为可选（开启后支持控件级吸附、长截图自动滚动、网页划词悬浮译标、译文原地回填、终端识别与冲突热键接管）。

<a id="常见问题"></a>
## 常见问题

<details>
<summary><strong>升级后需要重新授予权限吗？</strong></summary>

从旧版 ad-hoc 签名包切换到 Developer ID 签名版后，若系统提示，请重新授予屏幕录制和辅助功能权限。若经常从源码重编，先运行一次 `bash scripts/setup-cert.sh` 生成本机固定证书，之后 `bash scripts/install.sh --rebuild` 升级均可复用该证书。

</details>

<a id="selection-button-help"></a>
<details>
<summary><strong>为什么有些网页或应用选了字，悬浮译标却没出现？</strong></summary>

1. 在系统「隐私与安全性 › 辅助功能」中允许 Peekly，并在「设置 › 识字与翻译」开启「选中文字后显示悬浮译标」。
2. 用鼠标拖选文字或双击选词后松开。
3. 默认只通过辅助功能读取选区，或读取终端本次选中时自动复制的文字。密码框会跳过。
4. 未出现译标时，保持选中并按 `⌥X`，或从菜单栏打开「划词 / 文本翻译」。如果通过该应用的「拷贝」菜单取得文字并成功还原剪贴板，小窗左下角会显示「增强划词…」。
5. 选择「读不到选区时允许临时复制」只对当前来源应用生效。剪贴板管理器可能记录临时复制的内容。可在同一入口选「仅读取选区」撤销授权。图片或扫描件请使用 `⌥D` 框选翻译。

</details>

<details>
<summary><strong>自定义大模型接口不需要 API Key，怎么启用？</strong></summary>

在「设置 › 模型与服务」填写接口地址和模型名，留空 API Key。若显示「待验证」，点击「测试并启用」。Peekly 会向该接口发送固定示例句，收到有效译文后才切换服务。修改地址、协议、模型或请求头后需重新验证。

</details>

<details>
<summary><strong>会联网、上传截图或收集数据吗？</strong></summary>

无账号、无埋点，截图默认不出本机。仅在三种情况下联网：① 主动使用你配置的在线翻译（含内置免 Key Google 翻译）、OCR 或公式接口；② 打开公式窗口时从 jsDelivr 加载固定版本、带完整性校验的 KaTeX 脚本（不上传公式，离线回退 MathML）；③ 启动或手动检查时向 GitHub 查询最新正式版，打开设置和菜单栏时共用 10 分钟的静默刷新间隔（复用 ETag，待机零轮询）。本机 `~/Library/Application Support/Peekly/Logs` 日志（约 1 MB 以内，不含截图/文本/密钥）仅在你点击「复制诊断信息」时才会导出。

</details>

<details>
<summary><strong>已经装了 Snipaste / PixPin 等截图工具，会冲突吗？</strong></summary>

在「设置 › 快捷键」里点冲突体检即可查看占用并让 Peekly 优先接管，也可切换 4 套内置预设或自定义录键。

</details>

<details>
<summary><strong>为什么只有约 3 MB？为什么活动监视器里内存比 15 MB 高？</strong></summary>

Peekly 只调用 macOS 自带框架，编译启用 `-Osize`、LLVM Outliner 与符号裁剪，图标约 40 KB，多语 LZMA 词表共约 45 KB（CI 强制校验体积红线）。刚启动约 15 MB，首次打开各类界面时系统会建立字体、图标和色彩缓存（日常截图后约 23 MB，用过全部功能后实测 51–62 MB，重复使用不涨，0 泄漏）。详见 [内存实测](docs/MEMORY_ZH.md)。

</details>

<details>
<summary><strong>可以商用吗？为什么不是 MIT？</strong></summary>

采用 [PolyForm Noncommercial 1.0.0](LICENSE) 协议：源码公开，个人学习、研究和非商业使用免费；不允许未经授权的商业售卖、换皮分发或集成到付费产品。需要商业授权请通过 [GitHub Issues](https://github.com/BryanHoo/Peekly/issues) 联系。

</details>

<details>
<summary><strong>自动化调用、架构与性能指标（Raycast / URL Scheme / 源码开发）</strong></summary>

#### URL Scheme 与命令行唤起

支持 Raycast、Alfred、快捷指令与脚本调用（外部触发截图始终弹出交互确认界面）：

```bash
open "peekly://capture"     # 也支持 translate、ocr、silent-ocr、shelf、long、record、pin、settings
# 或运行 /Applications/Peekly.app/Contents/MacOS/Peekly --enter=ocr
```

#### 构建与架构

零第三方依赖：核心算法位于 `MSnipCore`（独立可测），AppKit 接入层位于 `Sources/MSnip`；CI 守门单文件 `≤ 800` 行并运行 **3,580+ 项单测断言**。

```bash
swift build                          # 编译检查
swift run MSnipTests                 # 运行全部单元测试
bash scripts/bundle.sh               # 打包 Apple 芯片版（arm64）
```

| 项目 | 数值 | 说明 |
| :--- | :--- | :--- |
| Apple 芯片版（`arm64`） | 约 3 MB（Zip 约 1.9 MB） | 约 96% 为裁剪后 Mach-O；CI 校验体积红线 |
| 资源文件 | 图标约 40 KB · LZMA 译文约 45 KB | 程序生成矢量图标 + 索引压缩多语词表 |
| 启动 / 日常内存与 CPU | 15 MB / 约 23 MB / 0.0% 待机 CPU | 全功能后 51–62 MB，`leaks` 0 泄漏，识字子进程 25s 退出释放 |
| 覆盖层刷新率 | 跟随显示器 | ProMotion 最高 120Hz |

</details>

## 反馈、鸣谢与许可协议

- 遇到问题或有建议欢迎 [提 Issue](https://github.com/BryanHoo/Peekly/issues)（附上「设置 › 通用 › 复制诊断信息」便于定位）。
- 感谢 [LINUX DO](https://linux.do/) 社区各位佬友的反馈与建议，也感谢 macOS 效率工具生态中众多优秀作品的启发。
- **许可协议**：采用 [PolyForm Noncommercial License 1.0.0](LICENSE)（SPDX：`PolyForm-Noncommercial-1.0.0`，源码公开）——允许个人、研究与非商业免费使用与保留声明的非商业分享；未经书面授权禁止商用、售卖、换皮分发或集成到付费产品。
