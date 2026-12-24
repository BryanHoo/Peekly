import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 支持 Esc 关闭、⌘↩ 一键复制、⌥↩ 回填、⌘±/0 缩放字号及可选 `Space / ← / → / ⌘C / ⌘W` 的通用浮窗面板
final class OCRFloatingWindow: NSPanel {
    var onEscape: (() -> Void)?
    var onQuickCopy: (() -> Void)?
    var onPasteBack: (() -> Void)?
    var onFontZoom: ((Int) -> Void)?
    var onStep: ((Int) -> Void)?
    var onCommandC: (() -> Void)?
    var closeOnSpace = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    override func keyDown(with event: NSEvent) {
        // 方向键本身会带 numericPad / function 标志。
        if event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty {
            if closeOnSpace && (event.keyCode == 53 || event.keyCode == 49) { onEscape?(); return }
            if event.keyCode == 123, let onStep { onStep(-1); return }
            if event.keyCode == 124, let onStep { onStep(1); return }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 || event.keyCode == 76 {
            if flags == .command { onQuickCopy?(); return true }
            if flags == .option, let onPasteBack { onPasteBack(); return true }
        }
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command {
            if ch == "c", let onCommandC { onCommandC(); return true }
            if ch == "w", closeOnSpace { onEscape?(); return true }
        }
        if flags == .command || flags == [.command, .shift] {
            if ch == "=" || ch == "+" { onFontZoom?(1); return true }
            if ch == "-" || ch == "_" { onFontZoom?(-1); return true }
            if ch == "0" { onFontZoom?(0); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 原位识字 / 静默识字 / 原位翻译切换至双栏对照窗时携带的已计算结果，直接复用以避免二次 OCR 或二次翻译请求
final class OCRDualPaneSeed {
    let appleOutput: OCRRecognitionOutput?
    let nonAppleOutcome: VisionLLMOCROutcome?
    let nonAppleEngine: OCREngineKind?
    let fallbackWarning: String?
    let sourceTextOverride: String?
    let preTranslatedText: String?
    let preTranslatedProvider: String?
    let preTranslatedTargetLang: TranslationTargetLang?
    let preTranslatedEngineID: UUID?

    init(
        appleOutput: OCRRecognitionOutput? = nil, nonAppleOutcome: VisionLLMOCROutcome? = nil,
        nonAppleEngine: OCREngineKind? = nil, fallbackWarning: String? = nil,
        sourceTextOverride: String? = nil, preTranslatedText: String? = nil,
        preTranslatedProvider: String? = nil, preTranslatedTargetLang: TranslationTargetLang? = nil,
        preTranslatedEngineID: UUID? = nil
    ) {
        self.appleOutput = appleOutput; self.nonAppleOutcome = nonAppleOutcome
        self.nonAppleEngine = nonAppleEngine; self.fallbackWarning = fallbackWarning
        self.sourceTextOverride = sourceTextOverride; self.preTranslatedText = preTranslatedText
        self.preTranslatedProvider = preTranslatedProvider
        self.preTranslatedTargetLang = preTranslatedTargetLang
        self.preTranslatedEngineID = preTranslatedEngineID
    }
}

/// 左图（原生 Live Text 实况划词）+ 右文（可编辑原文 + 流式多引擎译文对照 / 二维码提取）窗口控制器
@MainActor
final class OCRResultController: NSObject, NSWindowDelegate, NSTextViewDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }
    var onPinImage: ((CGImage, CGFloat, NSScreen) -> Void)?
    var onRecognizeLatex: ((CGImage, CGFloat, NSScreen) -> Void)?
    var onOpenOCRSettings: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onPrefsChanged: ((CGFloat, OCRLayoutMode, Bool) -> Void)?

    var window: OCRFloatingWindow?
    var titleLabel: NSTextField!
    var statusBadgeLabel: NSTextField!
    var translateButton: OCRPillButton!
    var latexButton: OCRPillButton!
    var topDivider: NSView!
    var settingsButton: OCRPillButton!
    var themeButton: OCRPillButton!
    var pinTopButton: OCRPillButton!

    var leftCard: NSView!
    let imageWell = NSView()
    var leftHeaderLabel: NSTextField!
    var leftTipLabel: NSTextField!
    var liveImageView: LiveTextImageView!

    var sourceCard: TextCardView!
    var sourceHeaderLabel: NSTextField!
    var statsLabel: NSTextField!
    var ocrEnginePill: LightDropdownPill!
    var mergeModeButton: OCRPillButton!
    var exactModeButton: OCRPillButton!
    var copySourceMiniBtn: OCRPillButton!
    var qrBannerBox: NSView!
    var qrValueLabel: NSTextField!
    var qrCopyBtn: OCRPillButton!
    var qrOpenBtn: OCRPillButton!
    var textScrollView: NSScrollView!
    var textView: NSTextView!

    // 独立译文对照卡片
    var transCard: TextCardView!
    let languageGroup = GeekCustomDrawView(passThrough: true)
    let engineGroup = GeekCustomDrawView(passThrough: true)
    var transHeaderLabel: NSTextField!
    var sourceLangPill: LightDropdownPill!; var swapLangBtn: OCRPillButton!
    var targetLangPill: LightDropdownPill!; var enginePill: LightDropdownPill!
    var retranslateBtn: OCRPillButton!; var copyTransMiniBtn: OCRPillButton!
    var transScrollView: NSScrollView!; var transTextView: NSTextView!

    var tableCopyButton: OCRPillButton!; var pinButton: OCRPillButton!
    var copySourceFooterBtn: OCRPillButton!; var copyButton: OCRPillButton!

    var currentCGImage: CGImage?; var currentScale: CGFloat = 2.0; var currentScreen: NSScreen?
    var currentOutput: OCRRecognitionOutput?; var layoutMode: OCRLayoutMode = .preserveLines
    var exactCodeMode: Bool = false; var isTranslationActive: Bool = false; var lastTranslationFailed: Bool = false
    var selectedOCREngine: OCREngineKind = .appleVision; var rawNonAppleText: String?; var nonAppleQRPayloads: [String] = []
    var selectedEngineID: UUID?; var selectedSourceLang: TranslationSourceLang?; var selectedTargetLang: TranslationTargetLang?
    var lastTranslatedSignature: String?
    var translationTask: Task<Void, Never>?; var visionOCRTask: Task<Void, Never>?
    nonisolated(unsafe) var ocrConfigObserver: NSObjectProtocol?; nonisolated(unsafe) var appearanceObserver: NSObjectProtocol?; var userEditedManually = false
    nonisolated(unsafe) var activationObservers: [NSObjectProtocol] = []
    var editorFontSize: CGFloat = 13.5; var requestToken: UInt64 = 0; var translationToken: UInt64 = 0
    var isPinned: Bool = ResultWindowKind.ocr.isAlwaysOnTop
    var isSuppressingAutoClose = false
    var pendingAutoCloseWork: DispatchWorkItem?
    var sourceAppKey: String?

    deinit {
        if let obs = ocrConfigObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
        activationObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func present(cgImage: CGImage, scaleFactor: CGFloat, screen: NSScreen, autoTranslate: Bool = false, seed: OCRDualPaneSeed? = nil, sourceAppKey: String? = nil) {
        self.requestToken &+= 1; self.translationToken &+= 1
        let token = self.requestToken
        translationTask?.cancel(); visionOCRTask?.cancel()
        self.sourceAppKey = sourceAppKey
        self.currentCGImage = cgImage; self.currentScale = max(1.0, scaleFactor); self.currentScreen = screen
        self.currentOutput = nil; self.rawNonAppleText = nil; self.nonAppleQRPayloads = []
        self.userEditedManually = false; self.isTranslationActive = autoTranslate; self.lastTranslationFailed = false
        self.selectedEngineID = seed?.preTranslatedEngineID; self.selectedSourceLang = nil; self.selectedTargetLang = seed?.preTranslatedTargetLang
        self.lastTranslatedSignature = nil
        self.selectedOCREngine = seed?.nonAppleEngine ?? OCRRecognitionConfig.load().engineKind
        if autoTranslate { self.layoutMode = .mergeParagraphs }

        ensureWindowCreated()
        guard let win = window else { return }

        mergeModeButton.isToggledOn = (layoutMode == .mergeParagraphs)
        syncTranslationMode()
        ocrEnginePill?.selectedIndex = OCREngineKind.allCases.firstIndex(of: selectedOCREngine) ?? 0
        exactModeButton?.isHidden = (selectedOCREngine != .appleVision)
        refreshTranslationPopups()

        let logicalSize = NSSize(
            width: CGFloat(cgImage.width) / currentScale,
            height: CGFloat(cgImage.height) / currentScale
        )
        liveImageView.setPreviewImageOnly(cgImage: cgImage, logicalSize: logicalSize, highlightBlocks: false)
        setStatusBadge(L("正在离线识别…"), color: MSnipUITheme.inkSecondary)
        textView.string = ""
        transTextView.string = autoTranslate ? L("等待文字识别后立即翻译…") : ""
        qrBannerBox.isHidden = true
        tableCopyButton?.isHidden = true
        updateStatsLabel()
        relayoutContent()

        ResultWindowKind.ocr.place(win, defaultSize: NSSize(width: 840, height: 520), on: screen)
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        isPinned = ResultWindowKind.ocr.isAlwaysOnTop
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true)
        syncPinButton()
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        isSuppressingAutoClose = true
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
        ResultWindowChrome.alignTrafficLights(in: win, barHeight: 38)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.isSuppressingAutoClose = false
        }

        let targetImg = cgImage
        if let seed {
            applyDualPaneSeed(seed, on: targetImg, token: token)
        } else {
            runOCRPass(on: targetImg, token: token)
        }
    }

    private func applyDualPaneSeed(_ seed: OCRDualPaneSeed, on image: CGImage, token: UInt64) {
        if isTranslationActive, let translated = seed.preTranslatedText, let source = seed.sourceTextOverride {
            rawNonAppleText = source
            textView.string = source
            transTextView.string = translated
            lastTranslatedSignature = currentTranslationSignature()
            setStatusBadge("✓ \(seed.preTranslatedProvider ?? L("离线翻译"))", color: MSnipUITheme.success)
            updateStatsLabel(); relayoutContent()
            attachLiveTextAndBarcodes(for: image, token: token)
            return
        }
        if let pre = seed.nonAppleOutcome {
            applyPreRecognizedOutcome(pre, on: image, token: token)
            return
        }
        if let output = seed.appleOutput {
            applyRecognitionOutput(output, fallbackWarning: seed.fallbackWarning, alreadyCopied: true)
            if let live = output.liveAnalysisObject {
                liveImageView?.applyPrecomputedAnalysis(live, highlightBlocks: false)
            } else {
                attachLiveTextOnly(for: image, token: token)
            }
            return
        }
        runOCRPass(on: image, token: token)
    }

    func setStatusBadge(_ text: String, color: NSColor) {
        guard let statusBadgeLabel else { return }
        ResultWindowChrome.setStatus(statusBadgeLabel, text: text, color: color)
        statusBadgeLabel.toolTip = text.isEmpty ? nil : text
    }

    func toggleMergeParagraphs() {
        let nextMode: OCRLayoutMode = (layoutMode == .mergeParagraphs) ? .preserveLines : .mergeParagraphs
        layoutMode = nextMode
        mergeModeButton?.isToggledOn = (nextMode == .mergeParagraphs)
        onPrefsChanged?(editorFontSize, layoutMode, exactCodeMode)
        let nextText: String? = currentOutput?.formattedText(for: nextMode)
            ?? rawNonAppleText.map { nextMode == .mergeParagraphs ? OCRTextFormatter.mergeTranscriptLines($0) : $0 }
        if let nextText {
            textView.string = nextText
            updateStatsLabel()
            if isTranslationActive { triggerStreamingTranslation() }
        }
    }

    func toggleExactCodeMode() {
        exactCodeMode.toggle()
        onPrefsChanged?(editorFontSize, layoutMode, exactCodeMode)
        exactModeButton?.isToggledOn = exactCodeMode
        guard let img = currentCGImage else { return }
        requestToken &+= 1
        let token = requestToken
        setStatusBadge(exactCodeMode ? L("正在按防纠错原样重识…") : L("正在按高精度模式重识…"), color: MSnipUITheme.inkSecondary)
        relayoutContent()
        runOCRPass(on: img, token: token)
    }

    func runOCRPass(on image: CGImage, token: UInt64) {
        runSelectedOCREngine(on: image, token: token)
    }

    /// 双栏是给人核对、挑选的：识别完成后不改剪贴板，只在用户点复制时写入。
    /// `alreadyCopied` 表示静默直拷已经复制过、因文字较多才打开双栏核对
    func applyRecognitionOutput(_ output: OCRRecognitionOutput, fallbackWarning: String? = nil, alreadyCopied: Bool = false) {
        self.currentOutput = output; self.rawNonAppleText = nil
        if output.isEmpty {
            setStatusBadge(fallbackWarning ?? L("未识别到文字或二维码"), color: MSnipUITheme.warning)
            textView.string = ""; transTextView.string = ""; qrBannerBox.isHidden = true
            updateStatsLabel(); relayoutContent(); return
        }

        let body = output.formattedText(for: layoutMode)
        textView.string = body

        if !isTranslationActive {
            let count = output.initialClipboardText.count
            if let warn = fallbackWarning {
                setStatusBadge(warn, color: MSnipUITheme.warning)
            } else {
                setStatusBadge(alreadyCopied ? L("✓ 已自动复制 · %@ 字", count) : L("✓ 识别完成 · %@ 字", count), color: MSnipUITheme.success)
            }
        }

        if let firstQR = output.qrPayloads.first {
            qrBannerBox.isHidden = false
            qrValueLabel.stringValue = L("二维码：%@", firstQR)
            qrValueLabel.toolTip = firstQR
            let isLink = firstQR.lowercased().hasPrefix("http://") || firstQR.lowercased().hasPrefix("https://")
            qrOpenBtn.isHidden = !isLink
        } else {
            qrBannerBox.isHidden = true
        }
        tableCopyButton?.isHidden = (output.tableResult == nil)
        updateStatsLabel()
        relayoutContent()

        if isTranslationActive {
            triggerStreamingTranslation()
        }
    }

    func copySourceText() {
        let selectedRange = textView.selectedRange()
        if selectedRange.length > 0, let sub = (textView.string as NSString?)?.substring(with: selectedRange) {
            ClipboardAndSave.copyText(sub)
            finishUserCopy(message: L("✓ 已复制选中文本（%@ 字）", sub.count))
            return
        }
        guard !textView.string.isEmpty else { return }
        ClipboardAndSave.copyText(textView.string)
        finishUserCopy(message: L("✓ 已复制全文（%@ 字）", textView.string.count))
    }

    func copyTranslationText() -> Bool {
        guard isTranslationActive && !lastTranslationFailed else { return false }
        let selTrans = transTextView.selectedRange()
        if selTrans.length > 0, let sub = (transTextView.string as NSString?)?.substring(with: selTrans) {
            ClipboardAndSave.copyText(sub)
            finishUserCopy(message: L("✓ 已复制选中译文（%@ 字）", sub.count))
            return true
        }
        let fullTrans = transTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPlaceholder = fullTrans.isEmpty || fullTrans == L("正在翻译…") || fullTrans == L("等待文字识别后立即翻译…") || fullTrans == L("等待识别原文…")
        guard !isPlaceholder else { return false }
        ClipboardAndSave.copyText(fullTrans)
        finishUserCopy(message: L("✓ 已复制全文译文（%@ 字）", fullTrans.count))
        return true
    }

    func copyPreferredText() {
        if liveImageView.hasSelection, liveImageView.copySelectionIfActive() {
            let cnt = liveImageView.selectedText.count
            finishUserCopy(message: cnt > 0 ? L("✓ 已复制左图划选（%@ 字）", cnt) : L("✓ 已复制左图划选文本"))
            return
        }
        if copyTranslationText() { return }
        copySourceText()
    }

    func adjustEditorFontSize(step: Int) {
        editorFontSize = (step == 0) ? 13.5 : min(24.0, max(11.0, editorFontSize + CGFloat(step)))
        onPrefsChanged?(editorFontSize, layoutMode, exactCodeMode)
        let font = NSFont.systemFont(ofSize: editorFontSize)
        for tv in [textView, transTextView] {
            guard let tv else { continue }
            tv.font = font
            var attrs = tv.typingAttributes
            attrs[.font] = font
            tv.typingAttributes = attrs
        }
    }

    func updateStatsLabel() {
        let s = textView?.string ?? ""
        let lines = s.isEmpty ? 0 : s.components(separatedBy: .newlines).filter { !$0.isEmpty }.count
        let txt = L("%@ 行 · %@ 字", lines, s.count)
        statsLabel?.stringValue = txt
        statsLabel?.toolTip = txt
        if sourceCard != nil, sourceCard.bounds.width > 0 { layoutSourceCardHeader() }
    }

    func windowDidResize(_ notification: Notification) { relayoutContent() }

    func windowDidEndLiveResize(_ notification: Notification) {
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: 38)
        if let f = window?.frame { ResultWindowKind.ocr.saveFrame(f) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        isSuppressingAutoClose = false
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: 38)
        if let win = window { ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true) }
    }

    func windowDidResignKey(_ notification: Notification) {
        scheduleAutoCloseIfUnpinned()
    }

    func windowDidMove(_ notification: Notification) {
        if let f = window?.frame { ResultWindowKind.ocr.saveFrame(f) }
    }

    func windowWillClose(_ notification: Notification) {
        FloatingTooltipHUD.hideAll()
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        LanguagePickerPopover.shared.closeIfShown()
        MSnipOptionPopover.shared.closeIfShown()
        if let f = window?.frame { ResultWindowKind.ocr.saveFrame(f) }
        teardownWindowState()
        onPrefsChanged?(editorFontSize, layoutMode, exactCodeMode)
        onWindowClosed?()
    }

    func teardownWindowState() {
        requestToken &+= 1; translationToken &+= 1
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        translationTask?.cancel(); translationTask = nil; visionOCRTask?.cancel(); visionOCRTask = nil
        if let obs = ocrConfigObserver { NotificationCenter.default.removeObserver(obs); ocrConfigObserver = nil }
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        activationObservers.forEach { NotificationCenter.default.removeObserver($0) }; activationObservers = []
        currentCGImage = nil; currentScreen = nil; currentOutput = nil; lastTranslatedSignature = nil
        liveImageView?.clearAll()
        textView?.string = ""; transTextView?.string = ""
        window?.delegate = nil; window?.contentView = nil; window = nil
        liveImageView = nil; textView = nil; transTextView = nil
        leftCard = nil; sourceCard = nil; transCard = nil; retranslateBtn = nil
    }

    func textDidChange(_ notification: Notification) { userEditedManually = true; updateStatsLabel() }
}

// MARK: - 视图树组装与自适应布局

/// OCR 与流式双栏对照翻译浮窗（Daylight Porcelain / Carbon Dark 统一卡片语义）视图树组装及自适应布局
extension OCRResultController {
    func ensureWindowCreated() {
        if window != nil { return }

        let win = OCRFloatingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 520),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = ""
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: ResultWindowKind.ocr.isAlwaysOnTop)
        win.minSize = NSSize(width: 780, height: 400)
        win.delegate = self
        win.onEscape = { [weak self] in self?.closeWindow() }
        win.onQuickCopy = { [weak self] in self?.copyPreferredText() }
        win.onFontZoom = { [weak self] step in self?.adjustEditorFontSize(step: step) }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 840, height: 520))
        root.wantsLayer = true; root.autoresizingMask = [.width, .height]
        win.contentView = root
        buildSubtree(in: root)
        self.window = win
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        activationObservers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.scheduleAutoCloseIfUnpinned() }
            }
        ]
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance) }
        }
    }

    private func buildSubtree(in root: NSView) {
        // 1) 轻巧顶栏：[● ● ●] 标题 状态徽章 ... [翻译对照] [LaTeX] | [⚙] [🌙] [📌]
        titleLabel = makeLabel(L("截图识字"), size: 13, weight: .semibold, color: ResultTheme.text)
        root.addSubview(titleLabel)

        statusBadgeLabel = makeLabel("", size: 11, weight: .medium, color: ResultTheme.inkMuted)
        statusBadgeLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(statusBadgeLabel)

        translateButton = ResultWindowChrome.addPill(
            L("翻译对照"), symbol: "character.bubble", height: 24, fontSize: 11.5,
            tip: L("展开或收起下方译文对照区"), in: root
        ) { [weak self] in self?.toggleTranslationPane() }

        latexButton = ResultWindowChrome.addPill(
            "LaTeX", symbol: "function", height: 24, fontSize: 11.5,
            tip: L("将此截图按数学公式重新识别 (LaTeX)"), in: root
        ) { [weak self] in
            guard let self, let img = self.currentCGImage else { return }
            let scr = self.currentScreen ?? NSScreen.main ?? NSScreen.screens.first
            if let scr { self.onRecognizeLatex?(img, self.currentScale, scr) }
        }

        topDivider = NSView(); topDivider.wantsLayer = true
        root.addSubview(topDivider)

        settingsButton = ResultWindowChrome.addPill(
            symbol: "slider.horizontal.3", height: 24,
            tip: L("前往「设置 → 识字与翻译」统一配置 OCR、公式与翻译引擎"), a11y: L("翻译设置"), in: root
        ) { [weak self] in
            guard let self else { return }
            self.isSuppressingAutoClose = true
            if self.isTranslationActive && self.lastTranslationFailed {
                self.onOpenSettings?()
            } else {
                self.onOpenOCRSettings?()
            }
        }

        themeButton = ResultWindowChrome.makeThemeButton { [weak self] dark in self?.applyWindowTheme(dark: dark) }
        themeButton.pillHeight = 24
        themeButton.setAccessibilityLabel(L("切换深浅外观"))
        root.addSubview(themeButton)

        pinTopButton = ResultWindowChrome.addPill(
            symbol: isPinned ? "pin.fill" : "pin", height: 24, a11y: L("固定窗口"), in: root
        ) { [weak self] in self?.togglePin() }
        syncPinButton()

        // 2) 左栏原图卡（含 28pt 轻量标题栏 + 原生实况文本划选区）
        leftCard = NSView()

        leftHeaderLabel = makeLabel(L("原图"), size: 11, weight: .semibold, color: ResultTheme.inkSecondary)
        leftCard.addSubview(leftHeaderLabel)

        leftTipLabel = makeLabel(L("划选后按 ⌘C 复制"), size: 10.5, weight: .regular, color: ResultTheme.inkMuted)
        leftCard.addSubview(leftTipLabel)

        imageWell.styleRoundedLayer(radius: 7)
        leftCard.addSubview(imageWell)

        liveImageView = LiveTextImageView(scaling: .scaleProportionallyUpOrDown)
        leftCard.addSubview(liveImageView)
        root.addSubview(leftCard)

        // 3) 右上：独立「原文」卡片（归属 OCR 识别引擎、合并段落、代码防纠错与快捷复制）
        sourceCard = TextCardView(cornerRadius: 10)

        sourceHeaderLabel = makeLabel(L("原文"), size: 11, weight: .semibold, color: ResultTheme.inkSecondary)
        sourceCard.addSubview(sourceHeaderLabel)

        statsLabel = makeLabel(L("0 行 · 0 字"), size: 10.5, weight: .regular, color: ResultTheme.inkMuted)
        statsLabel.lineBreakMode = .byTruncatingTail
        sourceCard.addSubview(statsLabel)

        buildOCREngineControls(in: sourceCard)

        mergeModeButton = ResultWindowChrome.addPill(
            L("合并段落"), symbol: "text.alignleft", height: 20, fontSize: 10.5,
            tip: L("合并硬换行组成完整段落（再次点击恢复保持原换行）"), in: sourceCard
        ) { [weak self] in self?.toggleMergeParagraphs() }
        mergeModeButton.isToggledOn = (layoutMode == .mergeParagraphs)

        exactModeButton = ResultWindowChrome.addPill(
            symbol: "curlybraces", height: 20,
            tip: L("代码防纠错：关闭 Apple 词典自动纠错，原样识别代码与标识符"), a11y: L("代码防纠错"), in: sourceCard
        ) { [weak self] in self?.toggleExactCodeMode() }
        exactModeButton.isToggledOn = exactCodeMode

        copySourceMiniBtn = ResultWindowChrome.addPill(
            symbol: "doc.on.doc", height: 20, tip: L("复制识别原文"), a11y: L("复制识别原文"), in: sourceCard
        ) { [weak self] in self?.copySourceText() }

        qrBannerBox = NSView()
        qrBannerBox.styleRoundedLayer(radius: 7)
        qrValueLabel = makeLabel("", size: 11, weight: .semibold, color: ResultTheme.inkPrimary)
        qrValueLabel.lineBreakMode = .byTruncatingMiddle
        qrBannerBox.addSubview(qrValueLabel)

        qrCopyBtn = ResultWindowChrome.addPill(L("复制码值"), height: 22, fontSize: 11, in: qrBannerBox) { [weak self] in
            if let code = self?.currentOutput?.qrPayloads.first ?? self?.nonAppleQRPayloads.first {
                ClipboardAndSave.copyText(code)
                self?.finishUserCopy(message: L("✓ 二维码内容已复制"))
            }
        }

        qrOpenBtn = ResultWindowChrome.addPill(L("打开链接"), height: 22, fontSize: 11, in: qrBannerBox) { [weak self] in
            if let raw = self?.currentOutput?.qrPayloads.first ?? self?.nonAppleQRPayloads.first, let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
            }
        }
        sourceCard.addSubview(qrBannerBox)

        textScrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        textScrollView.configureOverlayScroll()
        let tv = NSTextView(frame: NSRect(origin: .zero, size: textScrollView.contentSize))
        tv.configurePlainEditor(
            minHeight: 50, font: .systemFont(ofSize: editorFontSize), textColor: ResultTheme.text,
            inset: NSSize(width: 3, height: 8)
        )
        tv.delegate = self
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 4.5
        tv.defaultParagraphStyle = para
        tv.typingAttributes = [.font: NSFont.systemFont(ofSize: editorFontSize), .foregroundColor: ResultTheme.text, .paragraphStyle: para]
        textScrollView.documentView = tv
        self.textView = tv
        sourceCard.targetTextView = tv
        sourceCard.addSubview(textScrollView)
        root.addSubview(sourceCard)

        // 4) 右下：独立「译文」卡片（归属语种切换、翻译引擎、重译与快捷复制）
        buildTranslationSubtree(in: root)

        // 5) 极简底部动作条（左：贴原图 + 可选表格；右：可选复制原文 + 主 CTA）
        pinButton = ResultWindowChrome.addPill(L("贴原图到桌面"), symbol: "pin", height: 26, fontSize: 11.5, in: root) { [weak self] in
            guard let self, let img = self.currentCGImage else { return }
            let scr = self.currentScreen ?? NSScreen.main ?? NSScreen.screens.first
            if let scr { self.onPinImage?(img, self.currentScale, scr) }
        }

        buildTableCopyButton(in: root)

        copySourceFooterBtn = ResultWindowChrome.addPill(L("复制原文"), height: 26, fontSize: 11.5, tip: L("复制识别原文"), in: root) { [weak self] in self?.copySourceText() }

        copyButton = ResultWindowChrome.addPill(L("复制文本"), primary: true, height: 26, fontSize: 11.5, in: root) { [weak self] in self?.copyPreferredText() }
        copyButton.shortcutHint = "⌘↩"

        for button in [settingsButton!, themeButton!, pinTopButton!, translateButton!, latexButton!,
                       exactModeButton!, mergeModeButton!, copySourceMiniBtn!, copyTransMiniBtn!,
                       retranslateBtn!, swapLangBtn!, pinButton!] {
            button.isBorderless = true
        }
        for pill in [ocrEnginePill!, sourceLangPill!, targetLangPill!, enginePill!] { pill.isBorderless = true }
    }

    func relayoutContent() {
        guard let root = window?.contentView else { return }
        let W = root.bounds.width, H = root.bounds.height
        let pad = ResultPaneLayout.padding, cardGap = ResultPaneLayout.cardGap
        let topH = ResultPaneLayout.top, botH = ResultPaneLayout.bottom
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: topH)

        // 1) 顶栏排版
        let topY = round(H - topH + (topH - 24) * 0.5)
        var rx = W - pad
        for btn in [pinTopButton!, themeButton!, settingsButton!] {
            let sz = btn.intrinsicContentSize
            rx -= sz.width
            btn.frame = NSRect(x: rx, y: topY, width: sz.width, height: sz.height)
            rx -= ResultControlSpacing.tools
        }
        rx = settingsButton.frame.minX - 6
        topDivider.frame = NSRect(x: rx, y: round(H - topH + (topH - 14) * 0.5), width: 1, height: 14)
        rx -= 6
        for btn in [latexButton!, translateButton!] {
            let sz = btn.intrinsicContentSize
            rx -= sz.width
            btn.frame = NSRect(x: rx, y: topY, width: sz.width, height: sz.height)
            rx -= ResultControlSpacing.tools
        }

        titleLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(titleLabel, x: 76, width: titleLabel.frame.width + 2, centerY: H - topH * 0.5)
        statusBadgeLabel.sizeToFit()
        let badgeX = titleLabel.frame.maxX + 10
        let maxBadgeW = max(0, translateButton.frame.minX - badgeX - 10)
        ResultWindowChrome.placeCenteredNonFlipped(
            statusBadgeLabel, x: badgeX, width: min(statusBadgeLabel.frame.width + 2, maxBadgeW), centerY: H - topH * 0.5
        )

        // 2) 双栏主体：左 42% 原图卡 + 右 58% 原文/译文双卡
        let panes = ResultPaneLayout(size: root.bounds.size)
        let bodyY = panes.right.minY, bodyH = panes.right.height
        let leftW = panes.left.width, rightW = panes.right.width, rightX = panes.right.minX
        leftCard.frame = panes.left
        let leftHdrH: CGFloat = 28
        let leftHdrY = bodyH - leftHdrH
        leftHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(leftHeaderLabel, x: 12, width: leftHeaderLabel.frame.width + 2, centerY: leftHdrY + leftHdrH * 0.5)
        leftTipLabel.sizeToFit()
        let tipW = min(leftTipLabel.frame.width + 2, max(0, leftW - leftHeaderLabel.frame.maxX - 18))
        ResultWindowChrome.placeCenteredNonFlipped(leftTipLabel, x: leftW - 10 - tipW, width: tipW, centerY: leftHdrY + leftHdrH * 0.5)
        imageWell.frame = NSRect(x: 6, y: 6, width: leftW - 12, height: max(40, leftHdrY - 12))
        liveImageView.frame = NSRect(x: 10, y: 10, width: leftW - 20, height: max(32, leftHdrY - 20))

        // 3) 右侧独立「原文」与「译文」卡
        if isTranslationActive {
            transCard.isHidden = false
            let qrExtra: CGFloat = qrBannerBox.isHidden ? 0 : 34
            let netH = bodyH - cardGap
            let srcH = min(round(netH * 0.52), max(116, round(netH * 0.42) + qrExtra))
            let dstH = max(116, netH - srcH)
            sourceCard.frame = NSRect(x: rightX, y: bodyY + dstH + cardGap, width: rightW, height: srcH)
            transCard.frame = NSRect(x: rightX, y: bodyY, width: rightW, height: dstH)
            layoutSourceCardContent()
            layoutTranslationCardContent()
        } else {
            transCard.isHidden = true
            sourceCard.frame = panes.right
            layoutSourceCardContent()
        }

        // 4) 底部动作条
        let botBtnY = round((botH - 26) * 0.5)
        var leftFooterX = pad
        let psz = pinButton.intrinsicContentSize
        pinButton.frame = NSRect(x: leftFooterX, y: botBtnY, width: psz.width, height: psz.height)
        leftFooterX = pinButton.frame.maxX + ResultControlSpacing.actions
        if let tblBtn = tableCopyButton, !tblBtn.isHidden {
            let tsz = tblBtn.intrinsicContentSize
            tblBtn.frame = NSRect(x: leftFooterX, y: botBtnY, width: tsz.width, height: tsz.height)
        }

        let cpSz = copyButton.intrinsicContentSize
        copyButton.frame = NSRect(x: W - pad - cpSz.width, y: botBtnY, width: cpSz.width, height: cpSz.height)
        copySourceFooterBtn.isHidden = !isTranslationActive
        if isTranslationActive {
            let csSz = copySourceFooterBtn.intrinsicContentSize
            copySourceFooterBtn.frame = NSRect(x: copyButton.frame.minX - csSz.width - ResultControlSpacing.actions, y: botBtnY, width: csSz.width, height: csSz.height)
        }
    }

    func layoutSourceCardHeader() {
        let W = sourceCard.bounds.width, H = sourceCard.bounds.height
        let hdrH: CGFloat = 28
        let hdrY = H - hdrH

        let btnY = round(hdrY + (hdrH - 20) * 0.5)
        var rx = W - 8
        copySourceMiniBtn.frame = NSRect(x: rx - 20, y: btnY, width: 20, height: 20)
        rx = copySourceMiniBtn.frame.minX - ResultControlSpacing.tools

        if !exactModeButton.isHidden {
            exactModeButton.frame = NSRect(x: rx - 20, y: btnY, width: 20, height: 20)
            rx = exactModeButton.frame.minX - ResultControlSpacing.tools
        }

        let mergeSz = mergeModeButton.intrinsicContentSize
        mergeModeButton.frame = NSRect(x: rx - mergeSz.width, y: btnY, width: mergeSz.width, height: 20)
        rx = mergeModeButton.frame.minX - ResultControlSpacing.tools

        if let eng = ocrEnginePill {
            let engTitle = eng.items.indices.contains(eng.selectedIndex) ? eng.items[eng.selectedIndex] : ""
            let engW = min(132, max(88, ceil(GeekTheme.measureTextWidth(engTitle, font: .systemFont(ofSize: 10.5, weight: .medium))) + 42))
            eng.frame = NSRect(x: rx - engW, y: btnY, width: engW, height: 20)
            rx = eng.frame.minX - 6
        }

        sourceHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(sourceHeaderLabel, x: 12, width: sourceHeaderLabel.frame.width + 2, centerY: hdrY + hdrH * 0.5)
        statsLabel.sizeToFit()
        let statX = sourceHeaderLabel.frame.maxX + 6
        let statW = max(0, min(statsLabel.frame.width + 2, rx - statX))
        ResultWindowChrome.placeCenteredNonFlipped(statsLabel, x: statX, width: statW, centerY: hdrY + hdrH * 0.5)
    }

    private func layoutSourceCardContent() {
        let W = sourceCard.bounds.width, H = sourceCard.bounds.height
        layoutSourceCardHeader()
        var availTopY = H - 28 - 2
        if !qrBannerBox.isHidden {
            let qh: CGFloat = 30
            qrBannerBox.frame = NSRect(x: 8, y: availTopY - qh - 4, width: W - 16, height: qh)
            var rightBtnX = qrBannerBox.bounds.width - 5
            let qrBtnY = round((qh - 22) * 0.5)
            if !qrOpenBtn.isHidden {
                let osz = qrOpenBtn.intrinsicContentSize
                rightBtnX -= osz.width
                qrOpenBtn.frame = NSRect(x: rightBtnX, y: qrBtnY, width: osz.width, height: 22)
                rightBtnX -= ResultControlSpacing.actions
            }
            let csz = qrCopyBtn.intrinsicContentSize
            rightBtnX -= csz.width
            qrCopyBtn.frame = NSRect(x: rightBtnX, y: qrBtnY, width: csz.width, height: 22)
            ResultWindowChrome.placeCenteredNonFlipped(qrValueLabel, x: 10, width: max(40, rightBtnX - 16), centerY: qh * 0.5)
            availTopY = qrBannerBox.frame.minY - 4
        }
        textScrollView.frame = NSRect(x: 4, y: 2, width: W - 8, height: max(40, availTopY - 2))
        sourceCard.bodyMaxY = availTopY
        TextCardMetrics.syncTextViewBounds(textView, in: textScrollView)
    }

    private func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        ResultWindowChrome.makeLabel(text, size: size, weight: weight, color: color)
    }
}
