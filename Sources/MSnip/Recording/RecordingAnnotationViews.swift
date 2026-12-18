import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 录屏标注画布面板：通过 `.nonactivatingPanel` 在标注模式下接收快捷键与文字输入，不激活 MSnip 也不抢占被录制应用的激活态
final class RecordingDrawPanel: InputMethodAwarePanel {
    var allowKey = false
    override var canBecomeKey: Bool { allowKey }
    override var canBecomeMain: Bool { false }
}

/// 录屏实时多工具标注画布（画笔 / 荧光笔 / 箭头 / 矩形 / 椭圆 / 步骤序号 / 胶囊文字 / 聚光灯 + 渐隐激光 + 撤销重做）
final class RecordingDrawOverlayView: NSView, NSTextFieldDelegate {
    static let strokePresets: [CGFloat] = [2.5, 4.0, 6.5]
    private static let maxHistorySteps = 40
    private static let maxAnnotations = 80

    var activeTool: RecordingAnnotationTool = .pen {
        didSet {
            if oldValue != activeTool {
                commitInlineText(discardIfEmpty: true)
                window?.invalidateCursorRects(for: self)
                onStateChanged?()
            }
        }
    }
    var colorIndex: Int = 0 {
        didSet {
            let clamped = min(RGBAColor.presets.count - 1, max(0, colorIndex))
            if colorIndex != clamped { colorIndex = clamped; return }
            if oldValue != colorIndex {
                styleInlineTextField()
                onStateChanged?()
            }
        }
    }
    var lineWidth: CGFloat = 4.0 {
        didSet {
            let clamped = min(12.0, max(2.0, lineWidth))
            if abs(lineWidth - clamped) > 0.001 { lineWidth = clamped; return }
            if abs(oldValue - lineWidth) > 0.001 {
                styleInlineTextField()
                onStateChanged?()
            }
        }
    }
    var autoFade: Bool = false {
        didSet { if oldValue != autoFade { onStateChanged?() } }
    }

    var timeProvider: (() -> TimeInterval)?
    var onAnnotationsChanged: (([RecordingLiveAnnotation]) -> Void)?
    var onStateChanged: (() -> Void)?
    var onActiveFadeTick: (() -> Void)?
    var keepPanelKeyWhenIdle = false

    private(set) var annotations: [RecordingLiveAnnotation] = []
    private var undoStack: [[RecordingLiveAnnotation]] = []
    private var redoStack: [[RecordingLiveAnnotation]] = []
    private var draft: RecordingLiveAnnotation?
    private var dragStartPoint: CGPoint?
    private var fadeTimer: Timer?
    private var inlineTextField: NSTextField?
    private var inlineTextAnchorNorm: CGPoint?

    var currentColor: RGBAColor { RGBAColor.presets[min(RGBAColor.presets.count - 1, max(0, colorIndex))] }
    var isEditingText: Bool { inlineTextField != nil }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var hasAnnotations: Bool { !annotations.isEmpty || draft != nil }
    var nextStepNumber: Int {
        var maxNum = 0
        for item in annotations {
            if case .step(_, _, let n) = item.kind { maxNum = max(maxNum, n) }
        }
        return maxNum + 1
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    deinit { fadeTimer?.invalidate() }

    private func nowTime() -> TimeInterval {
        timeProvider?() ?? CACurrentMediaTime()
    }

    override func resetCursorRects() {
        let cursor: NSCursor = (activeTool == .text) ? .iBeam : .crosshair
        addCursorRect(bounds, cursor: cursor)
    }

    func resetSession() {
        cancelInlineText()
        annotations.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        draft = nil
        dragStartPoint = nil
        stopFadeTimerIfIdle()
        needsDisplay = true
        onAnnotationsChanged?([])
        onStateChanged?()
    }

    func undo() {
        cancelInlineText()
        _ = RecordingLiveAnnotation.pruneExpiredHistory(
            annotations: &annotations,
            undoStack: &undoStack,
            at: nowTime(),
            fadeDuration: RecordingOverlayCompositor.laserStrokeDuration
        )
        guard let prev = undoStack.popLast() else {
            onStateChanged?()
            return
        }
        redoStack.append(annotations)
        if redoStack.count > Self.maxHistorySteps { redoStack.removeFirst() }
        annotations = prev
        syncAfterMutation()
    }

    func redo() {
        cancelInlineText()
        guard var next = redoStack.popLast() else { return }
        undoStack.append(annotations)
        if undoStack.count > Self.maxHistorySteps { undoStack.removeFirst() }
        let now = nowTime()
        // 重做已过期的渐隐标注时刷新时间戳，确保能重新呈现
        for i in next.indices where next[i].isAutoFade {
            if !next[i].isVisible(at: now, fadeDuration: RecordingOverlayCompositor.laserStrokeDuration) {
                next[i].updatedAt = now
            }
        }
        annotations = next
        syncAfterMutation()
    }

    func clearAll(notify: Bool = true) {
        cancelInlineText()
        let hadItems = !annotations.isEmpty || draft != nil
        draft = nil
        dragStartPoint = nil
        guard hadItems else {
            if notify { onAnnotationsChanged?([]) }
            return
        }
        if notify { pushUndoSnapshot() }
        annotations.removeAll()
        if hasPendingAutoFade { ensureFadeTimer() } else { stopFadeTimerIfIdle() }
        needsDisplay = true
        if notify { onAnnotationsChanged?([]) }
        onStateChanged?()
    }

    func prepareForExitDrawingMode() {
        commitInlineText(discardIfEmpty: true)
        if draft != nil {
            draft = nil
            dragStartPoint = nil
            onAnnotationsChanged?(annotations)
            onStateChanged?()
            needsDisplay = true
        }
    }

    // MARK: - 鼠标绘制与文字输入交互

    override func mouseDown(with event: NSEvent) {
        let p = clampedPoint(convert(event.locationInWindow, from: nil))
        if activeTool == .text {
            if inlineTextField != nil {
                commitInlineText(discardIfEmpty: true)
            }
            beginInlineText(at: p)
            return
        }
        if inlineTextField != nil {
            commitInlineText(discardIfEmpty: true)
        }
        if let panel = window as? RecordingDrawPanel, keepPanelKeyWhenIdle, !panel.isKeyWindow {
            panel.makeKey()
        }

        let norm = normalized(p)
        let now = nowTime()
        dragStartPoint = p

        let kind: RecordingLiveAnnotation.Kind
        switch activeTool {
        case .pen:         kind = .pen([norm])
        case .highlighter: kind = .highlighter([norm])
        case .arrow:       kind = .arrow(from: norm, to: norm)
        case .rect:        kind = .rect(CGRect(origin: norm, size: .zero))
        case .ellipse:     kind = .ellipse(CGRect(origin: norm, size: .zero))
        case .spotlight:   kind = .spotlight(CGRect(origin: norm, size: .zero))
        case .step:        kind = .step(center: norm, tail: nil, number: nextStepNumber)
        case .text:        return
        }

        draft = RecordingLiveAnnotation(
            kind: kind,
            color: currentColor,
            lineWidth: lineWidth,
            isAutoFade: autoFade,
            updatedAt: now,
            isDraft: true
        )
        pushDraftToCompositor()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var current = draft, let start = dragStartPoint else { return }
        var p = clampedPoint(convert(event.locationInWindow, from: nil))
        let shiftHeld = event.modifierFlags.contains(.shift)

        switch current.kind {
        case .pen(var pts):
            let prev = CGPoint(x: (pts.last?.x ?? 0) * bounds.width, y: (pts.last?.y ?? 0) * bounds.height)
            guard hypot(p.x - prev.x, p.y - prev.y) >= 2.0 else { return }
            pts.append(normalized(p))
            current.kind = .pen(pts)

        case .highlighter(var pts):
            let prev = CGPoint(x: (pts.last?.x ?? 0) * bounds.width, y: (pts.last?.y ?? 0) * bounds.height)
            guard hypot(p.x - prev.x, p.y - prev.y) >= 2.0 else { return }
            if shiftHeld { p = CGPoint(x: p.x, y: start.y) }
            pts.append(normalized(p))
            current.kind = .highlighter(pts)

        case .arrow:
            if shiftHeld { p = snapAngle45(from: start, to: p) }
            current.kind = .arrow(from: normalized(start), to: normalized(p))

        case .rect:
            let r = constrainedRect(from: start, to: p, square: shiftHeld)
            current.kind = .rect(normalizedRect(r))

        case .ellipse:
            let r = constrainedRect(from: start, to: p, square: shiftHeld)
            current.kind = .ellipse(normalizedRect(r))

        case .spotlight:
            let r = constrainedRect(from: start, to: p, square: shiftHeld)
            current.kind = .spotlight(normalizedRect(r))

        case .step(let center, _, let number):
            let dist = hypot(p.x - start.x, p.y - start.y)
            current.kind = .step(center: center, tail: dist > 18 ? normalized(p) : nil, number: number)

        case .text:
            return
        }

        current.updatedAt = nowTime()
        draft = current
        pushDraftToCompositor()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard var finished = draft else { return }
        draft = nil
        dragStartPoint = nil
        finished.isDraft = false
        finished.updatedAt = nowTime()

        guard isMeaningful(finished) else {
            onAnnotationsChanged?(annotations)
            needsDisplay = true
            return
        }
        commitAnnotation(finished)
    }

    override func rightMouseDown(with event: NSEvent) {
        if inlineTextField != nil {
            cancelInlineText()
            return
        }
        undo()
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        guard abs(delta) > 0.2 else { return }
        let step: CGFloat = delta > 0 ? 0.5 : -0.5
        lineWidth = min(12.0, max(2.0, (lineWidth + step * 2).rounded() / 2))
    }

    // MARK: - 行内胶囊文字标签输入

    private func beginInlineText(at point: CGPoint) {
        let tf = NSTextField(frame: NSRect(
            x: min(max(8, point.x), max(8, bounds.width - 150)),
            y: min(max(8, point.y - 14), max(8, bounds.height - 34)),
            width: min(260, max(130, bounds.width - point.x - 12)),
            height: 28
        ))
        tf.isBordered = false
        tf.isBezeled = false
        tf.drawsBackground = true
        tf.focusRingType = .none
        tf.wantsLayer = true
        tf.layer?.cornerRadius = 8
        tf.layer?.cornerCurve = .continuous
        tf.layer?.borderWidth = 1.2
        tf.placeholderString = L("输入文字，回车确认…")
        tf.delegate = self
        addSubview(tf)
        inlineTextField = tf
        inlineTextAnchorNorm = normalized(CGPoint(x: tf.frame.minX, y: tf.frame.minY))
        styleInlineTextField()
        if let panel = window as? RecordingDrawPanel {
            panel.allowKey = true
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(tf)
        }
    }

    private func styleInlineTextField() {
        guard let tf = inlineTextField else { return }
        let fontPt = max(13.0, 12.0 + lineWidth * 1.4)
        tf.font = .systemFont(ofSize: fontPt, weight: .semibold)
        let c = currentColor
        let isLight = (0.299 * Double(c.r) + 0.587 * Double(c.g) + 0.114 * Double(c.b)) > 195.0
        tf.backgroundColor = NSColor(cgColor: c.cgColor)?.withAlphaComponent(0.92) ?? .systemRed
        tf.textColor = isLight ? MSnipUITheme.rgba(0x1A1C24FF) : .white
        tf.layer?.borderColor = (isLight ? MSnipUITheme.rgba(0x00000040) : MSnipUITheme.rgba(0xFFFFFF73)).cgColor
        let h = ceil(fontPt * 1.75)
        tf.frame.size.height = max(28, h)
    }

    func commitInlineText(discardIfEmpty: Bool) {
        guard let tf = inlineTextField else { return }
        let text = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchor = inlineTextAnchorNorm ?? normalized(tf.frame.origin)
        teardownInlineTextField()
        if !text.isEmpty || !discardIfEmpty {
            guard !text.isEmpty else { return }
            let ann = RecordingLiveAnnotation(
                kind: .text(origin: anchor, content: text),
                color: currentColor,
                lineWidth: lineWidth,
                isAutoFade: autoFade,
                updatedAt: nowTime(),
                isDraft: false
            )
            commitAnnotation(ann)
        }
    }

    func cancelInlineText() {
        guard inlineTextField != nil else { return }
        teardownInlineTextField()
    }

    private func teardownInlineTextField() {
        guard let tf = inlineTextField else { return }
        inlineTextField = nil
        inlineTextAnchorNorm = nil
        tf.delegate = nil
        tf.removeFromSuperview()
        if let panel = window as? RecordingDrawPanel {
            panel.allowKey = keepPanelKeyWhenIdle
            if keepPanelKeyWhenIdle {
                panel.makeFirstResponder(self)
                if !panel.isKeyWindow { panel.makeKey() }
            } else {
                panel.makeFirstResponder(nil)
            }
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitInlineText(discardIfEmpty: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitInlineText(discardIfEmpty: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelInlineText()
            return true
        }
        return false
    }

    // MARK: - 状态同步与渐隐定时器

    private func commitAnnotation(_ item: RecordingLiveAnnotation) {
        pushUndoSnapshot()
        if annotations.count >= Self.maxAnnotations { annotations.removeFirst() }
        annotations.append(item)
        syncAfterMutation()
    }

    private func pushUndoSnapshot() {
        undoStack.append(annotations)
        if undoStack.count > Self.maxHistorySteps { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private var hasPendingAutoFade: Bool {
        annotations.contains(where: \.isAutoFade) || undoStack.contains(where: { $0.contains(where: \.isAutoFade) })
    }

    private func syncAfterMutation() {
        if hasPendingAutoFade { ensureFadeTimer() }
        else { stopFadeTimerIfIdle() }
        onAnnotationsChanged?(annotations)
        onStateChanged?()
        needsDisplay = true
    }

    private func pushDraftToCompositor() {
        if let draft {
            onAnnotationsChanged?(annotations + [draft])
        } else {
            onAnnotationsChanged?(annotations)
        }
    }

    private func isMeaningful(_ item: RecordingLiveAnnotation) -> Bool {
        let w = max(1, bounds.width), h = max(1, bounds.height)
        switch item.kind {
        case .pen(let pts), .highlighter(let pts):
            return pts.count >= 2
        case .arrow(let a, let b):
            return hypot((b.x - a.x) * w, (b.y - a.y) * h) >= 6
        case .rect(let r), .ellipse(let r), .spotlight(let r):
            return r.width * w >= 6 && r.height * h >= 6
        case .step:
            return true
        case .text(_, let s):
            return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private func ensureFadeTimer() {
        guard fadeTimer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickFade() }
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    private func tickFade() {
        let now = nowTime()
        let hadVisibleFade = annotations.contains(where: \.isAutoFade)
        let diff = RecordingLiveAnnotation.pruneExpiredHistory(
            annotations: &annotations,
            undoStack: &undoStack,
            at: now,
            fadeDuration: RecordingOverlayCompositor.laserStrokeDuration
        )
        if diff.annotationsChanged {
            onAnnotationsChanged?(draft.map { annotations + [$0] } ?? annotations)
            onStateChanged?()
        } else {
            if diff.undoChanged { onStateChanged?() }
            if hadVisibleFade { onActiveFadeTick?() }
        }
        needsDisplay = true
        stopFadeTimerIfIdle()
    }

    private func stopFadeTimerIfIdle() {
        if !hasPendingAutoFade {
            fadeTimer?.invalidate()
            fadeTimer = nil
        }
    }

    // MARK: - 坐标辅助

    private func clampedPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(bounds.width, max(0, p.x)), y: min(bounds.height, max(0, p.y)))
    }

    private func normalized(_ p: CGPoint) -> CGPoint {
        let w = max(1, bounds.width), h = max(1, bounds.height)
        return CGPoint(x: min(1, max(0, p.x / w)), y: min(1, max(0, p.y / h)))
    }

    private func normalizedRect(_ r: CGRect) -> CGRect {
        let w = max(1, bounds.width), h = max(1, bounds.height)
        return CGRect(x: r.minX / w, y: r.minY / h, width: r.width / w, height: r.height / h)
    }

    private func constrainedRect(from a: CGPoint, to b: CGPoint, square: Bool) -> CGRect {
        var dx = b.x - a.x, dy = b.y - a.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        let x0 = min(a.x, a.x + dx), y0 = min(a.y, a.y + dy)
        return CGRect(x: x0, y: y0, width: abs(dx), height: abs(dy)).intersection(bounds)
    }

    private func snapAngle45(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let dist = hypot(dx, dy)
        guard dist > 1 else { return b }
        let angle = (atan2(dy, dx) / (.pi / 4.0)).rounded() * (.pi / 4.0)
        return clampedPoint(CGPoint(x: a.x + cos(angle) * dist, y: a.y + sin(angle) * dist))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let items = draft.map { annotations + [$0] } ?? annotations
        guard !items.isEmpty else { return }
        RecordingAnnotationRenderer.draw(
            items,
            at: nowTime(),
            fadeDuration: RecordingOverlayCompositor.laserStrokeDuration,
            in: ctx,
            size: bounds.size,
            scale: 1.0
        )
    }
}

// MARK: - 录屏实时标注工具条

/// 录屏开启标注模式后弹出的独立悬浮工具条（8 工具 + 渐隐激光开关 + 3 档线宽 + 6 色板 + 撤销/重做/清屏）
final class RecordingAnnotationBarView: NSView {
    enum Action {
        case selectTool(RecordingAnnotationTool)
        case toggleAutoFade
        case selectStrokeWidth(CGFloat)
        case selectColor(Int)
        case undo
        case redo
        case clearAll
    }

    static let barHeight: CGFloat = 40
    static let shadowPad: CGFloat = 12
    private static let outerPad: CGFloat = 6
    private static let btnH: CGFloat = 28

    var onAction: ((Action) -> Void)?
    var activeTool: RecordingAnnotationTool = .pen { didSet { if oldValue != activeTool { refreshLayout() } } }
    var autoFade: Bool = false { didSet { if oldValue != autoFade { refreshLayout() } } }
    var lineWidth: CGFloat = 4.0 { didSet { if abs(oldValue - lineWidth) > 0.05 { refreshLayout() } } }
    var colorIndex: Int = 0 { didSet { if oldValue != colorIndex { refreshLayout() } } }
    var nextStepNumber: Int = 1 { didSet { if oldValue != nextStepNumber { refreshLayout() } } }
    var canUndo: Bool = false { didSet { if oldValue != canUndo { refreshLayout() } } }
    var canRedo: Bool = false { didSet { if oldValue != canRedo { refreshLayout() } } }
    var canClear: Bool = false { didSet { if oldValue != canClear { refreshLayout() } } }
    var isHostedOverGlassBackdrop: Bool = false

    private struct HitSlot {
        let rect: CGRect
        let tip: String
        let enabled: Bool
        let action: Action
        let draw: (CGContext, CGRect, Bool) -> Void
    }

    private var slots: [HitSlot] = []
    private var separators: [CGFloat] = []
    private var hoveredIdx: Int?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 560, height: Self.barHeight + Self.shadowPad * 2))
        refreshLayout()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let next = slots.firstIndex(where: { $0.rect.contains(p) && $0.enabled })
        if next != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if next != hoveredIdx {
            hoveredIdx = next
            if let i = next, slots.indices.contains(i) {
                FloatingTooltipHUD.show(slots[i].tip, anchorRectInView: slots[i].rect, of: self)
            } else {
                FloatingTooltipHUD.hide(for: self)
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIdx = nil
        FloatingTooltipHUD.hide(for: self)
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { FloatingTooltipHUD.hide(for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        guard let slot = slots.first(where: { $0.rect.contains(p) && $0.enabled }) else { return }
        onAction?(slot.action)
    }

    func refreshLayout() {
        var list: [HitSlot] = []
        var seps: [CGFloat] = []
        let pad = Self.shadowPad
        let y = pad + Self.outerPad
        let h = Self.btnH
        var x = pad + Self.outerPad

        func addSep() {
            seps.append(x + 3)
            x += 8
        }

        // 1) 8 种高频实时标注工具
        for tool in RecordingAnnotationTool.allCases {
            let active = (tool == activeTool)
            let sym: String = {
                if tool == .step {
                    let clamped = min(50, max(1, nextStepNumber))
                    let name = "\(clamped).circle"
                    return NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil ? name : "1.circle"
                }
                return tool.sfSymbolName
            }()
            let rect = CGRect(x: x, y: y, width: 28, height: h)
            x += 30
            list.append(HitSlot(rect: rect, tip: tooltip(for: tool), enabled: true, action: .selectTool(tool)) { ctx, r, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: r, active: active, hovered: hov)
                GeekTheme.drawSymbol(sym, pointSize: 11.8, weight: .medium, in: r, alpha: 0.95, tint: active ? MSnipUITheme.accent : MSnipUITheme.inkPrimary)
            })
        }

        addSep()

        // 2) 渐隐激光模式切换胶囊（开启后所有画笔/形状 2.6 秒自动淡出）
        let fadeLabel = L("渐隐")
        let fadeFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
        let fadeSymW = GeekTheme.symbolEntry("sparkles", pointSize: 11.5, weight: .semibold)?.pointSize.width ?? 12
        let fadeTextW = GeekTheme.measureTextWidth(fadeLabel, font: fadeFont)
        let fadeW = max(54, ceil(fadeSymW + 4.5 + fadeTextW + 14))
        let fadeRect = CGRect(x: x, y: y, width: fadeW, height: h)
        x += fadeW + 2
        let fadeOn = autoFade
        let fadeTip = fadeOn
            ? L("渐隐模式已开启：新画的标记 2.6 秒后自动淡出（按 F 切换常驻）")
            : L("常驻模式：新画的标记持续保留，直到撤销或清屏（按 F 开启激光渐隐）")
        list.append(HitSlot(rect: fadeRect, tip: fadeTip, enabled: true, action: .toggleAutoFade) { ctx, r, hov in
            ToolbarView.drawButtonBg(ctx: ctx, rect: r, active: fadeOn, hovered: hov)
            let fg: NSColor = fadeOn ? MSnipUITheme.accent : MSnipUITheme.inkSecondary
            let sx = GeekTheme.snap(r.midX - (fadeSymW + 4.5 + fadeTextW) * 0.5)
            GeekTheme.drawSymbol("sparkles", pointSize: 11.5, weight: .semibold, in: CGRect(x: sx, y: r.minY, width: fadeSymW, height: r.height), alpha: 0.96, tint: fg)
            GeekTheme.drawText(fadeLabel, in: CGRect(x: sx + fadeSymW + 4.5, y: r.minY, width: fadeTextW + 2, height: r.height), font: fadeFont, color: fg)
        })

        addSep()

        // 3) 小 / 中 / 大 3 档线宽圆点
        let sizeSpecs: [(CGFloat, CGFloat, String)] = [
            (2.5, 2.5, L("细线条")),
            (4.0, 3.8, L("标准线条")),
            (6.5, 5.2, L("粗线条"))
        ]
        for (preset, dotR, tip) in sizeSpecs {
            let rect = CGRect(x: x, y: y, width: 20, height: h)
            x += 20
            let sel = abs(lineWidth - preset) < 0.8
            list.append(HitSlot(rect: rect, tip: tip, enabled: true, action: .selectStrokeWidth(preset)) { ctx, r, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: r, active: sel, hovered: hov)
                let col = sel ? MSnipUITheme.accent : MSnipUITheme.inkPrimary.withAlphaComponent(0.65)
                ctx.setFillColor(col.cgColor)
                ctx.fillEllipse(in: CGRect(x: r.midX - dotR, y: r.midY - dotR, width: dotR * 2, height: dotR * 2))
            })
        }

        addSep()

        // 4) 6 种高对比预设色板
        for (idx, color) in RGBAColor.presets.enumerated() {
            let rect = CGRect(x: x, y: y, width: 20, height: h)
            x += 20
            let sel = (idx == colorIndex)
            list.append(HitSlot(rect: rect, tip: L("切换标注颜色"), enabled: true, action: .selectColor(idx)) { ctx, r, hov in
                let side: CGFloat = sel ? 13.5 : (hov ? 12.5 : 11.2)
                let sw = CGRect(x: r.midX - side * 0.5, y: r.midY - side * 0.5, width: side, height: side)
                ctx.setFillColor(color.cgColor); ctx.fillEllipse(in: sw)
                ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor); ctx.setLineWidth(1.0); ctx.strokeEllipse(in: sw)
                if sel {
                    ctx.setStrokeColor(MSnipUITheme.accent.cgColor); ctx.setLineWidth(1.8)
                    ctx.strokeEllipse(in: sw.insetBy(dx: -2.1, dy: -2.1))
                }
            })
        }

        addSep()

        // 5) 撤销 / 重做 / 清空
        let ops: [(String, String, Bool, NSColor, Action)] = [
            ("arrow.uturn.backward", L("撤销上一步 (⌘Z / 右键)"), canUndo, MSnipUITheme.inkPrimary, .undo),
            ("arrow.uturn.forward", L("重做 (⌘⇧Z)"), canRedo, MSnipUITheme.inkPrimary, .redo),
            ("trash", L("清空全部标注 (C · 可 ⌘Z 撤回)"), canClear, MSnipUITheme.danger, .clearAll)
        ]
        for (sym, tip, enabled, tint, act) in ops {
            let rect = CGRect(x: x, y: y, width: 28, height: h)
            x += 30
            list.append(HitSlot(rect: rect, tip: tip, enabled: enabled, action: act) { ctx, r, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: r, active: false, hovered: hov && enabled)
                GeekTheme.drawSymbol(sym, pointSize: 11.8, weight: .medium, in: r, alpha: enabled ? 0.94 : 0.28, tint: tint)
            })
        }

        slots = list
        separators = seps
        if let idx = hoveredIdx, (!list.indices.contains(idx) || !list[idx].enabled) {
            hoveredIdx = nil
            FloatingTooltipHUD.hide(for: self)
        }
        let rightEdge = list.last?.rect.maxX ?? x
        setFrameSize(NSSize(width: round(rightEdge + Self.outerPad + pad), height: Self.barHeight + pad * 2))
        needsDisplay = true
    }

    private func tooltip(for tool: RecordingAnnotationTool) -> String {
        switch tool {
        case .pen:         return L("画笔 (%@)", tool.shortcutKey)
        case .highlighter: return L("荧光笔 (%@ · 按住 ⇧ 水平高亮)", tool.shortcutKey)
        case .arrow:       return L("箭头 (%@ · 按住 ⇧ 锁定角度)", tool.shortcutKey)
        case .rect:        return L("矩形框 (%@ · 按住 ⇧ 正方形)", tool.shortcutKey)
        case .ellipse:     return L("椭圆框 (%@ · 按住 ⇧ 正圆)", tool.shortcutKey)
        case .step:        return L("步骤序号 (%@ · 点击打点 / 拖拽拉出箭头)", tool.shortcutKey)
        case .text:        return L("文字标签 (%@ · 点击画面输入)", tool.shortcutKey)
        case .spotlight:   return L("聚光灯高亮 (%@ · 框选聚焦区域)", tool.shortcutKey)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pad = Self.shadowPad
        let barRect = bounds.insetBy(dx: pad, dy: pad)
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: MSnipUITheme.rgba(0x0000002E).cgColor)
            ctx.setFillColor(MSnipUITheme.cardBg.cgColor)
            ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 11.0, cornerHeight: 11.0, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: barRect, radius: 11.0)
        }

        ctx.saveGState()
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        for sx in separators {
            ctx.fill(CGRect(x: sx, y: round(barRect.midY - 9), width: 1, height: 18))
        }
        ctx.restoreGState()

        for (i, s) in slots.enumerated() {
            s.draw(ctx, s.rect, hoveredIdx == i)
        }
    }
}
