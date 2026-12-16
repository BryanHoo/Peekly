import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MSnipCore

/// ChatGPT 风格权限引导主控制器：
/// 1. 独立权限总览面板：双圆角卡片（屏幕录制 / 辅助功能），主次按钮随授权进度自动切换；
/// 2. 点击「允许」跳转「系统设置」后，无缝切换为吸附在列表下方的 ChatGPT 拖拽条与蓝白弹跳箭头。
@MainActor
final class PermissionGuideController: NSObject, NSWindowDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { isSessionActive || (panel?.isVisible ?? false) || settingsDock.isDockVisible }
    var onPermissionChanged: (() -> Void)?

    private var panel: NSPanel?
    private var pollTimer: Timer?
    private let settingsDock = SettingsDockOverlay()
    private var isSessionActive = false
    private var prefersAccessoryMode = false
    private var openedSpecificPane = false
    private var openPaneUptime: TimeInterval = 0
    private var openPaneTask: Task<Void, Never>?
    private var isRefreshingStatus = false
    private var lastScreenGranted = false
    private var lastAXGranted = false

    private var screenActionPill: PillControl!
    private var axActionPill: PillControl!
    private var relaunchPill: PillControl!
    private var donePill: PillControl!

    override init() {
        super.init()
        settingsDock.onBackRequested = { [weak self] in
            guard let self else { return }
            self.prefersAccessoryMode = false
            self.openedSpecificPane = false
            self.presentChecklistWindow()
        }
        settingsDock.onCloseRequested = { [weak self] in
            self?.closeAll()
        }
        settingsDock.onAppDropped = { [weak self] pane in
            // 拖进列表后授权记录已经存在，之后用 ScreenCaptureKit 实时确认是否生效不会再弹系统授权框
            if pane == .screenRecording { ScreenCapturer.hasTCCRecord = true }
            Task { @MainActor [weak self] in await self?.refreshStatus() }
        }
        settingsDock.onVisibilityChanged = { [weak self] dockVisible in
            guard let self, self.isSessionActive else { return }
            if dockVisible && self.prefersAccessoryMode {
                self.panel?.orderOut(nil)
            } else if !dockVisible && self.prefersAccessoryMode {
                let sysRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
                guard !sysRunning else { return }
                self.prefersAccessoryMode = false
                self.settingsDock.stopAndHide()
                if self.openedSpecificPane { self.closeAll() } else { self.presentChecklistWindow() }
            }
        }
    }

    func show(opening pane: PermissionPane? = nil) {
        ToastHUD.dismissImmediate()
        isSessionActive = true
        openedSpecificPane = (pane != nil)
        _ = ensureWindow()
        lastScreenGranted = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        lastAXGranted = AXIsProcessTrusted()
        updateUI(screenOK: lastScreenGranted, axOK: lastAXGranted)

        if pane == .accessibility && lastAXGranted {
            onPermissionChanged?()
            closeAll()
            ToastHUD.show(message: L("✓ 辅助功能权限已生效"))
            return
        }
        if pane == .screenRecording && lastScreenGranted {
            onPermissionChanged?()
            closeAll()
            ToastHUD.show(message: L("✓ 屏幕录制权限已生效，可以开始截图了"))
            return
        }

        startPolling()
        if let targetPane = pane {
            openPane(targetPane)
        } else {
            prefersAccessoryMode = false
            settingsDock.stopAndHide()
            presentChecklistWindow()
        }
    }

    func applyMockStateForPreview(screenOK: Bool, axOK: Bool) -> NSView {
        let win = ensureWindow()
        updateUI(screenOK: screenOK, axOK: axOK)
        return win.contentView!
    }

    private func presentChecklistWindow() {
        let win = ensureWindow()
        if !win.isVisible {
            positionChecklistWindow(win)
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSPanel {
        if let existing = panel { return existing }

        let w: CGFloat = 342
        let h: CGFloat = 244
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        p.title = L("开启 Peekly 权限"); p.titleVisibility = .hidden; p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.level = .floating; p.isFloatingPanel = true; p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false; p.isOpaque = false; p.backgroundColor = .clear; p.delegate = self
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)

        let root = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        root.wantsLayer = true
        let backdrop = MSnipGlassBackdropView(frame: root.bounds, role: .window, cornerRadius: 0, keepClassicVibrancy: true, isInteractiveGlass: false)
        backdrop.autoresizingMask = [.width, .height]
        root.addSubview(backdrop)
        p.contentView = root

        let rowW = w - 36
        let header = buildHeaderView(width: rowW)
        header.frame = NSRect(x: 18, y: 28, width: rowW, height: 36)
        let (screenRow, screenPill) = makePermissionRow(
            frame: NSRect(x: 18, y: 78, width: rowW, height: 54), isScreenRecording: true,
            title: L("屏幕录制"), subtitle: L("捕获屏幕画面与像素级放大取色")
        ) { [weak self] in self?.openPane(.screenRecording) }
        let (axRow, axPill) = makePermissionRow(
            frame: NSRect(x: 18, y: 140, width: rowW, height: 54), isScreenRecording: false,
            title: L("辅助功能"), subtitle: L("智能识别窗口与多层控件矩阵边界")
        ) { [weak self] in self?.openPane(.accessibility) }
        screenActionPill = screenPill
        axActionPill = axPill
        relaunchPill = PillControl(frame: NSRect(x: 18, y: 206, width: 68, height: 24), title: L("重启生效"), style: .subtleButton) { [weak self] in self?.relaunchApp() }
        donePill = PillControl(frame: NSRect(x: w - 18 - 62, y: 206, width: 62, height: 24), title: L("完成"), style: .subtleButton) { [weak self] in self?.closeAll() }
        [header, screenRow, axRow, relaunchPill, donePill].forEach { root.addSubview($0) }

        self.panel = p
        return p
    }

    private func makePermissionRow(
        frame: NSRect, isScreenRecording: Bool, title: String, subtitle: String, onAction: @escaping () -> Void
    ) -> (GeekCustomDrawView, PillControl) {
        let row = GeekCustomDrawView(frame: frame) { view, ctx, b in
            let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ctx.drawRoundedRect(
                b.insetBy(dx: 0.5, dy: 0.5), radius: 10,
                fill: (isDark ? MSnipUITheme.rgba(0xFFFFFF0D) : MSnipUITheme.rgba(0x00000006)).cgColor,
                stroke: (isDark ? MSnipUITheme.rgba(0xFFFFFF1C) : MSnipUITheme.rgba(0x00000017)).cgColor
            )
        }
        let actionPill = PillControl(
            frame: NSRect(x: frame.width - 12 - 66, y: round((frame.height - 25) * 0.5), width: 66, height: 25),
            title: L("允许"), style: .primaryButton, onClick: onAction
        )
        let badge = GeekCustomDrawView(frame: NSRect(x: 12, y: round((frame.height - 30) * 0.5), width: 30, height: 30), flipped: false) { _, ctx, b in
            if isScreenRecording {
                ctx.fillRoundedRect(b.insetBy(dx: 1, dy: 1), radius: 7.5, color: NSColor.labelColor.withAlphaComponent(0.08).cgColor)
            } else {
                let circleRect = b.insetBy(dx: 1.5, dy: 1.5)
                ctx.saveGState()
                ctx.addEllipse(in: circleRect); ctx.clip()
                if let grad = CGGradient(colorsSpace: ColorSpaces.sRGB, colors: [MSnipUITheme.rgba(0x249EFFFF).cgColor, MSnipUITheme.rgba(0x0073F5FF).cgColor] as CFArray, locations: [0, 1]) {
                    ctx.drawLinearGradient(grad, start: CGPoint(x: circleRect.midX, y: circleRect.maxY), end: CGPoint(x: circleRect.midX, y: circleRect.minY), options: [])
                }
                ctx.restoreGState()
                ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFFE0).cgColor)
                ctx.setLineWidth(1.1)
                ctx.strokeEllipse(in: circleRect.insetBy(dx: 2.0, dy: 2.0))
            }
        }
        let symbolView = NSImageView(frame: badge.bounds)
        symbolView.imageAlignment = .alignCenter
        symbolView.image = isScreenRecording ? NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil) : MSnipUITheme.systemSymbol("figure.arms.open")
        symbolView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: isScreenRecording ? 15.5 : 13, weight: isScreenRecording ? .medium : .bold)
        symbolView.contentTintColor = isScreenRecording ? .labelColor : .white
        badge.addSubview(symbolView)

        let titleLabel = NSTextField.msnipLabel(title, size: 13, weight: .semibold, color: .labelColor)
        let subLabel = NSTextField.msnipLabel(subtitle, size: 11, color: .secondaryLabelColor, truncate: .byTruncatingTail)
        subLabel.toolTip = subtitle
        GeekTheme.placeTwoLineStack(titleLabel, subLabel, x: 52, width: actionPill.frame.minX - 8 - 52, centerY: frame.height * 0.5, gap: 1.5)
        row.addSubview(badge); row.addSubview(titleLabel); row.addSubview(subLabel); row.addSubview(actionPill)
        return (row, actionPill)
    }

    private func buildHeaderView(width: CGFloat) -> NSView {
        let container = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 36))
        let iconView = NSImageView(frame: NSRect(x: 0, y: 1, width: 34, height: 34))
        let icon = (NSApp.applicationIconImage?.copy() as? NSImage) ?? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        icon.size = NSSize(width: 34, height: 34); iconView.image = icon

        let title = NSTextField.msnipLabel(L("开启 Peekly 权限"), size: 14.5, weight: .semibold, color: .labelColor)
        let sub = NSTextField.msnipLabel(L("点击允许后，从系统设置底部将图标拖入列表"), size: 11.5, color: .secondaryLabelColor, truncate: .byTruncatingTail)
        // 较长译文截断而不是撑宽固定 342pt 的面板（完整文案见提示）
        sub.toolTip = sub.stringValue
        GeekTheme.placeTwoLineStack(title, sub, x: 44, width: width - 44, centerY: 18, gap: 1.5)
        container.addSubview(iconView); container.addSubview(title); container.addSubview(sub)
        return container
    }

    private func positionChecklistWindow(_ win: NSWindow) {
        let vf = (MSnipUITheme.activeScreen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = round(max(vf.minX + 60, vf.midX - win.frame.width - 120))
        let y = round(vf.midY - win.frame.height * 0.5 + 20)
        win.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in await self?.refreshStatus() }
        }
    }

    private func refreshStatus() async {
        guard !isRefreshingStatus else { return }
        isRefreshingStatus = true
        defer { isRefreshingStatus = false }

        let screenOK = await ScreenCapturer.hasScreenCapturePermission()
        guard isSessionActive else { return }
        let axOK = AXIsProcessTrusted()
        let changed = (screenOK != lastScreenGranted || axOK != lastAXGranted)
        lastScreenGranted = screenOK
        lastAXGranted = axOK
        updateUI(screenOK: screenOK, axOK: axOK)

        if changed {
            // 引导窗每秒轮询一次，只在状态变化时记录，避免刷屏
            MSnipLog.info(.permission, "Permission state: screenRecording=\(screenOK ? "granted" : "missing") accessibility=\(axOK ? "granted" : "missing")")
            onPermissionChanged?()
        }
        if screenOK && axOK {
            closeAll()
            ToastHUD.show(message: L("✓ 屏幕录制与辅助功能权限均已生效"))
            return
        }
        if (settingsDock.isDockVisible || prefersAccessoryMode) && settingsDock.activePane == .screenRecording && screenOK {
            closeAll()
            ToastHUD.show(message: L("✓ 屏幕录制权限已生效，可以开始截图了"))
            return
        }
        if (settingsDock.isDockVisible || prefersAccessoryMode) && settingsDock.activePane == .accessibility && axOK {
            if openedSpecificPane {
                closeAll()
                ToastHUD.show(message: L("✓ 辅助功能权限已生效"))
            } else {
                prefersAccessoryMode = false
                settingsDock.stopAndHide()
                presentChecklistWindow()
            }
            return
        }
        // 若系统设置从未显露便已退出，在宽限期后主动结束跟踪，防止轮询定时器滞留
        if prefersAccessoryMode,
           ProcessInfo.processInfo.systemUptime - openPaneUptime >= 3.0,
           NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty {
            if openedSpecificPane {
                closeAll()
            } else {
                prefersAccessoryMode = false
                settingsDock.stopAndHide()
                presentChecklistWindow()
            }
        }
    }

    private func updateUI(screenOK: Bool, axOK: Bool) {
        screenActionPill.title = screenOK ? L("✓ 已开启") : L("允许")
        screenActionPill.style = screenOK ? .grantedBadge : .primaryButton

        axActionPill.title = axOK ? L("✓ 已开启") : L("允许")
        axActionPill.style = axOK ? .grantedBadge : (screenOK ? .primaryButton : .subtleButton)

        relaunchPill.isHidden = screenOK
        donePill.style = (screenOK && axOK) ? .primaryButton : .subtleButton
    }

    private func openPane(_ pane: PermissionPane) {
        openPaneTask?.cancel()
        openPaneUptime = ProcessInfo.processInfo.systemUptime
        prefersAccessoryMode = true
        panel?.orderOut(nil)

        openPaneTask = Task { @MainActor [weak self] in
            guard let self, self.isSessionActive else { return }
            // 先确认真的缺少权限，再清理旧授权记录，避免误删已生效但 CGPreflight 假阴性的录屏授权
            let alreadyGranted: Bool
            switch pane {
            case .screenRecording: alreadyGranted = await ScreenCapturer.hasScreenCapturePermission()
            case .accessibility:   alreadyGranted = AXIsProcessTrusted()
            }
            guard !Task.isCancelled, self.isSessionActive else { return }
            if alreadyGranted {
                self.onPermissionChanged?()
                self.closeAll()
                ToastHUD.show(message: pane == .screenRecording
                    ? L("✓ 屏幕录制权限已生效，可以开始截图了")
                    : L("✓ 辅助功能权限已生效"))
                return
            }
            // 用户接下来可能在列表里移除、重加 MSnip，旧记录不再可信；只有从卡片拖入后才恢复实时确认（见 hasTCCRecord）
            if pane == .screenRecording { ScreenCapturer.hasTCCRecord = false }

            if let bundleID = Bundle.main.bundleIdentifier {
                let tccService = (pane == .screenRecording) ? "ScreenCapture" : "Accessibility"
                await Task.detached(priority: .userInitiated) {
                    Self.purgeStaleTCCOffMain(bundleID: bundleID, tccService: tccService)
                }.value
            }
            guard !Task.isCancelled, self.isSessionActive else { return }
            self.openPaneUptime = ProcessInfo.processInfo.systemUptime
            if let url = pane.settingsURL { NSWorkspace.shared.open(url) }
            self.activateSystemSettings()
            self.settingsDock.startTracking(for: pane)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.activateSystemSettings() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                guard let self, self.isSessionActive, self.prefersAccessoryMode, !self.settingsDock.isDockVisible else { return }
                let sysRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").isEmpty
                guard !sysRunning else { return }
                self.prefersAccessoryMode = false
                self.settingsDock.stopAndHide()
                if self.openedSpecificPane { self.closeAll() } else { self.presentChecklistWindow() }
            }
        }
    }

    /// 实测没有权限时，先在后台清掉旧的授权记录，再让用户拖入：
    /// - ad-hoc 包：记录绑定旧版本的 CDHash，升级后列表里开关看着开着却不生效；
    /// - 证书签名包（本机证书、开发者证书）：同一台 Mac 装过 ad-hoc 包时，记录同样绑在那个 CDHash 上，
    ///   之后怎么拨开关都加不上。以前只清 ad-hoc 包，证书签名包会卡在这里
    private nonisolated static func purgeStaleTCCOffMain(bundleID: String, tccService: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        proc.arguments = ["reset", tccService, bundleID]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return }
        proc.waitUntilExit()
        MSnipLog.info(.permission, "Reset stale TCC entry before onboarding: \(tccService) status=\(proc.terminationStatus)")
    }

    private func activateSystemSettings() {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences") {
            app.activate(options: [.activateAllWindows])
        }
    }

    private func relaunchApp() {
        closeAll()
        MSnipRelauncher.relaunch()
    }

    private func closeAll() {
        ToastHUD.dismissImmediate()
        openPaneTask?.cancel()
        openPaneTask = nil
        isSessionActive = false
        prefersAccessoryMode = false
        openedSpecificPane = false
        pollTimer?.invalidate()
        pollTimer = nil
        settingsDock.stopAndHide()
        panel?.close()
        if panel != nil {
            panel?.delegate = nil
            panel?.contentView = nil
            panel = nil
            onWindowClosed?()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if !(prefersAccessoryMode && settingsDock.isDockVisible) {
            openPaneTask?.cancel()
            openPaneTask = nil
            isSessionActive = false
            prefersAccessoryMode = false
            openedSpecificPane = false
            pollTimer?.invalidate()
            pollTimer = nil
            settingsDock.stopAndHide()
            panel?.delegate = nil
            panel?.contentView = nil
            panel = nil
            onWindowClosed?()
        }
    }
}

// MARK: - 权限引导行与状态徽章控件

/// 零外边距的圆角胶囊按钮与状态签（消除原生 NSButton 隐形边距导致的错位）
private final class PillControl: NSView {
    enum Style {
        case subtleButton
        case primaryButton
        case grantedBadge
    }

    var title: String { didSet { labelField.stringValue = title; refreshAppearance() } }
    var style: Style { didSet { updateTrackingAreas(); refreshAppearance() } }
    var onClick: (() -> Void)?

    private let labelField = NSTextField.msnipLabel(size: 12, weight: .medium, color: .labelColor, align: .center)
    private var isHovered = false { didSet { if oldValue != isHovered { refreshAppearance() } } }
    private var isPressed = false { didSet { if oldValue != isPressed { refreshAppearance() } } }
    override var isFlipped: Bool { true }

    init(frame: NSRect, title: String, style: Style, onClick: (() -> Void)? = nil) {
        self.title = title
        self.style = style
        self.onClick = onClick
        super.init(frame: frame)
        labelField.stringValue = title
        addSubview(labelField)
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        GeekTheme.placeCentered(labelField, x: 2, width: max(10, bounds.width - 4), centerY: bounds.midY)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        guard style != .grantedBadge else { isHovered = false; isPressed = false; return }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) {
        guard style != .grantedBadge else { return }
        isPressed = true
    }

    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    private func refreshAppearance() {
        labelField.font = .systemFont(ofSize: 12, weight: style == .primaryButton ? .semibold : .medium)
        switch style {
        case .subtleButton:
            labelField.textColor = .labelColor
        case .primaryButton:
            labelField.textColor = .white
        case .grantedBadge:
            labelField.textColor = .systemGreen
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let bgColor: NSColor
        switch style {
        case .subtleButton:
            let alpha: CGFloat = isPressed ? 0.20 : (isHovered ? 0.14 : 0.09)
            bgColor = NSColor.labelColor.withAlphaComponent(alpha)
        case .primaryButton:
            let base = NSColor.controlAccentColor
            bgColor = isPressed ? (base.blended(withFraction: 0.18, of: .black) ?? base)
                : (isHovered ? (base.blended(withFraction: 0.10, of: .white) ?? base) : base)
        case .grantedBadge:
            bgColor = NSColor.systemGreen.withAlphaComponent(0.15)
        }
        ctx.fillRoundedRect(bounds, radius: 7, color: bgColor.cgColor)
    }
}

/// 圆形返回 / 关闭图标小按钮（NSImageView 矢量着色，零上下文污染）
final class CircleIconButton: NSView {
    private let showRestingFill: Bool
    private let iconView = NSImageView()
    var onClick: (() -> Void)?

    private var isHovered = false { didSet { if oldValue != isHovered { syncTint(); needsDisplay = true } } }
    private var isPressed = false { didSet { if oldValue != isPressed { needsDisplay = true } } }

    init(frame: NSRect = .zero, symbolName: String, showRestingFill: Bool = true, toolTip: String? = nil, onClick: (() -> Void)? = nil) {
        self.showRestingFill = showRestingFill
        self.onClick = onClick
        super.init(frame: frame)
        self.toolTip = toolTip

        iconView.frame = bounds
        iconView.autoresizingMask = [.width, .height]
        iconView.imageAlignment = .alignCenter
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        addSubview(iconView)
        syncTint()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; isPressed = false }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        guard isPressed else { return }
        isPressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    private func syncTint() {
        iconView.contentTintColor = isHovered ? .labelColor : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        let alpha: CGFloat = isPressed ? 0.18 : (isHovered ? 0.13 : (showRestingFill ? 0.08 : 0.0))
        if alpha > 0, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.setFillColor(NSColor.labelColor.withAlphaComponent(alpha).cgColor)
            ctx.fillEllipse(in: bounds)
        }
    }
}

#if DEBUG
extension PermissionGuideController {
    /// 仅 Debug：离屏渲染权限引导面板（未授权 / 已授权两种状态），不显示窗口、不轮询权限
    func debugRender(to dir: URL, suffix: String) {
        let p = ensureWindow()
        p.delegate = nil
        guard let root = p.contentView else { return }
        updateUI(screenOK: false, axOK: false)
        DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-perm-missing", to: dir, background: .windowBackgroundColor)
        updateUI(screenOK: true, axOK: false)
        DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-perm-partial", to: dir, background: .windowBackgroundColor)
    }
}
#endif

/// 等待当前进程完全退出后由 `open` 重新拉起本应用（授权生效、切换语言、应用内自更新共用，避免与单实例检查竞态）
@MainActor
enum MSnipRelauncher {
    static func relaunch() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [
            "-c",
            "i=0; while kill -0 \"$2\" 2>/dev/null && [ $i -lt 100 ]; do sleep 0.05; i=$((i+1)); done; open \"$1\"",
            "--",
            Bundle.main.bundlePath,
            "\(pid)"
        ]
        try? proc.run()
        NSApp.terminate(nil)
    }
}
