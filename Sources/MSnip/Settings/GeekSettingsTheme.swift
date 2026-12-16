import AppKit
import CoreGraphics
import CoreText
import Foundation
import MSnipCore

/// 设置中心双模动态设计令牌（暗黑 Carbon Dark / 明亮 Daylight Porcelain，随外观实时零闪烁切换）
enum GeekTheme {
    @MainActor static var currentMode: AppAppearanceMode = .dark
    @MainActor static var currentSurfaceStyle: AppSurfaceStyle = .classic {
        didSet { syncEffectiveGlassFlag() }
    }
    nonisolated(unsafe) static var _effectiveSurfaceStyle: AppSurfaceStyle = .classic
    static var _effectiveGlassActive: Bool { _effectiveSurfaceStyle != .classic }

    @MainActor static var effectiveSurfaceStyle: AppSurfaceStyle {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? .classic : currentSurfaceStyle
    }
    @MainActor static var usesGlassSurface: Bool { effectiveSurfaceStyle != .classic }
    @MainActor static func syncEffectiveGlassFlag() { _effectiveSurfaceStyle = effectiveSurfaceStyle }

    @MainActor static var isDark: Bool {
        switch currentMode {
        case .dark:   return true
        case .light:  return false
        case .system: return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    @MainActor static var windowAppearance: NSAppearance? {
        switch currentMode {
        case .dark:   return NSAppearance(named: .darkAqua)
        case .light:  return NSAppearance(named: .aqua)
        case .system: return nil
        }
    }

    @MainActor static var popoverAppearance: NSAppearance? {
        NSAppearance(named: isDark ? .darkAqua : .aqua)
    }

    static func resolvedCGColor(_ color: NSColor, for view: NSView) -> CGColor {
        var resolved = color.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }

    /// 紧凑动态色表（classicDark, classicLight, frostedDark, frostedLight, liquidDark, liquidLight；0 表示沿用上一档）
    private static let palette: [NSColor] = {
        let s: [UInt32] = [
            0x111317FF, 0xF3F5F9FF, 0, 0, 0, 0,                                     //  0 windowBg
            0x15181EFF, 0xFAFBFDFF, 0xFFFFFF11, 0xFFFFFF70, 0xFFFFFF0A, 0xFFFFFF38, //  1 barBg
            0x1B1F26FF, 0xFFFFFFFF, 0xFFFFFF1A, 0xFFFFFF94, 0xFFFFFF14, 0xFFFFFF70, //  2 cardBg
            0x252A34FF, 0xFBFCFEFF, 0xFFFFFF21, 0xFFFFFFB2, 0xFFFFFF1C, 0xFFFFFF94, //  3 controlBg
            0x303744FF, 0xEFF2F8FF, 0xFFFFFF33, 0xFFFFFFDB, 0xFFFFFF2E, 0xFFFFFFC2, //  4 controlHover
            0x13161BFF, 0xEEF1F6FF, 0x0000003D, 0x00000013, 0x0000002E, 0x0000000F, //  5 segTrackBg
            0x313846FF, 0xFFFFFFFF, 0xFFFFFF38, 0xFFFFFFE0, 0xFFFFFF40, 0xFFFFFFEB, //  6 segActiveBg
            0x2C323DFF, 0xD8DEE7FF, 0, 0, 0, 0,                                     //  7 switchOffBg
            0x13161BFF, 0xF5F7FAFF, 0x0000003D, 0xFFFFFFA8, 0x0000002E, 0xFFFFFF8A, //  8 inputBg
            0xFFFFFF0B, 0x00000009, 0, 0, 0, 0,                                     //  9 hoverSoft
            0xFFFFFF0E, 0x0000000C, 0, 0, 0, 0,                                     // 10 pillSubtle
            0xFFFFFF29, 0x0000002E, 0, 0, 0, 0,                                     // 11 inactiveDot
            0xFFFFFF14, 0x0F1A2E18, 0xFFFFFF28, 0x0F1A2E1D, 0xFFFFFF38, 0x0F1A2E22, // 12 border
            0xFFFFFF29, 0x0F1A2E2A, 0xFFFFFF3D, 0x0F1A2E2E, 0xFFFFFF4C, 0x0F1A2E32, // 13 borderStrong
            0xFFFFFF0F, 0x0F1A2E11, 0xFFFFFF20, 0x0F1A2E17, 0xFFFFFF24, 0x0F1A2E1A, // 14 divider
            0x0000004C, 0x0F1A2E17, 0, 0, 0, 0,                                     // 15 softShadow
            0xF2F5FAFF, 0x141923FF, 0xFAFAFAFF, 0x0F141FFF, 0, 0,                   // 16 inkPrimary
            0x9FABBFFF, 0x515B6DFF, 0xCCCCCCF5, 0x293347E6, 0, 0,                   // 17 inkSecondary
            0x717D91FF, 0x798395FF, 0xA8A8A8EB, 0x47546BD1, 0, 0,                   // 18 inkMuted
            0x4F90FFFF, 0x0C6EF3FF, 0, 0, 0, 0,                                     // 19 accent
            0x4F90FF29, 0x0C6EF321, 0, 0, 0, 0,                                     // 20 accentSoft
            0x34D399FF, 0x0D9468FF, 0, 0, 0, 0,                                     // 21 emerald
            0x34D39926, 0x0D94681F, 0, 0, 0, 0,                                     // 22 emeraldSoft
            0xF59E0BFF, 0xD87706FF, 0, 0, 0, 0,                                     // 23 amber
            0xF87171FF, 0xDC2626FF, 0, 0, 0, 0                                      // 24 danger
        ]
        return stride(from: 0, to: s.count, by: 6).map { i in
            let d = MSnipUITheme.rgba(s[i]), l = MSnipUITheme.rgba(s[i + 1])
            let gd = s[i + 2] != 0 ? MSnipUITheme.rgba(s[i + 2]) : d, gl = s[i + 3] != 0 ? MSnipUITheme.rgba(s[i + 3]) : l
            let ld = s[i + 4] != 0 ? MSnipUITheme.rgba(s[i + 4]) : gd, ll = s[i + 5] != 0 ? MSnipUITheme.rgba(s[i + 5]) : gl
            return NSColor(name: nil) { app in
                let dark = app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                switch _effectiveSurfaceStyle {
                case .classic: return dark ? d : l; case .frosted: return dark ? gd : gl; case .liquidGlass: return dark ? ld : ll
                }
            }
        }
    }()

    static var windowBg: NSColor { palette[0] };      static var barBg: NSColor { palette[1] };        static var cardBg: NSColor { palette[2] }
    static var controlBg: NSColor { palette[3] };     static var controlHover: NSColor { palette[4] }; static var segTrackBg: NSColor { palette[5] }
    static var segActiveBg: NSColor { palette[6] };   static var switchOffBg: NSColor { palette[7] };  static var inputBg: NSColor { palette[8] }
    static var hoverSoft: NSColor { palette[9] };     static var pillSubtle: NSColor { palette[10] };  static var inactiveDot: NSColor { palette[11] }
    static var border: NSColor { palette[12] };       static var borderStrong: NSColor { palette[13] };static var divider: NSColor { palette[14] }
    static var softShadow: NSColor { palette[15] };   static var inkPrimary: NSColor { palette[16] };  static var inkSecondary: NSColor { palette[17] }
    static var inkMuted: NSColor { palette[18] };     static var accent: NSColor { palette[19] };      static var accentSoft: NSColor { palette[20] }
    static var emerald: NSColor { palette[21] };      static var emeraldSoft: NSColor { palette[22] }; static var amber: NSColor { palette[23] }
    static var danger: NSColor { palette[24] }
}

class GeekFlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 自动响应深浅外观变化的图层背景/描边容器（消除切换主题时的静态 CGColor 残留）
final class GeekSurfaceView: GeekFlippedView, SurfaceRefreshable {
    var fillColor: NSColor? { didSet { syncLayerColors() } }
    var borderColor: NSColor? { didSet { syncLayerColors() } }

    init(frame: NSRect, fill: NSColor? = nil, border: NSColor? = nil, cornerRadius: CGFloat = 0, borderWidth: CGFloat = 0, masksToBounds: Bool = false) {
        self.fillColor = fill
        self.borderColor = border
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = borderWidth
        layer?.masksToBounds = masksToBounds
        syncLayerColors()
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncLayerColors()
    }
    func refreshSurfaceAppearance() { syncLayerColors() }

    private func syncLayerColors() {
        layer?.backgroundColor = fillColor.map { GeekTheme.resolvedCGColor($0, for: self) }
        layer?.borderColor = borderColor.map { GeekTheme.resolvedCGColor($0, for: self) }
    }
}

final class GeekHoverRowView: NSView {
    /// 同一时间只高亮一行。列表滚动时光标下的行换了，系统常常不给旧行发 mouseExited，
    /// 只靠进出事件会留下好几行灰底
    private static weak var current: GeekHoverRowView?
    private var hovered = false {
        didSet {
            guard oldValue != hovered else { return }
            needsDisplay = true
            if hovered {
                if let prev = Self.current, prev !== self { prev.hovered = false }
                Self.current = self
            } else if Self.current === self {
                Self.current = nil
            }
        }
    }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
        // 滚动后可见区域变了会走到这里：按光标此刻的位置重新判断，而不是沿用滚动前的状态
        if let win = window {
            hovered = visibleRect.contains(convert(win.mouseLocationOutsideOfEventStream, from: nil))
        } else {
            hovered = false
        }
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(GeekTheme.hoverSoft.cgColor)
        ctx.fill(bounds)
    }
}

final class GeekCardView: NSView, SurfaceRefreshable {
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 11.5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        layer?.masksToBounds = true
        syncLayerColors()
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncLayerColors()
    }
    func refreshSurfaceAppearance() { syncLayerColors() }

    private func syncLayerColors() {
        layer?.backgroundColor = GeekTheme.resolvedCGColor(GeekTheme.cardBg, for: self)
        layer?.borderColor = GeekTheme.resolvedCGColor(GeekTheme.border, for: self)
    }

    @discardableResult @inline(never)
    func addHairline(atY y: CGFloat, insetX: CGFloat = 16) -> GeekSurfaceView {
        let line = GeekSurfaceView(frame: NSRect(x: insetX, y: y, width: bounds.width - insetX * 2, height: 1), fill: GeekTheme.divider)
        line.autoresizingMask = [.width]
        addSubview(line)
        return line
    }
}

final class GeekSettingsWindowPanel: NSWindow {
    var onKeyDownIntercept: ((NSEvent) -> Bool)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown,
           let editor = firstResponder as? NSTextView, editor.isFieldEditor,
           let activeField = editor.delegate as? NSTextField {
            let hit = contentView?.hitTest(event.locationInWindow)
            let activeBox = activeField.superview as? GeekInputBox
            let activeStepper = activeField.superview as? GeekNumericStepper
            let insideActive = hit != nil && (
                hit!.isDescendant(of: activeField)
                || (activeBox != nil && hit!.isDescendant(of: activeBox!))
                || (activeStepper?.isPointInCenterArea(event.locationInWindow) == true)
            )
            if !insideActive {
                makeFirstResponder(nil)
            }
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyDownIntercept?(event) == true { return true }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if onKeyDownIntercept?(event) == true { return }
        super.keyDown(with: event)
    }
}

/// 极客暗色开关拨片（38 × 22，带细腻悬浮与旋钮阴影）
final class GeekToggleSwitch: NSView {
    var isOn: Bool = false { didSet { if oldValue != isOn { needsDisplay = true } } }
    var onToggle: ((Bool) -> Void)?
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(isOn: Bool = false) {
        self.isOn = isOn
        super.init(frame: NSRect(x: 0, y: 0, width: 38, height: 22))
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {
        isOn.toggle()
        onToggle?(isOn)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = CGPath(roundedRect: r, cornerWidth: r.height * 0.5, cornerHeight: r.height * 0.5, transform: nil)
        ctx.saveGState()
        let trackFill: NSColor = isOn ? GeekTheme.accent : (hovered ? GeekTheme.borderStrong : GeekTheme.switchOffBg)
        ctx.setFillColor(trackFill.cgColor)
        ctx.addPath(p); ctx.fillPath()
        ctx.setStrokeColor((isOn ? GeekTheme.accent : GeekTheme.border).cgColor)
        ctx.setLineWidth(1.0); ctx.addPath(p); ctx.strokePath()

        let d: CGFloat = 16
        let kx: CGFloat = isOn ? (bounds.width - d - 3) : 3
        ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2.0, color: MSnipUITheme.rgba(0x00000047).cgColor)
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fillEllipse(in: CGRect(x: kx, y: 3, width: d, height: d))
        ctx.restoreGState()
    }
}

/// 行内点击即可直接录制的立体等宽键帽（支持已绑定、未设置、已自定义高亮与录入态）
final class GeekHotKeyPill: NSView {
    var onClick: (() -> Void)?
    private(set) var text: String = ""
    private(set) var isRecording = false
    private(set) var isUnset = false
    private var isModified = false
    private var conflictSeverity: HotKeyConflictSeverity?
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func configure(
        label: String?,
        recording: Bool,
        modified: Bool = false,
        conflict: HotKeyConflictSeverity? = nil,
        prompt: String = L("按下双键…")
    ) {
        if recording {
            self.text = prompt
            self.isUnset = false
        } else if let label, !label.isEmpty {
            self.text = label
            self.isUnset = false
        } else {
            self.text = L("未设置")
            self.isUnset = true
        }
        self.isRecording = recording
        self.isModified = modified
        self.conflictSeverity = recording ? nil : conflict
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let p = CGPath(roundedRect: r, cornerWidth: 7.0, cornerHeight: 7.0, transform: nil)
        ctx.saveGState()
        let bgFill: NSColor
        let strokeCol: NSColor
        if isRecording {
            bgFill = GeekTheme.accentSoft; strokeCol = GeekTheme.accent
        } else if let sev = conflictSeverity {
            let tint = (sev == .blocking) ? GeekTheme.danger : GeekTheme.amber
            bgFill = hovered ? tint.withAlphaComponent(0.18) : tint.withAlphaComponent(0.10)
            strokeCol = tint.withAlphaComponent(hovered ? 0.85 : 0.62)
        } else {
            bgFill = hovered ? GeekTheme.controlHover : (isUnset ? GeekTheme.hoverSoft : GeekTheme.inputBg)
            strokeCol = hovered ? GeekTheme.borderStrong : (isModified ? GeekTheme.accent.withAlphaComponent(0.42) : GeekTheme.border)
        }
        ctx.setFillColor(bgFill.cgColor)
        ctx.addPath(p); ctx.fillPath()
        ctx.setStrokeColor(strokeCol.cgColor)
        ctx.setLineWidth(isRecording ? 1.5 : 1.0); ctx.addPath(p); ctx.strokePath()

        let font: NSFont = (isRecording || isUnset)
            ? .systemFont(ofSize: 12.0, weight: isRecording ? .semibold : .medium)
            : .monospacedSystemFont(ofSize: 13.5, weight: .semibold)
        let fg: NSColor = isRecording ? GeekTheme.accent : (isUnset ? GeekTheme.inkMuted : GeekTheme.inkPrimary)
        GeekTheme.drawText(text, in: bounds.insetBy(dx: 6, dy: 0), font: font, color: fg, align: .center)
        ctx.restoreGState()
    }
}

// MARK: - 设置页排版辅助与标签工厂

/// 设置中心像素级光学居中排版与 Retina 矢量图标渲染引擎
extension GeekTheme {
    struct SymbolMaskEntry {
        let cg: CGImage
        let pointSize: CGSize
    }

    private final class SymbolMaskBox {
        let entry: SymbolMaskEntry
        init(_ entry: SymbolMaskEntry) { self.entry = entry }
    }

    /// 有界可自动回收的 SF Symbol 遮罩缓存（内存紧张或重窗口关闭时由系统与 `trimSymbolCache` 释放，杜绝永久常驻数十张 CGImage）
    @MainActor private static let symbolCache: NSCache<NSString, SymbolMaskBox> = {
        let c = NSCache<NSString, SymbolMaskBox>()
        c.countLimit = 64
        c.totalCostLimit = 256 * 1024
        return c
    }()

    @MainActor static func trimSymbolCache() {
        symbolCache.removeAllObjects()
    }

    /// 按 @2x Retina 半点（1 物理像素）对齐坐标，消除 `round()` 带来的 2px 跳变
    static func snap(_ value: CGFloat, scale: CGFloat = 2.0) -> CGFloat {
        (value * scale).rounded() / scale
    }

    /// 测量单行文本精确排版宽度
    @inline(never)
    static func measureTextWidth(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return ceil(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    }

    /// 在 `isFlipped = true` 视图中以字体 `capHeight / 2` 为光学中轴绘制单行文本（中英文/数字/符号零下沉）
    /// 自绘文字放不下时允许的最小缩放比例
    static let minShrinkScale: CGFloat = 0.82

    /// 按 drawText 的规则（含缩字）判断文字能否完整放进给定宽度
    static func fitsWithShrink(_ text: String, font: NSFont, width: CGFloat) -> Bool {
        measureTextWidth(text, font: font) * minShrinkScale <= width
    }

    @inline(never)
    static func drawText(
        _ text: String,
        in rect: CGRect,
        font: NSFont,
        color: NSColor,
        align: NSTextAlignment = .left
    ) {
        guard !text.isEmpty, rect.width > 1, let ctx = NSGraphicsContext.current?.cgContext else { return }
        var font = font
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        var width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        // 放不下时先等比缩小字号（最多到 82%），仍放不下才截断：较长译文优先完整显示
        if width > rect.width, width * minShrinkScale <= rect.width,
           let shrunk = NSFont(descriptor: font.fontDescriptor, size: floor(font.pointSize * rect.width / width * 4) / 4) {
            font = shrunk
            attrs[.font] = shrunk
            line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        if width > rect.width + 0.5 {
            #if DEBUG
            TruncationAudit.record(text, needed: width, available: rect.width)
            #endif
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            if let trunc = CTLineCreateTruncatedLine(line, Double(rect.width), .end, token) {
                line = trunc
                width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
        }
        let drawX: CGFloat
        switch align {
        case .center: drawX = snap(rect.midX - width * 0.5)
        case .right:  drawX = snap(rect.maxX - width)
        default:      drawX = snap(rect.minX)
        }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = CGPoint(x: drawX, y: snap(rect.midY - font.capHeight * 0.5))
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// 按当前图形上下文实际像素倍率（`@1x` / `@2x` / `@3x`）读取缩放因子，避免非 Retina 屏误按 `@2x` 落到半像素发虚
    static func contextScale(_ ctx: CGContext) -> CGFloat {
        let dev = ctx.convertToDeviceSpace(CGSize(width: 1, height: 1))
        let s = max(abs(dev.width), abs(dev.height))
        guard s.isFinite, s > 0.5 else { return 2.0 }
        return max(1.0, min(3.0, s.rounded()))
    }

    /// 光栅化并裁剪 SF Symbol 的真实非透明墨迹边界（按实际屏幕倍率分档缓存 + 整像素对齐，消除 1x/2x 亚像素发虚）
    @MainActor
    static func symbolEntry(
        _ name: String,
        pointSize: CGFloat = 12.0,
        weight: NSFont.Weight = .semibold,
        scale requestedScale: CGFloat = 0
    ) -> SymbolMaskEntry? {
        let scale: CGFloat = {
            if requestedScale >= 1.0 { return max(1.0, min(3.0, requestedScale.rounded())) }
            let screenScale = NSScreen.main?.backingScaleFactor ?? 2.0
            return max(1.0, min(3.0, screenScale.rounded()))
        }()
        let key = "\(name)@\(pointSize)-\(weight.rawValue)@\(Int(scale))x" as NSString
        if let hit = symbolCache.object(forKey: key) { return hit.entry }
        guard let base = MSnipUITheme.systemSymbol(name, pointSize: pointSize) else { return nil }
        let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = base.withSymbolConfiguration(cfg) ?? base
        let padPt: CGFloat = 4.0
        let pw = max(4, Int(ceil(img.size.width * scale)) + Int(padPt * 2 * scale))
        let ph = max(4, Int(ceil(img.size.height * scale)) + Int(padPt * 2 * scale))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: pw * 4, bitsPerPixel: 32
        ) else { return nil }
        rep.size = NSSize(width: CGFloat(pw) / scale, height: CGFloat(ph) / scale)
        NSGraphicsContext.saveGraphicsState()
        if let nsCtx = NSGraphicsContext(bitmapImageRep: rep) {
            nsCtx.shouldAntialias = true
            nsCtx.imageInterpolation = .high
            NSGraphicsContext.current = nsCtx
            // 固定从整点 (4, 4) 起绘，保持 SF Symbol 原生字形 hinting 贴合像素网格
            img.draw(in: NSRect(x: padPt, y: padPt, width: img.size.width, height: img.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let ptr = rep.bitmapData else { return nil }
        let srcStride = rep.bytesPerRow
        var minX = pw, maxX = -1, minY = ph, maxY = -1
        for y in 0..<ph {
            let row = y * srcStride
            for x in 0..<pw where ptr[row + x * 4 + 3] > 2 {
                if x < minX { minX = x }; if x > maxX { maxX = x }
                if y < minY { minY = y }; if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let cw = maxX - minX + 1, ch = maxY - minY + 1
        // 单独拷贝为紧凑 8-bit alphaOnly 遮罩（省 4× 内存，并规避 CGImage.cropping 子图在 clip(to:mask:) 偶发右下角 1px 残留）
        guard let maskCtx = CGContext(
            data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: 0,
            // 显式灰度色彩空间 + UInt32 bitmapInfo：CI 上较旧的 SDK 不接受 nil 色彩空间与 CGBitmapInfo 重载，裁剪结果与 nil 逐像素一致
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ), let dstPtr = maskCtx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let dstStride = maskCtx.bytesPerRow
        for y in 0..<ch {
            let sRow = (minY + y) * srcStride
            let dRow = y * dstStride
            for x in 0..<cw {
                dstPtr[dRow + x] = ptr[sRow + (minX + x) * 4 + 3]
            }
        }
        guard let cropped = maskCtx.makeImage() else { return nil }
        let entry = SymbolMaskEntry(cg: cropped, pointSize: CGSize(width: CGFloat(cw) / scale, height: CGFloat(ch) / scale))
        symbolCache.setObject(SymbolMaskBox(entry), forKey: key, cost: cw * ch)
        return entry
    }

    @MainActor
    @inline(never)
    static func drawSymbol(
        _ name: String,
        pointSize: CGFloat = 12.0,
        weight: NSFont.Weight = .semibold,
        in rect: CGRect,
        alpha: CGFloat = 1.0,
        tint: NSColor
    ) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = contextScale(ctx)
        guard let entry = symbolEntry(name, pointSize: pointSize, weight: weight, scale: scale) else { return }
        let dst = CGRect(
            x: snap(rect.midX - entry.pointSize.width * 0.5, scale: scale),
            y: snap(rect.midY - entry.pointSize.height * 0.5, scale: scale),
            width: entry.pointSize.width,
            height: entry.pointSize.height
        )
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.translateBy(x: 0, y: dst.minY + dst.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.clip(to: dst, mask: entry.cg)
        ctx.setFillColor(tint.withAlphaComponent(alpha).cgColor)
        ctx.fill(dst)
        ctx.restoreGState()
    }

    /// 将单行 `NSTextField` 精确垂直居中放置于指定 `centerY`
    @inline(never)
    static func placeCentered(_ field: NSTextField, x: CGFloat, width: CGFloat, centerY: CGFloat) {
        let naturalH = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 600, height: 40)).height ?? 18)
        field.frame = NSRect(x: x, y: snap(centerY - naturalH * 0.5), width: width, height: naturalH)
    }

    /// 将主副标题双行 `NSTextField` 作为整体精确垂直居中于 `centerY`
    @inline(never)
    static func placeTwoLineStack(
        _ primary: NSTextField,
        _ secondary: NSTextField,
        x: CGFloat,
        width: CGFloat,
        centerY: CGFloat,
        gap: CGFloat = 2.0
    ) {
        let h1 = ceil(primary.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 600, height: 40)).height ?? 20)
        let h2 = ceil(secondary.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 600, height: 40)).height ?? 16)
        let total = h1 + gap + h2
        let topY = snap(centerY - total * 0.5 - 0.25)
        primary.frame = NSRect(x: x, y: topY, width: width, height: h1)
        secondary.frame = NSRect(x: x, y: snap(topY + h1 + gap), width: width, height: h2)
    }
}

/// 顶栏左侧品牌与版本微胶囊标识（与关闭圆点及中间分段切换共享绝对中轴）；有新版本时高亮提示并直达更新，否则点胶囊手动检查更新
final class GeekBrandTitleView: NSView {
    let versionText: String
    /// 检测到可升级的新版本号（如 "1.0.4"）；非空时高亮版本胶囊并显示更新提示点与上箭头
    var availableUpdateVersion: String? {
        didSet {
            guard availableUpdateVersion != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            updateTrackingAreas()
            refreshToolTip()
            needsDisplay = true
        }
    }
    /// 新版本的精简更新内容摘要（悬停版本胶囊时以多行气泡展示）
    var availableUpdateNotes: String? {
        didSet {
            guard availableUpdateNotes != oldValue else { return }
            refreshToolTip()
        }
    }
    /// 窄窗紧凑态：无更新时隐藏版本微胶囊仅留 MSnip；有更新时缩为紧致上箭头微胶囊
    var isCompactMode: Bool = false {
        didSet {
            guard isCompactMode != oldValue else { return }
            window?.invalidateCursorRects(for: self)
            updateTrackingAreas()
            needsDisplay = true
        }
    }
    /// 点击版本胶囊时回调（有新版本时直达更新，否则手动检查更新）；为 nil 时胶囊只作展示
    var onVersionClick: (() -> Void)? {
        didSet { window?.invalidateCursorRects(for: self); updateTrackingAreas(); refreshToolTip() }
    }
    private var versionHovered = false { didSet { if versionHovered != oldValue { needsDisplay = true } } }
    private var versionPressed = false { didSet { if versionPressed != oldValue { needsDisplay = true } } }
    private let brandFont = NSFont.systemFont(ofSize: 15.0, weight: .bold)
    private let verFont = NSFont.monospacedSystemFont(ofSize: 11.0, weight: .medium)
    override var isFlipped: Bool { true }
    init(frame: NSRect, version: String) {
        self.versionText = version
        super.init(frame: frame)
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private var brandWidth: CGFloat { GeekTheme.measureTextWidth("Peekly", font: brandFont) }
    private var showsVersionPill: Bool { !isCompactMode || availableUpdateVersion != nil }
    var versionPillRect: CGRect {
        let pillH: CGFloat = 20
        let pillY = GeekTheme.snap((bounds.height - pillH) * 0.5)
        if isCompactMode && availableUpdateVersion != nil {
            return CGRect(x: GeekTheme.snap(brandWidth + 7), y: pillY, width: 24, height: pillH)
        }
        let iconExtra: CGFloat = availableUpdateVersion != nil ? 13 : 0
        let pillW = ceil(GeekTheme.measureTextWidth(versionText, font: verFont)) + 12 + iconExtra
        return CGRect(x: GeekTheme.snap(brandWidth + 8), y: pillY, width: pillW, height: pillH)
    }
    var interactiveRect: CGRect {
        showsVersionPill
            ? versionPillRect
            : CGRect(x: 0, y: GeekTheme.snap((bounds.height - 24) * 0.5), width: ceil(brandWidth) + 2, height: 24)
    }
    var brandContentMaxX: CGFloat {
        showsVersionPill ? versionPillRect.maxX : ceil(brandWidth)
    }

    private var currentHoverTip: String? {
        if let update = availableUpdateVersion {
            let header = L("发现新版本 v%@ · 点击更新", update)
            if let notes = availableUpdateNotes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                return "\(header)\n\n\(notes)"
            }
            return header
        }
        return onVersionClick != nil ? L("点击检查更新") : nil
    }

    private func refreshToolTip() {
        removeAllToolTips()
        if versionHovered {
            FloatingTooltipHUD.show(currentHoverTip, anchorRectInView: interactiveRect, of: self, preferBelow: true, alignLeading: true, maxCardWidth: 380)
        }
    }

    override func resetCursorRects() {
        if onVersionClick != nil { addCursorRect(interactiveRect, cursor: .pointingHand) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        guard onVersionClick != nil else { versionHovered = false; FloatingTooltipHUD.hide(for: self); return }
        addTrackingArea(NSTrackingArea(rect: interactiveRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) {
        versionHovered = true
        FloatingTooltipHUD.show(currentHoverTip, anchorRectInView: interactiveRect, of: self, preferBelow: true, alignLeading: true, maxCardWidth: 380)
    }
    override func mouseExited(with event: NSEvent) {
        versionHovered = false
        versionPressed = false
        FloatingTooltipHUD.hide(for: self)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { versionHovered = false; versionPressed = false; FloatingTooltipHUD.hide(for: self) }
    }
    override func viewDidHide() {
        super.viewDidHide()
        versionHovered = false; versionPressed = false; FloatingTooltipHUD.hide(for: self)
    }
    override func mouseDown(with event: NSEvent) {
        guard onVersionClick != nil, interactiveRect.contains(convert(event.locationInWindow, from: nil)) else { super.mouseDown(with: event); return }
        FloatingTooltipHUD.hide(for: self)
        versionPressed = true
    }
    override func mouseUp(with event: NSEvent) {
        guard versionPressed else { super.mouseUp(with: event); return }
        versionPressed = false
        if interactiveRect.contains(convert(event.locationInWindow, from: nil)) { onVersionClick?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let bw = brandWidth
        GeekTheme.drawText("Peekly", in: CGRect(x: 0, y: 0, width: bw + 2, height: bounds.height), font: brandFont, color: GeekTheme.inkPrimary)
        guard showsVersionPill else { return }

        let pillR = versionPillRect
        let hasUpdate = (availableUpdateVersion != nil)
        let active = versionHovered || versionPressed
        let fillColor: NSColor = hasUpdate
            ? (active ? GeekTheme.accent.withAlphaComponent(0.20) : GeekTheme.accentSoft)
            : (active ? GeekTheme.accentSoft : GeekTheme.pillSubtle)
        let strokeColor: NSColor = hasUpdate
            ? (active ? GeekTheme.accent : GeekTheme.accent.withAlphaComponent(0.72))
            : (active ? GeekTheme.accent : GeekTheme.border)
        ctx.drawRoundedRect(pillR, radius: 5.5, fill: fillColor.cgColor, stroke: strokeColor.cgColor, lineWidth: hasUpdate ? (active ? 1.0 : 0.85) : 0.75)

        if hasUpdate {
            if isCompactMode {
                GeekTheme.drawSymbol("arrow.up", pointSize: 9.5, weight: .bold, in: pillR, tint: GeekTheme.accent)
            } else {
                let textW = ceil(GeekTheme.measureTextWidth(versionText, font: verFont))
                let textRect = CGRect(x: pillR.minX + 6, y: pillR.minY, width: textW + 1, height: pillR.height)
                GeekTheme.drawText(versionText, in: textRect, font: verFont, color: GeekTheme.accent, align: .left)
                let iconRect = CGRect(x: pillR.maxX - 15, y: pillR.minY, width: 10, height: pillR.height)
                GeekTheme.drawSymbol("arrow.up", pointSize: 9.2, weight: .bold, in: iconRect, tint: GeekTheme.accent)
            }

            let cx = pillR.maxX - 1.0, cy = pillR.minY + 1.0
            ctx.saveGState()
            ctx.setFillColor(GeekTheme.barBg.cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - 3.8, y: cy - 3.8, width: 7.6, height: 7.6))
            ctx.setFillColor(MSnipUITheme.rgba(0xFF6B38FF).cgColor)
            ctx.fillEllipse(in: CGRect(x: cx - 2.5, y: cy - 2.5, width: 5.0, height: 5.0))
            ctx.restoreGState()
        } else {
            GeekTheme.drawText(versionText, in: pillR, font: verFont, color: active ? GeekTheme.accent : GeekTheme.inkMuted, align: .center)
        }
    }
}

extension GeekTheme {
    /// 纯矢量 GitHub Octocat 徽标路径（16×16 顶向左下坐标系，定点数 0.01pt 编码，零外部资源依赖，@1x/@2x 锐利）
    private static let gitHubMarkPath: CGPath = {
        let pts: [UInt16] = [
            358, 0, 0, 358, 0, 800, 0, 1154, 229, 1453, 547, 1559, 587, 1566, 602, 1542, 602, 1521,
            602, 1502, 601, 1439, 601, 1372, 400, 1409, 348, 1323, 332, 1278, 323, 1255, 284, 1184, 250, 1165,
            222, 1150, 182, 1113, 249, 1112, 312, 1111, 357, 1170, 372, 1194, 444, 1315, 559, 1281, 605, 1260,
            612, 1208, 633, 1173, 656, 1153, 478, 1133, 292, 1064, 292, 758, 292, 671, 323, 599, 374, 543,
            366, 523, 338, 441, 382, 331, 382, 331, 449, 310, 602, 413, 666, 395, 734, 386, 802, 386,
            870, 386, 938, 395, 1002, 413, 1155, 309, 1222, 331, 1222, 331, 1266, 441, 1238, 523, 1230, 543,
            1281, 599, 1312, 670, 1312, 758, 1312, 1065, 1125, 1133, 947, 1153, 976, 1178, 1001, 1226, 1001, 1301,
            1001, 1408, 1000, 1494, 1000, 1521, 1000, 1542, 1015, 1567, 1055, 1559, 1373, 1453, 1600, 1154, 1600, 800,
            1600, 358, 1242, 0, 800, 0
        ]
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 8.0, y: 0.0))
        for i in stride(from: 0, to: pts.count, by: 6) {
            p.addCurve(to: CGPoint(x: CGFloat(pts[i + 4]) * 0.01, y: CGFloat(pts[i + 5]) * 0.01),
                       control1: CGPoint(x: CGFloat(pts[i]) * 0.01, y: CGFloat(pts[i + 1]) * 0.01),
                       control2: CGPoint(x: CGFloat(pts[i + 2]) * 0.01, y: CGFloat(pts[i + 3]) * 0.01))
        }
        p.closeSubpath()
        return p
    }()

    static func drawGitHubMark(in rect: CGRect, ctx: CGContext, tint: NSColor) {
        let side = min(rect.width, rect.height)
        guard side > 1 else { return }
        let scale = side / 16.0
        ctx.saveGState()
        ctx.translateBy(x: rect.midX - side * 0.5, y: rect.midY - side * 0.5)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(tint.cgColor)
        ctx.addPath(gitHubMarkPath)
        ctx.fillPath()
        ctx.restoreGState()
    }
}
