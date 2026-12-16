import AppKit
import CoreGraphics
import Foundation
import MSnipCore

// MARK: - 选区原位二维码悬浮结果胶囊

/// 截图选区命中二维码 / 条形码后展示的原位极简瓷白微胶囊（每张码独立贴于其中心正上方）
final class OverlayQRBannerView: GlassOverlayBarView {
    var item: DetectedBarcode? {
        didSet { rebuildLayout() }
    }
    /// 同屏存在多个同域名不同路径的链接时，在域名后追加末段路径便于区分
    var disambiguateHost: Bool = false {
        didSet { if oldValue != disambiguateHost { rebuildLayout() } }
    }

    var onCopy: ((ParsedBarcodePayload) -> Void)?
    var onOpen: ((ParsedBarcodePayload, URL) -> Void)?
    var onDismiss: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private enum HitKind: Equatable {
        case primary
        case copy
        case dismiss
    }

    private struct HitSlot {
        let rect: CGRect
        let kind: HitKind
        let tooltip: String
    }

    private var slots: [HitSlot] = []
    private var hoveredKind: HitKind?
    private var activeParsed: ParsedBarcodePayload?
    private var activeChipText: String = ""
    private var iconRect: CGRect = .zero
    private var titleRect: CGRect = .zero
    private var trailingGlyphRect: CGRect = .zero
    private var dividerX: CGFloat?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    static let barHeight: CGFloat = 24

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 148, height: Self.barHeight), cornerRadius: Self.barHeight * 0.5)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = MSnipUITheme.rgba(0x0A1429FF).cgColor
        layer?.shadowOpacity = 0.16
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: 2)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override var isHidden: Bool {
        didSet { if isHidden { clearHover() } }
    }

    private func rebuildLayout() {
        slots.removeAll()
        hoveredKind = nil
        dividerX = nil
        guard let item else {
            activeParsed = nil
            activeChipText = ""
            needsDisplay = true
            return
        }
        let parsed = ParsedBarcodePayload.parse(item.payload)
        activeParsed = parsed

        let h = Self.barHeight
        let pillH: CGFloat = 18
        let pillY = round((h - pillH) * 0.5)
        var x: CGFloat = 3

        // 参照 Apple Live Text 极简气泡：整块主芯片即直达动作（链接点击打开、Wi-Fi/文本点击复制），完整内容悬停展示
        let titleFont = NSFont.systemFont(ofSize: 11.0, weight: .medium)
        let chipText = chipDisplayTitle(for: parsed, font: titleFont)
        activeChipText = chipText
        let measuredTitleW = ceil(GeekTheme.measureTextWidth(chipText, font: titleFont))
        let titleW = min(108, max(36, measuredTitleW + 1))

        let hasOpen = (parsed.openActionLabel != nil && parsed.openableURL != nil)
        let chipStartX = x
        iconRect = CGRect(x: chipStartX + 5, y: round((h - 12) * 0.5), width: 12, height: 12)
        titleRect = CGRect(x: chipStartX + 20, y: 0, width: titleW, height: h)
        trailingGlyphRect = CGRect(x: titleRect.maxX + 3, y: round((h - 10) * 0.5), width: 10, height: 10)
        let primaryRect = CGRect(x: chipStartX, y: pillY, width: trailingGlyphRect.maxX - chipStartX + 6, height: pillH)
        let primaryTip = hasOpen
            ? "\(parsed.openActionLabel ?? L("打开")) · \(parsed.detailText)"
            : "\(parsed.primaryCopyLabel) · \(parsed.detailText)"
        slots.append(HitSlot(rect: primaryRect, kind: .primary, tooltip: primaryTip))
        x = primaryRect.maxX + 3

        dividerX = x + 0.5
        x += 4

        if hasOpen {
            let cr = CGRect(x: x, y: pillY, width: 18, height: pillH)
            slots.append(HitSlot(rect: cr, kind: .copy, tooltip: "\(parsed.primaryCopyLabel) · \(parsed.primaryCopyValue)"))
            x += 19
        }

        let dismissRect = CGRect(x: x, y: pillY, width: 16, height: pillH)
        slots.append(HitSlot(rect: dismissRect, kind: .dismiss, tooltip: L("暂时隐藏二维码提示")))
        x += 20

        let totalW = round(x)
        if abs(frame.width - totalW) > 0.5 {
            setFrameSize(NSSize(width: totalW, height: Self.barHeight))
        }
        needsDisplay = true
    }

    /// 气泡主标签精简文案：短链接显示域名+路径；长链接优先只展示域名（多码同域名不同路径时补末段区分）；Wi-Fi 仅显示网络名避免密码露在屏幕上
    private func chipDisplayTitle(for parsed: ParsedBarcodePayload, font: NSFont) -> String {
        switch parsed {
        case .url(let url, _, _):
            let host = url.host ?? ""
            let path = (url.path == "/" || url.path.isEmpty) ? "" : url.path
            let full = host + path
            if GeekTheme.measureTextWidth(full, font: font) <= 92 { return full }
            if disambiguateHost, !host.isEmpty {
                let last = url.lastPathComponent
                if !last.isEmpty && last != "/" { return "\(host)/\(last)" }
            }
            return host.isEmpty ? full : host
        case .wifi(let ssid, _, _, _, _):
            return ssid
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .text(let s):
            return s.replacingOccurrences(of: "\n", with: " ")
        }
    }

    static func compactDisplayTitle(for parsed: ParsedBarcodePayload) -> String {
        switch parsed {
        case .url(let url, _, _):
            let host = url.host ?? ""
            let path = (url.path == "/" || url.path.isEmpty) ? "" : url.path
            return host + path
        case .wifi(let ssid, let pass, _, _, _):
            if let pass { return "\(ssid) · \(pass)" }
            return ssid
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .text(let s):
            return s.replacingOccurrences(of: "\n", with: " ")
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        let hit = slots.first(where: { $0.rect.contains(p) })
        let next = hit?.kind
        let wasHovering = (hoveredKind != nil)
        let isHovering = (next != nil)
        if isHovering { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hoveredKind != next {
            hoveredKind = next
            needsDisplay = true
        }
        if wasHovering != isHovering { onHoverChanged?(isHovering) }
        if let hit, !hit.tooltip.isEmpty {
            FloatingTooltipHUD.show(hit.tooltip, anchorRectInView: hit.rect, of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredKind != nil {
            hoveredKind = nil
            needsDisplay = true
            onHoverChanged?(false)
        }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        guard let hit = slots.first(where: { $0.rect.contains(p) }) else { return }
        switch hit.kind {
        case .primary:
            guard let parsed = activeParsed else { return }
            if let url = parsed.openableURL { onOpen?(parsed, url) } else { onCopy?(parsed) }
        case .copy:
            if let parsed = activeParsed { onCopy?(parsed) }
        case .dismiss:
            onDismiss?()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let parsed = activeParsed else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: Self.barHeight * 0.5)
        }

        let hasOpen = (parsed.openableURL != nil && parsed.openActionLabel != nil)

        for slot in slots {
            let hov = (hoveredKind == slot.kind)
            switch slot.kind {
            case .primary:
                let tintAlpha: CGFloat = hov ? (isDark ? 0.28 : 0.17) : (isDark ? 0.15 : 0.09)
                ctx.saveGState()
                ctx.fillRoundedRect(slot.rect, radius: slot.rect.height * 0.5, color: MSnipUITheme.accent.withAlphaComponent(tintAlpha).cgColor)
                ctx.restoreGState()

                ToolbarView.drawToolbarIcon(parsed.symbolName, in: iconRect, baseSize: 10.6, alpha: 0.96, tint: MSnipUITheme.accent)
                let payloadText = activeChipText as NSString
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = hasOpen ? .byTruncatingMiddle : .byTruncatingTail
                let titleAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.0, weight: .medium),
                    .foregroundColor: MSnipUITheme.inkPrimary,
                    .paragraphStyle: para
                ]
                let tSz = payloadText.size(withAttributes: titleAttrs)
                let ty = round(titleRect.midY - tSz.height * 0.5)
                payloadText.draw(in: CGRect(x: titleRect.minX, y: ty, width: titleRect.width, height: ceil(tSz.height) + 1), withAttributes: titleAttrs)

                let cueSymbol = hasOpen ? "arrow.up.right" : "doc.on.doc"
                let cueTint = hasOpen ? MSnipUITheme.accent : MSnipUITheme.inkSecondary
                ToolbarView.drawToolbarIcon(cueSymbol, in: trailingGlyphRect, baseSize: hasOpen ? 8.2 : 9.0, alpha: hov ? 0.98 : 0.78, tint: cueTint)
            case .copy:
                if hov {
                    ctx.saveGState()
                    ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
                    ctx.fillEllipse(in: slot.rect)
                    ctx.restoreGState()
                }
                ToolbarView.drawToolbarIcon("doc.on.doc", in: slot.rect, baseSize: 9.8, alpha: hov ? 0.96 : 0.72, tint: MSnipUITheme.inkPrimary)
            case .dismiss:
                if hov {
                    ctx.saveGState()
                    ctx.setFillColor(MSnipUITheme.subtleFill.cgColor)
                    ctx.fillEllipse(in: CGRect(x: slot.rect.midX - 8, y: slot.rect.midY - 8, width: 16, height: 16))
                    ctx.restoreGState()
                }
                ToolbarView.drawToolbarIcon("xmark", in: slot.rect, baseSize: 8.4, alpha: hov ? 0.92 : 0.48, tint: MSnipUITheme.inkSecondary)
            }
        }

        if let dx = dividerX {
            ctx.saveGState()
            ctx.setFillColor((isDark ? MSnipUITheme.rgba(0xFFFFFF24) : MSnipUITheme.rgba(0x0000001A)).cgColor)
            ctx.fill(CGRect(x: dx, y: round((Self.barHeight - 10) * 0.5), width: 1, height: 10))
            ctx.restoreGState()
        }
    }
}

// MARK: - 截图右侧快捷水印悬浮控制面板

/// 紧贴选区右侧水印圆钮的紧凑浮层（关 / 角标 / 平铺 + 日期 + 实时文案输入框 + 大小/透明度双滑块）
final class OverlayWatermarkPanelView: GlassOverlayBarView, NSTextFieldDelegate {
    var activeStyle: CollageWatermarkStyle = .none { didSet { if oldValue != activeStyle { needsDisplay = true } } }
    var textValue: String = "" {
        didSet {
            if textField.stringValue != textValue { textField.stringValue = textValue }
        }
    }
    var sizeScaleValue: CGFloat = CaptureWatermarkConfig.defaultSizeScale {
        didSet {
            let clamped = CaptureWatermarkConfig.clampedSizeScale(sizeScaleValue)
            if abs(sizeScaleValue - clamped) > 0.0001 { sizeScaleValue = clamped; return }
            needsDisplay = true
        }
    }
    var opacityValue: CGFloat = CaptureWatermarkConfig.defaultOpacity {
        didSet {
            let clamped = CaptureWatermarkConfig.clampedOpacity(opacityValue)
            if abs(opacityValue - clamped) > 0.0001 { opacityValue = clamped; return }
            needsDisplay = true
        }
    }
    var includeDate: Bool = false { didSet { if oldValue != includeDate { needsDisplay = true } } }

    var onStyleChanged: ((CollageWatermarkStyle) -> Void)?
    var onTextChanged: ((String) -> Void)?
    var onSizeScaleChanged: ((CGFloat) -> Void)?
    var onOpacityChanged: ((CGFloat) -> Void)?
    var onIncludeDateChanged: ((Bool) -> Void)?
    var onRequestClose: (() -> Void)?

    static let panelSize = NSSize(width: 218, height: 98)
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private enum SliderKind { case size, opacity }

    private let textField = NSTextField()
    private var modeRects: [(CollageWatermarkStyle, CGRect, String)] = []
    private var dateRect: CGRect = .zero
    private var inputWellRect: CGRect = .zero
    private var sizeSliderHitRect: CGRect = .zero
    private var opacitySliderHitRect: CGRect = .zero
    private let trackMinX: CGFloat = 31
    private let trackMaxX: CGFloat = 158

    private var hoveredMode: CollageWatermarkStyle?
    private var hoveredDate = false
    private var hoveredSlider: SliderKind?
    private var draggingSlider: SliderKind?
    private var sizeScrollRemainder: CGFloat = 0

    var isEditingInput: Bool { !isHidden && fieldHasFocus }

    /// 输入框（含编辑中的字段编辑器）是否持有焦点，不管面板是否隐藏：隐藏时要靠它交还焦点
    private var fieldHasFocus: Bool {
        guard let fr = window?.firstResponder as? NSView else { return false }
        return fr === textField || fr.isDescendant(of: textField)
    }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.panelSize), cornerRadius: 9.0)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = MSnipUITheme.rgba(0x0A1429FF).cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 8
        layer?.shadowOffset = CGSize(width: 0, height: 3)

        setupLayoutGeometry()
        setupTextField()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    private func setupLayoutGeometry() {
        let segY: CGFloat = 6
        let segH: CGFloat = 20
        modeRects = [
            (.none,   CGRect(x: 7,   y: segY, width: 35, height: segH), L("关")),
            (.corner, CGRect(x: 44,  y: segY, width: 51, height: segH), L("角标")),
            (.tiled,  CGRect(x: 97,  y: segY, width: 51, height: segH), L("平铺"))
        ]
        dateRect = CGRect(x: 155, y: segY, width: 56, height: segH)
        inputWellRect = CGRect(x: 7, y: 31, width: Self.panelSize.width - 14, height: 22)
        sizeSliderHitRect = CGRect(x: 6, y: 56, width: 162, height: 18)
        opacitySliderHitRect = CGRect(x: 6, y: 76, width: 162, height: 18)
    }

    private func setupTextField() {
        // 无框透明输入控件嵌入自绘圆角凹槽中，消除暗黑模式下系统默认 NSTextField 浅灰生硬方框的割裂感
        textField.frame = NSRect(x: inputWellRect.minX + 7, y: inputWellRect.minY + 3.5, width: inputWellRect.width - 14, height: 15)
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.backgroundColor = .clear
        textField.focusRingType = .none
        textField.font = .systemFont(ofSize: 11.5)
        textField.textColor = MSnipUITheme.inkPrimary
        textField.maximumNumberOfLines = 1
        textField.usesSingleLineMode = true
        textField.cell?.isScrollable = true
        textField.delegate = self
        refreshInputPlaceholderStyle()
        addSubview(textField)
    }

    private func refreshInputPlaceholderStyle() {
        textField.textColor = MSnipUITheme.inkPrimary
        textField.placeholderAttributedString = NSAttributedString(
            string: L("输入水印文字（默认 Peekly）"),
            attributes: [
                .font: NSFont.systemFont(ofSize: 11.5),
                .foregroundColor: MSnipUITheme.inkMuted
            ]
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshInputPlaceholderStyle()
        needsDisplay = true
    }

    func endTextEditingIfNeeded() {
        if fieldHasFocus, let parent = superview {
            window?.makeFirstResponder(parent)
            needsDisplay = true
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                clearHover()
                endTextEditingIfNeeded()
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        guard draggingSlider == nil else { return }
        if inputWellRect.contains(p) {
            NSCursor.iBeam.set()
            clearNonTextHover()
            return
        }
        let nextMode = modeRects.first(where: { $0.1.contains(p) })?.0
        let nextDate = (nextMode == nil) && dateRect.contains(p)
        let nextSlider: SliderKind? = {
            guard nextMode == nil && !nextDate else { return nil }
            if sizeSliderHitRect.contains(p) { return .size }
            if opacitySliderHitRect.contains(p) { return .opacity }
            return nil
        }()

        if nextMode != nil || nextDate || nextSlider != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hoveredMode != nextMode || hoveredDate != nextDate || hoveredSlider != nextSlider {
            hoveredMode = nextMode; hoveredDate = nextDate; hoveredSlider = nextSlider
            needsDisplay = true
        }
        if nextDate {
            FloatingTooltipHUD.show(L("在水印文案末尾自动附加今天日期"), anchorRectInView: dateRect, of: self)
        } else if nextSlider == .size {
            FloatingTooltipHUD.show(L("拖拽或滚轮调节水印大小（1–100）"), anchorRectInView: sizeSliderHitRect, of: self)
        } else if nextSlider == .opacity {
            FloatingTooltipHUD.show(L("拖拽或滚轮调节水印透明度"), anchorRectInView: opacitySliderHitRect, of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    private func clearNonTextHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredMode != nil || hoveredDate || hoveredSlider != nil {
            hoveredMode = nil; hoveredDate = false; hoveredSlider = nil
            needsDisplay = true
        }
    }

    func clearHover() { clearNonTextHover() }
    override func mouseExited(with event: NSEvent) { clearHover() }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover() }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        if inputWellRect.contains(p) {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
            window?.makeFirstResponder(textField)
            needsDisplay = true
            return
        }
        endTextEditingIfNeeded()
        if let hitMode = modeRects.first(where: { $0.1.contains(p) })?.0 {
            activeStyle = hitMode
            onStyleChanged?(hitMode)
            return
        }
        if dateRect.contains(p) {
            includeDate.toggle()
            onIncludeDateChanged?(includeDate)
            return
        }
        if sizeSliderHitRect.contains(p) {
            draggingSlider = .size
            updateSlider(.size, atX: p.x)
        } else if opacitySliderHitRect.contains(p) {
            draggingSlider = .opacity
            updateSlider(.opacity, atX: p.x)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let kind = draggingSlider else { return }
        updateSlider(kind, atX: convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) { draggingSlider = nil }

    override func scrollWheel(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if p.y >= opacitySliderHitRect.minY {
            let delta = event.hasPreciseScrollingDeltas ? (-event.scrollingDeltaY * 0.004) : (event.scrollingDeltaY > 0 ? 0.05 : -0.05)
            guard abs(delta) > 0.0005 else { return }
            let next = CaptureWatermarkConfig.clampedOpacity(opacityValue + delta)
            opacityValue = next
            onOpacityChanged?(next)
        } else {
            let levelDelta: CGFloat = event.hasPreciseScrollingDeltas
                ? (-event.scrollingDeltaY * 0.35)
                : (event.scrollingDeltaY > 0 ? 3.0 : (event.scrollingDeltaY < 0 ? -3.0 : 0))
            guard abs(levelDelta) > 0.001 else { return }
            sizeScrollRemainder += levelDelta
            let step = Int(sizeScrollRemainder.rounded(.towardZero))
            guard step != 0 else { return }
            sizeScrollRemainder -= CGFloat(step)
            let curLevel = CaptureWatermarkConfig.sizeLevel(forScale: sizeScaleValue)
            let nextLevel = CaptureWatermarkConfig.clampedSizeLevel(curLevel + step)
            let nextScale = CaptureWatermarkConfig.sizeScale(forLevel: nextLevel)
            sizeScaleValue = nextScale
            onSizeScaleChanged?(nextScale)
        }
    }

    private func updateSlider(_ kind: SliderKind, atX x: CGFloat) {
        let span = max(1, trackMaxX - trackMinX)
        let ratio = min(1.0, max(0.0, (x - trackMinX) / span))
        switch kind {
        case .size:
            let levelSpan = CaptureWatermarkConfig.maxSizeLevel - CaptureWatermarkConfig.minSizeLevel
            let level = CaptureWatermarkConfig.minSizeLevel + Int((ratio * CGFloat(levelSpan)).rounded())
            let next = CaptureWatermarkConfig.sizeScale(forLevel: level)
            sizeScaleValue = next
            onSizeScaleChanged?(next)
        case .opacity:
            let next = CaptureWatermarkConfig.minOpacity + ratio * (CaptureWatermarkConfig.maxOpacity - CaptureWatermarkConfig.minOpacity)
            opacityValue = next
            onOpacityChanged?(next)
        }
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidBeginEditing(_ obj: Notification) { needsDisplay = true }
    func controlTextDidEndEditing(_ obj: Notification) { needsDisplay = true }

    func controlTextDidChange(_ obj: Notification) {
        onTextChanged?(textField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endTextEditingIfNeeded()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endTextEditingIfNeeded()
            onRequestClose?()
            return true
        }
        return false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 9.0)
        }

        let segFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        // 1) 模式三段胶囊（关 / 角标 / 平铺；「关」选中时用中性深灰而非高亮蓝，与开启态一目了然区分）
        let offSelectedFill = MSnipUITheme.rgba(0x5C697DFF)
        for (style, rect, label) in modeRects {
            let active = (activeStyle == style)
            let hov = (hoveredMode == style)
            let fill: NSColor = active
                ? (style == .none ? offSelectedFill : MSnipUITheme.accent)
                : (hov ? MSnipUITheme.subtleFill : MSnipUITheme.sidebarBg)
            ctx.saveGState()
            ctx.fillRoundedRect(rect, radius: 5.5, color: fill.cgColor)
            ctx.restoreGState()
            GeekTheme.drawText(label, in: rect, font: segFont, color: active ? .white : MSnipUITheme.inkPrimary, align: .center)
        }

        // 2) 「加日期」切换胶囊
        ctx.saveGState()
        let dateFill: NSColor = includeDate
            ? MSnipUITheme.accent.withAlphaComponent(0.16)
            : (hoveredDate ? MSnipUITheme.subtleFill : MSnipUITheme.sidebarBg)
        ctx.fillRoundedRect(dateRect, radius: 5.5, color: dateFill.cgColor)
        if includeDate {
            ctx.strokeRoundedRect(dateRect.insetBy(dx: 0.5, dy: 0.5), radius: 5.5, color: MSnipUITheme.accent.withAlphaComponent(0.65).cgColor, lineWidth: 1.0)
        }
        ctx.restoreGState()
        GeekTheme.drawText(
            L("加日期"),
            in: dateRect,
            font: .systemFont(ofSize: 10.5, weight: includeDate ? .semibold : .medium),
            color: includeDate ? MSnipUITheme.accent : MSnipUITheme.inkSecondary,
            align: .center
        )

        // 2.5) 深浅统一的圆角输入凹槽（聚焦时带柔和蓝色焦点环）
        let focused = isEditingInput
        let wellRect = inputWellRect.insetBy(dx: 0.5, dy: 0.5)
        ctx.saveGState()
        if focused {
            ctx.strokeRoundedRect(wellRect, radius: 6.0, color: MSnipUITheme.accent.withAlphaComponent(0.20).cgColor, lineWidth: 3.0)
        }
        ctx.drawRoundedRect(
            wellRect, radius: 6.0,
            fill: MSnipUITheme.inputWellBg.cgColor,
            stroke: (focused ? MSnipUITheme.accent.withAlphaComponent(0.85) : MSnipUITheme.borderStrong).cgColor,
            lineWidth: focused ? 1.2 : 0.9
        )
        ctx.restoreGState()

        // 3) 大小（1–100）与透明度（15%–100%）双微滑块
        let sizeLevel = CaptureWatermarkConfig.sizeLevel(forScale: sizeScaleValue)
        let sizeNorm = CGFloat(sizeLevel - CaptureWatermarkConfig.minSizeLevel)
            / CGFloat(max(1, CaptureWatermarkConfig.maxSizeLevel - CaptureWatermarkConfig.minSizeLevel))
        drawCompactSliderRow(
            ctx: ctx, cy: 65, symbol: "textformat.size",
            norm: sizeNorm,
            label: "\(sizeLevel)",
            highlighted: draggingSlider == .size || hoveredSlider == .size
        )
        let opNorm = (opacityValue - CaptureWatermarkConfig.minOpacity)
            / max(0.001, CaptureWatermarkConfig.maxOpacity - CaptureWatermarkConfig.minOpacity)
        drawCompactSliderRow(
            ctx: ctx, cy: 85, symbol: "circle.lefthalf.filled",
            norm: opNorm,
            label: "\(Int((opacityValue * 100).rounded()))%",
            highlighted: draggingSlider == .opacity || hoveredSlider == .opacity
        )
    }

    private func drawCompactSliderRow(
        ctx: CGContext,
        cy: CGFloat,
        symbol: String,
        norm: CGFloat,
        label: String,
        highlighted: Bool
    ) {
        ToolbarView.drawToolbarIcon(symbol, in: CGRect(x: 8, y: cy - 7, width: 14, height: 14), baseSize: 10.5, alpha: 0.78, tint: MSnipUITheme.inkSecondary)

        let trackH: CGFloat = 4.0
        let trackW = trackMaxX - trackMinX
        let trackRect = CGRect(x: trackMinX, y: round(cy - trackH * 0.5), width: trackW, height: trackH)
        let fillW = max(0, min(trackW, trackW * norm))

        ctx.saveGState()
        ctx.drawRoundedRect(trackRect, radius: 2.0, fill: MSnipUITheme.sidebarBg.cgColor, stroke: MSnipUITheme.borderHairline.cgColor, lineWidth: 0.8)
        if fillW > 1.0 {
            ctx.fillRoundedRect(CGRect(x: trackMinX, y: trackRect.minY, width: fillW, height: trackH), radius: 2.0, color: MSnipUITheme.accent.cgColor)
        }
        let thumbR: CGFloat = highlighted ? 5.6 : 4.8
        let thumbX = trackMinX + fillW
        let thumbRect = CGRect(x: thumbX - thumbR, y: cy - thumbR, width: thumbR * 2, height: thumbR * 2)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.0), blur: 2.5, color: MSnipUITheme.rgba(0x00000033).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: thumbRect)
        ctx.restoreGState()
        ctx.setStrokeColor(MSnipUITheme.accent.cgColor)
        ctx.setLineWidth(1.6)
        ctx.strokeEllipse(in: thumbRect.insetBy(dx: 0.5, dy: 0.5))

        // 右对齐读数并预留足量净空（滑块在 100 / 100% 最右端时仍与文字保持 ≥ 8pt 间距，绝不遮挡）
        let labelX = trackMaxX + 15
        GeekTheme.drawText(
            label,
            in: CGRect(x: labelX, y: cy - 8, width: Self.panelSize.width - labelX - 7, height: 16),
            font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            color: activeStyle != .none ? MSnipUITheme.accent : MSnipUITheme.inkSecondary,
            align: .right
        )
        ctx.restoreGState()
    }
}
