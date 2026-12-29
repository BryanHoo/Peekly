import AppKit
import Foundation
import MSnipCore

/// 四标签设置窗口，分别提交翻译服务、识字和公式的实际修改。
@MainActor
final class TranslationSettingsWindow: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, ReleasableWindowOwner {
    enum SettingsTab: Int, CaseIterable {
        case general = 0, shortcuts = 1, ocrAndLatex = 2, translation = 3
        var title: String {
            switch self {
            case .general:     return L("通用")
            case .shortcuts:   return L("快捷键")
            case .ocrAndLatex: return L("识字与翻译")
            case .translation: return L("模型与服务")
            }
        }
    }

    var onAppConfigMutated: (((inout AppConfig) -> Void) -> Void)?
    var onPreviewPinGlow: ((CGFloat) -> Void)?
    var appConfigProvider: (() -> AppConfig)?
    var isPriorityTapSuspendedProvider: (() -> Bool)?
    var isPriorityTapActiveProvider: (() -> Bool)?
    var onReapplyHotKeys: (() -> Void)?
    var onBeginHotKeyRecording: (() -> Void)?
    var onEndHotKeyRecording: (() -> Void)?
    var onOpenPermissionGuide: ((PermissionPane?) -> Void)?
    var availableUpdateVersionProvider: (() -> String?)?
    var availableUpdateNotesProvider: (() -> String?)?
    var onOpenUpdatePage: (() -> Void)?
    var onSettingsOpened: (() -> Void)?
    var onCheckForUpdatesNow: (() -> Void)?

    var window: GeekSettingsWindowPanel?
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }
    nonisolated(unsafe) var appearanceObserver: NSObjectProtocol?
    nonisolated(unsafe) var activationObserver: NSObjectProtocol?
    nonisolated(unsafe) var outsideClickMonitor: Any?
    nonisolated(unsafe) var localOutsideClickMonitor: Any?
    var pendingAutoCloseWork: DispatchWorkItem?
    var isSuppressingAutoClose = false
    var autoCloseGraceToken: UInt64 = 0
    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = activationObserver { NotificationCenter.default.removeObserver(obs) }
        if let mon = outsideClickMonitor { NSEvent.removeMonitor(mon) }
        if let mon = localOutsideClickMonitor { NSEvent.removeMonitor(mon) }
    }
    var activeTab: SettingsTab = .general
    var topBarView: GeekSurfaceView!
    var footerBarView: GeekSurfaceView!
    var footerDirBtn: GeekButton!
    var footerTipLabel: NSTextField!
    var topPinBtn: GeekButton!
    var topGithubBtn: GeekButton!
    var isPinned: Bool = UserDefaults.standard.bool(forKey: TranslationSettingsWindow.pinnedDefaultsKey)
    var brandTitleView: GeekBrandTitleView!
    var tabSegment: GeekSegmentControl!
    private(set) var loadedPages: [SettingsTab: GeekFlippedView] = [:]
    var translationListCard: GeekCardView!

    // 通用页控件
    var loginSwitch: GeekToggleSwitch!; var tipsSwitch: GeekToggleSwitch!; var keychainSwitch: GeekToggleSwitch!
    var autoSnapWindowSwitch: GeekToggleSwitch!
    var autoSnapControlSwitch: GeekToggleSwitch!
    var menuBarIconSwitch: GeekToggleSwitch?
    var saveDirPathLabel: NSTextField!
    var screenPermRow: GeekDotLabel!; var axPermRow: GeekDotLabel!
    var screenPermBtn: GeekButton!; var axPermBtn: GeekButton!
    var modeControls = GeneralModeControls()
    var ocrLatex = OCRLatexSettingsControls()

    // 快捷键页控件（双子模式：全局热键 + 截图内按键）
    var shortcutSubMode: Int = 0
    var shortcutModeSegment: GeekSegmentControl!
    var globalShortcutsBox: GeekFlippedView!
    var canvasShortcutsBox: GeekFlippedView!
    var activeRecordingSlot: GlobalHotKeyAction?
    var activeCanvasRecording: CanvasAction?
    var isRecordingHotKey: Bool { activeRecordingSlot != nil || activeCanvasRecording != nil }
    var hotKeyEnableLabel: NSTextField!
    var hotKeyEnableSwitch: GeekToggleSwitch!
    var resetShortcutsBtn: GeekButton!
    var presetPill: GeekDropdownPill!
    var presetLabel: NSTextField?
    var hotKeyHintLabel: NSTextField!
    var canvasKeyHintLabel: NSTextField!
    var hotKeyPills: [GlobalHotKeyAction: GeekHotKeyPill] = [:]
    var canvasKeyPills: [CanvasAction: GeekHotKeyPill] = [:]
    var shortcutAudit = ShortcutConflictUIState()

    // 翻译页状态与控件
    var persistence = SettingsPersistence()
    lazy var draft = persistence.loadTranslation()
    private var savedDraft: TranslationSettingsConfig?
    var selectedIndex: Int = 0
    // 行号会在删除服务时复用。只有表单仍属于同一服务，才能提交编辑或保留明文状态。
    var formProfileID: UUID?
    var isAPIKeyRevealed = false
    var isAdvancedExpanded = false
    var targetLangPill: GeekDropdownPill!
    var replaceTargetLangPill: GeekDropdownPill?

    var tableView: NSTableView!
    var addBtn: GeekButton!
    var removeBtn: GeekButton!

    var detailContainer: GeekCardView!; var detailHeaderTitle: NSTextField!; var detailHeaderSubtitle: NSTextField!
    var setDefaultBtn: GeekButton!; var formScrollView: NSScrollView!; var formContentView: GeekFlippedView!
    var guideCard: GeekFlippedView!
    var guideLabel: NSTextField!
    var getKeyBtn: GeekButton!
    var nameRow: GeekFlippedView!
    var nameField: NSTextField!
    var kindRow: GeekFlippedView!
    var kindPill: GeekDropdownPill!
    var llmProtocolRow: GeekFlippedView!
    var llmProtocolPill: GeekDropdownPill!
    var presetRowView: GeekFlippedView!
    var llmPresetPill: GeekDropdownPill!
    var presetGetKeyBtn: GeekButton!
    var nativeCardBox: GeekFlippedView!
    var nativeInfoLabel: NSTextField!

    var appIdRow: GeekFlippedView!
    var appIdLabel: NSTextField!
    var appIdField: NSTextField!
    var endpointRow: GeekFlippedView!
    var endpointLabel: NSTextField!
    var endpointField: NSTextField!
    var apiKeyRow: GeekFlippedView!
    var apiKeyLabel: NSTextField!
    var apiKeySecureBox: GeekInputBox!
    var apiKeyPlainBox: GeekInputBox!
    var apiKeySecureField: NSSecureTextField!
    var apiKeyPlainField: NSTextField!
    var pasteKeyBtn: GeekButton!
    var eyeToggleBtn: GeekButton!
    var modelRow: GeekFlippedView!
    var modelLabel: NSTextField!
    var modelInputBox: GeekInputBox!
    var modelField: NSTextField!
    var fetchModelsBtn: GeekButton!
    var pickCachedModelBtn: GeekButton!
    var advancedToggleBtn: GeekButton!
    var extra1Row: GeekFlippedView!
    var extraLabel1: NSTextField!
    var extraField1: NSTextField!
    var extra2Row: GeekFlippedView!
    var extraLabel2: NSTextField!
    var extraField2: NSTextField!
    var testBtn: GeekButton!; var testStatusLabel: NSTextField!
    var activeTestTask: Task<Void, Never>?; var activeFetchModelsTask: Task<Void, Never>?

    func show(tab: SettingsTab? = nil) {
        if let win = window, win.isVisible || win.isMiniaturized {
            if let tab, activeTab != tab { switchTab(tab) }
            if win.isMiniaturized { win.deminiaturize(nil) }
            if let vf = MSnipUITheme.activeScreen?.visibleFrame,
               let moved = WindowPlacementGeometry.repositionVisibleFrame(win.frame, onto: vf) {
                win.setFrame(moved, display: true)
            }
            beginShowingAutoCloseGrace()
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            installOutsideClickDismissMonitors()
            return
        }
        prepareToShow(tab: tab ?? .general)
        beginShowingAutoCloseGrace()
        NSApp.activate(ignoringOtherApps: true)
        if let win = window {
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main ?? NSScreen.screens.first
            let targetSize = resolvedInitialWindowSize(on: screen)
            let curSize = win.contentView?.bounds.size ?? win.frame.size
            if abs(curSize.width - targetSize.width) > 0.5 || abs(curSize.height - targetSize.height) > 0.5 {
                win.setContentSize(targetSize)
                layoutSettingsWindow()
            }
            MSnipUITheme.centerOnActiveScreen(win)
        }
        window?.makeKeyAndOrderFront(nil)
        installOutsideClickDismissMonitors()
        onSettingsOpened?()
    }

    func refreshAvailableUpdate(_ version: String?, notes: String? = nil) {
        brandTitleView?.availableUpdateVersion = version
        brandTitleView?.availableUpdateNotes = notes
        if let w = window?.contentView?.bounds.width { layoutTopBar(width: w) }
    }

    func prepareToShow(tab: SettingsTab) {
        draft = persistence.loadTranslation()
        if draft.profiles.isEmpty {
            draft.profiles = TranslationSettingsConfig.defaultStarterProfiles()
        }
        savedDraft = draft
        if let activeID = draft.activeProfileID,
           let idx = draft.profiles.firstIndex(where: { $0.id == activeID }) {
            selectedIndex = idx
        } else {
            selectedIndex = 0
        }

        ensureWindowBuilt()
        refreshSaveStatus()
        isPinned = UserDefaults.standard.bool(forKey: Self.pinnedDefaultsKey)
        syncPinButtonAndWindowLevel()
        refreshAvailableUpdate(availableUpdateVersionProvider?(), notes: availableUpdateNotesProvider?())
        applyAppearanceMode(appConfigProvider?().appearanceMode ?? GeekTheme.currentMode, persist: false)
        applySurfaceStyle(appConfigProvider?().surfaceStyle ?? GeekTheme.currentSurfaceStyle, persist: false)
        testBtn?.isEnabled = true; fetchModelsBtn?.isEnabled = true
        ocrLatex.ocrTestBtn?.isEnabled = true; ocrLatex.latexTestBtn?.isEnabled = true
        syncVisionModelButtons()
        cancelInlineHotKeyRecording(restoreHotKeys: false)
        displayTab(tab)
    }

    func ensureWindowBuilt() {
        if window != nil { return }
        let W = Self.defaultWindowSize.width, H = Self.defaultWindowSize.height
        let win = GeekSettingsWindowPanel(
            contentRect: NSRect(x: 0, y: 0, width: W, height: H),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = ""
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.animationBehavior = .none
        win.minSize = Self.minWindowSize
        win.standardWindowButton(.closeButton)?.isHidden = true
        win.standardWindowButton(.miniaturizeButton)?.isHidden = true
        win.standardWindowButton(.zoomButton)?.isHidden = true
        win.appearance = GeekTheme.windowAppearance
        win.backgroundColor = GeekTheme.windowBg
        win.level = .normal
        win.collectionBehavior = [.moveToActiveSpace]
        win.autorecalculatesKeyViewLoop = true // 打开「键盘导航」后按位置顺序 Tab 经过各控件
        win.delegate = self
        win.onKeyDownIntercept = { [weak self] ev in
            self?.handleInlineHotKeyEvent(ev) ?? false
        }

        let root = GeekSurfaceView(frame: NSRect(x: 0, y: 0, width: W, height: H), fill: GeekTheme.windowBg)
        root.autoresizingMask = [.width, .height]
        win.contentView = root

        buildTopBar(in: root, width: W)
        buildFooterBar(in: root, width: W, y: H - 42)
        GeekAccessibility.linkRowLabels(in: root)
        self.window = win
        layoutSettingsWindow()
        if appearanceObserver == nil {
            appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshSettingsWindowAppearance() }
            }
        }
    }

    private func buildTopBar(in root: GeekFlippedView, width W: CGFloat) {
        let bar = GeekSurfaceView(frame: NSRect(x: 0, y: 0, width: W, height: 58), fill: GeekTheme.barBg)
        bar.autoresizingMask = [.width]
        topBarView = bar
        root.addSubview(bar)

        bar.addSubview(GeekWindowCloseButton(frame: NSRect(x: 14, y: 15, width: 18, height: 28), kind: .close))
        bar.addSubview(GeekWindowCloseButton(frame: NSRect(x: 34, y: 15, width: 18, height: 28), kind: .minimize))
        bar.addSubview(GeekWindowCloseButton(frame: NSRect(x: 54, y: 15, width: 18, height: 28), kind: .zoom))
        let appVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let brand = GeekBrandTitleView(frame: NSRect(x: 76, y: 0, width: 136, height: 58), version: "v\(appVer)")
        brand.onVersionClick = { [weak self] in
            guard let self else { return }
            if self.brandTitleView?.availableUpdateVersion != nil {
                self.onOpenUpdatePage?()
            } else {
                self.onCheckForUpdatesNow?()
            }
        }
        brandTitleView = brand
        bar.addSubview(brand)

        tabSegment = GeekSegmentControl(
            items: SettingsTab.allCases.map(\.title),
            symbols: ["slider.horizontal.3", "command", "text.viewfinder", "cpu"],
            selectedIndex: 0
        )
        tabSegment.frame = NSRect(x: round((W - 432) * 0.5), y: 12, width: 432, height: 34)
        tabSegment.setAccessibilityLabel(L("设置"))
        tabSegment.onSelect = { [weak self] idx in
            guard let tab = SettingsTab(rawValue: idx) else { return }
            self?.switchTab(tab)
        }
        bar.addSubview(tabSegment)

        let pinBtn = GeekButton(title: "", symbol: isPinned ? "pin.fill" : "pin", style: isPinned ? .accent : .subtle)
        pinBtn.frame = NSRect(x: W - 28 - 30, y: 14, width: 30, height: 30)
        pinBtn.onClick = { [weak self] in self?.togglePin() }
        topPinBtn = pinBtn
        bar.addSubview(pinBtn)

        let githubBtn = GeekButton(title: "", style: .subtle)
        githubBtn.frame = NSRect(x: pinBtn.frame.minX - 8 - 30, y: 14, width: 30, height: 30)
        githubBtn.toolTip = L("在浏览器打开 GitHub 项目主页")
        githubBtn.setAccessibilityLabel(L("GitHub 项目主页"))
        githubBtn.customIconDrawer = { ctx, rect, tint in
            GeekTheme.drawGitHubMark(in: rect, ctx: ctx, tint: tint)
        }
        githubBtn.onClick = { NSWorkspace.shared.open(UpdateCheck.repositoryPage) }
        topGithubBtn = githubBtn
        bar.addSubview(githubBtn)

        let themeBtn = GeekButton(title: L("明亮"), symbol: "sun.max", style: .subtle)
        themeBtn.frame = NSRect(x: githubBtn.frame.minX - 8 - 76, y: 14, width: 76, height: 30)
        themeBtn.onClick = { [weak self] in self?.toggleDarkLightQuick() }
        modeControls.themeToggleBtn = themeBtn
        bar.addSubview(themeBtn)

        let topBorder = GeekSurfaceView(frame: NSRect(x: 0, y: 57, width: W, height: 1), fill: GeekTheme.border)
        topBorder.autoresizingMask = [.width]
        bar.addSubview(topBorder)
        syncPinButtonAndWindowLevel()
        layoutTopBar(width: W)
    }

    private func buildFooterBar(in root: GeekFlippedView, width W: CGFloat, y: CGFloat) {
        let foot = GeekSurfaceView(frame: NSRect(x: 0, y: y, width: W, height: 42), fill: GeekTheme.barBg)
        foot.autoresizingMask = [.width, .minYMargin]
        footerBarView = foot
        root.addSubview(foot)
        let footBorder = GeekSurfaceView(frame: NSRect(x: 0, y: 0, width: W, height: 1), fill: GeekTheme.border)
        footBorder.autoresizingMask = [.width]
        foot.addSubview(footBorder)

        let dirBtn = GeekButton(title: L("打开配置目录"), symbol: "folder", style: .ghost)
        dirBtn.contentAlignment = .left
        dirBtn.toolTip = L("在 Finder 中打开 Peekly 配置文件夹（含 config.json 与 translation_providers.json）")
        dirBtn.frame = NSRect(x: 20, y: 7, width: dirBtn.widthFitting(atLeast: 126), height: 28)
        dirBtn.onClick = { [weak self] in self?.revealConfigDirectory() }
        footerDirBtn = dirBtn
        foot.addSubview(dirBtn)

        let tip = NSTextField(labelWithString: L("自动保存 · ⌘W 关闭"))
        tip.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        tip.textColor = GeekTheme.inkMuted
        tip.alignment = .right
        let tipW = max(176, ceil(tip.intrinsicContentSize.width) + 2)
        GeekTheme.placeCentered(tip, x: W - 28 - tipW, width: tipW, centerY: 21.0)
        tip.autoresizingMask = [.minXMargin]
        footerTipLabel = tip
        foot.addSubview(tip)
    }

    func switchTab(_ tab: SettingsTab) {
        HotKeyConflictPopover.shared.closeIfShown(); ProviderAddAndPresetPopover.shared.closeIfShown(); MSnipOptionPopover.shared.closeIfShown()
        stopLiveHotKeyProbe(restoreHotKeys: true)
        cancelInlineHotKeyRecording(restoreHotKeys: true)
        flushActiveSettingsPage()
        displayTab(tab)
    }

    func loadPage(_ tab: SettingsTab, in root: NSView) -> GeekFlippedView {
        if let page = loadedPages[tab] { return page }
        // 控件按默认窗宽排版并配对旁白标签，再适配当前大小，缩过窗口后首次切页也一致。
        let page = GeekFlippedView(frame: Self.pageFrame(for: Self.defaultWindowSize))
        page.autoresizingMask = [.width, .height]
        page.isHidden = true
        root.addSubview(page, positioned: .below, relativeTo: footerBarView)
        switch tab {
        case .general: buildGeneralPage(in: page)
        case .shortcuts: buildShortcutsPage(in: page)
        case .ocrAndLatex: buildOCRAndLatexPage(in: page)
        case .translation: buildTranslationPage(in: page)
        }
        GeekAccessibility.linkRowLabels(in: page)
        loadedPages[tab] = page
        layoutSettingsWindow()
        return page
    }

    private func displayTab(_ tab: SettingsTab) {
        guard let root = window?.contentView else { return }
        let prevTab = activeTab
        let isChangingTab = (tab != prevTab)
        if isChangingTab {
            if prevTab == .translation, loadedPages[prevTab] != nil { cancelProfileRequests() }
            loadedPages[prevTab]?.isHidden = true
        }
        activeTab = tab
        tabSegment.selectedIndex = tab.rawValue
        let nextPage = loadPage(tab, in: root)
        switch tab {
        case .general: refreshGeneralPageUI()
        case .shortcuts: _ = rescanHotKeyConflicts()
        case .ocrAndLatex: refreshOCRAndLatexUI()
        case .translation:
            refreshTopBarPopups()
            tableView.reloadData()
            tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
            loadSelectedProfileIntoForm()
        }
        nextPage.isHidden = false
        refreshPermissionsRows()
        if isChangingTab, window?.isVisible == true {
            let dir: CGFloat = tab.rawValue > prevTab.rawValue ? 1.0 : -1.0
            MSnipUITheme.animateTabPageEntrance(nextPage, fromDirection: dir)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { draft.profiles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard draft.profiles.indices.contains(row) else { return nil }
        let p = draft.profiles[row]
        let issue = p.configurationIssue
        let isPrimary = p.id == draft.activeProfileID && p.isEnabled && issue == nil
        let dotColor: NSColor = !p.isEnabled
            ? GeekTheme.inkMuted
            : (isPrimary ? GeekTheme.emerald : (issue == nil ? GeekTheme.accent : GeekTheme.amber))
        let badge = issue?.setupStatus ?? (isPrimary ? L("使用中") : (issue == nil ? L("已就绪") : L("填 Key")))
        let stateDesc = issue?.setupStatus ?? (isPrimary ? L("当前使用中") : (issue == nil ? L("已就绪") : L("待填写密钥")))
        let tip = p.endpoint.isEmpty ? L("%@（%@）", p.displayName, stateDesc) : L("%@（%@）\n%@", p.displayName, stateDesc, p.endpoint)
        return ProviderRowCellView(title: p.displayName, badge: badge, isPrimary: isPrimary, isReady: issue == nil,
                                   isSelected: row == selectedIndex, dotColor: dotColor, fullTooltip: tip)
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        guard row >= 0, row != selectedIndex, draft.profiles.indices.contains(row) else { return }
        if apiKeyPlainField.currentEditor() != nil || apiKeySecureField.currentEditor() != nil {
            window?.makeFirstResponder(tableView)
        }
        commitCurrentFormEdits()
        selectedIndex = row; isAdvancedExpanded = false
        tableView.reloadData(); tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        loadSelectedProfileIntoForm()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        refreshPermissionsRows()
        if !(ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()) {
            Task { @MainActor [weak self] in
                if await ScreenCapturer.hasScreenCapturePermission() {
                    self?.refreshPermissionsRows()
                }
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        layoutSettingsWindow()
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        layoutSettingsWindow()
        saveCurrentWindowSize()
    }

    func windowWillClose(_ notification: Notification) {
        removeOutsideClickDismissMonitors()
        saveCurrentWindowSize()
        activeTestTask?.cancel(); activeFetchModelsTask?.cancel()
        ocrLatex.ocrTestTask?.cancel(); ocrLatex.latexTestTask?.cancel()
        testBtn?.isEnabled = true; fetchModelsBtn?.isEnabled = true
        ocrLatex.ocrTestBtn?.isEnabled = true; ocrLatex.latexTestBtn?.isEnabled = true
        syncVisionModelButtons()
        HotKeyConflictPopover.shared.closeIfShown(); ProviderAddAndPresetPopover.shared.closeIfShown(); MSnipOptionPopover.shared.closeIfShown()
        stopLiveHotKeyProbe(restoreHotKeys: true)
        cancelInlineHotKeyRecording(restoreHotKeys: true)
        flushActiveSettingsPage()
        onWindowClosed?()
    }

    func flushActiveSettingsPage() {
        if activeTab == .translation { commitCurrentFormEdits() }
        if activeTab == .ocrAndLatex { commitOCRAndLatexEdits() }
        // 非活跃页只有上次保存失败的草稿需要重试。两域同时更新时合并布局通知。
        let translationChanged = draft != savedDraft && persistDraft(notify: false)
        if ocrLatex.hasLoadedConfigs {
            saveOCRAndLatexConfigs(notifyForTranslation: translationChanged)
        } else if translationChanged { persistence.notify() }
    }

    // 写入失败时保留草稿供失焦重试，不能继续向用户显示已自动保存。
    func refreshSaveStatus() {
        guard let footerTipLabel else { return }
        let unsaved = draft != savedDraft || (ocrLatex.hasLoadedConfigs &&
            (ocrLatex.ocrConfig != ocrLatex.savedOCR || ocrLatex.latexConfig != ocrLatex.savedLatex))
        let status = unsaved ? L("设置未保存，请检查钥匙串和目录权限") : L("自动保存 · ⌘W 关闭")
        guard footerTipLabel.stringValue != status else { return }
        footerTipLabel.stringValue = status
        footerTipLabel.textColor = unsaved ? GeekTheme.danger : GeekTheme.inkMuted
        layoutFooterBar(width: footerBarView.bounds.width)
    }

    @discardableResult
    func persistDraft(notify: Bool = true) -> Bool {
        defer { refreshSaveStatus() }
        guard draft != savedDraft else { return true }
        var next = draft
        next.acceptReplacementKeys()
        guard persistence.saveTranslation(next) else { return false }
        draft = next
        savedDraft = next
        if notify { persistence.notify() }
        return true
    }
}

// MARK: - 翻译渠道表单视图与联动更新

/// 统一「模型与服务」管理页：集中管理大模型 API（OpenAI Chat/Responses、Anthropic、Gemini、Ollama）与各云翻译服务凭据，
/// 同时供给截图翻译、AI 视觉识字 (OCR) 与 LaTeX 公式识别复用；翻译偏好已拆出至「识字与翻译」标签页。
extension TranslationSettingsWindow {
    func buildTranslationPage(in page: GeekFlippedView) {
        let cardW = page.bounds.width - 56 // 784
        let pageH = page.bounds.height // 520

        // 1) 左侧服务列表（256px 宽敞栏宽，完整显示服务全称 + 底部添加/删除操作栏）
        let listW: CGFloat = 256
        let listH = pageH - 74 // 446
        let listCard = GeekCardView(frame: NSRect(x: 28, y: 16, width: listW, height: listH))
        self.translationListCard = listCard
        page.addSubview(listCard)

        let scroll = NSScrollView(frame: listCard.bounds.insetBy(dx: 4, dy: 6))
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)
        let tv = NSTableView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.style = .plain
        tv.intercellSpacing = NSSize(width: 0, height: 2)
        tv.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("PCol"))
        col.width = scroll.contentSize.width
        tv.addTableColumn(col); tv.headerView = nil; tv.rowHeight = 38
        tv.backgroundColor = .clear; tv.selectionHighlightStyle = .none
        tv.dataSource = self; tv.delegate = self
        scroll.documentView = tv; self.tableView = tv
        listCard.addSubview(scroll)

        addBtn = GeekButton(title: L("添加服务"), symbol: "plus", style: .subtle)
        addBtn.frame = NSRect(x: 28, y: listCard.frame.maxY + 10, width: listW - 78, height: 32)
        addBtn.onClick = { [weak self] in self?.popAddProviderMenu() }
        page.addSubview(addBtn)

        removeBtn = GeekButton(title: L("删除"), style: .subtle)
        removeBtn.frame = NSRect(x: 28 + listW - 70, y: listCard.frame.maxY + 10, width: 70, height: 32)
        removeBtn.onClick = { [weak self] in self?.removeSelectedProvider() }
        page.addSubview(removeBtn)

        // 2) 右侧详情配置卡片（514 × 488，宽敞零拥挤）
        let detailW = cardW - listW - 14 // 514
        let formCard = GeekCardView(frame: NSRect(x: 28 + listW + 14, y: 16, width: detailW, height: pageH - 32))
        page.addSubview(formCard)
        self.detailContainer = formCard
        buildDetailCard(in: formCard)
    }

    private func buildDetailCard(in cv: GeekCardView) {
        let fw = cv.bounds.width, fh = cv.bounds.height
        let ctrlX: CGFloat = 96
        let ctrlW = fw - ctrlX - 18

        // 卡片顶栏（60px）：服务名称 + 简明副标题 + 设为当前
        detailHeaderTitle = .msnipLabel(size: 15.0, weight: .semibold, color: GeekTheme.inkPrimary, truncate: .byTruncatingTail)
        cv.addSubview(detailHeaderTitle)

        detailHeaderSubtitle = .msnipLabel(size: 11.5, color: GeekTheme.inkMuted, truncate: .byTruncatingTail)
        cv.addSubview(detailHeaderSubtitle)
        GeekTheme.placeTwoLineStack(detailHeaderTitle, detailHeaderSubtitle, x: 18, width: fw - 138, centerY: 30.0, gap: 2.0)
        detailHeaderTitle.autoresizingMask = [.width]
        detailHeaderSubtitle.autoresizingMask = [.width]

        setDefaultBtn = addDetailBtn(L("设为当前"), style: .accent, frame: NSRect(x: fw - 110, y: 15, width: 92, height: 30), in: cv) { [weak self] in self?.onSetAsPrimaryClicked() }
        cv.addHairline(atY: 60, insetX: 0)

        let footerY = fh - 58
        let bodyRect = NSRect(x: 0, y: 61, width: fw, height: footerY - 61)
        let fScroll = NSScrollView(frame: bodyRect)
        fScroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(fScroll)
        let content = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: fScroll.contentSize.width, height: bodyRect.height))
        content.autoresizingMask = [.width]
        fScroll.documentView = content; cv.addSubview(fScroll)
        self.formScrollView = fScroll; self.formContentView = content

        // 传统云翻译指引条 + 官方「获取 Key ↗」直达按钮
        guideCard = makeSubCard(frame: NSRect(x: 18, y: 14, width: fw - 36, height: 42))
        guideCard.autoresizingMask = [.width]
        guideLabel = .msnipLabel(size: 12.0, weight: .medium, color: GeekTheme.inkSecondary, truncate: .byTruncatingTail)
        GeekTheme.placeCentered(guideLabel, x: 14, width: fw - 152, centerY: 21.0)
        guideLabel.autoresizingMask = [.width]
        guideCard.addSubview(guideLabel)

        getKeyBtn = addDetailBtn(L("获取 Key"), symbol: "arrow.up.right", style: .accent,
                                 frame: NSRect(x: fw - 36 - 96, y: 7, width: 88, height: 28), in: guideCard) { [weak self] in self?.onOpenConsoleURLClicked() }
        content.addSubview(guideCard)

        // Apple 离线开箱即用状态卡
        nativeCardBox = makeSubCard(frame: NSRect(x: 18, y: 16, width: fw - 36, height: 176))
        nativeCardBox.autoresizingMask = [.width]
        nativeInfoLabel = NSTextField(wrappingLabelWithString: "")
        nativeInfoLabel.font = .systemFont(ofSize: 13.0)
        nativeInfoLabel.textColor = GeekTheme.inkSecondary
        nativeInfoLabel.frame = NSRect(x: 16, y: 16, width: fw - 68, height: 104)
        nativeInfoLabel.autoresizingMask = [.width]
        nativeCardBox.addSubview(nativeInfoLabel)

        let sysLangBtn = GeekButton(title: L("打开系统翻译语言设置…"), symbol: "globe", style: .subtle)
        sysLangBtn.frame = NSRect(x: 16, y: 130, width: sysLangBtn.widthFitting(atLeast: 208), height: 30)
        sysLangBtn.onClick = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") { NSWorkspace.shared.open(url) }
        }
        nativeCardBox.addSubview(sysLangBtn)
        content.addSubview(nativeCardBox)

        // 统一 38px 行高与 30px 控件高度，所有控件严格对齐 x = 96 .. fw - 18
        (appIdRow, appIdLabel, appIdField) = makeDynamicRow(label: "AppID", placeholder: L("输入平台应用 ID"), mono: true, width: fw)

        apiKeyRow = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: fw, height: 38))
        apiKeyRow.autoresizingMask = [.width]
        apiKeyLabel = addRowCaption(L("API 密钥"), rowHeight: 38, in: apiKeyRow)
        let keyW = ctrlW - 94 // 50(粘贴) + 32(眼) + 12(双6pt间距)
        apiKeySecureField = NSSecureTextField()
        apiKeySecureBox = GeekInputBox(frame: NSRect(x: ctrlX, y: 4, width: keyW, height: 30), field: apiKeySecureField, placeholder: L("粘贴 API Key 即可使用"), mono: true)
        apiKeySecureBox.autoresizingMask = [.width]
        apiKeyRow.addSubview(apiKeySecureBox)
        apiKeyPlainField = NSTextField()
        apiKeyPlainBox = GeekInputBox(frame: NSRect(x: ctrlX, y: 4, width: keyW, height: 30), field: apiKeyPlainField, placeholder: L("粘贴 API Key 即可使用"), mono: true)
        apiKeyPlainBox.autoresizingMask = [.width]
        apiKeyPlainBox.isHidden = true
        apiKeyRow.addSubview(apiKeyPlainBox)

        pasteKeyBtn = addDetailBtn(L("粘贴"), frame: NSRect(x: ctrlX + keyW + 6, y: 4, width: 50, height: 30),
                                   tip: L("一键从剪贴板粘贴 API 密钥"), in: apiKeyRow) { [weak self] in self?.onPasteAPIKeyClicked() }
        eyeToggleBtn = addDetailBtn("", symbol: "eye", frame: NSRect(x: ctrlX + keyW + 62, y: 4, width: 32, height: 30),
                                    tip: L("显示 / 隐藏明文密钥"), in: apiKeyRow) { [weak self] in self?.toggleAPIKeyVisibility() }

        (llmProtocolRow, llmProtocolPill) = makeDropdownRow(
            label: L("接口格式"), symbol: "network", items: TranslationProviderKind.llmProtocolCases.map(\.llmFormatTitle),
            width: fw, onSelect: { [weak self] idx in self?.onSelectLLMProtocolIndex(idx) }
        )
        (presetRowView, llmPresetPill) = makeDropdownRow(
            label: L("服务预设"), symbol: "sparkles", customTitle: L("自定义 / 中转站"),
            width: fw, onCustomClick: { [weak self] anchor in self?.popLLMPresetMenu(from: anchor) }
        )
        presetGetKeyBtn = addDetailBtn(L("获取 Key"), symbol: "arrow.up.right", style: .accent,
                                       frame: NSRect(x: fw - 18 - 88, y: 4, width: 88, height: 30), in: presetRowView) { [weak self] in self?.onOpenConsoleURLClicked() }

        (nameRow, _, nameField) = makeDynamicRow(label: L("显示名称"), placeholder: L("自定义显示名称"), mono: false, width: fw)
        (kindRow, kindPill) = makeDropdownRow(
            label: L("服务类型"), symbol: "network", items: TranslationProviderKind.allCases.map(\.displayName),
            width: fw, onSelect: { [weak self] idx in self?.onSelectKindIndex(idx) }
        )

        (endpointRow, endpointLabel, endpointField) = makeDynamicRow(label: L("接口地址"), placeholder: L("https://your-api.com（自动补全协议路径）"), mono: true, width: fw)

        modelRow = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: fw, height: 38))
        modelRow.autoresizingMask = [.width]
        modelLabel = addRowCaption(L("模型名称"), rowHeight: 38, in: modelRow)
        modelField = NSTextField()
        let modelW = ctrlW - 112 // 32(下拉已拉取的模型) + 68(拉取) + 两处 6 间距
        modelInputBox = GeekInputBox(frame: NSRect(x: ctrlX, y: 4, width: modelW, height: 30), field: modelField, placeholder: L("如 deepseek-chat，或点右侧拉取"), mono: true)
        modelInputBox.autoresizingMask = [.width]
        modelRow.addSubview(modelInputBox)
        pickCachedModelBtn = addDetailBtn("", symbol: "chevron.down", frame: NSRect(x: ctrlX + modelW + 6, y: 4, width: 32, height: 30),
                                          a11y: L("选择已拉取的模型"), in: modelRow) { [weak self] in self?.onPickCachedModelClicked() }
        fetchModelsBtn = addDetailBtn(L("拉取"), symbol: "arrow.clockwise", frame: NSRect(x: ctrlX + modelW + 44, y: 4, width: 68, height: 30),
                                      tip: L("从当前接口地址重新拉取 /v1/models 可用模型列表"), in: modelRow) { [weak self] in self?.onFetchModelsClicked() }

        (extra1Row, extraLabel1, extraField1) = makeDynamicRow(label: L("提示词"), placeholder: "", mono: false, width: fw)
        (extra2Row, extraLabel2, extraField2) = makeDynamicRow(label: L("请求头"), placeholder: "", mono: true, width: fw)
        for field in [endpointField, modelField, apiKeySecureField, apiKeyPlainField, nameField, appIdField, extraField1, extraField2] {
            field?.delegate = self
        }

        advancedToggleBtn = addDetailBtn(L("高级设置（显示名称 / 提示词 / 请求头）"), symbol: "chevron.right", style: .ghost,
                                         frame: NSRect(x: 88, y: 0, width: fw - 106, height: 28), mask: [.width], in: content) { [weak self] in
            guard let self, self.draft.profiles.indices.contains(self.selectedIndex) else { return }
            self.commitCurrentFormEdits(); self.isAdvancedExpanded.toggle()
            self.updateFieldVisibility(for: self.draft.profiles[self.selectedIndex])
        }
        advancedToggleBtn.contentAlignment = .left
        for r in [llmProtocolRow!, presetRowView!, appIdRow!, apiKeyRow!, endpointRow!, modelRow!, nameRow!, kindRow!, extra1Row!, extra2Row!] { content.addSubview(r) }

        let footDiv = cv.addHairline(atY: footerY, insetX: 0)
        footDiv.autoresizingMask = [.width, .minYMargin]
        testBtn = addDetailBtn(L("测试并启用"), symbol: "bolt.horizontal", style: .accent,
                               frame: NSRect(x: 18, y: footerY + 14, width: 124, height: 30), mask: [.minYMargin], in: cv) { [weak self] in self?.onTestClicked() }

        testStatusLabel = .msnipLabel(size: 12.0, weight: .medium, color: GeekTheme.inkSecondary, mono: true, truncate: .byTruncatingTail)
        GeekTheme.placeCentered(testStatusLabel, x: 152, width: fw - 170, centerY: footerY + 29.0)
        testStatusLabel.autoresizingMask = [.width, .minYMargin]
        cv.addSubview(testStatusLabel)
    }

    @inline(never)
    private func addDetailBtn(
        _ title: String, symbol: String? = nil, style: GeekButton.Style = .subtle,
        frame: NSRect, mask: NSView.AutoresizingMask = [.minXMargin],
        tip: String? = nil, a11y: String? = nil, in parent: NSView, onClick: @escaping () -> Void
    ) -> GeekButton {
        let btn = GeekButton(title: title, symbol: symbol, style: style)
        btn.frame = frame; btn.autoresizingMask = mask
        if let tip { btn.toolTip = tip }
        if let a11y { btn.setAccessibilityLabel(a11y) }
        btn.onClick = onClick; parent.addSubview(btn)
        return btn
    }

    @inline(never)
    private func makeDropdownRow(
        label: String, symbol: String, items: [String] = [], customTitle: String? = nil, width: CGFloat,
        onSelect: ((Int) -> Void)? = nil, onCustomClick: ((NSView) -> Void)? = nil
    ) -> (GeekFlippedView, GeekDropdownPill) {
        let row = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 38))
        row.autoresizingMask = [.width]
        addRowCaption(label, rowHeight: 38, in: row)
        let pill = GeekDropdownPill(symbol: symbol, items: items)
        if let customTitle { pill.customDisplayTitle = customTitle }
        pill.frame = NSRect(x: 96, y: 4, width: width - 114, height: 30)
        pill.autoresizingMask = [.width]
        pill.onSelect = onSelect; pill.onCustomClick = onCustomClick
        row.addSubview(pill)
        return (row, pill)
    }

    @inline(never) private func makeSubCard(frame: NSRect) -> GeekFlippedView {
        GeekSurfaceView(frame: frame, fill: GeekTheme.inputBg, border: GeekTheme.border, cornerRadius: 9.0, borderWidth: 1.0)
    }

    @inline(never) private func makeDynamicRow(label: String, placeholder: String, mono: Bool, width fw: CGFloat) -> (GeekFlippedView, NSTextField, NSTextField) {
        let row = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: fw, height: 38))
        row.autoresizingMask = [.width]
        let lbl = addRowCaption(label, rowHeight: 38, in: row)
        let tf = NSTextField()
        let box = GeekInputBox(frame: NSRect(x: 96, y: 4, width: fw - 114, height: 30), field: tf, placeholder: placeholder, mono: mono)
        box.autoresizingMask = [.width]
        row.addSubview(box)
        return (row, lbl, tf)
    }

    @discardableResult
    @inline(never) private func addRowCaption(_ text: String, rowHeight: CGFloat, in parent: NSView) -> NSTextField {
        let lbl = NSTextField.msnipLabel(text, size: 13.0, weight: .medium, color: GeekTheme.inkSecondary, align: .right)
        lbl.allowsDefaultTighteningForTruncation = true
        GeekTheme.placeCentered(lbl, x: 12, width: 72, centerY: rowHeight * 0.5)
        parent.addSubview(lbl)
        return lbl
    }
}
