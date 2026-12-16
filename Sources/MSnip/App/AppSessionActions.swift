import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 命令行/URL Scheme 直达路由、按需懒加载窗口工厂、顶部暂存架联动与后台静默 OCR 直拷扩展
extension AppController {
    func makeOCRController() -> OCRResultController {
        let c = OCRResultController()
        c.editorFontSize = ocrEditorFontSize
        c.layoutMode = ocrLayoutMode
        c.exactCodeMode = ocrExactCodeMode
        c.onPrefsChanged = { [weak self] fontSz, mode, exact in
            self?.ocrEditorFontSize = fontSz
            self?.ocrLayoutMode = mode
            self?.ocrExactCodeMode = exact
        }
        c.onPinImage = { [weak self] img, scale, scr in self?.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: nil, screen: scr) }
        c.onRecognizeLatex = { [weak self] img, scale, scr in self?.latexController.present(cgImage: img, scaleFactor: scale, screen: scr) }
        c.onOpenOCRSettings = { [weak self] in
            self?.ocrSlot.loaded?.window?.level = .normal
            self?.translationSettings.show(tab: .ocrAndLatex)
        }
        c.onOpenSettings = { [weak self] in
            self?.ocrSlot.loaded?.window?.level = .normal
            self?.translationSettings.show(tab: .translation)
        }
        return c
    }

    func makeLatexController() -> LatexResultController {
        let c = LatexResultController()
        c.codeFontSize = latexCodeFontSize
        c.onFontSizeChanged = { [weak self] sz in self?.latexCodeFontSize = sz }
        c.onPinImage = { [weak self] img, scale, scr in self?.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: nil, screen: scr) }
        c.onOpenLatexSettings = { [weak self] in
            self?.latexSlot.loaded?.window?.level = .normal
            self?.translationSettings.show(tab: .ocrAndLatex)
        }
        return c
    }

    func makeTextTranslateController() -> TextTranslateWindowController {
        let c = TextTranslateWindowController()
        c.editorFontSize = textTranslateFontSize
        c.onFontSizeChanged = { [weak self] sz in self?.textTranslateFontSize = sz }
        c.showDictionaryProvider = { [weak self] in self?.config.textTranslateShowDictionary ?? true }
        c.windowPlacementProvider = { [weak self] in self?.config.textTranslatePlacement ?? .followCursor }
        c.textTranslateHotKeyProvider = { [weak self] in
            guard let self, self.config.hotKeysEnabled else { return nil }
            return self.config.activeCombo(for: .textTranslate)?.displayString
        }
        c.historyItemsProvider = { [weak self] in self?.textTranslationHistory.items ?? [] }
        c.onRecordHistory = { [weak self] item in self?.textTranslationHistory.record(item) }
        c.onClearHistory = { [weak self] in self?.textTranslationHistory.clear() }
        c.onOpenSettings = { [weak self] in
            self?.textTranslateSlot.loaded?.window?.level = .normal
            self?.translationSettings.show(tab: .translation)
        }
        c.onOpenAccessibilityGuide = { [weak self] in
            self?.textTranslateSlot.loaded?.window?.level = .normal
            self?.permissionGuide.show(opening: .accessibility)
        }
        return c
    }

    func setupSelectionBubble() {
        selectionBubbleController.isSuppressed = { [weak self] in
            guard let self else { return true }
            return self.activeSession != nil || self.activeLongShot != nil
                || self.activeRecording != nil || self.isCapturing || self.isStatusMenuOpen
                || (self.settingsSlot.loaded?.isRecordingHotKey == true)
        }
        selectionBubbleController.onTranslateSelection = { [weak self] text, app, anchor in
            guard let self, self.activeSession == nil, self.activeLongShot == nil, !self.isCapturing else { return }
            self.textTranslateController.present(
                initialText: text,
                sourceApp: app,
                needsAccessibilityHint: false,
                anchorPoint: anchor
            )
        }
        selectionBubbleController.onOpenSettings = { [weak self] in
            self?.translationSettings.show(tab: .ocrAndLatex)
        }
        selectionBubbleController.onDisableBubble = { [weak self] in
            guard let self else { return }
            self.config.selectionBubbleEnabled = false
            self.config.save()
            self.selectionBubbleController.syncEnabled(false)
            self.settingsSlot.loaded?.refreshOCRAndLatexUI()
            let keyHint = self.config.hotKeysEnabled ? self.config.activeCombo(for: .textTranslate)?.displayString : nil
            let msg = keyHint.map { L("已关闭悬浮译标 · 仍可按 %@ 划词翻译", $0) } ?? L("已关闭悬浮译标")
            ToastHUD.show(message: msg, actionTitle: L("设置 ›")) { [weak self] in
                self?.translationSettings.show(tab: .ocrAndLatex)
            }
        }
        selectionBubbleController.syncEnabled(config.selectionBubbleEnabled)
    }

    func makePermissionGuide() -> PermissionGuideController {
        let g = PermissionGuideController()
        g.onPermissionChanged = { [weak self] in
            guard let self else { return }
            self.hotKeyManager.apply(config: self.config)
            self.selectionBubbleController.syncEnabled(self.config.selectionBubbleEnabled)
            self.rebuildMenu()
            self.settingsSlot.loaded?.refreshPermissionsRows()
            self.settingsSlot.loaded?.refreshOCRAndLatexUI()
        }
        return g
    }

    func makeTranslationSettings() -> TranslationSettingsWindow {
        let w = TranslationSettingsWindow()
        w.appConfigProvider = { [weak self] in self?.config ?? AppConfig() }
        w.isPriorityTapActiveProvider = { [weak self] in self?.hotKeyManager.isPriorityTapActive ?? false }
        w.shortcutAudit.failedHotKeyActionsProvider = { [weak self] in self?.hotKeyManager.failedActions ?? [] }
        w.onReapplyHotKeys = { [weak self] in guard let self else { return }; self.hotKeyManager.apply(config: self.config) }
        w.onPreviewPinGlow = { [weak self] g in self?.pinManager.applyGlowStrengthToAll(g) }
        w.onAppConfigMutated = { [weak self] mutate in
            guard let self else { return }
            let oldGlow = self.config.pinGlowStrength
            let oldHistoryLimit = self.config.captureHistoryLimit
            let oldShowMenuBarIcon = self.config.showMenuBarIcon
            mutate(&self.config)
            self.config.save()
            SmartClipboardProjectionManager.shared.isAdaptiveEnabled = self.config.terminalPasteAdaptEnabled
            ToastHUD.configuredDurationSeconds = self.config.toastDurationSeconds
            if self.config.showMenuBarIcon != oldShowMenuBarIcon {
                self.applyMenuBarIconVisibility(announce: true)
            }
            if self.config.captureHistoryLimit != oldHistoryLimit {
                self.historyRing.updateMaxCount(self.config.captureHistoryLimit)
                if self.hasShelfInitialized { self.shelfController.refreshIfVisible() }
            }
            if abs(self.config.pinGlowStrength - oldGlow) > 0.001 {
                self.pinManager.applyGlowStrengthToAll(self.config.pinGlowStrength)
            }
            if self.hasShelfInitialized || self.config.topShelfTriggerMode != .manualOnly {
                self.shelfController.configureTrigger(mode: self.config.topShelfTriggerMode, zone: self.config.topShelfTriggerZone)
                self.shelfController.applyTheme()
                self.shelfController.refreshIfVisible()
            }
            self.collageSlot.loaded?.options = self.config.collageOptions
            self.selectionBubbleController.syncEnabled(self.config.selectionBubbleEnabled)
            self.hotKeyManager.apply(config: self.config)
            self.rebuildMenu()
            self.settingsSlot.loaded?.refreshTextTranslateHotKeyBadge()
        }
        w.onBeginHotKeyRecording = { [weak self] in self?.hotKeyManager.unregisterAll() }
        w.onEndHotKeyRecording = { [weak self] in guard let self else { return }; self.hotKeyManager.apply(config: self.config) }
        w.onOpenPermissionGuide = { [weak self] pane in self?.showPermissionGuide(pane: pane) }
        w.availableUpdateVersionProvider = { [weak self] in self?.updateChecker.available?.version.description }
        w.availableUpdateNotesProvider = { [weak self] in self?.updateChecker.available?.releaseNotes }
        w.onOpenUpdatePage = { [weak self] in self?.updateChecker.performUpdate() }
        w.onSettingsOpened = { [weak self] in self?.updateChecker.checkSilently() }
        w.onCheckForUpdatesNow = { [weak self] in self?.checkForUpdatesNow() }
        return w
    }

    func makeCollageStudio() -> CollageStudioController {
        let c = CollageStudioController()
        c.options = config.collageOptions
        c.historyRingProvider = { [weak self] in self?.historyRing }
        c.onOptionsChanged = { [weak self] opts in
            guard let self else { return }
            self.config.collageOptions = opts
            if !opts.watermarkText.isEmpty { self.config.captureWatermark.text = opts.watermarkText }
            self.config.scheduleSave()
        }
        c.onCopyCollage = { [weak self] img, scale in
            guard let self else { return }
            ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: scale)
            self.recordHistoryAndRefresh(img: img, scale: scale, isCollage: true)
            ToastHUD.show(message: L("✓ 已复制高清拼图到剪贴板 · %@ × %@ px", img.width, img.height), preview: img)
        }
        c.onPinCollage = { [weak self] img, scale in
            guard let self else { return }
            self.recordHistoryAndRefresh(img: img, scale: scale, isCollage: true)
            let mouse = NSEvent.mouseLocation
            if let scr = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first {
                self.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: nil, screen: scr)
            }
        }
        c.onSaveCollage = { [weak self] img, scale in self?.performInteractiveSave(img: img, scale: scale) }
        return c
    }

    func makeShelfController() -> ShelfPanelController {
        hasShelfInitialized = true
        let s = ShelfPanelController(historyRing: historyRing)
        s.isSuppressed = { [weak self] in
            guard let self else { return true }
            return self.activeSession != nil || self.activeLongShot != nil
                || self.activeRecording != nil || self.isCapturing || self.isStatusMenuOpen
        }
        s.onCopyHistory = { [weak self] entry in
            guard let self, let cg = self.historyRing.loadCGImage(for: entry) else { NSSound.beep(); return }
            ClipboardAndSave.copyToClipboard(cgImage: cg, scaleFactor: entry.scaleFactor)
            ToastHUD.show(message: L("已复制暂存截图 · %@ × %@", entry.pixelWidth, entry.pixelHeight))
        }
        s.onEditHistory = { [weak self] entry in
            guard let self, let cg = self.historyRing.loadCGImage(for: entry),
                  let scr = MSnipUITheme.activeScreen else { NSSound.beep(); return }
            s.hide()
            let win = self.pinManager.pin(cgImage: cg, scaleFactor: entry.scaleFactor, topLeftOnScreen: nil, screen: scr)
            win.beginAnnotationEditing()
        }
        s.onEditImage = { [weak self] cg, scale in
            guard let self, let scr = MSnipUITheme.activeScreen else { return }
            s.hide()
            let win = self.pinManager.pin(cgImage: cg, scaleFactor: scale, topLeftOnScreen: nil, screen: scr)
            win.beginAnnotationEditing()
        }
        s.onPinHistory = { [weak self] entry in
            guard let self, let cg = self.historyRing.loadCGImage(for: entry),
                  let scr = MSnipUITheme.activeScreen else { NSSound.beep(); return }
            s.hide()
            self.pinManager.pin(cgImage: cg, scaleFactor: entry.scaleFactor, topLeftOnScreen: nil, screen: scr)
        }
        s.onOCRHistory = { [weak self] entry in
            guard let self, let cg = self.historyRing.loadCGImage(for: entry),
                  let scr = MSnipUITheme.activeScreen else { NSSound.beep(); return }
            s.hide()
            self.presentOCR(img: cg, scale: entry.scaleFactor, screen: scr, optionHeld: NSEvent.modifierFlags.contains(.option))
        }
        s.onPinImage = { [weak self] cg, scale in
            guard let self, let scr = MSnipUITheme.activeScreen else { return }
            s.hide(); self.pinManager.pin(cgImage: cg, scaleFactor: scale, topLeftOnScreen: nil, screen: scr)
        }
        s.onOCRImage = { [weak self] cg, scale in
            guard let self, let scr = MSnipUITheme.activeScreen else { return }
            s.hide(); self.presentOCR(img: cg, scale: scale, screen: scr, optionHeld: NSEvent.modifierFlags.contains(.option))
        }
        s.onPinText = { [weak self] text in
            guard let self, let scr = MSnipUITheme.activeScreen else { return }
            let scale = max(1.0, scr.backingScaleFactor)
            guard let img = TextPinCardRenderer.render(text: text, scale: scale) else { return }
            s.hide(); self.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: nil, screen: scr)
        }
        s.onOpenCollageStudio = { [weak self] entries, imgs in self?.collageStudio.present(initialEntries: entries, initialImages: imgs) }
        s.onOpenSettings = { [weak self] in self?.openGeneralPreferences() }
        s.onHistoryMutated = { [weak self] in self?.rebuildMenu() }
        s.configureTrigger(mode: config.topShelfTriggerMode, zone: config.topShelfTriggerZone)
        return s
    }

    func setupShelfAndRemoteIPC() {
        if config.topShelfTriggerMode != .manualOnly {
            _ = shelfController
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                MainActor.assumeIsolated { self?.shelfController.presentInitiallyIfNeeded() }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(handleRemoteIPCNotification(_:)),
            name: Notification.Name(MSnipLaunchCommand.ipcNotificationName), object: nil
        )
        if let initialCmd = MSnipLaunchCommand.parse(arguments: CommandLine.arguments), initialCmd != .tray {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in
                MainActor.assumeIsolated { self?.executeLaunchCommand(initialCmd) }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openGeneralPreferences(); return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingLaunchSettingsWork?.cancel(); pendingLaunchSettingsWork = nil
        for url in urls {
            if let cmd = MSnipLaunchCommand.parse(url: url) { executeLaunchCommand(cmd); break }
        }
    }

    @objc private func handleRemoteIPCNotification(_ note: Notification) {
        guard let raw = note.object as? String, let cmd = MSnipLaunchCommand(rawValue: raw) else { return }
        Task { @MainActor [weak self] in self?.executeLaunchCommand(cmd) }
    }

    /// 执行来自 URL Scheme / 命令行 / IPC 的外部命令：调用方不可信，先经 `resolvedForExternalTrigger` 降级掉静默截屏
    func executeLaunchCommand(_ cmd: MSnipLaunchCommand) {
        pendingLaunchSettingsWork?.cancel(); pendingLaunchSettingsWork = nil
        switch cmd.resolvedForExternalTrigger {
        case .capture, .fullscreen: startCapture()
        case .delay:      startDefaultDelayedCapture()
        case .pin:        handlePinHotKey()
        case .ocr:        startQuickOCR()
        case .silentOCR:  beginCaptureSession(mode: .quickSilentOCR)
        case .translate:        startQuickTranslate()
        case .textTranslate:    startTextTranslate()
        case .translateReplace: startTranslateReplace()
        case .long:             startQuickLongShot()
        case .record:     startQuickRecord()
        case .latex:      startQuickLatex()
        case .shelf:      toggleTopShelf()
        case .settings:   openGeneralPreferences()
        case .tray:       break
        }
    }

    @objc func toggleTopShelf() { shelfController.toggle() }
    @objc func openCollageStudioWindow() { collageStudio.present() }

    /// 为纯代码 `.accessory` 菜单栏应用安装标准「编辑」主菜单，使全应用所有输入框（含 API 密钥密文框、文字标注与保存面板）原生支持 `⌘V / ⌘C / ⌘X / ⌘A / ⌘Z / ⌘⇧Z`
    func setupMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem(); appItem.submenu = NSMenu(title: "Peekly"); mainMenu.addItem(appItem)
        appItem.submenu?.addActionItem(L("退出 Peekly"), target: self, action: #selector(quitFromSettingsMenu(_:)), key: "q")
        let editItem = mainMenu.addActionItem(L("编辑"))
        let editMenu = NSMenu(title: L("编辑"))
        editMenu.addActionItem(L("撤销"), action: Selector(("undo:")), key: "z")
        editMenu.addActionItem(L("重做"), action: Selector(("redo:")), key: "z", mods: [.command, .shift])
        editMenu.addItem(.separator())
        editMenu.addActionItem(L("剪切"), action: #selector(NSText.cut(_:)), key: "x")
        editMenu.addActionItem(L("复制"), action: #selector(NSText.copy(_:)), key: "c")
        editMenu.addActionItem(L("粘贴"), action: #selector(NSText.paste(_:)), key: "v")
        editMenu.addActionItem(L("全选"), action: #selector(NSText.selectAll(_:)), key: "a")
        editItem.submenu = editMenu; NSApp.mainMenu = mainMenu
    }

    /// 保持 `statusItem.menu` 原生常驻挂载（100% 走系统原生零损耗展开与追踪通道），仅在 `⌥ + 左键` 点击状态栏图标时拦截切换顶部暂存架
    func installStatusBarMenuPreHook() {
        guard statusBarMouseMonitor == nil else { return }
        statusBarMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] ev in
            guard let self, NSApp.modalWindow == nil,
                  let btn = self.statusItem?.button, ev.window === btn.window,
                  ev.modifierFlags.intersection(.deviceIndependentFlagsMask) == .option else { return ev }
            self.toggleTopShelf()
            return nil
        }
    }
}

// MARK: - 导出保存、历史回溯与原位翻译

/// 主控制器快存导出、独立窗口抓拍与截图翻译快捷入口扩展
extension AppController {
    func handleGlobalHotKey(_ action: GlobalHotKeyAction) {
        switch action {
        case .capture:           startCapture()
        case .pin:               handlePinHotKey()
        case .ocr:               startQuickOCR()
        case .translate:         startQuickTranslate()
        case .textTranslate:     startTextTranslate()
        case .translateReplace:  startTranslateReplace()
        case .longShot:          startQuickLongShot()
        case .record:            startQuickRecord()
        case .delayedCapture:    startDefaultDelayedCapture()
        case .fullScreenCapture: performFullScreenCapture(fromMenu: false)
        case .latex:             startQuickLatex()
        case .togglePins:        togglePinsVisibility()
        case .repeatCapture:     repeatLastCapture()
        case .toggleShelf:       toggleTopShelf()
        }
    }

    @objc func startDefaultDelayedCapture() {
        if isStatusMenuOpen {
            (trackingRootMenu ?? statusItem.menu)?.cancelTrackingWithoutAnimation()
            finishStatusMenuTrackingIfNeeded()
        }
        if delayedCapture.isRunning {
            delayedCapture.cancel(showToast: true)
            return
        }
        delayedCapture.start(seconds: DelayedCaptureSettings.defaultSeconds) { [weak self] in self?.beginCaptureSession(mode: .standard) }
    }

    @objc func startQuickTranslate(_ sender: Any? = nil) { beginCaptureSession(mode: .quickTranslate, fromMenuClick: sender is NSMenuItem) }

    /// 划词 / 输入二合一纯文本翻译入口：前台应用或 MSnip 自家窗口/贴图有选中文字时自动取词直翻，无选中时呼出输入翻译小窗
    @objc func startTextTranslate(_ sender: Any? = nil) {
        let fromMenu = (sender is NSMenuItem)
        let capturedFrontApp = SelectionTextGrabber.currentExternalFrontmostApp()
        let capturedOwnSelection = captureOwnWindowSelectedText(externalFrontApp: capturedFrontApp)
        let anchorPoint = NSEvent.mouseLocation
        if isStatusMenuOpen || fromMenu {
            runAfterStatusMenuDismissed(fromMenuClick: fromMenu) { [weak self] in
                self?.launchTextTranslate(
                    frontApp: capturedFrontApp,
                    ownSelectedText: capturedOwnSelection,
                    anchorPoint: anchorPoint,
                    allowToggleClose: false
                )
            }
            return
        }
        launchTextTranslate(
            frontApp: capturedFrontApp,
            ownSelectedText: capturedOwnSelection,
            anchorPoint: anchorPoint,
            allowToggleClose: true
        )
    }

    private func launchTextTranslate(
        frontApp: NSRunningApplication?,
        ownSelectedText: String?,
        anchorPoint: NSPoint,
        allowToggleClose: Bool
    ) {
        guard activeSession == nil, activeLongShot == nil, !isCapturing else { return }
        selectionBubbleController.dismissImmediate()
        if allowToggleClose,
           let loaded = textTranslateSlot.loaded,
           loaded.isWindowVisible,
           loaded.window?.isKeyWindow == true,
           frontApp == nil {
            loaded.closeWindow()
            return
        }
        if let text = ownSelectedText {
            textTranslateController.present(initialText: text, anchorPoint: anchorPoint)
            return
        }
        // 上一次取词与剪贴板还原还没结束（连按快捷键、按键自动重复）时忽略这次触发
        guard SelectionTextGrabber.reserve() else { return }
        Task { @MainActor [weak self] in
            let grab = await SelectionTextGrabber.grabSelection(preferredFrontApp: frontApp)
            guard let self, self.activeSession == nil, self.activeLongShot == nil, !self.isCapturing else { return }
            self.textTranslateController.present(
                initialText: grab.text,
                sourceApp: grab.sourceApp,
                needsAccessibilityHint: grab.needsAccessibilityHint,
                anchorPoint: anchorPoint
            )
            if grab.copyBlocked {
                ToastHUD.show(message: L("读不到选中的文字"), subtitle: L("远程桌面或虚拟机里请先复制，再粘贴到翻译小窗"))
            }
        }
    }

    /// 读取 MSnip 自家窗口与无焦点干扰桌面贴图上的选中文字：
    /// - 贴图（`.nonactivatingPanel`）处于键盘焦点时即使外部应用仍在最前也优先取贴图实况文本选区；
    /// - MSnip 在最前时取 OCR / 公式 / 历史预览等窗口的焦点文本框或可见实况文本选区，跳过设置窗与单行输入框。
    private func captureOwnWindowSelectedText(externalFrontApp: NSRunningApplication?) -> String? {
        guard let window = NSApp.keyWindow, window.isVisible else { return nil }
        if let pin = window as? PinWindow {
            let live = pin.pinContentView.liveTextView
            guard !live.isHiddenOrHasHiddenAncestor, live.hasSelection else { return nil }
            let txt = live.selectedText
            return txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : txt
        }
        guard externalFrontApp == nil else { return nil }
        if settingsSlot.loaded?.window === window || textTranslateSlot.loaded?.window === window {
            return nil
        }
        if let textView = window.firstResponder as? NSTextView,
           !textView.isFieldEditor,
           !textView.isHiddenOrHasHiddenAncestor,
           let selected = TextTranslationPipeline.extractSelectedSubstring(from: textView.string, nsRange: textView.selectedRange()) {
            return selected
        }
        return window.contentView.flatMap(Self.visibleLiveTextSelection)
    }

    private static func visibleLiveTextSelection(in view: NSView) -> String? {
        guard !view.isHidden else { return nil }
        if let live = view as? LiveTextImageView {
            guard live.hasSelection else { return nil }
            let txt = live.selectedText
            return txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : txt
        }
        for sub in view.subviews {
            if let hit = visibleLiveTextSelection(in: sub) { return hit }
        }
        return nil
    }
    @objc func startTranslateReplace(_ sender: Any? = nil) {
        let fromMenu = (sender is NSMenuItem)
        let capturedFrontApp = SelectionTextGrabber.currentExternalFrontmostApp()
        if isStatusMenuOpen || fromMenu {
            runAfterStatusMenuDismissed(fromMenuClick: fromMenu) { [weak self] in
                self?.launchTranslateReplace(frontApp: capturedFrontApp)
            }
            return
        }
        launchTranslateReplace(frontApp: capturedFrontApp)
    }

    private func launchTranslateReplace(frontApp: NSRunningApplication?) {
        guard activeSession == nil, activeLongShot == nil, activeRecording == nil, !isCapturing else { return }
        selectionBubbleController.dismissImmediate()
        InputReplacementService.trigger(
            preferredFrontApp: frontApp,
            onRecordHistory: { [weak self] item in self?.textTranslationHistory.record(item) }
        ) { [weak self] in
            self?.permissionGuide.show(opening: .accessibility)
        }
    }

    @objc func startQuickLongShot(_ sender: Any? = nil) { beginCaptureSession(mode: .quickLongShot, fromMenuClick: sender is NSMenuItem) }
    @objc func startQuickRecord(_ sender: Any? = nil) { beginCaptureSession(mode: .quickRecord, fromMenuClick: sender is NSMenuItem) }
    @objc func startQuickLatex(_ sender: Any? = nil) { beginCaptureSession(mode: .quickLatex, fromMenuClick: sender is NSMenuItem) }
    @objc func togglePinsVisibility() { pinManager.toggleAllVisibility() }

    @objc func repeatLastCapture(_ sender: Any? = nil) {
        let fromMenu = (sender is NSMenuItem)
        if isStatusMenuOpen || fromMenu {
            runAfterStatusMenuDismissed(fromMenuClick: fromMenu) { [weak self] in self?.repeatLastCapture(nil) }
            return
        }
        if let rec = activeRecording {
            if rec.focusTrimWindowIfNeeded() {
                ToastHUD.show(message: L("请先完成或关闭当前录屏剪辑窗口"))
            } else {
                ToastHUD.show(message: L("正在录屏中 · 可在菜单栏结束或按 Esc 取消"))
            }
            return
        }
        guard activeSession == nil, activeLongShot == nil, !isCapturing else { return }
        guard let target = OverlaySession.lastCaptureTarget else {
            startCapture()
            return
        }
        ToastHUD.dismissImmediate()
        if hasQuickAccessInitialized { quickAccessOverlay.dismissImmediate() }
        isCapturing = true
        Task { @MainActor [weak self] in
            let snap = await ScreenCapturer.captureScreen(displayID: target.displayID)
            guard let self else { return }
            self.isCapturing = false
            guard let snap else {
                self.permissionGuide.show(opening: .screenRecording)
                return
            }
            let s = snap.scaleFactor
            let clamped = target.rect.intersection(CGRect(origin: .zero, size: snap.screen.frame.size))
            let pxRect = CGRect(
                x: round(clamped.minX * s), y: round(clamped.minY * s),
                width: max(2, round(clamped.width * s)), height: max(2, round(clamped.height * s))
            )
            guard let rawCropped = snap.cgImage.cropping(to: pxRect) else { return }
            let cropped = ImageTransform.detachedCopy(rawCropped)
            ClipboardAndSave.copyToClipboard(cgImage: cropped, scaleFactor: s)
            let entry = self.recordHistoryAndRefresh(img: cropped, scale: s)
            self.presentScreenshotFeedback(
                entry: entry, img: cropped, scale: s, triggerKind: .blindCapture, statusPrefix: L("重截已复制"),
                fallbackMessage: L("✓ 已重截上次区域并复制"), fallbackSubtitle: "\(cropped.width) × \(cropped.height) px"
            )
        }
    }

    @objc func openTranslationSettings() { translationSettings.show(tab: .translation) }
    @objc func openShortcutsSettings() {
        let settings = translationSettings
        settings.show(tab: .shortcuts)
        settings.revealGlobalShortcuts()
    }
    @objc func openGeneralPreferences() { translationSettings.show(tab: nil) }

    func enqueueQuickSave(img: CGImage, scale: CGFloat, directoryPath: String? = nil,
                          completion: @escaping @MainActor @Sendable (URL?) -> Void) {
        let directory = directoryPath.map(ClipboardAndSave.QuickSaveDirectory.selected) ?? .preferred(config.lastSaveDirectory)
        ClipboardAndSave.quickSaveImage(
            cgImage: img, scaleFactor: scale, directory: directory,
            format: config.exportImageFormat, exportAt1x: config.exportAt1xScale,
            filenameTemplate: config.filenameTemplate, completion: completion
        )
    }

    func performQuickSave(img: CGImage, scale: CGFloat, directoryPath: String? = nil, historyEntry: CaptureHistoryEntry? = nil) {
        enqueueQuickSave(img: img, scale: scale, directoryPath: directoryPath) { [weak self] url in
            guard let self else { return }
            guard let url else { ToastHUD.show(message: L("保存图片失败")); return }
            if let directoryPath { self.config.recordSaveDirectory(directoryPath); self.config.save(); self.rebuildMenu() }
            self.presentScreenshotFeedback(
                entry: historyEntry, img: img, scale: scale, savedURL: url, triggerKind: .fileOrRecording, statusPrefix: L("已保存"),
                fallbackMessage: L("✓ 已保存截图至「%@」", url.deletingLastPathComponent().lastPathComponent),
                fallbackSubtitle: url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                fallbackActionTitle: L("在访达中显示"),
                fallbackOnAction: { [weak self] in self?.activeSession?.cancel(); ClipboardAndSave.revealInFinder(url) }
            )
        }
    }

    func performInteractiveSave(img: CGImage, scale: CGFloat, historyEntry: CaptureHistoryEntry? = nil) {
        guard let res = ClipboardAndSave.savePNGInteractive(
            cgImage: img, scaleFactor: scale,
            initialDirectory: config.recentSaveDirectories.first ?? config.lastSaveDirectory,
            format: config.exportImageFormat, exportAt1x: config.exportAt1xScale,
            filenameTemplate: config.filenameTemplate
        ) else { return }
        config.recordSaveDirectory(res.dir); config.save(); rebuildMenu()
        let folderName = URL(fileURLWithPath: res.dir).lastPathComponent
        let shortPath = res.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        presentScreenshotFeedback(
            entry: historyEntry, img: img, scale: scale, savedURL: res.url, triggerKind: .fileOrRecording, statusPrefix: L("已保存"),
            fallbackMessage: L("✓ 已保存截图至「%@」", folderName),
            fallbackSubtitle: shortPath,
            fallbackActionTitle: L("在访达中显示"),
            fallbackOnAction: { [weak self] in self?.activeSession?.cancel(); ClipboardAndSave.revealInFinder(res.url) }
        )
    }

    func captureAndExportIsolatedWindow(
        windowID: CGWindowID,
        scale: CGFloat,
        backdrop: BackdropStyle,
        pin: Bool,
        origin: CGPoint,
        screen: NSScreen
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let winImg = await ScreenCapturer.captureIsolatedWindow(
                windowID: windowID,
                scaleFactor: scale,
                backdropStyle: backdrop
            ) else {
                ToastHUD.show(message: L("抓取独立窗口失败，请确认屏幕录制权限已开启"))
                return
            }
            let entry = self.recordHistoryAndRefresh(img: winImg, scale: scale)
            if pin {
                self.pinManager.pin(cgImage: winImg, scaleFactor: scale, topLeftOnScreen: origin, screen: screen)
                ToastHUD.show(message: L("已将纯净独立窗口贴到桌面"))
            } else {
                ClipboardAndSave.copyToClipboard(cgImage: winImg, scaleFactor: scale)
                self.presentScreenshotFeedback(
                    entry: entry, img: winImg, scale: scale, triggerKind: .blindCapture,
                    statusPrefix: L("独立窗已复制"),
                    fallbackMessage: L("纯净独立窗口（含悬浮阴影）已复制到剪贴板")
                )
            }
        }
    }

    func startRecordingSession(screen: NSScreen, rect: CGRect, initialFrame: CGImage?) {
        let rec = RegionRecordingSession()
        self.activeRecording = rec
        updateMenuBarRecordingState(true)
        rebuildMenu()
        rec.onCaptureStopped = { [weak self] in
            guard let self else { return }
            self.updateMenuBarRecordingState(false)
            self.rebuildMenu()
        }
        rec.onFormatChanged = { [weak self] fmt in
            guard let self else { return }
            self.config.preferredRecordingFormat = fmt
            self.config.save()
        }
        rec.onHUDPrefChanged = { [weak self] enabled in
            guard let self else { return }
            self.config.recordInteractionHUD = enabled
            self.config.save()
        }
        rec.onMicPrefChanged = { [weak self] enabled in
            guard let self else { return }
            self.config.recordingOptions.captureMicrophone = enabled
            self.config.save()
        }
        rec.onSnapshotCopy = { [weak self] cgImage, scale in
            guard let self else { return }
            ClipboardAndSave.copyToClipboard(cgImage: cgImage, scaleFactor: scale)
            _ = self.recordHistoryAndRefresh(img: cgImage, scale: scale)
        }
        rec.onSnapshotPin = { [weak self] cgImage, scale, scr in
            guard let self else { return }
            _ = self.recordHistoryAndRefresh(img: cgImage, scale: scale)
            let target = scr ?? NSScreen.main ?? NSScreen.screens.first
            let origin = CGPoint(x: 80, y: 80)
            if let target {
                _ = self.pinManager.pin(cgImage: cgImage, scaleFactor: scale, topLeftOnScreen: origin, screen: target)
            }
        }
        rec.onComplete = { [weak self] outcome in
            guard let self else { return }
            self.activeRecording = nil
            self.updateMenuBarRecordingState(false)
            self.rebuildMenu()
            switch outcome {
            case .copiedFile(let url, let fmt):
                self.shelfController.recordMediaFile(url)
                if self.config.quickAccessMode.shouldShow(for: .fileOrRecording) {
                    self.quickAccessOverlay.presentMediaFile(url: url, format: fmt, statusPrefix: L("已复制"))
                } else {
                    let kb = ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1024
                    ToastHUD.show(message: L("%@ 已复制到剪贴板 (%@ KB) · 可直接粘贴发送", fmt.badgeTitle, max(1, kb)))
                }
            case .savedFile(let url, let fmt, let dir):
                self.config.recordSaveDirectory(dir); self.config.save()
                self.shelfController.recordMediaFile(url)
                if self.config.quickAccessMode.shouldShow(for: .fileOrRecording) {
                    self.quickAccessOverlay.presentMediaFile(url: url, format: fmt, statusPrefix: L("已保存"))
                } else {
                    ToastHUD.show(
                        message: L("✓ 已保存 %@ 录屏文件", fmt.badgeTitle),
                        subtitle: url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                        actionTitle: L("在访达中显示 ›"),
                        onAction: { ClipboardAndSave.revealInFinder(url) }
                    )
                }
            case .cancelled:
                break
            }
        }
        rec.start(
            screen: screen,
            selectionLocalTopLeft: rect,
            initialCroppedFrame: initialFrame,
            defaultFormat: config.preferredRecordingFormat,
            interactionHUD: config.recordInteractionHUD,
            recordingOptions: config.recordingOptions,
            initialSaveDirectory: config.lastSaveDirectory,
            autoStartCountdown: true
        )
    }

    func startLongShotSession(screen: NSScreen, rect: CGRect, initialFrame: CGImage?) {
        let longShot = LongShotSession(snapshot: initialFrame)
        self.activeLongShot = longShot
        longShot.onComplete = { [weak self] outcome in
            guard let self else { return }
            self.activeLongShot = nil
            switch outcome {
            case .copied(let img, let scale):
                ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: scale)
                let entry = self.recordHistoryAndRefresh(img: img, scale: scale)
                self.presentScreenshotFeedback(
                    entry: entry, img: img, scale: scale, triggerKind: .interactiveCopy,
                    statusPrefix: L("已复制"), fallbackMessage: "", silentWhenSkipped: true
                )
            case .quickSaved(let img, let scale):
                let entry = self.recordHistoryAndRefresh(img: img, scale: scale)
                self.performQuickSave(img: img, scale: scale, historyEntry: entry)
            case .saved(let img, let scale):
                let entry = self.recordHistoryAndRefresh(img: img, scale: scale)
                self.performInteractiveSave(img: img, scale: scale, historyEntry: entry)
            case .pinned(let img, let scale, let origin, let targetScreen):
                self.recordHistoryAndRefresh(img: img, scale: scale)
                self.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: origin, screen: targetScreen)
            case .pinAndAnnotate(let img, let scale, let origin, let targetScreen):
                self.recordHistoryAndRefresh(img: img, scale: scale)
                let pinWin = self.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: origin, screen: targetScreen)
                pinWin.beginAnnotationEditing()
            case .extractText(let img, let scale, let targetScreen):
                self.recordHistoryAndRefresh(img: img, scale: scale)
                self.presentOCR(img: img, scale: scale, screen: targetScreen, isLongImage: true)
            case .translateText(let img, let scale, let targetScreen):
                self.recordHistoryAndRefresh(img: img, scale: scale)
                self.ocrController.present(cgImage: img, scaleFactor: scale, screen: targetScreen, autoTranslate: true)
            case .cancelled:
                break
            }
        }
        longShot.start(
            screen: screen,
            selectionLocalTopLeft: rect,
            pinHint: config.activeCombo(for: .pin)?.displayString ?? "P"
        )
    }

    @objc func handlePinHotKey() {
        if let ls = activeLongShot, ls.pinCurrentIfPossible() { return }
        if let session = activeSession, session.pinCurrentSelectionIfPossible() { return }
        guard activeSession == nil, activeLongShot == nil, activeRecording == nil else { return }
        pinManager.pinFromClipboard()
    }
}
