import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 截图选区下方的浅色紧凑悬浮主工具栏（复刻 PixPin 单行清爽工具条，支持左侧手柄自由拖拽位置）
final class ToolbarView: NSView, SurfaceRefreshable {
    enum Action {
        case selectTool(ToolKind?)
        case toggleTextCapsule
        case selectArrowStyle(ArrowStyle)
        case toggleDashed
        case selectShapeStyle(ShapeStyle)
        case selectColor(Int)
        case toggleEyedropper
        case selectStroke(CGFloat)
        case undo
        case redo
        case clearAnnotations
        case autoRedact
        case cycleCornerRadius
        case captureWindow
        case ocr(optionHeld: Bool)
        case recognizeLatex
        case toggleInPlaceTranslate
        case translateWindow
        case startLongShot
        case startRecording
        case selectRecordingFormat(RecordingFormat)
        case toggleRecordingHUD
        case confirmBeginRecording
        case exitRecordingMode
        case pin
        case save
        case quickSave
        case cancel
        case confirmCopy
    }

    enum ItemVisual {
        case divider
        case icon(symbol: String, active: Bool, tint: NSColor, hoverTint: NSColor?)
        case groupedTool(symbol: String, hasChevron: Bool, active: Bool)
        case saveChevron
        case primaryConfirm(label: String, symW: CGFloat, textW: CGFloat)
        case recordingFormat(label: String, active: Bool)
        case beginRecording(label: String, textW: CGFloat)
    }

    struct HitItem {
        let rect: CGRect
        let tooltip: String
        let enabled: Bool
        let visual: ItemVisual
        let action: Action
    }

    var onAction: ((Action) -> Void)?
    var onDraggedOrigin: ((NSPoint) -> Void)?

    var activeTool: ToolKind? {
        didSet {
            if oldValue != activeTool, let t = activeTool { rememberGroupChoice(t) }
            if oldValue != activeTool { markItemsDirty() }
        }
    }
    var lastShapeTool: ToolKind = .rect
    var lastBrushTool: ToolKind = .pen
    var lastRedactTool: ToolKind = UserDefaults.standard.bool(forKey: "annotation.blur") ? .gaussianBlur : .mosaic

    var textCapsule: Bool = false { didSet { if oldValue != textCapsule { markItemsDirty() } } }
    var inPlaceTranslateActive: Bool = false { didSet { if oldValue != inPlaceTranslateActive { markItemsDirty() } } }
    var ocrPresentation: OCRDefaultPresentation = .silentCopy { didSet { if oldValue != ocrPresentation { markItemsDirty() } } }
    var translateAutoOpenDualPane: Bool = false { didSet { if oldValue != translateAutoOpenDualPane { markItemsDirty() } } }
    var nextStepNumber: Int = 1 { didSet { if oldValue != nextStepNumber { markItemsDirty() } } }
    var colorIndex: Int = 0 { didSet { if oldValue != colorIndex { markItemsDirty() } } }
    var customColor: RGBAColor? { didSet { if oldValue != customColor { markItemsDirty() } } }
    var eyedropperActive: Bool = false { didSet { if oldValue != eyedropperActive { markItemsDirty() } } }
    var lineWidth: CGFloat = 3.0 { didSet { if oldValue != lineWidth { markItemsDirty() } } }
    var cornerRadiusPt: CGFloat = 0 { didSet { if oldValue != cornerRadiusPt { markItemsDirty() } } }
    var backdropStyle: BackdropStyle = .none { didSet { if oldValue != backdropStyle { markItemsDirty() } } }
    var canUndo: Bool = false { didSet { if oldValue != canUndo { markItemsDirty() } } }
    var canRedo: Bool = false { didSet { if oldValue != canRedo { markItemsDirty() } } }
    /// 最左端撤销 / 重做（含分隔线）当前占的宽度；收起时为 0。放置方据此让其余按钮在它们出现或收起时保持原位
    var leadingUndoWidth: CGFloat = 0
    /// 撤销 / 重做收起时它们本该占的宽度；显示时为 0
    var hiddenUndoWidth: CGFloat = 0
    var pinHint: String = "⌥T" { didSet { if oldValue != pinHint { markItemsDirty() } } }
    var canvasKeyMap: [CanvasAction: String] = CanvasAction.defaultMap { didSet { if oldValue != canvasKeyMap { markItemsDirty() } } }
    var isPinEditorMode: Bool = false { didSet { if oldValue != isPinEditorMode { markItemsDirty() } } }
    /// 拼图内嵌标注已在窗口顶部提供返回和完成。
    var showsPinEditorActions = true { didSet { if oldValue != showsPinEditorActions { markItemsDirty() } } }
    var showsDragHandle: Bool = true { didSet { if oldValue != showsDragHandle { markItemsDirty() } } }

    func keyUpper(_ action: CanvasAction) -> String {
        (canvasKeyMap[action] ?? action.defaultKey).uppercased()
    }
    var isRecordingMode: Bool = false { didSet { if oldValue != isRecordingMode { markItemsDirty() } } }
    var recordingFormat: RecordingFormat = .gif { didSet { if oldValue != recordingFormat { markItemsDirty() } } }
    var recordingHUDEnabled: Bool = true { didSet { if oldValue != recordingHUDEnabled { markItemsDirty() } } }

    var items: [HitItem] = []
    private var itemsDirty = true
    private var hoveredIndex: Int?
    private var isDraggingBar = false
    private var dragMouseStart: NSPoint = .zero
    private var dragOriginStart: NSPoint = .zero
    private let glassCompanion = MSnipGlassCompanion(role: .overlayBar, cornerRadius: 8.5)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    static let barHeight: CGFloat = 34
    static let gripWidth: CGFloat = 15

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 540, height: Self.barHeight))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = MSnipUITheme.rgba(0x0A1429FF).cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: 4)
        rebuildItems()
        itemsDirty = false
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func rememberGroupChoice(_ tool: ToolKind) {
        switch tool {
        case .rect, .ellipse, .spotlight: lastShapeTool = tool
        case .pen, .highlighter, .line: lastBrushTool = tool
        case .mosaic, .gaussianBlur:
            lastRedactTool = tool
            UserDefaults.standard.set(tool == .gaussianBlur, forKey: "annotation.blur")
        default: break
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    private func markItemsDirty() {
        itemsDirty = true
        needsDisplay = true
    }

    func refreshState() {
        rebuildItems()
        itemsDirty = false
        needsDisplay = true
    }

    private func ensureItemsUpToDate() {
        if itemsDirty { rebuildItems(); itemsDirty = false }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden { clearHover() }
            _ = glassCompanion.sync(for: self)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    /// 统一悬停驱动入口（兼容 120Hz VSync 零延迟直推与 AppKit mouseMoved，彻底消除非激活面板 hover 掉帧与迟钝）
    func updateHover(atLocalPoint p: CGPoint) {
        guard !isDraggingBar else { return }
        ensureItemsUpToDate()
        let idx = items.firstIndex(where: { $0.rect.contains(p) && $0.enabled })
        let onGrip = (showsDragHandle && idx == nil && p.x <= Self.gripWidth + 2)
        if idx != nil {
            NSCursor.pointingHand.set()
        } else if onGrip {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
        if idx != hoveredIndex {
            let oldIdx = hoveredIndex
            hoveredIndex = idx
            if let o = oldIdx, items.indices.contains(o) { setNeedsDisplay(items[o].rect.insetBy(dx: -3, dy: -3)) }
            if let n = idx, items.indices.contains(n) { setNeedsDisplay(items[n].rect.insetBy(dx: -3, dy: -3)) }
        }
        if let n = idx, items.indices.contains(n) {
            FloatingTooltipHUD.show(items[n].tooltip, anchorRectInView: items[n].rect, of: self)
        } else if onGrip {
            FloatingTooltipHUD.show(L("按住拖拽移动工具栏位置"), anchorRectInView: CGRect(x: 0, y: 0, width: Self.gripWidth, height: bounds.height), of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if let old = hoveredIndex {
            hoveredIndex = nil
            if items.indices.contains(old) { setNeedsDisplay(items[old].rect.insetBy(dx: -3, dy: -3)) }
            else { needsDisplay = true }
        }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover(); glassCompanion.detach() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { glassCompanion.detach() } else { _ = glassCompanion.sync(for: self) }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        _ = glassCompanion.sync(for: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        _ = glassCompanion.sync(for: self)
    }

    func refreshSurfaceAppearance() {
        _ = glassCompanion.sync(for: self)
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        ensureItemsUpToDate()
        let p = convert(event.locationInWindow, from: nil)
        if showsDragHandle, p.x <= Self.gripWidth + 2 {
            isDraggingBar = true
            dragMouseStart = NSEvent.mouseLocation
            dragOriginStart = isPinEditorMode
                ? (window.map { NSPoint(x: $0.frame.minX, y: $0.frame.minY + frame.minY) } ?? .zero)
                : frame.origin
            NSCursor.closedHand.push()
            return
        }
        guard let item = items.first(where: { $0.rect.contains(p) && $0.enabled }) else { return }
        if case .quickSave = item.action, event.modifierFlags.contains(.option) {
            onAction?(.save)
        } else if case .ocr = item.action {
            onAction?(.ocr(optionHeld: event.modifierFlags.contains(.option)))
        } else if case .toggleInPlaceTranslate = item.action {
            let openDual = event.modifierFlags.contains(.option) ? !translateAutoOpenDualPane : (translateAutoOpenDualPane && !inPlaceTranslateActive)
            onAction?(openDual ? .translateWindow : .toggleInPlaceTranslate)
        } else {
            onAction?(item.action)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingBar else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - dragMouseStart.x
        if isPinEditorMode {
            let dy = now.y - dragMouseStart.y
            onDraggedOrigin?(NSPoint(x: round(dragOriginStart.x + dx), y: round(dragOriginStart.y + dy)))
            return
        }
        guard let sup = superview else { return }
        let dy = -(now.y - dragMouseStart.y) // superview (OverlayView) isFlipped = true
        let nx = min(max(6, round(dragOriginStart.x + dx)), sup.bounds.width - bounds.width - 6)
        let ny = min(max(6, round(dragOriginStart.y + dy)), sup.bounds.height - bounds.height - 6)
        let nextOrigin = NSPoint(x: nx, y: ny)
        setFrameOrigin(nextOrigin)
        onDraggedOrigin?(nextOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        if isDraggingBar {
            isDraggingBar = false
            NSCursor.pop()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        ensureItemsUpToDate()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.saveGState()
        ctx.clip(to: dirtyRect)

        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 8.5)
        }

        if showsDragHandle {
            Self.drawGripDots(ctx: ctx, in: CGRect(x: 4, y: 0, width: Self.gripWidth - 2, height: Self.barHeight))
        }

        for (i, item) in items.enumerated() where item.rect.insetBy(dx: -4, dy: -4).intersects(dirtyRect) {
            Self.drawHitItem(item, hovered: hoveredIndex == i, in: ctx)
        }
        ctx.restoreGState()
    }

    @inline(never)
    static func drawHitItem(_ item: HitItem, hovered hov: Bool, in ctx: CGContext) {
        let r = item.rect
        switch item.visual {
        case .divider:
            ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
            ctx.fill(r)
        case .icon(let symbol, let active, let tint, let hoverTint):
            drawButtonBg(ctx: ctx, rect: r, active: active, hovered: hov && item.enabled)
            drawToolbarIcon(symbol, in: r, alpha: item.enabled ? 0.96 : 0.30, tint: hov && item.enabled ? (hoverTint ?? tint) : tint)
        case .groupedTool(let symbol, let hasChevron, let active):
            drawButtonBg(ctx: ctx, rect: r, active: active, hovered: hov)
            let iconRect = hasChevron ? CGRect(x: r.minX + 4, y: r.minY, width: 19, height: r.height) : r
            drawToolbarIcon(symbol, in: iconRect, alpha: 0.96, tint: active ? accentBlue : inkDark)
            if hasChevron { drawSmallChevron(ctx: ctx, x: r.maxX - 8.0, centerY: r.midY + 0.5, active: active) }
        case .saveChevron:
            drawButtonBg(ctx: ctx, rect: r, active: false, hovered: hov)
            drawSmallChevron(ctx: ctx, x: r.midX - 1.0, centerY: r.midY + 0.5, active: hov)
        case .primaryConfirm(let label, let symW, let textW):
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: r, radius: 5.8, hovered: hov)
            let gap: CGFloat = 4.5
            let sx = GeekTheme.snap(r.midX - (symW + gap + textW) * 0.5)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 0.8, color: MSnipUITheme.rgba(0x00000024).cgColor)
            GeekTheme.drawSymbol("checkmark", pointSize: 10.5, weight: .semibold, in: CGRect(x: sx, y: r.minY, width: symW, height: r.height), alpha: 0.98, tint: .white)
            GeekTheme.drawText(label, in: CGRect(x: sx + symW + gap, y: r.minY, width: textW + 2, height: r.height), font: .systemFont(ofSize: 12.0, weight: .medium), color: .white)
            ctx.restoreGState()
        case .recordingFormat(let label, let active):
            drawButtonBg(ctx: ctx, rect: r, active: active, hovered: hov)
            GeekTheme.drawText(label, in: r, font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), color: active ? accentBlue : MSnipUITheme.inkSecondary, align: .center)
        case .beginRecording(let label, let tw):
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: r, radius: 5.5, color: MSnipUITheme.danger, hovered: hov)
            let sx = GeekTheme.snap(r.midX - (7.0 + 6.0 + tw) * 0.5)
            MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: sx + 3.5, y: r.midY), color: .white, halo: false)
            GeekTheme.drawText(label, in: CGRect(x: sx + 13, y: r.minY, width: tw + 2, height: r.height), font: .systemFont(ofSize: 12, weight: .semibold), color: .white)
        }
    }
}

// MARK: - 主工具栏自绘与图标渲染

/// 悬浮工具栏（Daylight Porcelain 清爽浅色白底风格）的按钮底色、SF Symbol 位图缓存、拖拽手柄与主操作胶囊绘制
extension ToolbarView {
    static let inkDark = MSnipUITheme.inkPrimary
    static let accentBlue = MSnipUITheme.accent

    @inline(never)
    static func drawButtonBg(ctx: CGContext, rect: CGRect, active: Bool, hovered: Bool, darkSurface: Bool = false) {
        guard active || hovered else { return }
        ctx.saveGState()
        if darkSurface {
            ctx.fillRoundedRect(rect, radius: 5.5, color: (active ? accentBlue.withAlphaComponent(0.88) : MSnipUITheme.rgba(0xFFFFFF26)).cgColor)
        } else if active {
            ctx.fillRoundedRect(rect, radius: 5.5, color: MSnipUITheme.activeSoftFill.cgColor)
            ctx.strokeRoundedRect(rect.insetBy(dx: 0.5, dy: 0.5), radius: 5.0, color: accentBlue.withAlphaComponent(0.35).cgColor)
        } else {
            ctx.fillRoundedRect(rect, radius: 5.5, color: MSnipUITheme.hoverFill.cgColor)
        }
        ctx.restoreGState()
    }

    static func drawGripDots(ctx: CGContext, in rect: CGRect) {
        ctx.saveGState()
        ctx.setFillColor(MSnipUITheme.inkMuted.withAlphaComponent(0.55).cgColor)
        let cols: [CGFloat] = [round(rect.midX - 2.3), round(rect.midX + 2.3)]
        let rows: [CGFloat] = [round(rect.midY - 4.5), round(rect.midY), round(rect.midY + 4.5)]
        for cx in cols {
            for cy in rows {
                ctx.fillEllipse(in: CGRect(x: cx - 1.0, y: cy - 1.0, width: 2.0, height: 2.0))
            }
        }
        ctx.restoreGState()
    }

    static func drawSmallChevron(ctx: CGContext, x: CGFloat, centerY: CGFloat, active: Bool) {
        ctx.saveGState()
        let tint = active ? accentBlue.withAlphaComponent(0.85) : MSnipUITheme.inkSecondary.withAlphaComponent(0.65)
        ctx.setStrokeColor(tint.cgColor)
        ctx.setLineWidth(1.2)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let cx = round(x * 2.0) * 0.5
        let cy = round(centerY * 2.0) * 0.5
        ctx.move(to: CGPoint(x: cx - 2.0, y: cy - 0.9))
        ctx.addLine(to: CGPoint(x: cx, y: cy + 1.2))
        ctx.addLine(to: CGPoint(x: cx + 2.0, y: cy - 0.9))
        ctx.strokePath()
        ctx.restoreGState()
    }

    @inline(never) static func drawSymbol(_ name: String, in rect: CGRect, pointSize: CGFloat = 12.2, alpha: CGFloat = 0.94, tint: NSColor = ToolbarView.inkDark) {
        GeekTheme.drawSymbol(name, pointSize: pointSize, weight: .medium, in: rect, alpha: alpha, tint: tint)
    }

    /// 截图主工具栏居中字号图标渲染（14pt 基准 + 按符号墨迹密度微调字号与字重，让整排图标视觉大小与清晰度齐平）
    @inline(never) static func drawToolbarIcon(_ name: String, in rect: CGRect, baseSize: CGFloat = 14.0, alpha: CGFloat = 0.96, tint: NSColor = ToolbarView.inkDark) {
        let (delta, weight): (CGFloat, NSFont.Weight) = {
            switch name {
            case "pencil":
                return (1.0, .semibold)
            case "arrow.up.right":
                return (0.0, .semibold)
            case "character":
                return (0.5, .semibold)
            case "xmark":
                return (-0.5, .semibold)
            case "text.viewfinder", "function", "character.bubble":
                return (1.0, .medium)
            case "checkerboard.rectangle", "drop.circle", "eraser", "pin", "square.and.arrow.down", "cursorarrow.click.2", "camera.viewfinder":
                return (0.5, .medium)
            default:
                if name.hasSuffix(".circle") { return (1.0, .medium) }
                return (0.0, .medium)
            }
        }()
        GeekTheme.drawSymbol(name, pointSize: baseSize + delta, weight: weight, in: rect, alpha: alpha, tint: tint)
    }

    static func drawEyedropperItem(
        ctx: CGContext,
        rect: CGRect,
        active: Bool,
        customColor: RGBAColor?,
        hovered: Bool
    ) {
        drawButtonBg(ctx: ctx, rect: rect, active: active, hovered: hovered)
        let tint: NSColor = active ? accentBlue : inkDark
        drawSymbol("eyedropper", in: rect, pointSize: 13.5, alpha: 0.96, tint: tint)
        if let c = customColor {
            let dot = CGRect(x: rect.maxX - 8.5, y: rect.maxY - 8.5, width: 6, height: 6)
            ctx.setFillColor(c.cgColor)
            ctx.fillEllipse(in: dot)
            ctx.setStrokeColor(NSColor.white.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: dot)
        }
    }

    /// 绘制二级样式栏内的连续大小进度条（紧随大中小快选圆点之后：蓝轨滑块 + 右侧等宽数值读数）
    static func drawSubbarSizeSlider(
        ctx: CGContext,
        boundsH: CGFloat,
        trackMinX: CGFloat,
        trackMaxX: CGFloat,
        labelX: CGFloat,
        ratio: CGFloat,
        readout: String,
        highlighted: Bool
    ) {
        let cy = boundsH * 0.5
        ctx.saveGState()

        let trackH: CGFloat = 4.5
        let trackW = trackMaxX - trackMinX
        let trackRect = CGRect(x: trackMinX, y: round(cy - trackH * 0.5), width: trackW, height: trackH)
        ctx.drawRoundedRect(trackRect, radius: 2.25, fill: MSnipUITheme.sidebarBg.cgColor, stroke: MSnipUITheme.borderHairline.cgColor)

        let fillW = max(0, min(trackW, trackW * ratio))
        if fillW > 1.0 {
            ctx.fillRoundedRect(CGRect(x: trackMinX, y: trackRect.minY, width: fillW, height: trackH), radius: 2.25, color: MSnipUITheme.accent.cgColor)
        }

        let thumbR: CGFloat = highlighted ? 6.8 : 5.8
        let thumbX = trackMinX + fillW
        let thumbRect = CGRect(x: thumbX - thumbR, y: cy - thumbR, width: thumbR * 2, height: thumbR * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3.0, color: MSnipUITheme.rgba(0x00000033).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: thumbRect)
        ctx.restoreGState()
        ctx.setStrokeColor(MSnipUITheme.accent.cgColor)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: thumbRect.insetBy(dx: 0.5, dy: 0.5))

        let readoutFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        GeekTheme.drawText(
            readout,
            in: CGRect(x: round(labelX), y: 0, width: max(20, GeekTheme.measureTextWidth(readout, font: readoutFont) + 4), height: boundsH),
            font: readoutFont,
            color: MSnipUITheme.inkPrimary
        )
        ctx.restoreGState()
    }

    /// 录屏模式下的悬浮工具栏配置项（GIF/MP4、点击波纹回显、切回截图、退出、数学居中「● 开始录制」主按钮）
    func buildRecordingSetupItems(x: inout CGFloat, y: CGFloat, h: CGFloat, into list: inout [HitItem]) {
        for fmt in RecordingFormat.allCases {
            let active = (recordingFormat == fmt)
            let rect = CGRect(x: x, y: y, width: 42, height: h)
            x += 44
            list.append(HitItem(
                rect: rect, tooltip: L("录屏输出格式：%@", fmt.badgeTitle), enabled: true,
                visual: .recordingFormat(label: fmt.badgeTitle, active: active),
                action: .selectRecordingFormat(fmt)
            ))
        }
        let hudTip = recordingHUDEnabled
            ? L("已开启：录屏显示点击波纹与按键提示（点击关闭）")
            : L("已关闭：点击开启录屏点击波纹与按键提示")
        list.append(iconAction(
            x: &x, y: y, h: h, symbol: "cursorarrow.click.2", tip: hudTip, enabled: true,
            active: recordingHUDEnabled, tint: recordingHUDEnabled ? Self.accentBlue : Self.inkDark, action: .toggleRecordingHUD
        ))
        x = appendDivider(at: x, into: &list)
        list.append(iconAction(x: &x, y: y, h: h, symbol: "camera.viewfinder", tip: L("切回截图工具栏 (%@)", keyUpper(.record)), enabled: true, tint: Self.inkDark, action: .exitRecordingMode))
        list.append(iconAction(x: &x, y: y, h: h, symbol: "xmark", tip: L("直接退出录屏 (%@)", keyUpper(.cancel)), enabled: true, tint: MSnipUITheme.inkSecondary, action: .cancel))
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let label = L("开始录制")
        let tw = GeekTheme.measureTextWidth(label, font: font)
        let recW = max(88, ceil(7.0 + 6.0 + tw + 18))
        let recRect = CGRect(x: x + 2, y: y, width: recW, height: h)
        x += 2 + recW
        list.append(HitItem(
            rect: recRect, tooltip: L("开始录制当前选区 (↩ / 双击选区)"), enabled: true,
            visual: .beginRecording(label: label, textW: tw),
            action: .confirmBeginRecording
        ))
    }

    static func drawArrowStyleGlyph(_ kind: ArrowStyle, in rect: CGRect, tint: NSColor, ctx: CGContext) {
        let a = CGPoint(x: rect.midX - 5.2, y: rect.midY + 5.0)
        let b = CGPoint(x: rect.midX + 5.2, y: rect.midY - 5.0)
        ctx.saveGState()
        ctx.setStrokeColor(tint.cgColor); ctx.setFillColor(tint.cgColor)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        switch kind {
        case .tapered:
            let ta = CGPoint(x: rect.midX - 5.6, y: rect.midY + 5.4)
            let tb = CGPoint(x: rect.midX + 5.6, y: rect.midY - 5.4)
            let dx = tb.x - ta.x, dy = tb.y - ta.y, len = max(1, hypot(dx, dy))
            let ux = dx / len, uy = dy / len, px = -uy, py = ux
            let wingBase = CGPoint(x: tb.x - ux * 6.0, y: tb.y - uy * 6.0)
            let neck = CGPoint(x: tb.x - ux * 4.3, y: tb.y - uy * 4.3)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: ta.x + px * 0.35, y: ta.y + py * 0.35))
            ctx.addLine(to: CGPoint(x: neck.x + px * 1.35, y: neck.y + py * 1.35))
            ctx.addLine(to: CGPoint(x: wingBase.x + px * 3.1, y: wingBase.y + py * 3.1))
            ctx.addLine(to: tb)
            ctx.addLine(to: CGPoint(x: wingBase.x - px * 3.1, y: wingBase.y - py * 3.1))
            ctx.addLine(to: CGPoint(x: neck.x - px * 1.35, y: neck.y - py * 1.35))
            ctx.addLine(to: CGPoint(x: ta.x - px * 0.35, y: ta.y - py * 0.35))
            ctx.closePath(); ctx.fillPath()
        case .classic:
            ctx.setLineWidth(1.55)
            ctx.move(to: a); ctx.addLine(to: CGPoint(x: b.x - 2.6, y: b.y + 2.6)); ctx.strokePath()
            ctx.move(to: b); ctx.addLine(to: CGPoint(x: b.x - 5.6, y: b.y + 0.8)); ctx.addLine(to: CGPoint(x: b.x - 0.8, y: b.y + 5.6))
            ctx.closePath(); ctx.fillPath()
        case .openV:
            ctx.setLineWidth(1.55)
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            ctx.move(to: CGPoint(x: b.x - 5.2, y: b.y + 0.5)); ctx.addLine(to: b); ctx.addLine(to: CGPoint(x: b.x - 0.5, y: b.y + 5.2))
            ctx.strokePath()
        case .double:
            ctx.setLineWidth(1.45)
            ctx.move(to: CGPoint(x: a.x + 2.5, y: a.y - 2.5)); ctx.addLine(to: CGPoint(x: b.x - 2.5, y: b.y + 2.5)); ctx.strokePath()
            ctx.move(to: b); ctx.addLine(to: CGPoint(x: b.x - 4.8, y: b.y + 0.6)); ctx.addLine(to: CGPoint(x: b.x - 0.6, y: b.y + 4.8))
            ctx.closePath(); ctx.fillPath()
            ctx.move(to: a); ctx.addLine(to: CGPoint(x: a.x + 4.8, y: a.y - 0.6)); ctx.addLine(to: CGPoint(x: a.x + 0.6, y: a.y - 4.8))
            ctx.closePath(); ctx.fillPath()
        }
        ctx.restoreGState()
    }

    static func drawDashGlyph(in rect: CGRect, tint: NSColor, ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(tint.cgColor)
        ctx.setLineWidth(1.75); ctx.setLineCap(.round)
        ctx.setLineDash(phase: 0, lengths: [2.8, 2.6])
        ctx.move(to: CGPoint(x: rect.midX - 6.0, y: rect.midY))
        ctx.addLine(to: CGPoint(x: rect.midX + 6.0, y: rect.midY))
        ctx.strokePath()
        ctx.restoreGState()
    }

    static func drawShapeStyleGlyph(_ kind: ShapeStyle, isEllipse: Bool, in rect: CGRect, tint: NSColor, ctx: CGContext) {
        let box = isEllipse
            ? CGRect(x: rect.midX - 5.2, y: rect.midY - 5.2, width: 10.4, height: 10.4)
            : CGRect(x: rect.midX - 5.8, y: rect.midY - 4.4, width: 11.6, height: 8.8)
        let path = isEllipse
            ? CGPath(ellipseIn: box, transform: nil)
            : CGPath(roundedRect: box, cornerWidth: 2.0, cornerHeight: 2.0, transform: nil)
        ctx.saveGState()
        if kind == .filled {
            ctx.setFillColor(tint.withAlphaComponent(0.32).cgColor)
            ctx.addPath(path); ctx.fillPath()
        }
        ctx.setStrokeColor(tint.cgColor); ctx.setLineWidth(1.4)
        if kind == .dashed { ctx.setLineDash(phase: 0, lengths: [2.6, 2.1]) }
        ctx.addPath(path); ctx.strokePath()
        ctx.restoreGState()
    }
}

/// 所见即所得无框文字输入与 1Capture 风格引导线备注实时背景绘制（截图覆盖层、贴图与内嵌拼图编辑器共用）
@MainActor
enum AnnotationTextEditorChrome {
    static let calloutDragThreshold: CGFloat = 10.0

    static func placeholder(capsule: Bool, hasTail: Bool) -> String {
        if hasTail { return L("输入备注") }
        return capsule ? L("输入胶囊标签（⇧↩ 换行 · ⌘B 切纯字）") : L("输入文字（⇧↩ 换行 · ⌘B 切胶囊底）")
    }

    static func styleField(_ field: NSTextField, style: AnnotationStyle, hasTail: Bool, zoom: CGFloat = 1.0) {
        let z = max(0.05, zoom)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = false
        field.lineBreakMode = .byWordWrapping
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.wantsLayer = true
        let font = NSFont.systemFont(ofSize: style.fontSize * z, weight: .semibold)
        field.font = font

        let luma = 0.299 * Double(style.color.r) + 0.587 * Double(style.color.g) + 0.114 * Double(style.color.b)
        let fg: NSColor = style.textCapsule
            ? (luma > 195.0 ? NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1.0) : .white)
            : (NSColor(cgColor: style.color.cgColor) ?? .systemRed)
        field.textColor = fg
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder(capsule: style.textCapsule, hasTail: hasTail),
            attributes: [.font: font, .foregroundColor: fg.withAlphaComponent(0.55)]
        )
        if let layer = field.layer {
            layer.shadowColor = (luma < 72.0 ? NSColor.white : NSColor.black).cgColor
            layer.shadowOpacity = style.textCapsule ? 0 : 0.72
            layer.shadowRadius = 1.6
            layer.shadowOffset = CGSize(width: 0, height: -1)
        }
    }

    static func layoutFrames(
        text: String,
        origin: CGPoint,
        tail: CGPoint? = nil,
        style: AnnotationStyle,
        limit: CGRect,
        zoom: CGFloat = 1.0
    ) -> (outerLogical: CGRect, fieldFrame: CGRect) {
        let z = max(0.05, zoom)
        let sample = text.isEmpty ? placeholder(capsule: style.textCapsule, hasTail: tail != nil) : (text.hasSuffix("\n") ? text + " " : text)
        let padX: CGFloat = style.textCapsule ? max(7.0, round(style.fontSize * 0.52) - 2.0) : 0
        let padY: CGFloat = style.textCapsule ? max(4.0, round(style.fontSize * 0.28) - 1.0) : 0
        // 按 NSTextField 实际渲染字号（fontSize * z）测量：避开 SF Pro 20pt 以下光学校正变宽，并补足 NSTextFieldCell 固定水平内边距
        let fieldFont = NSFont.systemFont(ofSize: style.fontSize * z, weight: .semibold)
        func measureFieldLogical(maxInnerLogical: CGFloat) -> CGSize {
            let innerScreenW = max(16.0, maxInnerLogical * z - 6.0)
            let b = (sample as NSString).boundingRect(
                with: CGSize(width: innerScreenW, height: 2000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: fieldFont]
            ).size
            return CGSize(width: ceil((b.width + 8.0) / z) + padX * 2, height: ceil((b.height + 4.0) / z) + padY * 2)
        }
        let logicalRaw = AnnotationRenderer.measureText(sample, fontSize: style.fontSize, capsule: style.textCapsule)
        let fieldRaw = measureFieldLogical(maxInnerLogical: 2000)
        let raw = CGSize(width: max(logicalRaw.width, fieldRaw.width), height: max(logicalRaw.height, fieldRaw.height))
        var desiredW: CGFloat = text.isEmpty ? max(96.0, raw.width + 8.0) : max(44.0, raw.width + 8.0)
        if text.isEmpty, let tail, tail.x > origin.x + 80.0 {
            desiredW = min(desiredW, max(96.0, tail.x - origin.x - 10.0))
        }
        let maxW = max(80.0, limit.maxX - origin.x)
        let outW = ceil(min(maxW, desiredW))
        let measured: CGSize = (raw.width > outW)
            ? measureFieldLogical(maxInnerLogical: max(20.0, outW - padX * 2))
            : raw
        let minLineH = ceil(style.fontSize * (style.textCapsule ? 1.55 : 1.35))
        let maxH = max(minLineH, limit.maxY - origin.y)
        let outH = ceil(min(maxH, max(measured.height, minLineH)))
        let outer = CGRect(x: origin.x, y: origin.y, width: outW, height: outH)
        let inner = CGRect(
            x: (outer.minX + padX) * z,
            y: (outer.minY + padY) * z,
            width: max(24.0, (outer.width - padX * 2) * z),
            height: max(20.0, (outer.height - padY * 2) * z)
        )
        return (outer, inner)
    }

    static func drawLiveBackdrop(outerBox: CGRect, tail: CGPoint?, style: AnnotationStyle, in ctx: CGContext, zoom: CGFloat = 1.0) {
        let z = max(0.05, zoom)
        if let tail {
            AnnotationCurve.drawTextCalloutLeader(box: outerBox, tail: tail, style: style, in: ctx)
        }
        ctx.saveGState()
        if style.textCapsule {
            let radius = min(12.0, outerBox.height * 0.42)
            let pill = CGPath(roundedRect: outerBox, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -2.0), blur: 5.0, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.32))
            ctx.setFillColor(style.color.cgColor)
            ctx.addPath(pill); ctx.fillPath()
            ctx.restoreGState()
            let luma = 0.299 * Double(style.color.r) + 0.587 * Double(style.color.g) + 0.114 * Double(style.color.b)
            ctx.setStrokeColor(luma > 195.0 ? CGColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.28) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.45))
            ctx.setLineWidth(1.2 / z)
            ctx.addPath(pill); ctx.strokePath()
        } else {
            let frame = outerBox.insetBy(dx: -3 / z, dy: -2 / z)
            let path = CGPath(roundedRect: frame, cornerWidth: 5 / z, cornerHeight: 5 / z, transform: nil)
            ctx.setStrokeColor(MSnipUITheme.rgba(0x0000005C).cgColor)
            ctx.setLineWidth(2.0 / z); ctx.setLineDash(phase: 0, lengths: [4 / z, 3 / z])
            ctx.addPath(path); ctx.strokePath()
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.15 / z)
            ctx.addPath(path); ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

extension ToolbarView.Action {
    // 截图和贴图只记住用户主动修改的那一项，选中旧标注时同步的其他属性不应覆盖偏好。
    func applyStyle(to style: inout AnnotationStyle, document: inout AnnotationDocument, selection: Int?) {
        let defaults = UserDefaults.standard
        let tool = selection.flatMap { document.objects.indices.contains($0) ? document.objects[$0].sourceTool : nil }
        switch self {
        case .selectArrowStyle(let arrow):
            style.arrowStyle = arrow
            defaults.set(Int(arrow.rawValue), forKey: "annotation.arrowStyle")
            if let selection, tool == .arrow {
                document.modifyWithHistory(at: selection) { $0.style.arrowStyle = arrow }
            }
        case .toggleDashed:
            style.dashed.toggle()
            defaults.set(style.dashed, forKey: "annotation.dashed")
            if let selection, tool == .arrow || tool == .line {
                document.modifyWithHistory(at: selection) { $0.style.dashed = style.dashed }
            }
        case .selectShapeStyle(let shape):
            style.shapeStyle = shape
            defaults.set(Int(shape.rawValue), forKey: "annotation.shapeStyle")
            if let selection, tool == .rect || tool == .ellipse {
                document.modifyWithHistory(at: selection) { $0.style.shapeStyle = shape }
            }
        default: break
        }
    }
}
