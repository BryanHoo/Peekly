import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 顶部高密度实用暂存条（MSnip Shelf）控制器：
/// 仅 `98pt` 紧凑高度、零浪费顶栏、右侧 3 行规整工具列与自适应宽度卡片带，兼顾 550ms 顶边悬停呼出与 3 模式切换（截图静默入架不弹窗打扰）。
@MainActor
final class ShelfPanelController {
    static let panelHeight: CGFloat = 98.0
    /// 右侧操作栏宽度（英文计数与「Collage / PDF」更长，略放宽）
    static var railWidth: CGFloat { MSnipL10n.usesEnglish ? 128.0 : 112.0 }
    static let cardGap: CGFloat = 7.0

    var onCopyHistory: ((CaptureHistoryEntry) -> Void)?
    var onEditHistory: ((CaptureHistoryEntry) -> Void)?
    var onPinHistory: ((CaptureHistoryEntry) -> Void)?
    var onOCRHistory: ((CaptureHistoryEntry) -> Void)?
    var onEditImage: ((CGImage, CGFloat) -> Void)?
    var onPinImage: ((CGImage, CGFloat) -> Void)?
    var onOCRImage: ((CGImage, CGFloat) -> Void)?
    var onPinText: ((String) -> Void)?
    var onOpenCollageStudio: (([CaptureHistoryEntry], [(String, CGImage, CGFloat)]) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onHistoryMutated: (() -> Void)?

    private(set) lazy var store = ShelfStore()
    unowned let historyRing: CaptureHistoryRing
    private let edgeWatcher = ShelfEdgeWatcher()

    var panel: NSPanel?
    var effectView: MSnipGlassBackdropView?
    fileprivate var rootView: ShelfClotheslineView?
    var scrollView: ShelfHorizontalScrollView?
    var stripView: GeekFlippedView?
    var railView: ShelfActionRailView?
    var leftNavBtn: ShelfEdgeArrowButton?
    var rightNavBtn: ShelfEdgeArrowButton?
    var emptyLabel: NSTextField?
    weak var hotKeyManager: HotKeyManager?
    private var imagePreview: NSPanel?
    weak var activeHoveredCard: ShelfCardView? {
        didSet {
            imagePreview?.orderOut(nil)
            imagePreview = nil
            hotKeyManager?.setShelfPreviewEnabled(activeHoveredCard?.canOCR == true && isVisible && isSuppressed?() != true)
        }
    }
    var selectedItemIDs: [UUID] = []

    var isPinnedOpen = false
    private var manuallyHidden = false
    private(set) var isVisible = false
    private var activeScreenFrame: NSRect?
    private var lastTriggerAnchorX: CGFloat?
    var hoverGlobalMonitor: Any?
    var hoverLocalMonitor: Any?
    private var interactiveActivityToken: NSObjectProtocol?
    private var idleTeardownWork: DispatchWorkItem?
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?
    nonisolated(unsafe) private var activationObserver: NSObjectProtocol?

    var triggerMode: TopShelfTriggerMode {
        get { edgeWatcher.triggerMode }
        set { configureTrigger(mode: newValue, zone: triggerZone) }
    }
    var triggerZone: TopShelfTriggerZone {
        get { edgeWatcher.triggerZone }
        set { configureTrigger(mode: triggerMode, zone: newValue) }
    }
    var isSuppressed: (() -> Bool)? { get { edgeWatcher.isSuppressed } set { edgeWatcher.isSuppressed = newValue } }

    init(historyRing: CaptureHistoryRing) {
        self.historyRing = historyRing
        edgeWatcher.onTriggerShow = { [weak self] anchorX in
            self?.show(on: nil, peekDuration: 0, fromHotkey: false, triggerAnchorX: anchorX)
        }
        edgeWatcher.onTriggerHide = { [weak self] in self?.hide(manual: false) }
        edgeWatcher.hasItemsProvider = { [weak self] in
            guard let self else { return false }
            return !self.historyRing.entries.isEmpty || !self.store.customItems.isEmpty
        }
        edgeWatcher.panelFrameProvider = { [weak self] in self?.panel?.frame }
        edgeWatcher.panelScreenFrameProvider = { [weak self] in self?.activeScreenFrame }
        edgeWatcher.isPinnedProvider = { [weak self] in self?.isPinnedOpen ?? false }
        edgeWatcher.isVisibleProvider = { [weak self] in self?.isVisible ?? false }
        // 常驻暂存架在切换前台应用时可能收不到 mouseExited，主动归还空格键。
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearAllHoverStates() }
        }
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyTheme() }
        }
    }

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
    }

    func configureTrigger(mode: TopShelfTriggerMode, zone: TopShelfTriggerZone) {
        let modeChanged = (edgeWatcher.triggerMode != mode)
        edgeWatcher.configure(mode: mode, zone: zone)
        guard modeChanged else { return }
        manuallyHidden = (mode == .manualOnly)
        switch mode {
        case .alwaysShown:
            isPinnedOpen = false
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: false)
        case .manualOnly:
            isPinnedOpen = false
            if isVisible { hide(manual: true) }
        case .topEdgeHover:
            isPinnedOpen = false
            if isVisible { edgeWatcher.startAutoHideWatch(peekDuration: 0, fromHotkey: false) }
        }
    }

    func presentInitiallyIfNeeded() {
        if triggerMode == .alwaysShown && !manuallyHidden {
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: false)
        }
    }

    func toggle() {
        if isVisible {
            hide(manual: true)
        } else {
            manuallyHidden = false
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: true)
        }
    }

    func notifyNewCaptureRecorded() {
        if isVisible {
            reloadCards()
            return
        }
        if triggerMode == .alwaysShown && !manuallyHidden {
            show(on: screenUnderCursor(), peekDuration: 0, fromHotkey: false)
        }
    }

    func show(on screen: NSScreen? = nil, peekDuration: TimeInterval = 0, fromHotkey: Bool = false, triggerAnchorX: CGFloat? = nil) {
        guard let targetScreen = screen ?? screenUnderCursor() else { return }
        idleTeardownWork?.cancel(); idleTeardownWork = nil
        activeScreenFrame = targetScreen.frame
        lastTriggerAnchorX = fromHotkey ? nil : triggerAnchorX
        ensurePanelBuilt()
        guard let panel else { return }
        applyTheme()
        let items = store.mergedItems(historyRing: historyRing)
        let targetRect = computePanelFrame(forItemCount: items.count, on: targetScreen)
        layoutPanel(in: isVisible ? targetRect : targetRect.offsetBy(dx: 0, dy: 14))
        populateCards(items)
        // 仅在短暂自动收起悬停期内保活，常驻/钉住/热键打开均不阻止 macOS App Nap 节能
        if triggerMode != .alwaysShown && !isPinnedOpen && !fromHotkey {
            if interactiveActivityToken == nil {
                let opts: ProcessInfo.ActivityOptions = [.userInteractive, .latencyCritical]
                interactiveActivityToken = ProcessInfo.processInfo.beginActivity(options: opts, reason: "Peekly Top Shelf Hover Tracking")
            }
        } else {
            endInteractiveActivity()
        }
        startVisibleHoverMonitors()

        if !isVisible {
            panel.alphaValue = 0.0; panel.orderFrontRegardless(); isVisible = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.17; ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(targetRect, display: true); panel.animator().alphaValue = 1.0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.syncHoverWithCurrentMouse() }
            })
        } else {
            panel.orderFrontRegardless()
            syncHoverWithCurrentMouse()
        }
        edgeWatcher.startAutoHideWatch(peekDuration: peekDuration, fromHotkey: fromHotkey)
    }

    func endInteractiveActivity() {
        if let tok = interactiveActivityToken {
            ProcessInfo.processInfo.endActivity(tok)
            interactiveActivityToken = nil
        }
    }

    func hide(manual: Bool = false) {
        edgeWatcher.stopTransientTimers()
        stopVisibleHoverMonitors()
        endInteractiveActivity()
        if manual { manuallyHidden = true }
        clearAllHoverStates()
        guard isVisible, let panel else { return }
        isVisible = false
        // 锁屏可能推迟淡出回调，从收起时开始计算空闲时间，重新展开时再取消回收。
        scheduleIdlePanelTeardown()
        let endRect = panel.frame.offsetBy(dx: 0, dy: 14)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14; ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(endRect, display: true); panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let panel, self.panel === panel, !self.isVisible else { return }
                panel.orderOut(nil)
                self.stripView?.subviews.forEach { $0.removeFromSuperview() }
            }
        })
    }

    /// 隐藏后闲置 30 秒自动销毁 `NSVisualEffectView` 面板视图树并归还内存页（下次悬停毫秒级按需重建）
    private func scheduleIdlePanelTeardown() {
        idleTeardownWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.idleTeardownWork = nil
                self.panel?.discardAnimatedPanel()
                self.panel = nil
                self.effectView = nil; self.rootView = nil; self.scrollView = nil; self.stripView = nil
                self.railView = nil; self.leftNavBtn = nil; self.rightNavBtn = nil; self.emptyLabel = nil
                self.activeHoveredCard = nil
                self.historyRing.releaseShelfThumbnailCache()
                MemoryRelief.schedule(delay: 0.05)
            }
        }
        idleTeardownWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30.0, execute: work)
    }

    func refreshIfVisible() { if isVisible { reloadCards() } }

    func reloadCards() {
        let items = store.mergedItems(historyRing: historyRing)
        if isVisible, let scr = NSScreen.screens.first(where: { activeScreenFrame == $0.frame }) ?? screenUnderCursor() {
            layoutPanel(in: computePanelFrame(forItemCount: items.count, on: scr))
        }
        populateCards(items)
    }

    func toggleImagePreview() {
        if let preview = imagePreview {
            preview.orderOut(nil)
            imagePreview = nil
            return
        }
        guard let card = activeHoveredCard, card.canOCR, let panel, let screen = panel.screen,
              isSuppressed?() != true else { return }
        let image: NSImage?
        switch card.item {
        case .history(let entry):
            image = historyRing.loadCGImage(for: entry).map { NSImage(cgImage: $0, size: .zero) }
        case .custom(let file):
            image = file.filePath.flatMap { ShelfStore.loadCardThumbnail(fileURL: URL(fileURLWithPath: $0), maxPixelSize: 2048) }
        }
        guard let image else { NSSound.beep(); return }
        let visible = screen.visibleFrame
        let scale = min(1, visible.width * 0.8 / image.size.width, visible.height * 0.7 / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                           width: size.width, height: size.height)
        let preview = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        preview.contentView = NSImageView(image: image)
        preview.ignoresMouseEvents = true
        preview.hidesOnDeactivate = false
        preview.level = .floating
        preview.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        imagePreview = preview
        if isVisible { preview.orderFrontRegardless() }
    }

    func setActiveHoveredCard(_ card: ShelfCardView) {
        if activeHoveredCard !== card {
            activeHoveredCard?.clearHover()
            activeHoveredCard = card
        }
    }

    // MARK: - Construction & Layout

    private func computePanelFrame(forItemCount count: Int, on screen: NSScreen) -> NSRect {
        let maxW = min(1140.0, screen.frame.width - 40.0)
        let w = ShelfTriggerGeometry.dockPanelWidth(
            itemCount: count,
            cardWidth: ShelfCardView.cardSize.width,
            cardGap: Self.cardGap,
            railWidth: Self.railWidth,
            maxWidth: maxW
        )
        let h = Self.panelHeight
        let metrics = ShelfEdgeWatcher.screenMetrics(for: screen)
        let avoidNotch = (lastTriggerAnchorX != nil) ? edgeWatcher.resolvedAvoidance(for: screen).avoidNotch : false
        let x = ShelfTriggerGeometry.panelOriginX(
            panelWidth: w,
            metrics: metrics,
            triggerAnchorX: lastTriggerAnchorX,
            avoidNotch: avoidNotch
        )
        let y = round(screen.visibleFrame.maxY - h - 3.0)
        return NSRect(x: x, y: y, width: w, height: h)
    }

    private func ensurePanelBuilt() {
        guard panel == nil else { return }
        let initRect = NSRect(x: 0, y: 0, width: 640, height: Self.panelHeight)
        let p = NSPanel(contentRect: initRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isFloatingPanel = true; p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.animationBehavior = .none
        p.acceptsMouseMovedEvents = true

        let host = NSView(frame: initRect)
        let ev = MSnipGlassBackdropView(frame: initRect, role: .floatingPanel, cornerRadius: 14, keepClassicVibrancy: true)
        ev.autoresizingMask = [.width, .height]
        ev.layer?.borderWidth = 0.75
        host.addSubview(ev)

        let root = ShelfClotheslineView(frame: initRect)
        root.autoresizingMask = [.width, .height]
        root.onPointerMoved = { [weak self] in self?.syncHoverWithCurrentMouse() }
        root.onPointerExited = { [weak self] in self?.clearAllHoverStates() }
        root.onDropFiles = { [weak self] urls in
            guard let self else { return }
            let n = self.store.addFileURLs(urls)
            if n > 0 { self.reloadCards(); ToastHUD.show(message: L("已挂架 %@ 个文件", n)) }
        }
        root.onDropImage = { [weak self] cg in
            guard let self else { return }
            if self.historyRing.record(cgImage: cg, scaleFactor: NSScreen.main?.backingScaleFactor ?? 2.0) != nil {
                self.reloadCards(); self.onHistoryMutated?(); ToastHUD.show(message: L("已将图片挂上暂存架"))
            } else {
                self.showHistoryDisabledToast()
            }
        }
        root.onDropText = { [weak self] txt in
            guard let self else { return }
            if self.store.addText(txt) { self.reloadCards(); ToastHUD.show(message: L("已将文本挂上暂存架")) }
        }
        host.addSubview(root)

        let sv = ShelfHorizontalScrollView(frame: .zero)
        sv.configureOverlayScroll(vertical: false, horizontalElasticity: .automatic)
        sv.onScrollOffsetChanged = { [weak self] in self?.updateScrollNavButtons(); self?.syncHoverWithCurrentMouse() }
        let strip = GeekFlippedView(frame: .zero)
        sv.documentView = strip; root.addSubview(sv)

        let rail = ShelfActionRailView(frame: .zero)
        rail.onTogglePin = { [weak self] in
            guard let self else { return }
            self.isPinnedOpen.toggle(); self.railView?.isPinned = self.isPinnedOpen
            if self.isPinnedOpen {
                self.edgeWatcher.stopTransientTimers(); self.endInteractiveActivity(); self.stopVisibleHoverMonitors()
            } else if self.triggerMode != .alwaysShown {
                self.edgeWatcher.startAutoHideWatch(peekDuration: 0, fromHotkey: false); self.startVisibleHoverMonitors()
            }
        }
        rail.onClose = { [weak self] in self?.isPinnedOpen = false; self?.railView?.isPinned = false; self?.hide(manual: true) }
        rail.onAddClipboard = { [weak self] in
            guard let self else { return }
            switch self.store.addFromClipboard(historyRing: self.historyRing) {
            case .added(let msg):
                self.reloadCards(); self.onHistoryMutated?(); ToastHUD.show(message: msg)
            case .historyDisabled:
                self.showHistoryDisabledToast()
            case .empty:
                ToastHUD.show(message: L("剪贴板暂无可加入的图片、文件或文本"))
            }
        }
        rail.onOpenCollage = { [weak self] in self?.triggerCollageStudio() }
        root.addSubview(rail)

        let lBtn = ShelfEdgeArrowButton(symbolName: "chevron.left", toolTip: L("向左翻页"))
        lBtn.onClick = { [weak self] in self?.scrollView?.scrollBy(deltaX: -340) }; root.addSubview(lBtn)
        let rBtn = ShelfEdgeArrowButton(symbolName: "chevron.right", toolTip: L("向右翻页"))
        rBtn.onClick = { [weak self] in self?.scrollView?.scrollBy(deltaX: 340) }; root.addSubview(rBtn)

        let empty = NSTextField(labelWithString: L("暂无条目 · 截图与录屏自动收录于此，或直接拖入文件 / 文字"))
        empty.font = .systemFont(ofSize: 11.5, weight: .regular); empty.alignment = .center; root.addSubview(empty)

        p.contentView = host
        panel = p; effectView = ev; rootView = root; scrollView = sv; stripView = strip
        railView = rail; leftNavBtn = lBtn; rightNavBtn = rBtn; emptyLabel = empty
    }

    private func showHistoryDisabledToast() {
        ToastHUD.show(
            message: L("已关闭历史截图保留，无法暂存图片"),
            actionTitle: L("打开设置 ›"),
            essential: true
        ) { [weak self] in self?.onOpenSettings?() }
    }
}

// MARK: - 暂存架视觉容器与卡片网格

/// 顶部紧凑暂存条根容器：负责高通透毛玻璃底衬、内圈微高光描边、右侧精致竖向分割线与拖入高亮
private final class ShelfClotheslineView: NSView {
    var onDropFiles: (([URL]) -> Void)?
    var onDropImage: ((CGImage) -> Void)?
    var onDropText: ((String) -> Void)?
    var onPointerMoved: (() -> Void)?
    var onPointerExited: (() -> Void)?
    var dividerX: CGFloat = 0 { didSet { if abs(oldValue - dividerX) > 0.5 { needsDisplay = true } } }

    private var isDragTargeted = false { didSet { if oldValue != isDragTargeted { needsDisplay = true } } }
    private var hoverTrackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, .png, .tiff, .string])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let ta = hoverTrackingArea { removeTrackingArea(ta) }
        let ta = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(ta); hoverTrackingArea = ta
    }

    override func mouseEntered(with event: NSEvent) { onPointerMoved?() }
    override func mouseMoved(with event: NSEvent) { onPointerMoved?() }
    override func mouseExited(with event: NSEvent) { onPointerExited?() }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDragTargeted = true; return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isDragTargeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragTargeted = false
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onDropFiles?(urls); return true
        }
        if let raw = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let ns = NSImage(data: raw), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            onDropImage?(ImageTransform.detachedCopy(cg)); return true
        }
        if let txt = pb.string(forType: .string), !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            onDropText?(txt); return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let isDark = GeekTheme.isDark

        // 1) 经典模式下保留柔和毛玻璃润色与内圈镜面细边；磨砂/液态玻璃模式由底层 MSnipGlassBackdropView 统一呈现
        if !GeekTheme.usesGlassSurface {
            let tint = isDark
                ? MSnipUITheme.rgba(0x1C1F269E)
                : MSnipUITheme.rgba(0xF7F9FBB8)
            ctx.setFillColor(tint.cgColor)
            ctx.fill(bounds)

            ctx.strokeRoundedRect(bounds.insetBy(dx: 0.9, dy: 0.9), radius: 13.2, color: (isDark ? MSnipUITheme.rgba(0xFFFFFF1C) : MSnipUITheme.rgba(0xFFFFFF9E)).cgColor, lineWidth: 0.75)
        }

        // 3) 右侧实用工具列精致竖向分割线
        if dividerX > 10 && dividerX < bounds.width - 10 {
            ctx.setFillColor((isDark ? MSnipUITheme.rgba(0xFFFFFF1A) : MSnipUITheme.rgba(0x00000014)).cgColor)
            ctx.fill(CGRect(x: floor(dividerX) + 0.5, y: 11, width: 1, height: bounds.height - 22))
        }

        // 4) 拖入文件/文字时的虚线高亮反馈
        guard isDragTargeted else { return }
        let r = bounds.insetBy(dx: 2.5, dy: 2.5)
        let path = CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(GeekTheme.accent.withAlphaComponent(isDark ? 0.16 : 0.10).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(GeekTheme.accent.withAlphaComponent(0.92).cgColor)
        ctx.setLineWidth(1.8); ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }
}

/// 顶部实用暂存条布局、翻页对称指示与卡片填充扩展
extension ShelfPanelController {
    /// 先调窗口，再按内容区排版。根视图和材质层由 AppKit 自动伸缩，提前手动设宽会重复加上宽度差。
    private func layoutPanel(in rect: NSRect) {
        guard let panel, let rootView else { return }
        if panel.frame != rect { panel.setFrame(rect, display: false) }
        let h = rootView.bounds.height
        let railX = rootView.bounds.width - Self.railWidth
        rootView.dividerX = railX

        // 右侧精炼控制列（10pt 呼吸留白）
        railView?.frame = NSRect(x: railX + 9, y: 8, width: Self.railWidth - 18, height: h - 16)

        leftNavBtn?.frame = NSRect(x: 3, y: 7, width: 22, height: h - 14)
        rightNavBtn?.frame = NSRect(x: railX - 25, y: 7, width: 22, height: h - 14)
        if let el = emptyLabel { GeekTheme.placeCentered(el, x: 14, width: railX - 28, centerY: h * 0.5) }
        applyScrollFrame(railX: railX, height: h, hasOverflow: !(leftNavBtn?.isHidden ?? true) || !(rightNavBtn?.isHidden ?? true))
    }

    func applyScrollFrame(railX: CGFloat, height h: CGFloat, hasOverflow: Bool) {
        let inset: CGFloat = hasOverflow ? 27 : 8
        scrollView?.frame = NSRect(x: inset, y: 7, width: max(60, railX - inset * 2), height: h - 14)
    }

    func updateScrollNavButtons() {
        guard let sv = scrollView, let doc = sv.documentView, let root = rootView else { return }
        let railX = root.dividerX
        let overflow = doc.frame.width > (railX - 16) + 2
        applyScrollFrame(railX: railX, height: root.bounds.height, hasOverflow: overflow)
        let maxX = max(0, doc.frame.width - sv.contentView.bounds.width)
        let curX = sv.contentView.bounds.origin.x
        leftNavBtn?.isHidden = !overflow
        rightNavBtn?.isHidden = !overflow
        leftNavBtn?.isNavEnabled = curX > 2
        rightNavBtn?.isNavEnabled = curX < maxX - 2
    }

    func setMenuTrackingPaused(_ paused: Bool) {
        edgeWatcher.isPausedForMenuTracking = paused
    }

    func applyTheme() {
        let isDark = GeekTheme.isDark
        let glass = GeekTheme.usesGlassSurface
        let app = NSAppearance(named: isDark ? .darkAqua : .aqua)
        panel?.appearance = app
        effectView?.appearance = app
        effectView?.syncStyle()
        effectView?.layer?.borderWidth = glass ? 0 : 0.75
        effectView?.layer?.borderColor = glass ? nil : (isDark ? MSnipUITheme.rgba(0xFFFFFF29) : MSnipUITheme.rgba(0x0000001F)).cgColor
        emptyLabel?.textColor = isDark
            ? MSnipUITheme.rgba(0x8591A6FF)
            : MSnipUITheme.rgba(0x707D8FFF)
        if let rootView { ResultWindowChrome.invalidateSubtree(rootView) }
    }

    func populateCards(_ items: [ShelfCardItem]) {
        guard let stripView, let scrollView else { return }
        activeHoveredCard = nil
        let validIDs = items.map(\.id)
        selectedItemIDs.removeAll { !validIDs.contains($0) }
        stripView.subviews.forEach { $0.removeFromSuperview() }
        railView?.itemCount = items.count
        railView?.selectedCount = selectedItemIDs.count
        railView?.isPinned = isPinnedOpen
        emptyLabel?.isHidden = !items.isEmpty

        let cardW = ShelfCardView.cardSize.width, cardH = ShelfCardView.cardSize.height
        var x: CGFloat = 0
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        for item in items {
            let card = buildCardView(for: item, timeFormatter: tf)
            card.selectionOrder = selectedItemIDs.firstIndex(of: item.id).map { $0 + 1 }
            card.onHoverStart = { [weak self] c in self?.setActiveHoveredCard(c) }
            card.onHoverEnd = { [weak self] card in
                if self?.activeHoveredCard === card { self?.activeHoveredCard = nil }
            }
            card.onToggleSelect = { [weak self] it in self?.toggleSelection(for: it) }
            card.frame = NSRect(x: x, y: 0, width: cardW, height: cardH)
            stripView.addSubview(card)
            x += cardW + Self.cardGap
        }
        let totalW = max(0, x - (items.isEmpty ? 0 : Self.cardGap))
        stripView.frame = NSRect(x: 0, y: 0, width: max(scrollView.bounds.width, totalW), height: cardH)
        updateScrollNavButtons()
        if isVisible { syncHoverWithCurrentMouse() }
    }

    func toggleSelection(for item: ShelfCardItem) {
        if let idx = selectedItemIDs.firstIndex(of: item.id) {
            selectedItemIDs.remove(at: idx)
        } else {
            selectedItemIDs.append(item.id)
        }
        if let stripView {
            for case let card as ShelfCardView in stripView.subviews {
                card.selectionOrder = selectedItemIDs.firstIndex(of: card.item.id).map { $0 + 1 }
            }
        }
        railView?.selectedCount = selectedItemIDs.count
    }

    /// 仅在短暂悬停展开期间启用全局监听；常驻/钉住模式走面板内局部 `NSTrackingArea`，屏幕外零唤醒
    func startVisibleHoverMonitors() {
        if triggerMode == .alwaysShown || isPinnedOpen { stopVisibleHoverMonitors(); return }
        guard hoverGlobalMonitor == nil, hoverLocalMonitor == nil else { return }
        hoverGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncHoverWithCurrentMouse() }
        }
        hoverLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] ev in
            self?.syncHoverWithCurrentMouse()
            return ev
        }
    }

    func stopVisibleHoverMonitors() {
        if let m = hoverGlobalMonitor { NSEvent.removeMonitor(m); hoverGlobalMonitor = nil }
        if let m = hoverLocalMonitor { NSEvent.removeMonitor(m); hoverLocalMonitor = nil }
    }

    func clearAllHoverStates() {
        if let prev = activeHoveredCard { prev.clearHover(); activeHoveredCard = nil }
        railView?.clearHover()
    }

    func syncHoverWithCurrentMouse() {
        guard isVisible, let panel else { return }
        let screenPt = NSEvent.mouseLocation
        guard ShelfTriggerGeometry.containsInclusive(panel.frame.insetBy(dx: -4, dy: -4), point: screenPt) else {
            clearAllHoverStates()
            return
        }
        let winPt = panel.convertPoint(fromScreen: screenPt)
        railView?.syncHover(atWindowPoint: winPt)

        guard let sv = scrollView, let strip = stripView else { return }
        let visibleScrollRect = sv.convert(sv.bounds, to: nil)
        guard visibleScrollRect.contains(winPt) else {
            if let prev = activeHoveredCard { prev.clearHover(); activeHoveredCard = nil }
            return
        }
        let sp = strip.convert(winPt, from: nil)
        let step = ShelfCardView.cardSize.width + Self.cardGap
        let idx = Int(floor(sp.x / step))
        if idx >= 0, idx < strip.subviews.count,
           let card = strip.subviews[idx] as? ShelfCardView {
            let lp = card.convert(winPt, from: nil)
            if card.bounds.contains(lp) {
                setActiveHoveredCard(card)
                card.updateHover(at: lp)
                return
            }
        }
        if let prev = activeHoveredCard { prev.clearHover(); activeHoveredCard = nil }
    }
}

#if DEBUG
extension ShelfPanelController {
    /// 覆盖 640 点初始窗口放大、缩小、再次展开，以及滚动回调重新布局的路径。
    static func auditScrollBounds(to dir: URL, suffix: String) -> [String] {
        let ring = CaptureHistoryRing(directoryURL: dir.appendingPathComponent("shelf-samples"))
        let shelf = ShelfPanelController(historyRing: ring)
        defer { withExtendedLifetime(ring) {} }
        let oldStyle = GeekTheme.currentSurfaceStyle
        defer { GeekTheme.currentSurfaceStyle = oldStyle }
        let items = (1...15).map {
            ShelfCardItem.custom(ShelfCustomItem(kind: .text, title: "#\($0)", textContent: "Peekly \($0)"))
        }
        shelf.ensurePanelBuilt()
        guard let host = shelf.panel?.contentView, let root = shelf.rootView, let rail = shelf.railView,
              let scroll = shelf.scrollView, let next = shelf.rightNavBtn else { return ["Shelf unavailable"] }
        var failures: [String] = []
        if let sample = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let entry = ring.record(cgImage: sample, scaleFactor: 1) {
            shelf.populateCards([.history(entry)])
            shelf.activeHoveredCard = shelf.stripView?.subviews.first as? ShelfCardView
            shelf.toggleImagePreview()
            if (shelf.imagePreview?.contentView as? NSImageView)?.image == nil { failures.append("Shelf image preview missing") }
            shelf.toggleImagePreview()
            if shelf.imagePreview != nil { failures.append("Space failed to dismiss preview") }
            shelf.toggleImagePreview()
            if let card = shelf.activeHoveredCard { card.onHoverEnd?(card) }
            if shelf.imagePreview != nil { failures.append("Preview survived hover exit") }
            ring.flushPendingWrites()
            // 连续销毁并重开，旧请求不得回调，新请求应从磁盘恢复并供后续卡片同步复用。
            ring.releaseShelfThumbnailCache()
            var stale = false, loaded: NSImage?, cached: NSImage?
            ring.loadShelfThumbnail(for: entry) { _ in stale = true }
            ring.releaseShelfThumbnailCache()
            ring.loadShelfThumbnail(for: entry) { loaded = $0 }
            let deadline = Date().addingTimeInterval(2)
            while loaded == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
            ring.loadShelfThumbnail(for: entry) { cached = $0 }
            if stale || loaded?.size != NSSize(width: 106, height: 62) || cached == nil || ring.residentShelfThumbnailCount != 1 {
                failures.append("Shelf thumbnail invalid after teardown and reload")
            }
        } else { failures.append("Missing shelf image fixture") }
        for style in [AppSurfaceStyle.frosted, .classic, .liquidGlass] {
            GeekTheme.currentSurfaceStyle = style
            shelf.applyTheme()
            for (width, count) in [(1140, 15), (680, 15), (1140, 2)] {
                shelf.layoutPanel(in: NSRect(x: 0, y: 0, width: CGFloat(width), height: panelHeight))
                shelf.populateCards(Array(items.prefix(count)))
                scroll.contentView.scroll(to: NSPoint(x: count == 15 ? 52 : 0, y: 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                scroll.onScrollOffsetChanged?()
                host.layoutSubtreeIfNeeded()
                let buttonsOK = [39, 69].allSatisfy {
                    host.hitTest(rail.convert(CGPoint(x: 18, y: $0), to: host)) === rail
                }
                if root.bounds.size != host.bounds.size || shelf.effectView?.bounds.size != host.bounds.size ||
                    scroll.frame.maxX > root.dividerX || rail.frame.minX < root.dividerX || !buttonsOK ||
                    next.isHidden != (count == 2) || (!next.isHidden && scroll.frame.maxX > next.frame.minX) {
                    failures.append("Shelf \(style) \(width)pt / \(count): scroll or action bounds")
                }
                if style == .frosted && count == 15 {
                    DebugSettingsSnapshot.writePNG(host, named: "\(suffix)-shelf-scroll-\(width)", to: dir, background: GeekTheme.windowBg)
                }
            }
        }
        // 不推进动画，直接模拟收起后经过 30 秒，确保锁屏时也能回收面板和缩略图。
        shelf.isVisible = true
        shelf.hide(manual: true)
        guard let work = shelf.idleTeardownWork else { return failures + ["Shelf cleanup waits for animation"] }
        work.perform()
        work.cancel()
        if shelf.panel != nil || shelf.stripView != nil || ring.residentShelfThumbnailCount != 0 {
            failures.append("Hidden shelf retained its panel or thumbnail cache")
        }
        return failures
    }
}
#endif
