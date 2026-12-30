import AppKit
import CoreGraphics
import Foundation
import MSnipCore

extension Notification.Name {
    static let msnipOpenTranslationSettings = Notification.Name("MSnip.openTranslationSettings")
}

/// 应用主控制器：管理菜单栏常驻图标、全局快捷键路由、截图历史环、长截图、对照识字与贴图池
@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    var statusItem: NSStatusItem!
    var statusMenu: NSMenu?
    var updateMenuItem: NSMenuItem?
    var updateSepItem: NSMenuItem?
    var axMenuItem: NSMenuItem?
    var permWarnSepItem: NSMenuItem?
    var historyRootItem: NSMenuItem?
    var historySubmenu: NSMenu?
    var renderedHistoryMenuIDs: [UUID] = []
    var config: AppConfig

    init(config: AppConfig = .load()) {
        self.config = config
        super.init()
    }

    let hotKeyManager = HotKeyManager()
    lazy var historyRing = CaptureHistoryRing(maxCount: config.captureHistoryLimit) { [weak self] in
        guard let self else { return }
        self.rebuildMenu()
        if self.hasShelfInitialized { self.shelfController.refreshIfVisible() }
        ToastHUD.show(message: L("未能保存截图历史"), essential: true)
    }
    let pinManager = PinManager()
    let updateChecker = UpdateChecker()
    var hasDelayedCapture = false
    /// 静默识字的序号：再次发起或点「改看双栏」时递增，旧结果作废
    var silentOCRToken: UInt64 = 0
    /// 静默识字的等待提示：在屏幕上时由它自己显示「首次准备模型」，不再另弹提示
    weak var silentOCRPending: ToastHUD.PendingToast?
    /// 其他入口等系统第一次编译识字模型时的提示与秒数刷新
    var visionPrepToast: ToastHUD.PendingToast?
    var visionPrepTicker: Timer?
    var hasShelfInitialized = false
    var hasQuickAccessInitialized = false
    /// 设置、拼图、识字、公式与权限引导窗口关闭即释放（见 OnDemandWindowSlot），需要时再重建
    var ocrEditorFontSize: CGFloat = 13.5
    var ocrLayoutMode: OCRLayoutMode = .preserveLines
    var ocrExactCodeMode: Bool = false
    var latexCodeFontSize: CGFloat = 13.5
    var textTranslateFontSize: CGFloat = 13.5
    var textTranslationHistory = TextTranslationHistoryRing(maxCount: 30)
    lazy var ocrSlot = OnDemandWindowSlot { [unowned self] in self.makeOCRController() }
    var ocrController: OCRResultController { ocrSlot.value }
    lazy var textTranslateSlot = OnDemandWindowSlot { [unowned self] in self.makeTextTranslateController() }
    var textTranslateController: TextTranslateWindowController { textTranslateSlot.value }
    lazy var latexSlot = OnDemandWindowSlot { [unowned self] in self.makeLatexController() }
    var latexController: LatexResultController { latexSlot.value }
    lazy var settingsSlot = OnDemandWindowSlot { [unowned self] in self.makeTranslationSettings() }
    var translationSettings: TranslationSettingsWindow { settingsSlot.value }
    lazy var permissionGuideSlot = OnDemandWindowSlot { [unowned self] in self.makePermissionGuide() }
    var permissionGuide: PermissionGuideController { permissionGuideSlot.value }
    lazy var delayedCapture: DelayedCaptureController = { hasDelayedCapture = true; return DelayedCaptureController() }()
    lazy var collageSlot = OnDemandWindowSlot { [unowned self] in self.makeCollageStudio() }
    var collageStudio: CollageStudioController { collageSlot.value }
    lazy var shelfController: ShelfPanelController = makeShelfController()
    lazy var historyPreviewSlot = OnDemandWindowSlot { HistoryPreviewController() }
    lazy var quickAccessOverlay: QuickAccessOverlayController = { hasQuickAccessInitialized = true; return makeQuickAccessOverlay() }()
    let selectionBubbleController = SelectionBubbleController()
    /// 读屏、选区、长截图、录屏互斥。延时截图倒计时尚未占用屏幕，由 beginScreenRead 统一撤销。
    enum Capture {
        case idle, reading, overlay(OverlaySession), longShot(LongShotSession), recording(RegionRecordingSession)

        var isIdle: Bool {
            if case .idle = self { return true }
            return false
        }

        // 录屏期间仍允许手动取词翻译，划词气泡与暂存架则只在空闲时出现。
        var allowsTextTranslation: Bool {
            switch self {
            case .idle, .recording: return true
            case .reading, .overlay, .longShot: return false
            }
        }
    }
    var capture = Capture.idle
    var activeLongShot: LongShotSession? {
        guard case .longShot(let session) = capture else { return nil }
        return session
    }
    var activeRecording: RegionRecordingSession? {
        guard case .recording(let session) = capture else { return nil }
        return session
    }
    var pendingLaunchSettingsWork: DispatchWorkItem?
    var isStatusMenuOpen = false
    var needsMenuRebuild = false
    weak var trackingRootMenu: NSMenu?
    var menuActivityToken: NSObjectProtocol?
    var statusBarMouseMonitor: Any?
    private var lastInputAccess = (listen: false, post: false)
    private var axRefreshWorkItem: DispatchWorkItem?

    func applicationWillTerminate(_ notification: Notification) {
        pendingLaunchSettingsWork?.cancel()
        pendingLaunchSettingsWork = nil
        if let settings = settingsSlot.loaded {
            settings.window?.makeFirstResponder(nil)
            settings.saveCurrentWindowSize()
            settings.flushActiveSettingsPage()
        }
        hotKeyManager.unregisterAll()
        selectionBubbleController.shutdown()
        VisionWorkerClient.shared.shutdown()
        config.flushPendingSave()
        historyRing.flushPendingWrites()
        ClipboardAndSave.flushPendingSaves()
        MSnipLog.info(.app, "Terminate")
        MSnipLog.flush()
    }

    private func setUpInputProtection() {
        let access = InputEventAccess.shared
        lastInputAccess = access.permissions
        access.onPostDenied = { [weak self] in
            self?.refreshInputPermissions(.postDenied)
        }
        hotKeyManager.onTapFallback = { [weak self] in
            self?.refreshInputPermissions(.tapFallback)
        }
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.axRefreshWorkItem == nil else { return }
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        self?.axRefreshWorkItem = nil
                        self?.refreshInputPermissions()
                    }
                }
                self.axRefreshWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshInputPermissions() }
        }
        guard Bundle.main.bundleURL.pathExtension == "app", let binary = Bundle.main.executableURL else { return }
        let watching = access.observeUpdates(bundleURL: Bundle.main.bundleURL, executableURL: binary) { [weak self] in
            guard let self else { return }
            self.hotKeyManager.unregisterAll()
            self.hotKeyManager.setShelfPreviewEnabled(false)
            self.textTranslateSlot.loaded?.stopOutsideClickMonitor()
            self.stopInputAssistance()
            self.selectionBubbleController.shutdown()
            MSnipLog.warning(.permission, "Application replaced; stopped input monitoring")
            guard !self.updateChecker.isInstalling else { return }
            self.settingsSlot.loaded?.refreshShortcutsPageUI()
            ToastHUD.show(message: L("应用文件已更换，全局热键已暂停，请重新打开 Peekly"), essential: true)
        }
        if !watching { MSnipLog.warning(.app, "Application replacement monitor unavailable") }
    }

    enum InputRefresh { case system, guide, postDenied, tapFallback }

    /// 权限通知、唤醒和实际投递失败共用这一条路径。不要在录制热键或实测冲突时抢回注册。
    func refreshInputPermissions(_ reason: InputRefresh = .system) {
        let access = InputEventAccess.shared
        guard !access.applicationReplaced else { return }
        let current = reason == .postDenied ? (listen: access.canListen, post: false) : access.permissions
        let changed = current != lastInputAccess
        guard changed || reason != .system else { return }
        if changed {
            lastInputAccess = current
            MSnipLog.info(.permission, "Input access changed: accessibility=\(current.listen) postEvent=\(current.post)")
        }
        if !current.post { stopInputAssistance() }
        if !changed && reason == .postDenied { return }
        let settings = settingsSlot.loaded
        // Tap 回退时管理器已完成常规注册，不能再次解绑并抢占相同组合键。
        if reason != .tapFallback, settings?.isRecordingHotKey != true, settings?.shortcutAudit.liveDetective.isListening != true {
            hotKeyManager.apply(config: config, allowTap: current.post)
        }
        syncSelectionBubble()
        rebuildMenu()
        settings?.refreshPermissionsRows(accessibilityGranted: current.listen)
        settings?.refreshOCRAndLatexUI()
    }

    private func stopInputAssistance() {
        activeLongShot?.autoScroller.stop(restoreCursor: false)
        activeLongShot?.borderView?.useLocalSelection()
        SmartClipboardProjectionManager.shared.stopEditorMonitoring()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DiagnosticLogging.logLaunchEnvironment()
        let launchOrigin = Self.currentLaunchOrigin()
        AppAppearanceCoordinator.shared.start(
            initialMode: config.appearanceMode,
            initialSurfaceStyle: config.surfaceStyle,
            onPersist: { [weak self] mode in
                guard let self else { return }
                self.config.appearanceMode = mode
                self.config.scheduleSave()
            },
            onPersistSurfaceStyle: { [weak self] style in
                guard let self else { return }
                self.config.surfaceStyle = style
                self.config.scheduleSave()
            }
        )
        ClipboardAndSave.scheduleMediaCleanup(atLaunch: true)
        SmartClipboardProjectionManager.shared.filenameTemplate = config.filenameTemplate
        SmartClipboardProjectionManager.shared.isAdaptiveEnabled = config.terminalPasteAdaptEnabled
        ToastHUD.configuredDurationSeconds = config.toastDurationSeconds
        pinManager.defaultGlowStrength = config.pinGlowStrength
        ExternalCopyGuard.install()
        setupMainMenu()
        setupStatusBar()
        setupCallbacks()
        setupShelfAndRemoteIPC()
        setupUpdateChecker()
        setupVisionModelPreparation()
        if MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(
            origin: launchOrigin, menuBarIconVisible: config.showMenuBarIcon,
            launchCommand: MSnipLaunchCommand.parse(arguments: CommandLine.arguments)
        ) {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingLaunchSettingsWork = nil
                    guard self.capture.isIdle else { return }
                    self.openGeneralPreferences()
                }
            }
            pendingLaunchSettingsWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.28, execute: work)
        }
        NotificationCenter.default.addObserver(forName: .msnipOpenTranslationSettings, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.openTranslationSettings() }
        }
        setUpInputProtection()
        setupSelectionBubble()
        hotKeyManager.apply(config: config)
        if config.hotKeysEnabled && !hotKeyManager.failedActions.isEmpty {
            let names = hotKeyManager.failedActions.map(\.rawValue).compactSorted().joined(separator: ", ")
            MSnipLog.warning(.hotkey, "\(hotKeyManager.failedActions.count) global hotkey(s) failed to register: \(names)")
            ToastHUD.show(message: L("⚠ %@ 项全局快捷键注册冲突", hotKeyManager.failedActions.count), actionTitle: L("查看冲突 ›")) { [weak self] in
                self?.openShortcutsSettings()
            }
        }
        // 启动期检查录屏权限：没有授权记录时只做静默判断，不调起系统授权框（否则系统框和下面的轻提示同时弹出）；
        // 缺少权限时只保留菜单入口并显示轻提示，由权限引导带用户去系统设置拖入开启
        Task { @MainActor [weak self] in
            let ok = await ScreenCapturer.hasScreenCapturePermission()
            let axOK = RegionDetector.checkAccessibilityPermission(prompt: false)
            MSnipLog.info(.permission, "Launch permissions: screenRecording=\(ok ? "granted" : "missing") accessibility=\(axOK ? "granted" : "missing")")
            guard let self else { return }
            self.axMenuItem?.isHidden = ok
            self.permWarnSepItem?.isHidden = ok
            self.settingsSlot.loaded?.refreshPermissionsRows()
            if !ok {
                ToastHUD.show(
                    message: L("Peekly 需要「屏幕录制」权限才能截图"),
                    subtitle: L("点击右侧按钮前往授权，或稍后在菜单栏开启"),
                    actionTitle: L("前往授权 ›"),
                    essential: true
                ) { [weak self] in
                    self?.permissionGuide.show(opening: .screenRecording)
                }
            }
        }
    }

    // MARK: - Setup

    private func setupUpdateChecker() {
        updateChecker.onAvailabilityChanged = { [weak self] in
            guard let self else { return }
            self.syncUpdateMenuItem()
            self.settingsSlot.loaded?.refreshAvailableUpdate(
                self.updateChecker.available?.version.description,
                notes: self.updateChecker.available?.releaseNotes
            )
        }
        updateChecker.start { [weak self] in
            guard let self else { return false }
            return self.pendingLaunchSettingsWork != nil || !self.capture.isIdle
        }
    }

    /// 手动检查更新（点击设置窗左上角版本胶囊）：立即查询一次并用通知给出结果
    func checkForUpdatesNow() {
        ToastHUD.show(message: L("正在检查更新…"), essential: true)
        updateChecker.check(userInitiated: true) { [weak self] outcome in
            guard let self else { return }
            let installed = self.updateChecker.currentVersion ?? "-"
            switch outcome {
            case .available(let release):
                let actionTitle = self.updateChecker.canInstallInPlace(for: release) ? L("立即更新 ›") : L("查看更新 ›")
                ToastHUD.show(message: L("Peekly %@ 已发布", release.version.description), subtitle: L("当前版本 %@", installed),
                              actionTitle: actionTitle, essential: true) { [weak self] in self?.updateChecker.performUpdate() }
            case .upToDate:
                ToastHUD.show(message: L("✓ 已是最新版本（%@）", installed), essential: true)
            case .failed:
                ToastHUD.show(message: L("检查更新失败，请检查网络后重试"), essential: true)
            }
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = MSnipUITheme.menuBarIcon(recording: false)
            button.imagePosition = .imageOnly
            button.toolTip = L("Peekly· 点击展开菜单 · ⌥+左键切换暂存架")
            button.setAccessibilityLabel(L("Peekly"))
        }
        installStatusBarMenuPreHook()
        rebuildMenu()
        applyMenuBarIconVisibility(announce: false)
    }

    /// 读取触发本次启动的 Apple Event：手动打开带「打开应用」事件，登录自启另带 `keyAELaunchedAsLogInItem`；
    /// 无「打开应用」事件时按后台处理（旧版 LaunchAgent 由 launchd 直接拉起时 AppKit 仍会补发打开事件，故另由 `--tray` 区分）
    private static func currentLaunchOrigin() -> MSnipLaunchOrigin {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEOpenApplication)
        else { return .background }
        let prop = event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
        let origin: MSnipLaunchOrigin = prop == OSType(keyAELaunchedAsLogInItem) || prop == OSType(keyAELaunchedAsServiceItem) ? .loginItem : .manual
        MSnipLog.info(.app, "Launch origin: \(origin.rawValue)")
        return origin
    }

    /// 按设置显示或隐藏菜单栏图标；隐藏后全局快捷键照常工作，再次打开 App（`applicationShouldHandleReopen`）会打开设置
    /// 录屏期间临时显示：红点与「完成 / 放弃当前录屏」入口都在菜单栏里，结束后恢复隐藏
    func applyMenuBarIconVisibility(announce: Bool) {
        statusItem?.isVisible = config.showMenuBarIcon || activeRecording != nil
        guard announce, !config.showMenuBarIcon else { return }
        ToastHUD.show(message: L("菜单栏图标已隐藏"), subtitle: L("快捷键仍然有效；在启动台或访达中再次打开 Peekly 即可回到设置"), essential: true)
    }

    func updateMenuBarRecordingState(_ recording: Bool) {
        statusItem?.button?.image = MSnipUITheme.menuBarIcon(recording: recording)
        applyMenuBarIconVisibility(announce: false)
    }

    private func setupCallbacks() {
        hotKeyManager.onTrigger = { [weak self] action in Task { @MainActor in self?.handleGlobalHotKey(action) } }
        pinManager.onCountChanged = { [weak self] _ in self?.rebuildMenu() }
        pinManager.onSaveImage = { [weak self] img, scale in self?.performInteractiveSave(img: img, scale: scale) }
        pinManager.onQuickSaveImage = { [weak self] img, scale in self?.performQuickSave(img: img, scale: scale) }
        pinManager.onExtractOCR = { [weak self] img, scale, scr in
            self?.presentOCR(img: img, scale: scale, screen: scr, optionHeld: NSEvent.modifierFlags.contains(.option))
        }
        pinManager.onTranslateImage = { [weak self] img, scale, scr in self?.ocrController.present(cgImage: img, scaleFactor: scale, screen: scr, autoTranslate: true) }
        pinManager.onGlowStrengthChanged = { [weak self] g in self?.syncPinGlowStrength(g, applyToExistingPins: false) }
    }

    func syncPinGlowStrength(_ g: CGFloat, applyToExistingPins: Bool) {
        let clamped = min(1.0, max(0.0, g))
        config.pinGlowStrength = clamped
        pinManager.defaultGlowStrength = clamped
        if applyToExistingPins { pinManager.applyGlowStrengthToAll(clamped) }
        settingsSlot.loaded?.modeControls.extra.pinGlowSlider?.value = clamped
        config.scheduleSave()
    }

    // MARK: - Core Capture & LongShot Actions

    @objc func startCapture(_ sender: Any? = nil) { beginCaptureSession(mode: .standard, fromMenuClick: sender is NSMenuItem) }
    @objc func startQuickOCR(_ sender: Any? = nil) { beginCaptureSession(mode: .quickOCR, fromMenuClick: sender is NSMenuItem) }

    func beginCaptureSession(mode: OverlayQuickLaunchMode = .standard, fromMenuClick: Bool = false) {
        if isStatusMenuOpen || fromMenuClick {
            runAfterStatusMenuDismissed(fromMenuClick: fromMenuClick) { [weak self] in
                self?.beginCaptureSession(mode: mode, fromMenuClick: false)
            }
            return
        }
        guard beginScreenRead() else { return }
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontPID = frontApp?.processIdentifier
        let sourceAppKey = TranslationService.appMemoryKey(for: frontApp)
        let autoSnapWindows = config.autoSnapWindowEnabled
        let autoSnapControls = config.autoSnapControlEnabled
        let selfSnap = RegionAXPreindexer.captureSelfWindows(primaryScreenHeight: primaryH, includeControls: autoSnapControls)
        Task { @MainActor [weak self] in
            async let detectorTask = Task.detached(priority: .userInitiated) {
                RegionDetector.captureBeforeOverlay(
                    primaryScreenHeight: primaryH,
                    frontmostPID: frontPID,
                    sourceAppKey: sourceAppKey,
                    selfWindows: selfSnap,
                    preindexControls: autoSnapControls
                )
            }.value
            async let snapshotsTask = ScreenCapturer.captureAllScreens()
            let (regionDetector, snapshots) = await (detectorTask, snapshotsTask)
            guard let self else { return }
            guard !snapshots.isEmpty else {
                self.capture = .idle
                ScreenCapturer.runtimeVerifiedAccess = false
                self.permissionGuide.show(opening: .screenRecording)
                return
            }

            let session = OverlaySession()
            self.capture = .overlay(session)

            session.onStyleUpdated = { [weak self] cIdx, width in
                guard let self else { return }
                self.config.defaultColorIndex = cIdx; self.config.defaultLineWidth = width; self.config.scheduleSave()
            }
            session.onCapsuleUpdated = { [weak self] cap in
                guard let self else { return }; self.config.defaultTextCapsule = cap; self.config.scheduleSave()
            }
            session.onPrefsUpdated = { [weak self] fmt, showTips in
                guard let self else { return }
                self.config.colorCopyFormat = fmt; self.config.showShortcutTips = showTips; self.config.scheduleSave()
            }
            session.onRecordingPrefsUpdated = { [weak self] fmt, hud in
                guard let self else { return }
                self.config.preferredRecordingFormat = fmt; self.config.recordInteractionHUD = hud; self.config.scheduleSave()
            }
            session.onWatermarkConfigUpdated = { [weak self] wm in
                guard let self else { return }
                self.config.captureWatermark = wm
                self.config.backdropWatermark = wm.text
                if !wm.text.isEmpty { self.config.collageOptions.watermarkText = wm.text }
                self.config.scheduleSave()
            }
            session.onCornerRadiusUpdated = { [weak self] ratio in
                guard let self else { return }
                self.config.captureCornerRadiusRatio = ratio
                self.config.scheduleSave()
            }
            session.onQuickSaveInPlace = { [weak self] img, scale in
                guard let self else { return }
                let entry = self.recordHistoryAndRefresh(img: img, scale: scale)
                self.performQuickSave(img: img, scale: scale, historyEntry: entry)
            }
            session.onComplete = { [weak self] outcome in
                self?.handleOverlayOutcome(outcome, sourceAppKey: sourceAppKey)
            }

            let pinCombo = self.config.activeCombo(for: .pin)
            session.start(
                snapshots: snapshots,
                regionDetector: regionDetector,
                colorIndex: self.config.defaultColorIndex,
                lineWidth: self.config.defaultLineWidth,
                colorCopyFormat: self.config.colorCopyFormat,
                showShortcutTips: self.config.showShortcutTips,
                autoSnapWindowsEnabled: autoSnapWindows,
                autoSnapControlsEnabled: autoSnapControls,
                textCapsule: self.config.defaultTextCapsule,
                pinHint: pinCombo?.displayString ?? "",
                saveFolderOptions: ClipboardAndSave.quickSaveFolders(
                    preferred: self.config.lastSaveDirectory,
                    recent: self.config.recentSaveDirectories
                ),
                recordingFormat: self.config.preferredRecordingFormat,
                recordingHUDEnabled: self.config.recordInteractionHUD,
                launchMode: mode,
                canvasKeyMap: self.config.resolvedCanvasKeyMap,
                activePinCombo: pinCombo,
                ocrPresentation: self.config.ocrPresentation,
                ocrAutoPolicy: self.config.ocrAutoPolicy,
                translateAutoOpenDualPane: self.config.translateAutoOpenDualPane,
                backdropAspectRatio: self.config.backdropAspectRatio,
                backdropWatermark: self.config.backdropWatermark,
                captureWatermark: self.config.captureWatermark,
                captureCornerRadiusRatio: self.config.captureCornerRadiusRatio
            )
        }
    }

    private func handleOverlayOutcome(_ outcome: OverlaySession.Outcome, sourceAppKey: String?) {
        capture = .idle
        switch outcome {
        case .copied(let img, let scale):
            ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: scale)
            let entry = recordHistoryAndRefresh(img: img, scale: scale)
            presentScreenshotFeedback(
                entry: entry, img: img, scale: scale, triggerKind: .interactiveCopy,
                statusPrefix: L("已复制"), fallbackMessage: "", silentWhenSkipped: true
            )
        case .copiedWithPath(let img, let scale):
            ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: scale, forceIncludePath: true)
            let entry = recordHistoryAndRefresh(img: img, scale: scale)
            presentScreenshotFeedback(
                entry: entry, img: img, scale: scale, triggerKind: .interactiveCopy,
                statusPrefix: L("已复制(含路径)"), fallbackMessage: L("已复制截图与临时 PNG 路径")
            )
        case .saved(let img, let scale):
            let entry = recordHistoryAndRefresh(img: img, scale: scale)
            performInteractiveSave(img: img, scale: scale, historyEntry: entry)
        case .quickSaved(let img, let scale):
            let entry = recordHistoryAndRefresh(img: img, scale: scale)
            performQuickSave(img: img, scale: scale, historyEntry: entry)
        case .savedToFolder(let img, let scale, let dir):
            let entry = recordHistoryAndRefresh(img: img, scale: scale)
            performQuickSave(img: img, scale: scale, directoryPath: dir, historyEntry: entry)
        case .pinned(let img, let scale, let origin, let screen):
            recordHistoryAndRefresh(img: img, scale: scale)
            pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: origin, screen: screen)
        case .isolatedWindow(let winID, let scale, let backdrop, let shouldPin, let origin, let screen):
            captureAndExportIsolatedWindow(
                windowID: winID, scale: scale, backdrop: backdrop,
                pin: shouldPin, origin: origin, screen: screen
            )
        case .copiedColor(let value, let swatch, let pt):
            ClipboardAndSave.copyText(value)
            let pLabel = config.activeCombo(for: .pin)?.displayString
            let msg = pLabel.map { L("%@ 已复制  ·  %@ 贴色卡", value, $0) } ?? L("%@ 已复制", value)
            ToastHUD.show(message: msg, swatch: swatch, near: pt)
        case .copiedCoordinate(let value, let pt):
            ClipboardAndSave.copyText(value)
            ToastHUD.show(message: L("坐标 %@ 已复制", value), near: pt)
        case .extractText(let img, let scale, let scr, let seed):
            ocrController.present(cgImage: img, scaleFactor: scale, screen: scr, autoTranslate: false, seed: seed, sourceAppKey: sourceAppKey)
        case .silentExtractText(let img, let scale, let scr, let reviewsLongResult):
            performSilentOCRCopy(img: img, scale: scale, screen: scr, reviewsLongResult: reviewsLongResult)
        case .recognizeLatex(let img, let scale, let scr):
            latexController.present(cgImage: img, scaleFactor: scale, screen: scr)
        case .translateText(let img, let scale, let scr, let seed):
            ocrController.present(cgImage: img, scaleFactor: scale, screen: scr, autoTranslate: true, seed: seed, sourceAppKey: sourceAppKey)
        case .openedBarcodeURL(let parsed, let url):
            ClipboardAndSave.copyText(parsed.primaryCopyValue)
            NSWorkspace.shared.open(url)
        case .openTranslationSettings:
            translationSettings.show(tab: .translation)
        case .startLongShot(let screen, let rect, let initialImg):
            startLongShotSession(screen: screen, rect: rect, initialFrame: initialImg)
        case .startRecording(let screen, let rect, let initialImg):
            startRecordingSession(screen: screen, rect: rect, initialFrame: initialImg)
        case .cancelled:
            break
        }
    }

    @discardableResult
    func recordHistoryAndRefresh(img: CGImage, scale: CGFloat, isCollage: Bool = false) -> CaptureHistoryEntry? {
        let entry = historyRing.record(cgImage: img, scaleFactor: scale, isCollage: isCollage,
                                       clipboard: SmartClipboardProjectionManager.shared.trackedBacking)
        if hasShelfInitialized || config.topShelfTriggerMode == .alwaysShown {
            shelfController.notifyNewCaptureRecorded()
        }
        // 下次展开时菜单代理会读取最新历史。仅释放旧子菜单持有的图标，截图完成时无需重建全部快捷键和图标。
        if !renderedHistoryMenuIDs.isEmpty {
            if isStatusMenuOpen {
                needsMenuRebuild = true
            } else {
                historySubmenu?.removeAllItems()
                renderedHistoryMenuIDs.removeAll()
            }
        }
        return entry
    }
}

// MARK: - 快捷抓屏与多图拼接入口

/// 主控制器一键全屏抓屏扩展
extension AppController {
    /// 所有抓屏入口在首次异步操作前占用状态，避免独立窗口抓取期间再次启动截图。
    func beginScreenRead() -> Bool {
        if hasDelayedCapture { delayedCapture.cancel() }
        guard !blockCaptureForRecording(), capture.isIdle else { return false }
        capture = .reading
        ToastHUD.dismissImmediate()
        selectionBubbleController.dismissImmediate()
        if hasQuickAccessInitialized { quickAccessOverlay.dismissImmediate() }
        if hasShelfInitialized { shelfController.clearAllHoverStates() }
        return true
    }

    private func blockCaptureForRecording() -> Bool {
        guard let rec = activeRecording else { return false }
        if rec.phase == .saving {
            ToastHUD.show(message: L("正在保存录屏…"))
        } else if rec.focusTrimWindowIfNeeded() {
            ToastHUD.show(message: L("请先完成或关闭当前录屏剪辑窗口"))
        } else {
            ToastHUD.show(message: L("正在录屏中 · 可在菜单栏结束或按 Esc 取消"))
        }
        return true
    }

    /// 一键抓取鼠标所在显示器整屏（菜单触发时按住 ⌥ 强制直接快存；快捷键触发按偏好设定执行）
    @objc func captureCurrentFullScreen() {
        performFullScreenCapture(fromMenu: true)
    }

    func performFullScreenCapture(fromMenu: Bool, forceSaveOverride: Bool? = nil) {
        let effectiveForceSave = forceSaveOverride ?? (fromMenu && NSEvent.modifierFlags.contains(.option))
        if isStatusMenuOpen {
            runAfterStatusMenuDismissed(fromMenuClick: fromMenu) { [weak self] in
                self?.performFullScreenCapture(fromMenu: false, forceSaveOverride: effectiveForceSave)
            }
            return
        }
        let mouse = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen,
              let displayID = ScreenCapturer.screenDisplayID(screen) else {
            return
        }
        guard beginScreenRead() else { return }
        Task { @MainActor [weak self] in
            // 仅菜单点击触发时稍等 40ms 待顶部菜单收起，全局快捷键触发零延迟直抓
            if fromMenu { try? await Task.sleep(nanoseconds: 40_000_000) }
            let snap = await ScreenCapturer.captureScreen(displayID: displayID)
            guard let self else { return }
            self.capture = .idle
            guard let snap else {
                ScreenCapturer.runtimeVerifiedAccess = false
                self.permissionGuide.show(opening: .screenRecording)
                return
            }
            let img = snap.cgImage
            let scale = snap.scaleFactor
            if !effectiveForceSave { ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: scale) }
            let entry = self.recordHistoryAndRefresh(img: img, scale: scale)
            if effectiveForceSave {
                self.performQuickSave(img: img, scale: scale, historyEntry: entry)
            } else {
                self.presentScreenshotFeedback(
                    entry: entry, img: img, scale: scale, triggerKind: .blindCapture, statusPrefix: L("已截全屏"),
                    fallbackMessage: L("✓ 已截取当前全屏并复制"), fallbackSubtitle: "\(img.width) × \(img.height) px",
                    fallbackActionTitle: L("保存到默认目录 ›"),
                    fallbackOnAction: { [weak self] in self?.performQuickSave(img: img, scale: scale) }
                )
            }
        }
    }

    func makeQuickAccessOverlay() -> QuickAccessOverlayController {
        let qa = QuickAccessOverlayController()
        qa.onResolveHistoryCGImage = { [weak self] id in
            guard let self, let entry = self.historyRing.entries.first(where: { $0.id == id }),
                  let cg = self.historyRing.loadCGImage(for: entry) else { return nil }
            return (cg, entry.scaleFactor)
        }
        qa.onResolveHistoryDragWriter = { [weak self] id in
            guard let self, let entry = self.historyRing.entries.first(where: { $0.id == id }) else { return nil }
            return self.historyRing.dragWriter(for: entry)
        }
        let activeScreen: () -> NSScreen? = {
            let pt = NSEvent.mouseLocation
            return NSScreen.screens.first(where: { $0.frame.contains(pt) }) ?? NSScreen.main ?? NSScreen.screens.first
        }
        qa.onAnnotateImage = { [weak self] img, scale in
            guard let self, let scr = activeScreen() else { return }
            let win = self.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: nil, screen: scr)
            win.beginAnnotationEditing()
        }
        qa.onPinImage = { [weak self] img, scale in
            guard let self, let scr = activeScreen() else { return }
            self.pinManager.pin(cgImage: img, scaleFactor: scale, topLeftOnScreen: nil, screen: scr)
        }
        qa.onOCRImage = { [weak self] img, scale in
            guard let self, let scr = activeScreen() else { return }
            self.presentOCR(img: img, scale: scale, screen: scr, optionHeld: NSEvent.modifierFlags.contains(.option))
        }
        qa.onQuickSaveImage = { [weak self] img, scale in
            self?.performQuickSave(img: img, scale: scale)
        }
        return qa
    }

    func presentScreenshotFeedback(
        entry: CaptureHistoryEntry?,
        img: CGImage,
        scale: CGFloat,
        savedURL: URL? = nil,
        triggerKind: QuickAccessTriggerKind = .fileOrRecording,
        statusPrefix: String,
        fallbackMessage: String,
        fallbackSubtitle: String? = nil,
        fallbackActionTitle: String? = nil,
        fallbackOnAction: (() -> Void)? = nil,
        silentWhenSkipped: Bool = false
    ) {
        if config.quickAccessMode.shouldShow(for: triggerKind), (entry != nil || savedURL != nil) {
            quickAccessOverlay.presentScreenshot(entryID: entry?.id, sourceImage: img, scale: scale, savedURL: savedURL, statusPrefix: statusPrefix)
        } else if !silentWhenSkipped, !fallbackMessage.isEmpty {
            ToastHUD.show(
                message: fallbackMessage, subtitle: fallbackSubtitle, preview: img,
                actionTitle: fallbackActionTitle, onAction: fallbackOnAction
            )
        }
    }
    /// 隐藏菜单栏图标后仍能在设置窗口里按 ⌘Q 退出（贴图、识字等窗口里按 ⌘Q 不会误退出）
    @objc func quitFromSettingsMenu(_ sender: Any?) {
        guard let w = settingsSlot.loaded?.window, NSApp.keyWindow === w else { return }
        NSApp.terminate(nil)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(quitFromSettingsMenu(_:)) {
            guard let w = settingsSlot.loaded?.window else { return false }
            return NSApp.keyWindow === w
        }
        return true
    }
}
