import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 长截图和录屏共用的取景框。仅在长截图开始滚动前允许调整。
final class LongShotBorderView: NSView, SurfaceRefreshable {
    enum StatusStyle {
        case ready
        case stitching
        case recording
        case warning
        case finishedBottom
    }

    static let sidePad: CGFloat = 6
    static let topBadgeSpace: CGFloat = 32

    weak var editor: LongShotSession?
    var compactStatusIfNeeded = false
    let mouseTap = InputEventTap(.longShot)
    var hoverMonitor: Any?
    deinit {
        mouseTap.stop()
        if let hoverMonitor { NSEvent.removeMonitor(hoverMonitor) }
    }
    var drag: (start: CGPoint, rect: CGRect, handle: ResizeHandle?)?
    var captureRect: CGRect {
        CGRect(x: Self.sidePad, y: Self.topBadgeSpace, width: bounds.width - Self.sidePad * 2,
               height: bounds.height - Self.topBadgeSpace - Self.sidePad)
    }

    private let statusBackdrop = MSnipGlassBackdropView(frame: .zero, role: .floatingPanel, cornerRadius: 6.5, isInteractiveGlass: false)
    private let statusOverlay = GeekCustomDrawView(passThrough: true)

    var statusText: String = L("纵向长截图 · 在框内上下滚动拼接") { didSet { syncStatusPill(); needsDisplay = true } }
    var statusStyle: StatusStyle = .ready { didSet { syncStatusPill(); needsDisplay = true } }
    var countdownNumber: Int? { didSet { needsDisplay = true } }
    var countdownProgress: CGFloat = 1.0 { didSet { needsDisplay = true } }
    var countdownFormatBadge: String = "GIF"
    var pinPillInsideTop: Bool = false { didSet { syncStatusPill(); needsDisplay = true } }

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        statusOverlay.onDraw = { [weak self] _, ctx, b in
            guard let self, b.width > 8, b.height > 8 else { return }
            let accent = Self.accent(for: self.statusStyle)
            let glass = GeekTheme.usesGlassSurface
            ctx.drawRoundedRect(
                b.insetBy(dx: 0.5, dy: 0.5), radius: 6.5,
                fill: glass ? nil : MSnipUITheme.cardBg.cgColor,
                stroke: MSnipGlassBackdropView.usesNativeLiquidGlass() ? nil : accent.withAlphaComponent(glass ? 0.35 : 0.45).cgColor
            )
            MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: 11.5, y: b.midY), color: accent, halo: true)
            guard b.width > 24 else { return }
            GeekTheme.drawText(
                self.statusText,
                in: CGRect(x: 21, y: 0, width: max(20, b.width - 29), height: b.height),
                font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
                color: MSnipUITheme.inkPrimary
            )
        }
        addSubview(statusBackdrop)
        addSubview(statusOverlay)
        syncStatusPill()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        syncStatusPill()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncStatusPill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncStatusPill()
        needsDisplay = true
    }

    func refreshSurfaceAppearance() {
        statusBackdrop.syncStyle()
        syncStatusPill()
        needsDisplay = true
    }

    func statusPillContains(_ point: CGPoint) -> Bool {
        guard let window else { return false }
        return statusOverlay.frame.contains(convert(window.convertPoint(fromScreen: point), from: nil))
    }

    private func resolvedStatusPillRect() -> CGRect {
        guard captureRect.width > 8, captureRect.height > 8 else { return .zero }
        let frameRect = captureRect.insetBy(dx: -1.5, dy: -1.5)
        let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let tW = GeekTheme.measureTextWidth(statusText, font: statusFont)
        let pillW = compactStatusIfNeeded && ceil(tW) + 32 > bounds.width - 8 ? 24 : min(bounds.width - 8, ceil(tW) + 32)
        let pillH: CGFloat = 24
        let pillY = pinPillInsideTop ? round(frameRect.minY + 8) : max(2, frameRect.minY - pillH - 5)
        let pillX = pinPillInsideTop ? round(frameRect.minX + 8) : frameRect.minX
        return CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
    }

    private func syncStatusPill() {
        let r = resolvedStatusPillRect()
        let empty = r.width <= 4 || r.height <= 4
        statusBackdrop.isHidden = empty || !GeekTheme.usesGlassSurface
        statusOverlay.isHidden = empty
        guard !empty else { return }
        if statusBackdrop.frame != r { statusBackdrop.frame = r }
        if statusOverlay.frame != r { statusOverlay.frame = r }
        statusBackdrop.syncStyle()
        statusOverlay.needsDisplay = true
    }

    static func accent(for style: StatusStyle) -> NSColor {
        switch style {
        case .ready, .finishedBottom: return MSnipUITheme.accent
        case .stitching:              return MSnipUITheme.success
        case .recording:              return MSnipUITheme.danger
        case .warning:                return MSnipUITheme.warning
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        guard captureRect.width > 8, captureRect.height > 8 else { return }

        let accent = Self.accent(for: statusStyle)

        // 1) 外侧镂空高光边框（严丝合缝贴在采集区外沿，不污染内部像素）
        let frameRect = captureRect.insetBy(dx: -1.5, dy: -1.5)
        ctx.saveGState()
        ctx.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
        ctx.setLineWidth(2.0)
        ctx.setLineDash(phase: 0, lengths: statusStyle == .warning ? [6, 4] : [])
        ctx.stroke(frameRect)

        if editor != nil {
            OverlayView.drawSelectionHandles(ctx: ctx, sel: captureRect, cornerRadius: 0, borderCol: accent)
        } else {
            let arm: CGFloat = min(14, min(frameRect.width, frameRect.height) * 0.2)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setLineWidth(3.2)
            ctx.setLineCap(.round)
            let corners: [(CGPoint, CGFloat, CGFloat)] = [
                (CGPoint(x: frameRect.minX, y: frameRect.minY), 1, 1),
                (CGPoint(x: frameRect.maxX, y: frameRect.minY), -1, 1),
                (CGPoint(x: frameRect.minX, y: frameRect.maxY), 1, -1),
                (CGPoint(x: frameRect.maxX, y: frameRect.maxY), -1, -1)
            ]
            for (pt, sx, sy) in corners {
                ctx.move(to: CGPoint(x: pt.x + sx * arm, y: pt.y))
                ctx.addLine(to: pt)
                ctx.addLine(to: CGPoint(x: pt.x, y: pt.y + sy * arm))
            }
            ctx.strokePath()
        }
        ctx.restoreGState()

        // 2) 顶部状态胶囊由子视图 `statusBackdrop` + `statusOverlay` 承载，随经典/磨砂/液态玻璃实时切换

        // 3) 录屏开始前的倒计时
        if let n = countdownNumber {
            let rawSide = min(94, max(54, min(captureRect.width, captureRect.height) * 0.45))
            let side = floor(rawSide / 2.0) * 2.0
            let badgeRect = CGRect(
                x: round(captureRect.midX - side * 0.5),
                y: round(captureRect.midY - side * 0.5),
                width: side,
                height: side
            )
            let coral = MSnipUITheme.rgba(0xF5405EFF)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -5), blur: 16, color: MSnipUITheme.rgba(0x00000052).cgColor)
            ctx.setFillColor(MSnipUITheme.rgba(0x141A26E6).cgColor)
            ctx.fillEllipse(in: badgeRect)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFF24).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: badgeRect.insetBy(dx: 0.5, dy: 0.5))

            let ringInset: CGFloat = max(4.5, round(side * 0.068))
            let ringW: CGFloat = side >= 76 ? 3.5 : 2.8
            let ringR = (side - ringInset * 2) * 0.5
            ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFF24).cgColor)
            ctx.setLineWidth(ringW)
            ctx.strokeEllipse(in: badgeRect.insetBy(dx: ringInset, dy: ringInset))

            let startA: CGFloat = -.pi * 0.5
            let endA = startA + (.pi * 2.0) * max(0.02, min(1.0, countdownProgress))
            ctx.setStrokeColor(coral.cgColor)
            ctx.setLineWidth(ringW)
            ctx.setLineCap(.round)
            ctx.addArc(center: CGPoint(x: badgeRect.midX, y: badgeRect.midY), radius: ringR, startAngle: startA, endAngle: endA, clockwise: false)
            ctx.strokePath()

            let numSize = round(side * 0.44)
            let baseFont = NSFont.systemFont(ofSize: numSize, weight: .bold)
            let roundedFont = baseFont.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: numSize) } ?? baseFont
            let numStr = "\(n)" as NSString
            let numAttrs: [NSAttributedString.Key: Any] = [.font: roundedFont, .foregroundColor: NSColor.white]
            let nSz = numStr.size(withAttributes: numAttrs)
            let yOffset: CGFloat = side >= 78 ? -5.0 : 0.0
            numStr.draw(
                at: CGPoint(x: round(badgeRect.midX - nSz.width * 0.5), y: round(badgeRect.midY - nSz.height * 0.5 + yOffset)),
                withAttributes: numAttrs
            )
            if side >= 78 {
                let capAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .bold),
                    .foregroundColor: MSnipUITheme.rgba(0xFFFFFF9E)
                ]
                let cNs = countdownFormatBadge as NSString
                let cSz = cNs.size(withAttributes: capAttrs)
                cNs.draw(
                    at: CGPoint(x: round(badgeRect.midX - cSz.width * 0.5), y: round(badgeRect.maxY - 26)),
                    withAttributes: capAttrs
                )
            }
            ctx.restoreGState()
        }
    }

}

/// 实时拼接预览卡片：长图按固定宽度显示（不随长图变长而缩窄），自动跟随当前画面，
/// 用与取景框同色的框标出这一帧截到了长图的哪里，侧边细条显示所见部分在整张长图中的位置
final class LongShotPreviewView: NSView {
    var preview: ScrollStitchPreview? { didSet { needsDisplay = true } }
    /// 还没拼出预览时显示开始那一帧
    var placeholderImage: CGImage? { didSet { needsDisplay = true } }
    var accent: NSColor = MSnipUITheme.accent { didSet { needsDisplay = true } }
    var axis: ScrollStitchAxis = .vertical { didSet { needsDisplay = true } }
    var pixelSize: (width: Int, height: Int) = (0, 0) { didSet { needsDisplay = true } }
    var isHostedOverGlassBackdrop = false

    static let headerH: CGFloat = 27
    static let footerH: CGFloat = 22
    static let inset: CGFloat = 9

    override var isFlipped: Bool { true }

    /// 图片区（视图坐标）：纵向时宽度固定，横向时高度固定
    var imageArea: CGRect {
        CGRect(x: Self.inset, y: Self.headerH, width: max(10, bounds.width - Self.inset * 2),
               height: max(10, bounds.height - Self.headerH - Self.footerH))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 10)
        }

        (L("长图预览") as NSString).draw(at: CGPoint(x: 10, y: 7), withAttributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: MSnipUITheme.inkPrimary
        ])
        if let p = preview, p.viewLengthPx > 0 {
            let badge = String(format: "%.1f×", Double(p.totalLengthPx) / Double(p.viewLengthPx)) as NSString
            let bAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold), .foregroundColor: MSnipUITheme.success
            ]
            let bSz = badge.size(withAttributes: bAttrs)
            badge.draw(at: CGPoint(x: round(bounds.width - bSz.width - 10), y: 7.5), withAttributes: bAttrs)
        }

        let area = imageArea
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: area, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: area, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.clip()
        if let p = preview { drawPreview(p, in: area, ctx: ctx) } else if let img = placeholderImage { drawPlaceholder(img, in: area) }
        ctx.restoreGState()

        let dimStr = (pixelSize.width > 0 ? "\(pixelSize.width) × \(pixelSize.height)" : L("等待画面…")) as NSString
        let dAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: MSnipUITheme.inkSecondary
        ]
        let dSz = dimStr.size(withAttributes: dAttrs)
        dimStr.draw(at: CGPoint(x: round((bounds.width - dSz.width) * 0.5), y: bounds.height - 18), withAttributes: dAttrs)
    }

    private func drawPreview(_ p: ScrollStitchPreview, in area: CGRect, ctx: CGContext) {
        let backing = max(1, window?.backingScaleFactor ?? 2)
        let vertical = p.axis == .vertical
        // 预览按图片区的像素尺寸渲染，1:1 画出才清晰
        let imgW = CGFloat(p.image.width) / backing, imgH = CGFloat(p.image.height) / backing
        let dst = CGRect(x: area.minX, y: area.minY, width: min(area.width, imgW), height: min(area.height, imgH))
        NSImage(cgImage: p.image, size: NSSize(width: imgW, height: imgH))
            .draw(in: CGRect(x: area.minX, y: area.minY, width: imgW, height: imgH), from: .zero, operation: .copy,
                  fraction: 1.0, respectFlipped: true, hints: nil)

        let ptPerPx = p.scale / backing
        // 当前画面框：与取景框同色，半透明填充便于在深色内容上辨认
        if let v = p.viewStartPx {
            let a = CGFloat(v - p.windowStartPx) * ptPerPx, len = CGFloat(p.viewLengthPx) * ptPerPx
            var box = vertical
                ? CGRect(x: dst.minX, y: dst.minY + a, width: dst.width, height: len)
                : CGRect(x: dst.minX + a, y: dst.minY, width: len, height: dst.height)
            box = box.intersection(dst).insetBy(dx: 1, dy: 1)
            if !box.isNull, box.width > 2, box.height > 2 {
                ctx.setFillColor(accent.withAlphaComponent(0.12).cgColor)
                ctx.fill(box)
                ctx.strokeRoundedRect(box, radius: 3, color: accent.cgColor, lineWidth: 2)
            }
        }
        // 长图超出预览时，侧边细条显示所见部分（与当前画面）在整张长图中的位置
        guard p.totalLengthPx > p.windowLengthPx else { return }
        let total = CGFloat(p.totalLengthPx)
        let track = vertical
            ? CGRect(x: area.maxX - 5, y: area.minY + 3, width: 3, height: area.height - 6)
            : CGRect(x: area.minX + 3, y: area.maxY - 5, width: area.width - 6, height: 3)
        let span = vertical ? track.height : track.width
        func seg(_ start: Int, _ length: Int) -> CGRect {
            let a = CGFloat(start) / total * span, l = max(6, CGFloat(length) / total * span)
            return vertical ? CGRect(x: track.minX, y: track.minY + min(a, span - l), width: track.width, height: l)
                            : CGRect(x: track.minX + min(a, span - l), y: track.minY, width: l, height: track.height)
        }
        ctx.fillRoundedRect(track, radius: 1.5, color: MSnipUITheme.inkSecondary.withAlphaComponent(0.18).cgColor)
        ctx.fillRoundedRect(seg(p.windowStartPx, p.windowLengthPx), radius: 1.5, color: MSnipUITheme.inkSecondary.withAlphaComponent(0.45).cgColor)
        if let v = p.viewStartPx {
            ctx.fillRoundedRect(seg(v, p.viewLengthPx), radius: 1.5, color: accent.cgColor)
        }
    }

    private func drawPlaceholder(_ img: CGImage, in area: CGRect) {
        guard img.width > 0, img.height > 0 else { return }
        let s = min(area.width / CGFloat(img.width), area.height / CGFloat(img.height))
        let w = CGFloat(img.width) * s, h = CGFloat(img.height) * s
        let dst = CGRect(x: area.minX + (area.width - w) * 0.5, y: area.minY, width: w, height: h)
        NSImage(cgImage: img, size: dst.size).draw(in: dst, from: .zero, operation: .copy, fraction: 1.0, respectFlipped: true, hints: nil)
    }

}

// MARK: - 长截图底部悬浮控制栏

/// 长截图底部非抢焦悬浮操作栏（清爽浅色磨砂白底风 + 纵横切换/撤回上段/直达标注 + 蓝色主完成胶囊）
final class LongShotControlBarView: NSView {
    enum Action {
        case toggleAutoScroll
        case toggleAxis
        case undoLast
        case annotate
        case extractText
        case translateText
        case pin
        case save
        case saveAs
        case cancel
        case finishCopy
    }

    var onAction: ((Action) -> Void)?
    var isHostedOverGlassBackdrop = false
    var isAutoScrolling = false { didSet { if oldValue != isAutoScrolling { refreshSlots() } } }
    var axis: ScrollStitchAxis = .vertical { didSet { if oldValue != axis { refreshSlots() } } }
    var canUndoLast = false { didSet { if oldValue != canUndoLast { refreshSlots() } } }
    var pinHint: String = "⌘2" { didSet { refreshSlots() } }

    private typealias ButtonSlot = (rect: CGRect, tip: String, action: Action,
                                    render: (CGContext, CGRect, Bool) -> Void)

    private var slots: [ButtonSlot] = []
    private var hoveredIdx: Int?
    private lazy var buttons = slots.indices.map { AccessibleButton(self, index: $0) }
    weak var captureGroup: LongShotBorderView?

    /// 控制条和取景框分属两个不抢焦点的面板，旁白从同一个长截图组访问所有操作。
    private final class AccessibleButton: NSAccessibilityElement {
        weak var bar: LongShotControlBarView?
        let index: Int

        init(_ bar: LongShotControlBarView, index: Int) {
            self.bar = bar
            self.index = index
            super.init()
        }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func accessibilityParent() -> Any? { bar }
        override func accessibilityLabel() -> String? { bar?.slots[index].tip }
        override func isAccessibilityEnabled() -> Bool { bar?.enabled(index) == true }
        override func accessibilityFrame() -> NSRect {
            guard let bar, let window = bar.window else { return .zero }
            return window.convertToScreen(bar.convert(bar.slots[index].rect, to: nil))
        }
        override func accessibilityPerformPress() -> Bool {
            guard let bar, bar.enabled(index), let perform = bar.onAction else { return false }
            perform(bar.slots[index].action)
            return true
        }
    }

    private func enabled(_ index: Int) -> Bool { slots[index].action != .undoLast || canUndoLast }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .toolbar }
    override func accessibilityLabel() -> String? { L("滚动长截图") }
    override func accessibilityParent() -> Any? { captureGroup ?? super.accessibilityParent() }
    override func accessibilityChildren() -> [Any]? { buttons }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    static let barSize = NSSize(width: 447, height: 40)

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.barSize))
        refreshSlots()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let idx = slots.firstIndex(where: { $0.rect.contains(p) })
        if idx != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if idx != hoveredIdx {
            hoveredIdx = idx
            if let i = idx, slots.indices.contains(i) {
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
        if let index = slots.firstIndex(where: { $0.rect.contains(p) }), enabled(index) {
            let slot = slots[index]
            if slot.action == .save && event.modifierFlags.contains(.option) {
                onAction?(.saveAs)
            } else {
                onAction?(slot.action)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 9.5)
        }
        for (i, s) in slots.enumerated() {
            s.render(ctx, s.rect, hoveredIdx == i)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSlots()
    }

    private static func drawLabel(_ label: String, symbol: String, in r: CGRect, color: NSColor,
                                  gap: CGFloat, alpha: CGFloat = 1) {
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let symW = GeekTheme.symbolEntry(symbol, pointSize: 11, weight: .semibold)?.pointSize.width ?? 10
        let textW = GeekTheme.measureTextWidth(label, font: font)
        let sx = GeekTheme.snap(r.midX - (symW + gap + textW) * 0.5)
        GeekTheme.drawSymbol(symbol, pointSize: 11, weight: .semibold,
                             in: CGRect(x: sx, y: r.minY, width: symW, height: r.height), alpha: alpha, tint: color)
        GeekTheme.drawText(label, in: CGRect(x: sx + symW + gap, y: r.minY, width: textW + 2, height: r.height),
                           font: font, color: color)
    }

    private func refreshSlots() {
        var list: [ButtonSlot] = []
        let y: CGFloat = 5, h: CGFloat = 30
        var x: CGFloat = 7

        let autoW: CGFloat = 96
        let autoRect = CGRect(x: x, y: y, width: autoW, height: h)
        let running = isAutoScrolling
        list.append(ButtonSlot(
            rect: autoRect,
            tip: running ? L("停止自动滚动") : L("沿当前方向自动滚动，手动滚动即可接管"),
            action: .toggleAutoScroll,
            render: { ctx, r, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: r, active: running, hovered: hov)
                let sym = running ? "pause.fill" : "play.fill"
                let fg = running ? MSnipUITheme.accent : MSnipUITheme.inkPrimary
                Self.drawLabel(running ? L("停止滚动") : L("自动滚动"), symbol: sym, in: r, color: fg, gap: 5.5, alpha: 0.95)
            }
        ))
        x += autoW + 8

        let axisSym = (axis == .vertical) ? "arrow.up.and.down" : "arrow.left.and.right"
        let axisTip = (axis == .vertical) ? L("当前纵向长截图 · 点击切换为横向长截图") : L("当前横向长截图 · 点击切换为纵向长截图")
        let undoTint = canUndoLast ? MSnipUITheme.inkPrimary : MSnipUITheme.inkSecondary.withAlphaComponent(0.35)
        let iconDefs: [(String, String, NSColor, Bool, Action)] = [
            (axisSym, axisTip, axis == .horizontal ? MSnipUITheme.accent : MSnipUITheme.inkPrimary, axis == .horizontal, .toggleAxis),
            ("arrow.uturn.backward", L("撤回上一段拼接 (⌘Z)"), undoTint, false, .undoLast),
            ("pencil.tip", L("完成并直接进入标注编辑"), MSnipUITheme.inkPrimary, false, .annotate),
            ("text.viewfinder", L("长图识字 (OCR)"), MSnipUITheme.inkPrimary, false, .extractText),
            ("character.bubble", L("长图翻译"), MSnipUITheme.inkPrimary, false, .translateText),
            ("pin", L("长图贴到屏幕 (%@)", pinHint), MSnipUITheme.inkPrimary, false, .pin),
            ("square.and.arrow.down", L("保存长图到默认目录（按住 ⌥ 点击另存为）"), MSnipUITheme.inkPrimary, false, .save),
            ("xmark", L("取消长截图 (Esc)"), MSnipUITheme.danger, false, .cancel)
        ]
        for (sym, tip, tint, active, act) in iconDefs {
            let r = CGRect(x: x, y: y, width: 28, height: h)
            x += 31
            list.append(ButtonSlot(rect: r, tip: tip, action: act) { ctx, rect, hov in
                ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: active, hovered: hov)
                ToolbarView.drawToolbarIcon(sym, in: rect, baseSize: 13.5, alpha: 0.96, tint: tint)
            })
        }

        let okRect = CGRect(x: x + 2, y: y, width: 76, height: h)
        list.append(ButtonSlot(rect: okRect, tip: L("完成并复制长图到剪贴板 (⌘↩ / ↩)"), action: .finishCopy) { ctx, r, hov in
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: r, radius: 6.5, hovered: hov)
            Self.drawLabel(L("完成"), symbol: "checkmark", in: r, color: .white, gap: 5)
        })
        slots = list
        needsDisplay = true
    }

    #if DEBUG
    /// 用真实的辅助功能按钮调用控制条，不发送系统滚轮，也不启动采集。
    static func auditControls() -> [String] {
        let bar = LongShotControlBarView()
        let window = NSPanel(contentRect: bar.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = bar
        guard let items = bar.accessibilityChildren() as? [NSAccessibilityElement], items.count == 10,
              items.allSatisfy({ $0.accessibilityRole() == .button && $0.accessibilityLabel()?.isEmpty == false
                  && !$0.accessibilityFrame().isEmpty }) else { return ["Long screenshot toolbar has unlabeled or missing controls"] }
        var calls: [LongShotControlBarView.Action] = []
        bar.onAction = { [weak bar] action in
            calls.append(action)
            if action == .toggleAxis { bar?.axis = .horizontal }
            if action == .toggleAutoScroll { bar?.isAutoScrolling = true }
        }
        let axis = items[1].accessibilityLabel(), auto = items[0].accessibilityLabel()
        guard !items[2].accessibilityPerformPress(), items[1].accessibilityPerformPress(), items[0].accessibilityPerformPress(),
              axis != items[1].accessibilityLabel(), auto != items[0].accessibilityLabel() else {
            return ["Long screenshot axis, auto-scroll or disabled undo is stale"]
        }
        bar.canUndoLast = true
        for item in items.dropFirst(2) where !item.accessibilityPerformPress() { return ["Long screenshot action unavailable"] }
        return calls == [.toggleAxis, .toggleAutoScroll, .undoLast, .annotate, .extractText, .translateText, .pin, .save, .cancel, .finishCopy]
            ? [] : ["Long screenshot accessibility action mismatch"]
    }
    #endif
}

// MARK: - LongShotSession Panel Construction & Layout

extension LongShotSession {
    func setupPanels(pinHint: String) {
        let bp = makeLongShotPanel(frame: .zero, ignoresMouse: true)
        let bv = LongShotBorderView(frame: .zero)
        bv.editor = self
        bv.compactStatusIfNeeded = true
        bp.contentView = bv
        self.borderPanel = bp
        self.borderView = bv

        let pp = makeLongShotPanel(frame: NSRect(x: 0, y: 0, width: 200, height: 260), ignoresMouse: true)
        pp.hasShadow = true
        let pv = LongShotPreviewView(frame: NSRect(x: 0, y: 0, width: 200, height: 260))
        pv.isHostedOverGlassBackdrop = true
        pp.contentView = MSnipGlassPanelHostView(
            frame: pv.frame, content: pv,
            isInteractiveGlass: false,
            cardRectProvider: { [weak pv] in pv?.bounds ?? .zero },
            radiusProvider: { 10.0 }
        )
        self.previewPanel = pp
        self.previewView = pv

        let barSz = LongShotControlBarView.barSize
        let cp = makeLongShotPanel(frame: NSRect(origin: .zero, size: barSz), ignoresMouse: false)
        let cv = LongShotControlBarView()
        cv.isHostedOverGlassBackdrop = true
        cv.pinHint = pinHint
        cv.onAction = { [weak self] act in self?.handleControlAction(act) }
        cp.contentView = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: barSz), content: cv,
            cardRectProvider: { [weak cv] in cv?.bounds ?? .zero },
            radiusProvider: { 9.5 }
        )
        cv.captureGroup = bv
        bv.setAccessibilityElement(true)
        bv.setAccessibilityRole(.group)
        bv.setAccessibilityLabel(L("滚动长截图"))
        bv.setAccessibilityChildren([cv])
        self.controlPanel = cp
        self.controlView = cv

        layoutSelection()
    }

    func layoutSelection() {
        guard let screen = targetScreen else { return }
        let localRect = captureLocalRect
        let appKitSel = NSRect(
            x: screen.frame.minX + localRect.minX,
            y: screen.frame.maxY - localRect.maxY,
            width: localRect.width,
            height: localRect.height
        )

        let pad = LongShotBorderView.sidePad
        let topSpace = LongShotBorderView.topBadgeSpace
        let borderFrame = NSRect(
            x: appKitSel.minX - pad,
            y: appKitSel.minY - pad,
            width: appKitSel.width + pad * 2,
            height: appKitSel.height + pad + topSpace
        )
        borderPanel?.setFrame(borderFrame, display: false)
        let inside = borderFrame.maxY > screen.visibleFrame.maxY
        if borderView?.pinPillInsideTop != inside { borderView?.pinPillInsideTop = inside }
        let barSz = LongShotControlBarView.barSize
        let barX = min(max(screen.frame.minX + 8, appKitSel.maxX - barSz.width), screen.frame.maxX - barSz.width - 8)
        let belowY = appKitSel.minY - barSz.height - 10
        let aboveY = borderFrame.maxY + 8
        let barY = (belowY >= screen.visibleFrame.minY + 6)
            ? belowY
            : (aboveY + barSz.height <= screen.visibleFrame.maxY ? aboveY : screen.visibleFrame.minY + 12)
        controlPanel?.setFrameOrigin(NSPoint(x: round(barX), y: round(barY)))
        layoutPreviewPanel(beside: appKitSel, on: screen, axis: captureAxis)
        previewSelection()
    }

    /// 纵向时预览放在选区左右两侧、与选区同高；横向时放在选区上方或下方、与选区同宽。
    /// 预览面板不进入采集画面（自己的窗口已排除在外），但仍尽量不压住选区和操作栏
    private func layoutPreviewPanel(beside sel: CGRect, on screen: NSScreen, axis: ScrollStitchAxis) {
        guard let panel = previewPanel, let view = previewView else { return }
        let vis = screen.visibleFrame
        let bar = controlPanel?.frame ?? .zero
        var frame: NSRect
        if axis == .vertical {
            let w = min(320, max(220, round(sel.width * 0.45)))
            let h = min(vis.height - 20, max(260, sel.height))
            let rightX = sel.maxX + 12, leftX = sel.minX - w - 12
            let x = rightX + w + 8 <= screen.frame.maxX ? rightX : (leftX >= screen.frame.minX + 8 ? leftX : screen.frame.maxX - w - 10)
            let y = min(max(vis.minY + 10, sel.maxY - h), vis.maxY - h - 10)
            frame = NSRect(x: round(x), y: round(y), width: w, height: round(h))
        } else {
            let w = min(vis.width - 20, max(320, sel.width)), h: CGFloat = 176
            let x = min(max(vis.minX + 10, sel.minX), vis.maxX - w - 10)
            let above = sel.maxY + LongShotBorderView.topBadgeSpace + 8
            let candidates = [above, bar.minY - h - 8, sel.minY - h - 10]
            let y = candidates.first { $0 >= vis.minY + 6 && $0 + h <= vis.maxY - 6 && !NSRect(x: x, y: $0, width: w, height: h).intersects(bar) }
                ?? (vis.minY + 10)
            frame = NSRect(x: round(x), y: round(y), width: round(w), height: h)
        }
        if view.axis == axis, panel.frame.size == frame.size, previewSize.crossPx > 0 {
            panel.setFrameOrigin(frame.origin)
            return
        }
        panel.setFrame(frame, display: false)
        panel.contentView?.frame = NSRect(origin: .zero, size: frame.size)
        view.frame = NSRect(origin: .zero, size: frame.size)
        (panel.contentView as? SurfaceRefreshable)?.refreshSurfaceAppearance()
        view.axis = axis
        let backing = max(1, screen.backingScaleFactor), area = view.imageArea
        let crossPt = axis == .vertical ? area.width : area.height, longPt = axis == .vertical ? area.height : area.width
        previewSize = (Int((crossPt * backing).rounded(.down)), Int((longPt * backing).rounded(.down)))
        view.needsDisplay = true
    }

    private func makeLongShotPanel(frame: NSRect, ignoresMouse: Bool) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.animationBehavior = .none; p.isFloatingPanel = true
        p.level = .statusBar; p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear
        p.hasShadow = !ignoresMouse; p.ignoresMouseEvents = ignoresMouse
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)
        return p
    }
}
