import AppKit
import ApplicationServices
import Foundation
import MSnipCore
import QuartzCore

/// 悬浮译标默认只读选区，只有用户为来源应用开启增强划词后才允许临时复制。关闭时移除监听和窗口。
@MainActor
final class SelectionBubbleController: NSObject {
    var isSuppressed: (() -> Bool)?
    var onTranslateSelection: ((String, NSRunningApplication?, NSPoint) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onDisableBubble: (() -> Void)?

    private var isFeatureEnabled = false
    private var dragMonitor: Any?
    private var dismissGlobalMonitor: Any?
    private var dismissLocalMonitor: Any?
    private var appSwitchObserver: NSObjectProtocol?
    private var appearanceObserver: NSObjectProtocol?

    private struct MouseDown {
        let point: CGPoint    // Quartz 屏幕坐标，与 AX 命中测试同系
        let timestamp: TimeInterval
        let pid: pid_t
        let bundleID: String?
        let clickCount: Int
        let pasteboardCount: Int?
        let dragCount: Int
        let menuCopyEnabled: Bool
    }
    private var mouseDown: MouseDown?
    private var downProbe: Task<SelectionAXReader.Probe, Never>?
    private var inspectTask: Task<Void, Never>?

    private var panel: RecordingDrawPanel?
    private var autoHideWorkItem: DispatchWorkItem?
    private var pendingText: String?
    private var pendingApp: NSRunningApplication?
    private var pendingAnchor: NSPoint = .zero
    private var isContextMenuOpen = false

    func syncEnabled(_ enabled: Bool) {
        isFeatureEnabled = enabled
        let shouldMonitor = enabled && AXIsProcessTrusted()
        if shouldMonitor {
            installDragMonitorIfNeeded()
        } else {
            teardownAll()
        }
    }

    func dismissImmediate() {
        cancelInspection()
        hideBubble()
    }

    func shutdown() {
        teardownAll()
    }

    // MARK: - Global Gesture Monitoring

    private func installDragMonitorIfNeeded() {
        guard dragMonitor == nil else { return }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleGlobalMouseEvent(event)
            }
        }
    }

    private func teardownAll() {
        dismissImmediate()
        if let m = dragMonitor { NSEvent.removeMonitor(m); dragMonitor = nil }
    }

    private func cancelInspection() {
        mouseDown = nil
        downProbe?.cancel(); downProbe = nil
        inspectTask?.cancel(); inspectTask = nil
    }

    private func handleGlobalMouseEvent(_ event: NSEvent) {
        guard isFeatureEnabled, AXIsProcessTrusted() else { teardownAll(); return }
        guard isSuppressed?() != true else { dismissImmediate(); return }
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        // 全局监听回调可能在鼠标已经松开后才收到按下事件。距离和时长必须取事件本身。
        guard let primaryTop = NSScreen.screens.first?.frame.maxY else { return }
        func flipY(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: primaryTop - p.y) }
        let point = event.cgEvent?.location ?? flipY(NSEvent.mouseLocation)
        switch event.type {
        case .leftMouseDown:
            dismissImmediate()
            guard let app = SelectionTextGrabber.currentExternalFrontmostApp(),
                  !TextTranslationPipeline.isSensitiveBundleID(app.bundleIdentifier) else { return }
            let bundleID = app.bundleIdentifier
            let allowOpt = SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: bundleID)
            let blockedMods: NSEvent.ModifierFlags = allowOpt ? [.command, .control] : [.command, .control, .option]
            guard mods.intersection(blockedMods).isEmpty else { return }
            let pid = app.processIdentifier
            let menuCopyEnabled = SelectionAppRule(bundleID)?.enabled == true
            // 未授权的普通应用无需观察系统剪贴板。终端和编辑器可额外核对本次选中即复制。
            let observeClipboard = (menuCopyEnabled || allowOpt) && !SelectionTextGrabber.isBusy
            mouseDown = MouseDown(
                point: point, timestamp: event.timestamp, pid: pid, bundleID: bundleID,
                clickCount: event.clickCount, pasteboardCount: observeClipboard ? NSPasteboard.general.changeCount : nil,
                dragCount: NSPasteboard(name: .drag).changeCount, menuCopyEnabled: menuCopyEnabled
            )
            let trimTerminalSpaces = ClipboardTerminalAdapter.isTerminalBundleID(bundleID)
            downProbe = Task {
                var result = await SelectionAXReader.read(
                    pid: pid, at: point, preflight: true, trimTrailingLineSpaces: trimTerminalSpaces, checkMenuWindow: menuCopyEnabled
                )
                // 已经拖开或松手时，读到的可能就是这次新选的文字，不能拿来当作旧选区过滤。
                if case .text = result.selection {
                    let now = flipY(NSEvent.mouseLocation)
                    if NSEvent.pressedMouseButtons & 1 == 0 || hypot(now.x - point.x, now.y - point.y) >= 6 {
                        result.selection = .unavailable
                    }
                }
                return result
            }
        case .leftMouseUp:
            guard let start = mouseDown, let before = downProbe else { return }
            mouseDown = nil
            let clicks = max(start.clickCount, event.clickCount)
            let dragDist = hypot(point.x - start.point.x, point.y - start.point.y)
            let allowOpt = SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: start.bundleID)
            let blockedMods: NSEvent.ModifierFlags = allowOpt ? [.command, .control] : [.command, .control, .option]
            let hasDisqualifying = !mods.intersection(blockedMods).isEmpty
            guard start.dragCount == NSPasteboard(name: .drag).changeCount, SelectionGestureFilter.shouldInspect(
                dragDistance: dragDist,
                durationSeconds: event.timestamp - start.timestamp, clickCount: clicks,
                hasDisqualifyingModifiers: hasDisqualifying
            ) else { cancelInspection(); return }
            let anchor = flipY(point)
            let released = ContinuousClock.now
            let terminal = ClipboardTerminalAdapter.isTerminalBundleID(start.bundleID)
            let releaseCount = start.pasteboardCount != nil && !SelectionTextGrabber.isBusy ? NSPasteboard.general.changeCount : nil
            installDismissMonitors()
            inspectTask = Task { [weak self] in
                guard let self else { return }
                defer {
                    if !Task.isCancelled {
                        downProbe = nil; inspectTask = nil
                        if panel == nil { hideBubble() }
                    }
                }
                let prior = await before.value
                guard prior.selection != .blocked else { return }
                var inspection = SelectionBubbleInspection(before: prior.selection, clickCount: clicks)
                let canUseClipboard = prior.window != nil && releaseCount != nil
                var canUseMenu = canUseClipboard && start.menuCopyEnabled && prior.permitsMenuCopy
                    && releaseCount == start.pasteboardCount && (clicks >= 2 || dragDist >= 10)
                // 在原有的等待时间内多读一次 AX。所有时刻均从松手算起，尽早返回原生选区。
                for delay in SelectionBubbleInspection.delaysMS {
                    do { try await Task.sleep(until: released + .milliseconds(delay), clock: .continuous) }
                    catch { return }
                    guard sourceApp(for: start.pid, allowOptionHeld: allowOpt) != nil else { return }
                    // AX 可能长时间无响应。只在最后一次查询前确认松手附近的写入，避免认领之后无关的复制。
                    let final = delay == SelectionBubbleInspection.delaysMS.last
                    let terminalCopy = final && allowOpt && canUseClipboard && ContinuousClock.now <= released + .milliseconds(delay + 25)
                        && NSPasteboard.general.changeCount != start.pasteboardCount
                    let current = await SelectionAXReader.read(pid: start.pid, at: point, trimTrailingLineSpaces: terminal,
                                                               checkMenuWindow: canUseMenu)
                    guard !Task.isCancelled, current.sameWindow(as: prior) else { return }
                    canUseMenu = canUseMenu && current.permitsMenuCopy && current.menuWindowID == prior.menuWindowID
                    let step = inspection.step(
                        current.selection, differentElement: current.differentElement(from: prior), final: final,
                        menuCopyAllowed: canUseMenu && NSPasteboard.general.changeCount == start.pasteboardCount,
                        terminalCopyAvailable: terminalCopy && current.window != nil
                    )
                    let text: String
                    switch step {
                    case .stop: return
                    case .retry: continue
                    case .show:
                        guard case .text(let value, _, _) = current.selection else { return }
                        text = value
                    case .copyFromMenu, .terminalCopy:
                        guard let releaseCount, let value = await inspectClipboard(start, at: point, probe: current,
                            allowOption: allowOpt, mayCopy: step == .copyFromMenu,
                            releaseCount: releaseCount), SelectionGestureFilter.isValidBubbleSelection(value) else { return }
                        text = value
                    }
                    guard let app = sourceApp(for: start.pid, allowOptionHeld: allowOpt) else { return }
                    showBubble(text: text.trimmingCharacters(in: .whitespacesAndNewlines), sourceApp: app, near: anchor)
                    return
                }
            }
        default:
            break
        }
    }

    private func inspectClipboard(_ start: MouseDown, at point: CGPoint, probe: SelectionAXReader.Probe,
                                  allowOption: Bool, mayCopy: Bool, releaseCount: Int) async -> String? {
        let board = NSPasteboard.general
        let pid = start.pid
        guard let before = start.pasteboardCount, sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
        if !mayCopy {
            guard await SelectionAXReader.isTerminal(pid: pid, bundleID: start.bundleID),
                  sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
            // 终端自行复制时只读，不归还快照。未标明来源的写入必须发生在松手后。
            let latest = await SelectionAXReader.recheckBeforeCopy(pid: pid, at: point, probe: probe)
            guard latest != .blocked, sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
            if case .text(let text, _, _) = latest { return text }
            return TranslationPasteboard.readCopy(on: board, after: before, from: start.bundleID,
                                                  terminalReleaseCount: releaseCount)?.text
        }
        let menu = await Task.detached(priority: .userInitiated) {
            SelectionAXReader.probeMenuItem(pid: pid, commandKey: "C")
        }.value
        guard sourceApp(for: pid, allowOptionHeld: allowOption) != nil else { return nil }
        return await SelectionTextGrabber.copySelectionForBubble(
            menu: menu, pid: pid, pointer: point, probe: probe, before: before
        )
    }

    private func sourceApp(for pid: pid_t, allowOptionHeld: Bool = false) -> NSRunningApplication? {
        let blockedMods: NSEvent.ModifierFlags = allowOptionHeld ? [.command, .control] : [.command, .control, .option]
        guard !Task.isCancelled, isFeatureEnabled, isSuppressed?() != true, !SelectionTextGrabber.isBusy,
              AXIsProcessTrusted(), NSEvent.modifierFlags.intersection(blockedMods).isEmpty,
              let app = SelectionTextGrabber.currentExternalFrontmostApp(), app.processIdentifier == pid,
              !TextTranslationPipeline.isSensitiveBundleID(app.bundleIdentifier) else { return nil }
        return app
    }

    // MARK: - Bubble Window Lifecycle

    private func showBubble(text: String, sourceApp: NSRunningApplication, near cursor: NSPoint) {
        pendingText = text
        pendingApp = sourceApp
        pendingAnchor = cursor

        let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let bubbleFrame = SelectionBubblePlacement.frame(near: cursor, screenVisibleFrame: vf, bubbleSize: SelectionBubbleView.preferredSize)

        let p = RecordingDrawPanel(
            contentRect: bubbleFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)

        let bubbleView = SelectionBubbleView(frame: NSRect(origin: .zero, size: SelectionBubbleView.preferredSize))
        bubbleView.isHostedOverGlassBackdrop = true
        bubbleView.onTrigger = { [weak self] in self?.triggerPendingTranslation() }
        bubbleView.onHoverChanged = { [weak self] hovering in
            guard let self else { return }
            if hovering {
                self.autoHideWorkItem?.cancel(); self.autoHideWorkItem = nil
            } else if !self.isContextMenuOpen {
                self.scheduleAutoHide(after: 1.8)
            }
        }
        bubbleView.onContextMenu = { [weak self, weak bubbleView] event in
            guard let self, let view = bubbleView else { return }
            self.presentContextMenu(for: view, event: event)
        }
        let host = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: SelectionBubbleView.preferredSize),
            content: bubbleView,
            cardRectProvider: { [weak bubbleView] in bubbleView?.bounds ?? .zero },
            radiusProvider: { SelectionBubbleView.preferredSize.height * 0.5 }
        )
        p.contentView = host
        host.wantsLayer = true
        p.alphaValue = 0
        p.orderFrontRegardless()
        if let layer = host.layer {
            let cx = host.bounds.midX, cy = host.bounds.midY
            var startT = CATransform3DMakeTranslation(cx, cy, 0)
            startT = CATransform3DScale(startT, 0.88, 0.88, 1.0)
            startT = CATransform3DTranslate(startT, -cx, -cy, 0)
            let scaleAnim = CABasicAnimation(keyPath: "transform")
            scaleAnim.fromValue = NSValue(caTransform3D: startT)
            scaleAnim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            scaleAnim.duration = 0.11
            scaleAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(scaleAnim, forKey: "bubblePop")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.11
            p.animator().alphaValue = 1
        }
        self.panel = p
        scheduleAutoHide(after: 4.5)
    }

    private func triggerPendingTranslation() {
        let text = pendingText
        let app = pendingApp
        let anchor = pendingAnchor
        hideBubble()
        guard let text, !text.isEmpty else { return }
        onTranslateSelection?(text, app, anchor)
    }

    private func presentContextMenu(for view: NSView, event: NSEvent) {
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
        isContextMenuOpen = true
        let menu = NSMenu()
        menu.addActionItem(L("立即翻译"), target: self, action: #selector(menuTranslateClicked))
        menu.addActionItem(L("划词翻译设置…"), target: self, action: #selector(menuSettingsClicked))
        menu.addItem(.separator())
        menu.addActionItem(L("关闭悬浮译标"), target: self, action: #selector(menuDisableClicked))

        NSMenu.popUpContextMenu(menu, with: event, for: view)
        isContextMenuOpen = false
        if panel != nil { scheduleAutoHide(after: 1.5) }
    }

    @objc private func menuTranslateClicked() { triggerPendingTranslation() }
    @objc private func menuSettingsClicked() { hideBubble(); onOpenSettings?() }
    @objc private func menuDisableClicked() { hideBubble(); onDisableBubble?() }

    private func installDismissMonitors() {
        dismissGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            // 忽略本应用合成的瞬态 ⌘C 按键，避免 AX 兜底取词过程中把自身中断
            if event.type == .keyDown,
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) == EditorPasteMonitor.syntheticPasteTag {
                return
            }
            MainActor.assumeIsolated { self?.dismissImmediate() }
        }
        dismissLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if let self, self.panel == nil || event.window !== self.panel { self.dismissImmediate() }
            return event
        }
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissImmediate() }
        }
        appearanceObserver = NotificationCenter.default.addObserver(
            forName: .msnipAppearanceDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let p = self?.panel else { return }
                p.appearance = GeekTheme.windowAppearance
                if let root = p.contentView { ResultWindowChrome.invalidateSubtree(root) }
            }
        }
    }

    private func scheduleAutoHide(after seconds: TimeInterval) {
        autoHideWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hideBubble() }
        }
        autoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func hideBubble() {
        autoHideWorkItem?.cancel(); autoHideWorkItem = nil
        if let m = dismissGlobalMonitor { NSEvent.removeMonitor(m); dismissGlobalMonitor = nil }
        if let m = dismissLocalMonitor { NSEvent.removeMonitor(m); dismissLocalMonitor = nil }
        if let obs = appSwitchObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs); appSwitchObserver = nil }
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        if let p = panel {
            if let v = p.contentView {
                FloatingTooltipHUD.hide(for: v)
                for sub in v.subviews { FloatingTooltipHUD.hide(for: sub) }
            }
            p.orderOut(nil)
            p.contentView = nil
            panel = nil
        }
        pendingText = nil
        pendingApp = nil
    }
}

/// 轻巧的 24×24 圆形悬浮译标徽章（深浅外观自适应，左键直翻、右键快捷设置/关闭）
final class SelectionBubbleView: NSView {
    static let preferredSize = NSSize(width: 24, height: 24)

    var onTrigger: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    var isHostedOverGlassBackdrop = false

    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        onHoverChanged?(true)
        FloatingTooltipHUD.show(L("翻译选中文字（右键可关闭悬浮译标）"), anchorRectInView: bounds, of: self)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        pressed = false
        onHoverChanged?(false)
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if inside { onTrigger?() }
    }

    override func rightMouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        onContextMenu?(event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hovered = false; pressed = false; FloatingTooltipHUD.hide(for: self) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.75, dy: 0.75)
        let useGlass = isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface
        let path = CGPath(ellipseIn: r, transform: nil)
        ctx.saveGState()
        if !useGlass || pressed || hovered {
            let bg = (pressed || hovered) ? ResultTheme.activeSoftFill : ResultTheme.cardSolid.withAlphaComponent(0.96)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(path); ctx.fillPath()
        }
        if !useGlass || pressed || hovered {
            let border = (pressed || hovered) ? ResultTheme.accent.withAlphaComponent(0.65) : ResultTheme.borderStrong
            ctx.setStrokeColor(border.cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path); ctx.strokePath()
        }
        GeekTheme.drawSymbol("character.bubble", pointSize: 11.5, weight: .semibold, in: bounds, alpha: 0.98, tint: ResultTheme.accent)
        ctx.restoreGState()
    }
}
