import AppKit
import CoreGraphics
import Foundation
import MSnipCore

enum PermissionPane {
    case screenRecording
    case accessibility

    var settingsURL: URL? {
        switch self {
        case .screenRecording:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        case .accessibility:
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        }
    }
}

/// ChatGPT 风格的「系统设置」底部拖拽卡片主体视图（467 × 108）
private final class SettingsAccessoryCardView: NSView {
    var onBackClicked: (() -> Void)? { didSet { backButton.onClick = onBackClicked } }
    var onCloseClicked: (() -> Void)? { didSet { closeButton.onClick = onCloseClicked } }
    var onDragStateChanged: ((Bool) -> Void)? { didSet { appRow.onDragStateChanged = onDragStateChanged } }
    var onAppDropped: ((NSPoint) -> Void)? { didSet { appRow.onDropped = onAppDropped } }

    private let backdrop = MSnipGlassBackdropView(frame: .zero, role: .floatingReadable, cornerRadius: 13, keepClassicVibrancy: true, isInteractiveGlass: false)
    private let borderOverlay = GeekCustomDrawView(flipped: false, passThrough: true) { view, ctx, b in
        guard !GeekTheme.usesGlassSurface else { return }
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let stroke = isDark ? MSnipUITheme.rgba(0xFFFFFF29) : MSnipUITheme.rgba(0xD6D6DEF2)
        ctx.strokeRoundedRect(b.insetBy(dx: 0.5, dy: 0.5), radius: 13, color: stroke.cgColor)
    }
    private let backButton = CircleIconButton(symbolName: "chevron.left", showRestingFill: true, toolTip: L("返回权限列表"))
    private let closeButton = CircleIconButton(symbolName: "xmark", showRestingFill: false, toolTip: L("关闭提示"))
    private let promptLabel = NSTextField(labelWithAttributedString: NSAttributedString())
    private let appRow = DraggableAppRowView(frame: .zero)
    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        backdrop.frame = bounds
        backdrop.autoresizingMask = [.width, .height]
        addSubview(backdrop)

        let w = frameRect.width, h = frameRect.height
        backButton.frame = NSRect(x: 16, y: 13, width: 24, height: 24)
        closeButton.frame = NSRect(x: w - 13 - 22, y: 14, width: 22, height: 22)
        promptLabel.lineBreakMode = .byTruncatingTail
        appRow.frame = NSRect(x: 16, y: h - 14 - 44, width: w - 32, height: 44)

        addSubview(backButton)
        addSubview(promptLabel)
        addSubview(closeButton)
        addSubview(appRow)

        borderOverlay.frame = bounds
        borderOverlay.autoresizingMask = [.width, .height]
        addSubview(borderOverlay)

        setPane(.screenRecording)
        GeekTheme.placeCentered(promptLabel, x: 50, width: closeButton.frame.minX - 8 - 50, centerY: 25)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    func setPane(_ pane: PermissionPane) {
        let reg: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.0, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let bold: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.0, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let str = NSMutableAttributedString(string: L("拖入上方列表开启"), attributes: reg)
        str.append(NSAttributedString(string: (pane == .screenRecording) ? L("屏幕录制") : L("辅助功能"), attributes: bold))
        str.append(NSAttributedString(string: L("（若已有 Peekly 请先点「-」移除再重加）"), attributes: reg))
        promptLabel.attributedStringValue = str
        promptLabel.toolTip = str.string
    }
}

/// 复刻 ChatGPT `SystemSettingsAccessoryWindow` + `ArrowWindow`：
/// 自动吸附在「系统设置」右侧详情面板底部（录屏页精准停靠在「录屏与系统录音」列表正下方），配蓝白弹跳上指箭头。
@MainActor
final class SettingsDockOverlay {
    var onBackRequested: (() -> Void)?
    var onCloseRequested: (() -> Void)?
    var onVisibilityChanged: ((Bool) -> Void)?
    /// 用户把 MSnip 从卡片拖到了「系统设置」窗口上（参数为当前引导的权限）
    var onAppDropped: ((PermissionPane) -> Void)?

    private var panel: NSPanel?
    private var arrowPanel: NSPanel?
    private var cardView: SettingsAccessoryCardView?
    private var arrowView: HintArrowView?
    private var trackTimer: Timer?
    private var manuallyDismissed = false
    private(set) var activePane: PermissionPane = .screenRecording

    var isDockVisible: Bool { panel?.isVisible == true }

    func startTracking(for pane: PermissionPane) {
        activePane = pane
        manuallyDismissed = false
        ensurePanels()
        cardView?.setPane(pane)
        syncPosition()
        guard trackTimer == nil else { return }
        let timer = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPosition() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackTimer = timer
    }

    func stopAndHide() {
        trackTimer?.invalidate()
        trackTimer = nil
        hidePanels()
    }

    private func ensurePanels() {
        guard panel == nil else { return }
        let size = NSSize(width: 467, height: 108)
        let p = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)

        let card = SettingsAccessoryCardView(frame: NSRect(origin: .zero, size: size))
        card.onBackClicked = { [weak self] in
            self?.manuallyDismissed = true
            self?.stopAndHide()
            self?.onBackRequested?()
        }
        card.onCloseClicked = { [weak self] in
            self?.manuallyDismissed = true
            self?.stopAndHide()
            self?.onCloseRequested?()
        }
        card.onDragStateChanged = { [weak self] dragging in
            self?.arrowPanel?.animator().alphaValue = dragging ? 0.0 : 1.0
        }
        card.onAppDropped = { [weak self] point in
            guard let self, Self.systemSettingsWindowContains(point) else { return }
            self.onAppDropped?(self.activePane)
        }
        p.contentView = card

        let arrowSize = NSSize(width: 64, height: 56)
        let ap = NSPanel(
            contentRect: NSRect(origin: .zero, size: arrowSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        ap.level = .floating
        ap.isFloatingPanel = true
        ap.hidesOnDeactivate = false
        ap.isReleasedWhenClosed = false
        ap.isOpaque = false
        ap.backgroundColor = .clear
        ap.hasShadow = false
        ap.ignoresMouseEvents = true

        let av = HintArrowView(frame: NSRect(origin: .zero, size: arrowSize))
        ap.contentView = av

        self.panel = p
        self.arrowPanel = ap
        self.cardView = card
        self.arrowView = av
    }

    private func hidePanels() {
        let wasVisible = panel?.isVisible == true
        if let p = panel, let ap = arrowPanel, p.childWindows?.contains(ap) == true {
            p.removeChildWindow(ap)
        }
        arrowPanel?.orderOut(nil)
        panel?.orderOut(nil)
        if wasVisible { onVisibilityChanged?(false) }
    }

    private func syncPosition() {
        guard !manuallyDismissed, let panel, let arrowPanel else { return }
        guard let origin = locateSystemSettingsDockOrigin(barSize: panel.frame.size) else {
            hidePanels()
            return
        }
        let arrowOrigin = NSPoint(x: origin.x + 42 - 32, y: origin.y + panel.frame.height - 14)
        if panel.frame.origin != origin {
            panel.setFrameOrigin(origin)
            arrowPanel.setFrameOrigin(arrowOrigin)
        }
        if !panel.isVisible {
            arrowPanel.setFrameOrigin(arrowOrigin)
            panel.orderFrontRegardless()
            if panel.childWindows?.contains(arrowPanel) != true {
                panel.addChildWindow(arrowPanel, ordered: .above)
            }
            arrowView?.startBounceAnimation()
            onVisibilityChanged?(true)
        }
    }

    /// 落点处最上层的普通窗口是否属于「系统设置」（拖到桌面、访达等别处不算拖进了授权列表）
    private static func systemSettingsWindowContains(_ screenPoint: NSPoint) -> Bool {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let quartzPoint = CGPoint(x: screenPoint.x, y: primaryH - screenPoint.y)
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").map(\.processIdentifier)
        guard !pids.isEmpty else { return false }
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in rawList where (entry[kCGWindowLayer as String] as? Int ?? -1) == 0 {
            guard let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(quartzPoint) else { continue }
            return (entry[kCGWindowOwnerPID as String] as? pid_t).map(pids.contains) ?? false
        }
        return false
    }

    private func locateSystemSettingsDockOrigin(barSize: NSSize) -> NSPoint? {
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        guard primaryH > 0 else { return nil }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let sysSettingsPIDs = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").map(\.processIdentifier)
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []

        var occludersAbove: [CGRect] = []
        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID,
                  (entry[kCGWindowLayer as String] as? Int ?? -1) == 0,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: dict),
                  cgBounds.width >= 200, cgBounds.height >= 150 else { continue }

            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let isSysSettings = sysSettingsPIDs.contains(pid)
                || owner == "系统设置" || owner == "System Settings" || owner == "System Preferences"
            if isSysSettings, cgBounds.width >= 480, cgBounds.height >= 360 {
                let barX = cgBounds.width >= 660 ? (cgBounds.maxX - barSize.width - 20) : (cgBounds.midX - barSize.width * 0.5)
                let topQuartzY: CGFloat
                switch activePane {
                case .screenRecording:
                    // 停靠在上方「录屏与系统录音」列表正下方，完整遮住易混淆的「仅系统录音」区域
                    topQuartzY = min(cgBounds.maxY - barSize.height - 14, max(cgBounds.minY + 340, cgBounds.minY + 471))
                case .accessibility:
                    topQuartzY = cgBounds.maxY - barSize.height - 14
                }
                let barQuartzRect = CGRect(x: barX, y: topQuartzY, width: barSize.width, height: barSize.height)
                if occludersAbove.contains(where: { !$0.intersection(barQuartzRect).isNull }) { return nil }
                return NSPoint(x: round(barX), y: round(primaryH - barQuartzRect.maxY))
            }
            occludersAbove.append(cgBounds)
        }
        return nil
    }
}
