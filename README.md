<div align="center">

<img src="docs/peekly-icon.png" width="96" alt="Peekly icon">

# Peekly

**A ~3 MB pure-native Swift alternative to CleanShot X & Shottr for macOS**

Screenshots & annotation · Desktop pins · Bidirectional scrolling · GIF / MP4 recording · Offline OCR & LaTeX · In-place & selection translation<br/>
Zero third-party dependencies · 0% idle CPU · Local-first privacy · Free for personal use

<p>
  <a href="https://github.com/BryanHoo/Peekly/releases"><img alt="Release" src="https://img.shields.io/github/v/release/BryanHoo/Peekly?style=flat-square&label=release&color=0C6EF3"></a>
  <a href="https://github.com/BryanHoo/Peekly/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/BryanHoo/Peekly/ci.yml?style=flat-square&label=CI"></a>
  <a href="#how-it-compares"><img alt="Swift 0 Deps" src="https://img.shields.io/badge/Swift-0_Deps-F05138?style=flat-square&logo=swift&logoColor=white"></a>
  <a href="#how-it-compares"><img alt="App Size ~3 MB" src="https://img.shields.io/badge/size-~3_MB-16A34A?style=flat-square"></a>
  <img alt="macOS 14+" src="https://img.shields.io/badge/macOS-14%2B-111827?style=flat-square&logo=apple&logoColor=white">
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-PolyForm_Noncommercial-D97706?style=flat-square"></a>
</p>

[**GitHub**](https://github.com/BryanHoo/Peekly) · [**⬇️ Install**](#quick-install) · [Compare](#how-it-compares) · [Overview](#see-it-in-action) · [Features](#features) · [FAQ](#faq) · [简体中文](README_ZH.md)

</div>

<br/>

[![Press ⌥A to snap accurately across editor panels, mark the error with a box and arrow, auto-redact API keys and email offline, translate in place, and paste the PNG file path straight into Terminal](docs/showcase/hero-en.gif)](docs/showcase/README.md)

<p align="center"><sub>8-second workflow: <code>⌥A</code> smart panel snap → markup → offline API key &amp; email redaction → in-place Apple offline translation → <code>⌘V</code> pastes the PNG path straight into Claude Code / Codex / Terminal (and the image in chat apps).</sub></p>

<a id="quick-install"></a>
## Quick Install

On an Apple silicon Mac running macOS 14 or later, download the ZIP, unzip it, and drag **Peekly.app** into Applications. [Download the latest release](https://github.com/BryanHoo/Peekly/releases/latest) · [Changelog](CHANGELOG.md)

Peekly 0.6.0 lets you test and enable custom translation endpoints that require no API key. [Release notes](docs/releases/v0.6.0.md)

To build from source, install Xcode Command Line Tools (`xcode-select --install`), then run the following commands.

```bash
git clone https://github.com/BryanHoo/Peekly.git
cd Peekly
bash scripts/install.sh --rebuild
```

If MSnip is running, quit it first. See [upgrade and permission instructions](#install).

<a id="how-it-compares"></a>
## How it compares

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/showcase/footprint-en-dark.svg" />
  <source media="(prefers-color-scheme: light)" srcset="docs/showcase/footprint-en-light.svg" />
  <img src="docs/showcase/footprint-en-light.svg" width="100%" alt="Peekly ~3 MB macOS app size comparison, bundle breakdown, and measured idle memory" />
</picture>

Built exclusively on Apple's built-in frameworks (AppKit, ScreenCaptureKit, Vision, VideoToolbox, Accelerate, Translation) — no Electron, Qt, ONNX, or `ffmpeg`. Launches at ~15 MB RAM (~23 MB after captures, 0% idle CPU, zero leaks); offline Vision OCR/QR runs in an on-demand helper that exits after 25 s idle and returns all memory to macOS ([memory report](docs/MEMORY.md)).

| | macOS built-in | Shottr | Snipaste | CleanShot X | PixPin | **Peekly** |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Price** | Free | Free / $12 | Free / Pro $8.99+ | $35 (1 yr updates) | Free / ¥80/yr | **Free for personal use** |
| **Size &amp; stack** | Built-in | ~2–3 MB · Swift | ~37 MB · Qt | ~70 MB · Swift | ~280 MB · Qt / ONNX | **~3 MB · Native Swift (0 deps)** |
| **Idle &amp; OCR memory** | System managed | Apple Vision | Bundled model | Cloud sync · Vision | Bundled ONNX | **15 MB launch · 23 MB active · 0% CPU · OCR frees after 25 s** |
| **Scrolling capture** | — | ✓ | — | ✓ vertical + horizontal | ✓ | **✓ vertical + horizontal (bidirectional)** |
| **Screen recording** | ✓ video | — | — | ✓ video + GIF | ✓ video + GIF | **✓ H.264 MP4 + LZ4 GIF, live markup &amp; trim** |
| **Text recognition (OCR)** | via Preview | ✓ | ✓ Pro | ✓ | ✓ | **✓ offline, Table to Markdown / cloud &amp; vision LLM** |
| **QR / barcode scanning** | — | ✓ | — | — | ✓ | **✓ multi-QR floating pills + Wi-Fi password copy** |
| **Screenshot &amp; text translation** | via Preview | — | — | — | ✓ paid (screenshot) | **✓ offline in-place / side-by-side / selection / parallel / replace** |
| **Math to LaTeX** | — | — | — | — | ✓ paid | **✓ basic offline + cloud &amp; vision LLM** |
| **Auto privacy redaction** | — | — | — | — | ✓ | **✓ offline one-click local redaction** |
| **Paste image path in terminals** | — | — | — | — | — | **✓** |

<sub>Compiled from official sites and public macOS installers (Dec 2026, list prices). "—" means not mentioned or unsupported.</sub>

<a id="see-it-in-action"></a>
## Overview

<a href="docs/showcase/README.md"><img src="docs/showcase/bento-en.png" width="100%" alt="Peekly overview: in-place screenshot translation, parallel multi-engine text translation, bidirectional scrolling capture, and multi-QR pills with live tiled watermark" /></a>

<p align="center"><sub><a href="docs/showcase/README.md">Full bilingual gallery</a></sub></p>

<details>
<summary><b>Watch individual workflow recordings (14 clips: Translation · Pins · Scrolling · Recording · OCR · Collage · Shelf)</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="translate-in-place"></a>
      <b>Translate screenshots in place</b><br/>
      <sub>Press <code>Y</code> to paint Apple offline translation over the original background; hold to compare, or <code>⌥Y</code> for <a href="docs/showcase/translate-side-by-side-en.gif">side-by-side</a>.</sub><br/><br/>
      <a href="docs/showcase/translate-in-place-en.gif"><img src="docs/showcase/translate-in-place-en.gif" width="100%" alt="In-place English screenshot translation"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="input-translate-replace"></a>
      <b>Translate &amp; replace inside inputs</b><br/>
      <sub>Press <code>⌥⇧X</code> in GitHub, Slack, or Mail to translate and replace in place — zero popups, full <code>⌘Z</code> undo.</sub><br/><br/>
      <a href="docs/showcase/input-translate-replace-en.gif"><img src="docs/showcase/input-translate-replace-en.gif" width="100%" alt="In-place input translation and replace"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="selection-translation"></a><a id="editor-selection"></a>
      <b>Floating selection translate button</b><br/>
      <sub>Highlight text in Chrome or editors and click the floating icon for offline translation and <code>⌥↩</code> paste back. <a href="#selection-button-help">Help?</a></sub><br/><br/>
      <a href="docs/showcase/selection-translate-browser.gif"><img src="docs/showcase/selection-translate-browser.gif" width="100%" alt="Floating selection translate button in Chrome"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="parallel-translation"></a>
      <b>Parallel multi-engine &amp; polish</b><br/>
      <sub>Compare Apple offline (38 ms) and LLM providers side by side, with drag reordering, session cache, Polish, Fix &amp; Explain.</sub><br/><br/>
      <a href="docs/showcase/stills/parallel-translate-en.png"><img src="docs/showcase/stills/parallel-translate-en.png" width="100%" alt="Parallel multi-engine translation window"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="pin-to-desktop"></a>
      <b>Pin to desktop (Live Text + in-place edit)</b><br/>
      <sub>Float any capture with <code>P</code>: copy text via Live Text, re-annotate in place, zoom, click-through, or <code>⌘-drag</code> out as PNG.</sub><br/><br/>
      <a href="docs/showcase/pin-window-en.gif"><img src="docs/showcase/pin-window-en.gif" width="100%" alt="Desktop pin with Live Text and in-place annotation"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="scrolling-capture"></a>
      <b>Bidirectional scrolling capture</b><br/>
      <sub>Press <code>⌥F</code> and scroll either direction on either axis with live stitched preview. <a href="docs/showcase/outputs/trail-log.png">Full PNG</a></sub><br/><br/>
      <a href="docs/showcase/scrolling-capture.gif"><img src="docs/showcase/scrolling-capture.gif" width="100%" alt="Bidirectional scrolling capture"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="draw-while-recording"></a><a id="record-and-trim"></a>
      <b>Live-ink recording &amp; lossless trim</b><br/>
      <sub>Hardware H.264 MP4 &amp; LZ4 GIF with 8 live annotation tools (persistent or 2.6 s fade) and timeline trimming. <a href="docs/showcase/record-and-trim-en.gif">Trim demo</a></sub><br/><br/>
      <a href="docs/showcase/recording-ink-en.gif"><img src="docs/showcase/recording-ink-en.gif" width="100%" alt="Live annotation while recording"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="top-shelf"></a><a id="open-the-shelf-from-the-menu-bar"></a><a id="image-collage"></a>
      <b>Top Shelf &amp; collage studio</b><br/>
      <sub>Touch the top screen edge (notch-aware), <code>⌘-click</code> captures in order, and assemble grids or strips with backdrops &amp; badges. <a href="docs/showcase/collage-en.gif">Collage demo</a></sub><br/><br/>
      <a href="docs/showcase/top-shelf-en.gif"><img src="docs/showcase/top-shelf-en.gif" width="100%" alt="Top Shelf and image collage"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="one-click-redaction"></a>
      <b>One-click local redaction</b><br/>
      <sub>Mask API keys, emails, phones, and card numbers locally on your Mac while keeping labels readable (<code>⌘Z</code> undo).</sub><br/><br/>
      <a href="docs/showcase/stills/redaction-en.png"><img src="docs/showcase/stills/redaction-en.png" width="100%" alt="One-click local redaction"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="multi-qr-watermark"></a>
      <b>Multi-QR pills &amp; quick watermark</b><br/>
      <sub>Detect multiple QR codes at once with individual action pills, corner radius, and live tiled or badge watermarks.</sub><br/><br/>
      <a href="docs/showcase/stills/multi-qr-watermark-en.png"><img src="docs/showcase/stills/multi-qr-watermark-en.png" width="100%" alt="Multi-QR pills and watermark"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="table-ocr"></a>
      <b>Table OCR to Markdown</b><br/>
      <sub>Press <code>T</code> on any table for offline Apple Vision OCR and one-click Markdown / TSV copy.</sub><br/><br/>
      <a href="docs/showcase/table-ocr-en.gif"><img src="docs/showcase/table-ocr-en.gif" width="100%" alt="Table OCR to Markdown"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="math-to-latex"></a>
      <b>Math to LaTeX</b><br/>
      <sub>Press <code>⇧T</code> on equations for side-by-side original, live MathML/KaTeX preview, and LaTeX source.</sub><br/><br/>
      <a href="docs/showcase/latex-en.gif"><img src="docs/showcase/latex-en.gif" width="100%" alt="Math to LaTeX"/></a>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="multi-paragraph-translation"></a><a id="side-by-side-translation"></a>
      <b>Multi-paragraph &amp; side-by-side translation</b><br/>
      <sub>Translate multi-paragraph docs in place while leaving code untouched, or press <code>⌥Y</code> for <a href="docs/showcase/translate-side-by-side-en.gif">dual-pane view</a>.</sub><br/><br/>
      <a href="docs/showcase/translate-en.gif"><img src="docs/showcase/translate-en.gif" width="100%" alt="Multi-paragraph in-place translation"/></a>
    </td>
    <td width="50%" valign="top">
      <a id="find-recent-screenshots-in-the-menu-bar"></a><a id="menu-bar"></a>
      <b>Menu bar recent history</b><br/>
      <sub>Hover <b>Recent Screenshots</b> for thumbnails, timestamps, and dimensions; click to copy back instantly.</sub><br/><br/>
      <a href="docs/showcase/menu-bar-en.gif"><img src="docs/showcase/menu-bar-en.gif" width="100%" alt="Recent screenshots in menu bar"/></a>
    </td>
  </tr>
</table>
</details>

<details>
<summary><b>Preview Settings window (General · Shortcuts · OCR &amp; Translate · Services)</b></summary>
<br/>
<table>
  <tr>
    <td width="50%" valign="top">
      <a id="peekly-settings-general"></a>
      <b>General</b> · Permissions, appearance &amp; save location<br/><br/>
      <img src="docs/peekly-settings-en.png" width="100%" alt="General settings"/>
    </td>
    <td width="50%" valign="top">
      <a id="peekly-settings-shortcuts"></a>
      <b>Shortcuts</b> · Presets, recording &amp; conflict scan<br/><br/>
      <img src="docs/peekly-settings-shortcuts-en.png" width="100%" alt="Shortcuts settings"/>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <a id="peekly-settings-ocr"></a>
      <b>OCR &amp; Translate</b> · Display modes &amp; window placement<br/><br/>
      <img src="docs/peekly-settings-ocr-en.png" width="100%" alt="OCR and Translate settings"/>
    </td>
    <td width="50%" valign="top">
      <a id="peekly-settings-services"></a>
      <b>Services</b> · Apple offline, LLMs &amp; cloud engines<br/><br/>
      <img src="docs/peekly-settings-services-en.png" width="100%" alt="Services settings"/>
    </td>
  </tr>
</table>
</details>

<a id="features"></a>
## Features

- **Context-aware paste for AI terminals**: `⌘V` pastes a temporary PNG path in Claude Code, Codex, Cursor, Ghostty, iTerm2, and IDE terminals — while pasting images or files normally in chat apps, browsers, and Finder.
- **Smart capture, 12 markup tools & local redaction**: control/window/region snapping (`⌥A`), transparent window shadows (`⇧↩`), 1–60 s timer (`⌥W`), corner radius (`B`), quick watermarks (`J`), 12 editable markup tools with 100-step undo, and one-click offline redaction of API keys, emails, phones, and card numbers.
- **Offline, in-place & multi-engine translation**: paint translations right over screenshots (`Y`), translate and replace directly inside any text field (`⌥⇧X`), or use the selection popup (`⌥X` / floating icon) with remembered fixed or cursor-following position, drag-to-reorder parallel providers, session caching across Translate / Polish / Fix / Explain, dictionary lookup, and system neural TTS. Supports Apple offline (macOS 15+), keyless Google, DeepL, Baidu, Tencent, Youdao, and OpenAI / Anthropic / Gemini / Ollama LLMs.
- **Bidirectional scrolling capture (`⌥F`)**: stitches up/down and left/right on one shared page canvas, supports adjustable selections before scrolling, context-band borrowing for short panes, trackpad bounce trimming, and auto-scroll with instant manual wheel takeover.
- **Live-ink MP4 / GIF recording (`⌥R`)**: hardware H.264 60 fps MP4 (system audio + mic narration) and LZ4 disk-streamed GIF, with 8 live annotation tools (persistent or 2.6 s laser fade), click ripples, keystroke HUD, and lossless timeline trimming.
- **Pins, Top Shelf, Collage & offline OCR / LaTeX**: floating Live Text pins (`P`) with in-place re-annotation and `⌘-drag` PNG export; notch-aware Top Shelf (`⌥Q`) and Collage Studio; offline Vision OCR with Table-to-Markdown, simultaneous multi-QR pills, and Math-to-LaTeX with offline MathML / online KaTeX preview.
- **Native macOS polish**: Classic / Frosted / macOS 26–27 native Liquid Glass surfaces, optional hidden menu bar icon, 4 shortcut presets with conflict scanning and takeover, and English / 简体中文 / 繁體中文 UI.

<a id="install"></a>
## Direct Download & Permissions

**Upgrading from an older build**　Peekly’s bundle ID changed from `top.xy.msnip` to `com.bryanhoo.Peekly`. Quit the old app and install the new build manually once. The old updater only accepts the previous ID. Review permission prompts and login items to keep the old app from launching alongside Peekly.

**Local data**　Peekly stores JSON settings and shelf items in `~/Library/Application Support/Peekly/`, screenshot history in `History/`, and logs in `Logs/` under the same folder. Peekly leaves older data untouched. Reconfigure any settings and API keys you used with the old storage locations.

Download `Peekly-v*-macOS-arm64.zip` for Apple silicon (M1 and later) from [GitHub Releases](https://github.com/BryanHoo/Peekly/releases).

Unzip the Developer ID-signed and Apple-notarized package, then drag **Peekly.app** into Applications. Future updates install in-app with one click (SHA-256 and signature verified). When prompted at launch, choose **Remind Me Later** to see the prompt next launch or **Skip This Version** to wait for the next release. You can still update from the menu bar or Settings.

> [!IMPORTANT]
> Official builds are distributed through GitHub Releases. Peekly is free for personal use.

**Requirements & permissions**: macOS 14 Sonoma or later (Apple offline translation requires macOS 15+). **Screen Recording** is required; **Accessibility** is optional (enables UI-control snapping, scrolling auto-scroll, floating selection translate button, in-place paste-back, IDE terminal detection, and hotkey conflict takeover).

<a id="faq"></a>
## FAQ

<details>
<summary><strong>Do I need to re-grant permissions after updating?</strong></summary>

When switching from an older ad-hoc build to the Developer ID-signed release, grant Screen Recording and Accessibility permissions again if macOS prompts you. If you rebuild from source often, run `bash scripts/setup-cert.sh` once so `bash scripts/install.sh --rebuild` keeps a stable local certificate.

</details>

<a id="selection-button-help"></a>
<details>
<summary><strong>Why doesn’t the floating translate button appear in some apps or webpages?</strong></summary>

1. Enable Peekly in **System Settings › Privacy & Security › Accessibility**, then turn on **Show floating button on text selection** in **Settings › OCR & Translate**.
2. Drag across text or double-click a word, then release.
3. By default, Peekly reads selections through Accessibility or uses text your terminal automatically copied for this selection. It skips password fields.
4. If the button doesn’t appear, keep the text selected and press `⌥X` or choose **Translate Text / Selection** from the menu bar. When Peekly gets text from the app’s Copy command and restores the clipboard, **Enhanced selection…** appears at the bottom left of the translation window.
5. Choose **Allow temporary copies if selection is unavailable** for that app only. Clipboard managers may save these copies. Choose **Read selection only** in the same menu to revoke access. For images or scanned pages, use `⌥D`.

</details>

<details>
<summary><strong>How do I use a custom LLM endpoint that doesn’t require an API key?</strong></summary>

In **Settings › Services**, enter the endpoint URL and model name, then leave the API key blank. If the service shows **Untested**, click **Test & Use**. Peekly sends a fixed sample sentence to the endpoint and switches services only after receiving a valid translation. Test again after changing the URL, protocol, model, or request headers.

</details>

<details>
<summary><strong>Does it go online, upload screenshots, or collect data?</strong></summary>

No accounts, no analytics, and captures stay on your Mac. Network requests only happen in three cases: (1) when you actively invoke a configured cloud/LLM translation, OCR, or math endpoint (including built-in keyless Google Translate); (2) loading a pinned, integrity-checked KaTeX script from jsDelivr in the math window (nothing uploaded; falls back to offline MathML); (3) checking GitHub for the latest stable release at launch or on request. Settings and the menu bar share a 10-minute cooldown for automatic checks, reuse ETags, and never poll while idle. Local logs in `~/Library/Application Support/Peekly/Logs` (~1 MB max, no screenshots/text/keys) never leave your Mac unless you click Copy Diagnostics.

</details>

<details>
<summary><strong>Will shortcuts conflict with Snipaste or PixPin?</strong></summary>

Open **Settings › Shortcuts** to scan for conflicts and let Peekly take priority, switch among 4 built-in presets, or record custom shortcuts.

</details>

<details>
<summary><strong>How is it only ~3 MB, and why does Activity Monitor show more than 15 MB?</strong></summary>

Peekly uses only built-in macOS frameworks, compiles with `-Osize`, LLVM Outliner, symbol stripping, procedural ~40 KB icon, and ~45 KB LZMA-compressed localization (enforced by CI). It launches at ~15 MB; the first time each window or tool opens, macOS builds font, icon, and color caches (~23 MB after captures, 51–62 MB after using every feature, flat on repeated use, 0 leaks). See the [full memory report](docs/MEMORY.md).

</details>

<details>
<summary><strong>Can I use it commercially? Why not MIT?</strong></summary>

Peekly uses [PolyForm Noncommercial 1.0.0](LICENSE): source-available and free for personal, research, and noncommercial use. Commercial resale, rebranding, or bundling into paid products requires written permission — contact via [GitHub Issues](https://github.com/BryanHoo/Peekly/issues).

</details>

<details>
<summary><strong>Automation, architecture &amp; benchmarks (Raycast / URL Scheme / building)</strong></summary>

#### URL Scheme &amp; CLI triggers

Works with Raycast, Alfred, Shortcuts, and scripts (external capture triggers always open the interactive overlay):

```bash
open "peekly://capture"     # also translate, ocr, silent-ocr, shelf, long, record, pin, settings
# Or run /Applications/Peekly.app/Contents/MacOS/Peekly --enter=ocr
```

#### Architecture &amp; build commands

Zero third-party dependencies: UI-free algorithms live in `MSnipCore` and AppKit UI lives in `Sources/MSnip`. CI enforces `≤ 800` lines per file and runs **3,580+ unit test assertions**.

```bash
swift build                          # compile check
swift run MSnipTests                 # run all unit tests
bash scripts/bundle.sh               # package for Apple silicon (arm64)
```

| Item | Value | Notes |
| :--- | :--- | :--- |
| Apple silicon app (`arm64`) | ~3 MB (~1.9 MB zipped) | ~96% stripped Mach-O; enforced by CI size gate |
| Bundled resources | Icon ~40 KB · LZMA l10n ~45 KB | procedural icon + indexed/compressed localization |
| Launch / active RAM &amp; CPU | 15 MB / ~23 MB / 0.0% idle CPU | 51–62 MB after all features; `leaks` 0; OCR helper exits after 25 s |
| Capture overlay refresh | follows display | up to 120 Hz on ProMotion |

</details>

## Feedback & License

- Found a bug or have an idea? [Open an issue](https://github.com/BryanHoo/Peekly/issues) (attaching **Settings › General › Copy Diagnostics** helps a lot).
- Thanks to the [LINUX DO](https://linux.do/) community for feedback and suggestions, and to the native macOS tools that inspired Peekly.
- **License**: [PolyForm Noncommercial License 1.0.0](LICENSE) (`PolyForm-Noncommercial-1.0.0`, source-available) — free for personal, research, and noncommercial use; commercial use or redistribution requires written permission.
