import AppKit
import Foundation
import MSnipCore

/// 独立纯文本翻译浮窗控制器（划词 + 输入 + 多引擎并行对照 + 原生词典/TTS + 快捷模式 + 弹性高度；关闭即释放）
@MainActor
final class TextTranslateWindowController: NSObject, NSWindowDelegate, NSTextViewDelegate, NSTextStorageDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }
    var onOpenSettings: (() -> Void)?
    var onOpenAccessibilityGuide: (() -> Void)?
    var onFontSizeChanged: ((CGFloat) -> Void)?
    var showDictionaryProvider: (() -> Bool)?
    var windowPlacementProvider: (() -> TextTranslateWindowPlacement)?
    var textTranslateHotKeyProvider: (() -> String?)?
    var canEnableSelection: (() -> Bool)?
    var historyItemsProvider: (() -> [TextTranslationHistoryItem])?
    var onRecordHistory: ((TextTranslationHistoryItem) -> Void)?
    var onClearHistory: (() -> Void)?

    var window: OCRFloatingWindow?
    var editorFontSize: CGFloat = 13.5

    // 顶栏与语种控制行
    var modeBar: TextTranslateModeBar!
    var historyBtn: OCRPillButton!
    var settingsBtn: OCRPillButton!
    var themeBtn: OCRPillButton!
    var pinBtn: OCRPillButton!

    var languageGroup: NSView!
    var engineGroup: NSView!
    var sourceLangPill: LightDropdownPill!
    var swapLangBtn: OCRPillButton!
    var targetLangPill: LightDropdownPill!
    var enginePill: LightDropdownPill!
    var compareBtn: OCRPillButton!

    // 辅助功能未授权轻提醒（仅划词入口且未授权时显示）
    var axBanner: NSView!
    var axBannerLabel: NSTextField!
    var axGrantBtn: OCRPillButton!

    // 原文卡片
    var sourceCard: NSView!
    var sourceHeaderLabel: NSTextField!
    var sourceCountLabel: NSTextField!
    var mergeLinesBtn: OCRPillButton!
    var splitCodeBtn: OCRPillButton!
    var sourceSpeakBtn: OCRPillButton!
    var clearBtn: OCRPillButton!
    var translateNowBtn: OCRPillButton!
    var sourceScrollView: NSScrollView!
    var sourceTextView: NSTextView!
    var sourcePlaceholderLabel: NSTextField!

    // 可选系统内建词典卡片（查词时毫秒弹出）
    var dictionaryCard: DictionaryCardView!

    // 译文卡片组（单引擎直接展示单卡，多引擎并行时在滚动区内垂直并排流式展示）
    var resultsScrollView: NSScrollView!
    var resultsDocView: NSView!
    var resultCards: [TranslationResultCardView] = []
    var selectedResultCardKey: String?

    // 底栏
    var hintLabel: NSTextField!
    var selectionRuleButton: OCRPillButton!
    var selectionRule: SelectionAppRule?
    var pasteBackBtn: OCRPillButton!
    var copyBtn: OCRPillButton!

    // 会话状态
    let speechPronouncer = SpeechPronouncer()
    var sourceApp: NSRunningApplication?
    var rawSourceBeforeMerge: String?
    var currentDictEntry: SystemDictionaryEntry?
    var selectedMode: TranslationTaskMode = .translate
    var isPinned: Bool = ResultWindowKind.textTranslate.isAlwaysOnTop
    var autoMergeLines: Bool = TranslationService.shared.settings.autoMergeLineBreaks
    /// 源语种只在这个窗口里生效，不写进全局设置（截图翻译始终自动检测）
    var selectedSourceLang: TranslationSourceLang = .auto
    var selectedTargetLang: TranslationTargetLang = TranslationService.shared.settings.targetLang
    var selectedEngineID: UUID? = TranslationService.shared.settings.activeProfileID
    var compareProfileIDs: [UUID] = TranslationService.shared.settings.compareProfileIDs
    var needsAccessibilityBanner = false
    var isSuppressingAutoClose = false
    var isApplyingProgrammaticSourceEdit = false
    var isProgrammaticResize = false
    var userManuallyResized = false
    var pendingAutoHeightAfterPopover = false
    /// 多引擎译文区上次布局时是否超出一屏；从放得下变成放不下时闪一下滚动条
    var resultsOverflowHinted = false
    var translationToken: UInt64 = 0
    var translationTask: Task<Void, Never>?
    var dictionaryTask: Task<Void, Never>?
    private var pendingAutoCloseWork: DispatchWorkItem?
    private var cancelExternalClicks: (() -> Void)?
    private var clickGeneration: UInt64 = 0
    // 全局观察只收到其他应用的事件。窗内、子窗口和 MSnip 的其他窗口均不会触发，也不拦截原点击。
    var observeExternalClicks: (@escaping (TimeInterval) -> Void) -> (() -> Void)? = { handler in
        guard let token = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                           handler: { handler($0.timestamp) }) else { return nil }
        return { NSEvent.removeMonitor(token) }
    }
    var copyFeedbackWork: DispatchWorkItem?
    var streamingRelayoutWork: DispatchWorkItem?
    var sessionResultCache = TranslationSessionCache()
    var cachedDictSource: String?
    var cachedDictEntry: SystemDictionaryEntry?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    deinit {
        cancelExternalClicks?()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    @inline(never)
    var activeCompareProfiles: [TranslationProviderProfile] {
        let enabled = TranslationService.shared.selectableProfiles
        var seen: [UUID] = []
        var out: [TranslationProviderProfile] = []
        for id in compareProfileIDs where !seen.contains(id) {
            if let p = enabled.first(where: { $0.id == id }) {
                seen.append(id)
                out.append(p)
                if out.count >= CompareEngineSelection.maxParallelCount { break }
            }
        }
        return out
    }

    /// 当前任务模式下实际参与并行对照的服务（润色 / 纠错 / 解释自动跳过非大模型服务）
    @inline(never)
    var modeCompareProfiles: [TranslationProviderProfile] {
        let list = activeCompareProfiles
        guard list.count >= 2 else { return [] }
        return CompareEngineSelection.profilesForMode(list, mode: selectedMode)
    }

    var isParallelMode: Bool { modeCompareProfiles.count >= 2 }

    /// 并行模式下因过滤非大模型而仅剩 1 个大模型服务时，保留其引擎卡片身份以保持视觉一致
    @inline(never)
    var soloParallelProfile: TranslationProviderProfile? {
        guard selectedMode.requiresLLM else { return nil }
        let list = modeCompareProfiles
        return list.count == 1 ? list[0] : nil
    }

    @inline(never)
    var effectiveSingleEngineID: UUID? {
        soloParallelProfile?.id ?? currentSingleEngineID
    }

    @inline(never)
    var currentSingleEngineID: UUID? {
        let enabled = TranslationService.shared.selectableProfiles
        if let id = selectedEngineID, enabled.contains(where: { $0.id == id }) { return id }
        if let active = TranslationService.shared.settings.resolvedActiveProfile?.id,
           enabled.contains(where: { $0.id == active }) { return active }
        return enabled.first?.id
    }

    @inline(never)
    var effectiveCompareSelectionIDs: [UUID] {
        CompareEngineSelection.effectiveSelected(
            compareIDs: compareProfileIDs,
            activeSingleID: currentSingleEngineID,
            availableIDs: TranslationService.shared.selectableProfiles.map(\.id)
        )
    }

    /// 呈现轻量翻译浮窗：`initialText` 非空时立即自动翻译（划词翻译），为空时聚焦原文输入框（输入翻译）
    func present(
        initialText: String? = nil,
        sourceApp: NSRunningApplication? = nil,
        needsAccessibilityHint: Bool = false,
        restoredMenuText: Bool = false,
        anchorPoint: NSPoint? = nil
    ) {
        translationTask?.cancel()
        dictionaryTask?.cancel()
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        speechPronouncer.stop()
        translationToken &+= 1

        let cfg = TranslationService.shared.settings
        // 源语种沿用这个窗口上次的选择（新窗口为自动检测），不从全局读取
        selectedTargetLang = cfg.targetLang
        selectedEngineID = cfg.activeProfileID
        compareProfileIDs = cfg.compareProfileIDs
        autoMergeLines = cfg.autoMergeLineBreaks
        isPinned = ResultWindowKind.textTranslate.isAlwaysOnTop
        self.sourceApp = sourceApp
        self.needsAccessibilityBanner = needsAccessibilityHint && (initialText == nil)
        self.currentDictEntry = nil
        self.pendingAutoHeightAfterPopover = false

        ensureWindowCreated()
        guard let win = window else { return }
        configureSelectionRule(SelectionAppRule(sourceApp?.bundleIdentifier), name: sourceApp?.localizedName,
                               restoredMenuText: restoredMenuText)
        if !win.isVisible { userManuallyResized = false }

        rebuildResultCards()
        syncControlsFromState()

        let trimmed = initialText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            rawSourceBeforeMerge = trimmed
            let prepared = autoMergeLines ? TextTranslationPipeline.mergeLineBreaks(trimmed) : trimmed
            setSourceTextProgrammatically(prepared)
        } else {
            rawSourceBeforeMerge = nil
            setSourceTextProgrammatically("")
        }
        resetResultCardsText(placeholder: "")
        dictionaryCard.isHidden = true

        updateSourceMeta(autoResize: false)
        if let key = textTranslateHotKeyProvider?(), !key.isEmpty {
            sourcePlaceholderLabel.stringValue = L("输入文字按 ↩ 翻译 · 选中文字按 %@ 划词", key)
        } else {
            sourcePlaceholderLabel.stringValue = L("输入或粘贴文字，按 ↩ 翻译（⇧↩ 换行）")
        }
        updatePasteBackButtonVisibility()

        let targetPoint = anchorPoint ?? NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(targetPoint) }) ?? NSScreen.main ?? NSScreen.screens.first
        let shouldReposition = !win.isVisible
            || (targetScreen.map { WindowPlacementGeometry.repositionVisibleFrame(win.frame, onto: $0.visibleFrame) != nil } ?? false)
        if shouldReposition {
            let frame = resolveInitialFrame(near: targetPoint, minSize: win.minSize)
            isProgrammaticResize = true
            win.setFrame(frame, display: true)
            isProgrammaticResize = false
        }
        relayoutContent(autoAdjustHeight: !userManuallyResized)
        applyWindowLevelAndPin()
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)

        isSuppressingAutoClose = false
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
        syncOutsideClickMonitor()
        ResultWindowChrome.alignTrafficLights(in: win, barHeight: 32, customX: [12])
        if trimmed.isEmpty {
            win.makeFirstResponder(sourceTextView)
        }
        if !trimmed.isEmpty {
            triggerTranslation()
        }
    }

    func ensureWindowCreated() {
        if window != nil { return }
        let panel = OCRFloatingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 260),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = L("文本翻译")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.minSize = NSSize(width: 410, height: 230)
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.closeWindow() }
        panel.onQuickCopy = { [weak self] in self?.copyActiveResult(closeAfterIfUnpinned: false) }
        panel.onPasteBack = { [weak self] in self?.performPasteBack() }
        panel.onFontZoom = { [weak self] step in self?.adjustFontSize(step) }

        let root = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        root.wantsLayer = true
        panel.contentView = root
        self.window = panel

        speechPronouncer.onStateChanged = { [weak self] activeOwner in
            self?.syncSpeakingIndicators(activeOwnerID: activeOwner)
        }

        buildSubtree(in: root)
        rebuildResultCards()
        applyFontSize(editorFontSize)
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: false)

        // 划词小窗可能还没拿到键盘焦点就切出了应用，此时不会收到窗口失焦通知。
        windowObservers = ResultWindowChrome.observeAppActivation(of: panel) { [weak self] active in
            self?.appActivationChanged(active)
        }
        windowObservers.append(NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance) }
        })
    }

    /// 划词时小窗可能始终没拿到焦点。外部按下无需等应用失活，也不走切换应用的延时。
    func syncOutsideClickMonitor() {
        stopOutsideClickMonitor()
        guard !isPinned, isWindowVisible, !InputEventAccess.shared.applicationReplaced else { return }
        let generation = clickGeneration, start = ProcessInfo.processInfo.systemUptime
        cancelExternalClicks = observeExternalClicks { [weak self] timestamp in
            guard let self, generation == self.clickGeneration, timestamp >= start,
                  let window = self.window, !NSApp.isHidden, self.canAutoClose else { return }
            // close() 先发 windowWillClose。先把隐藏操作交给 WindowServer，
            // 避免同一轮主线程上的监听移除、朗读停止和视图清理拖住画面。
            window.orderOut(nil)
            CATransaction.flush()
            window.close()
        }
    }

    func stopOutsideClickMonitor() {
        clickGeneration &+= 1
        cancelExternalClicks?()
        cancelExternalClicks = nil
    }

    func closeWindow() {
        FloatingTooltipHUD.hideAll()
        LanguagePickerPopover.shared.closeIfShown()
        MSnipOptionPopover.shared.closeIfShown()
        window?.close()
    }

    // MARK: - NSWindowDelegate

    func windowWillStartLiveResize(_ notification: Notification) {
        if !isProgrammaticResize { userManuallyResized = true }
    }

    var usesFixedPlacement: Bool {
        isPinned || (windowPlacementProvider?() == .fixed)
    }

    func windowDidResize(_ notification: Notification) {
        relayoutContent(autoAdjustHeight: false)
        if !isProgrammaticResize, let win = window, win.isVisible {
            ResultWindowKind.textTranslate.saveFrame(win.frame)
            if usesFixedPlacement { ResultWindowKind.textTranslate.saveFixedFrame(win.frame) }
        }
    }

    func windowDidMove(_ notification: Notification) {
        if !isProgrammaticResize, let win = window, win.isVisible {
            ResultWindowKind.textTranslate.saveFrame(win.frame)
            if usesFixedPlacement { ResultWindowKind.textTranslate.saveFixedFrame(win.frame) }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        isSuppressingAutoClose = false
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: 32, customX: [12])
        if let win = window { ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true) }
    }

    private var canAutoClose: Bool {
        guard let window, window.isVisible, !window.isMiniaturized, window.attachedSheet == nil else { return false }
        return !isPinned && !isSuppressingAutoClose && NSApp.modalWindow == nil
            && !LanguagePickerPopover.shared.isShown && !MSnipOptionPopover.shared.isActive
    }

    private func appActivationChanged(_ active: Bool) {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        guard !active, canAutoClose else { return }
        // 等系统完成焦点交接再复核，切回应用、固定窗口或展开菜单时都要保留当前译文。
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingAutoCloseWork = nil
            guard !NSApp.isActive, !NSApp.isHidden, self.window?.isKeyWindow == false, self.canAutoClose else { return }
            self.closeWindow()
        }
        pendingAutoCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func windowWillClose(_ notification: Notification) {
        stopOutsideClickMonitor()
        FloatingTooltipHUD.hideAll()
        speechPronouncer.stopAndRelease()
        translationTask?.cancel(); translationTask = nil
        dictionaryTask?.cancel(); dictionaryTask = nil
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        copyFeedbackWork?.cancel(); copyFeedbackWork = nil
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        LanguagePickerPopover.shared.closeIfShown()
        MSnipOptionPopover.shared.closeIfShown()
        if let f = window?.frame, userManuallyResized || isPinned {
            ResultWindowKind.textTranslate.saveFrame(f)
        }
        sourceApp = nil
        selectionRule = nil
        currentDictEntry = nil
        sessionResultCache.removeAll()
        cachedDictSource = nil
        cachedDictEntry = nil
        pendingAutoHeightAfterPopover = false
        resultCards.removeAll()
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        windowObservers.removeAll()
        sourceTextView?.textStorage?.delegate = nil
        sourceTextView?.delegate = nil
        window?.delegate = nil; window?.contentView = nil; window = nil
        onWindowClosed?()
    }

    // MARK: - 原文编辑

    // 输入法组字先写入文本存储，选词后才触发 textDidChange。组字期间只切换提示。
    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        let hasText = textStorage.length > 0
        MainActor.assumeIsolated { sourcePlaceholderLabel.isHidden = hasText }
    }

    func textDidChange(_ notification: Notification) {
        guard !isApplyingProgrammaticSourceEdit else { return }
        rawSourceBeforeMerge = nil
        if needsAccessibilityBanner && !sourceTextView.string.isEmpty {
            needsAccessibilityBanner = false
        }
        updateSourceMeta(autoResize: true)
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === sourceTextView else { return false }
        // 输入框会把 Esc 当作「补全」自己处理掉，窗口的 cancelOperation 收不到：这里直接关窗（输入法组字中除外）
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) || commandSelector == #selector(NSResponder.complete(_:)) {
            if textView.hasMarkedText() { return false }
            closeWindow()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if textView.hasMarkedText() { return false }
            let mods = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if mods.contains(.shift) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if mods.isEmpty {
                triggerTranslation(forceRefresh: true)
                return true
            }
        }
        return false
    }

    // MARK: - Window Framing Helpers

    func applyWindowLevelAndPin() {
        guard let win = window else { return }
        ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true)
        syncPinButton()
    }

    func resolveInitialFrame(near point: NSPoint, minSize: NSSize) -> NSRect {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return NSRect(x: 200, y: 200, width: 450, height: 260) }
        let defaultSize = NSSize(width: 450, height: 260)
        if usesFixedPlacement {
            let fallbackW = ResultWindowKind.textTranslate.savedSize?.width ?? defaultSize.width
            return WindowPlacementGeometry.resolveTopAnchoredFrame(
                saved: ResultWindowKind.textTranslate.savedFixedFrame,
                defaultSize: NSSize(width: fallbackW, height: defaultSize.height),
                minSize: minSize,
                targetVisibleFrame: screen.visibleFrame
            )
        }
        return WindowPlacementGeometry.resolveCursorAnchoredFrame(
            near: point,
            savedWidth: ResultWindowKind.textTranslate.savedSize?.width,
            defaultSize: defaultSize,
            minSize: minSize,
            targetVisibleFrame: screen.visibleFrame
        )
    }

    func recordReadSourceLanguageIfNeeded(source: String, sourceLang: TranslationSourceLang, mode: TranslationTaskMode) {
        guard mode == .translate else { return }
        TranslationService.shared.recordReadTranslation(
            appKey: TranslationService.appMemoryKey(for: sourceApp),
            sourceText: source,
            explicitSource: sourceLang
        )
    }
}
