import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 极客微按钮（13pt 清晰字号，图标真实墨迹宽度与文字整体光学居中）
final class GeekButton: NSView {
    enum Style { case ghost, subtle, accent, emeraldSoft, amberSoft, dangerSoft, primary }
    var title: String { didSet { needsDisplay = true } }
    var symbolName: String? { didSet { needsDisplay = true } }
    var style: Style { didSet { needsDisplay = true } }
    var shortcutHint: String? { didSet { needsDisplay = true } }
    /// 仅结果窗口启用，设置和其他面板保持各自的尺寸。
    var usesCompactSpacing = false
    private var iconTitleGap: CGFloat { usesCompactSpacing ? ResultControlSpacing.iconTitle : 5.5 }
    var mono: Bool = false
    var contentAlignment: NSTextAlignment = .center { didSet { needsDisplay = true } }
    var isEnabled: Bool = true { didSet { needsDisplay = true } }
    var customIconDrawer: ((CGContext, CGRect, NSColor) -> Void)? { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(title: String, symbol: String? = nil, style: Style = .subtle, mono: Bool = false) {
        self.title = title; self.symbolName = symbol; self.style = style; self.mono = mono
        super.init(frame: .zero)
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: isEnabled ? .pointingHand : .arrow) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { if isEnabled { onClick?() } }

    private var titleFont: NSFont {
        mono ? .monospacedSystemFont(ofSize: 12.0, weight: .medium)
            : .systemFont(ofSize: 12.5, weight: (style == .subtle || style == .ghost) ? .medium : .semibold)
    }

    private var shortcutFont: NSFont { .systemFont(ofSize: 10.5, weight: .medium) }
    private var shortcutWidth: CGFloat {
        guard let shortcutHint else { return 0 }
        return GeekTheme.measureTextWidth(shortcutHint, font: shortcutFont) + ResultControlSpacing.shortcut + 1
    }

    /// 完整显示图标与标题所需的最小宽度（英文等较长文案据此放宽固定宽度）
    var fittingWidth: CGFloat {
        let symPt: CGFloat = title.isEmpty ? 12.5 : 11.5
        let iconW = symbolName.flatMap { GeekTheme.symbolEntry($0, pointSize: symPt, weight: .semibold) }?.pointSize.width ?? 0
        let gap = (iconW > 0 && !title.isEmpty) ? iconTitleGap : 0
        let inset = usesCompactSpacing ? ResultControlSpacing.inset : 10
        return ceil(iconW + gap + GeekTheme.measureTextWidth(title, font: titleFont) + shortcutWidth + 2 * inset + 2)
    }

    /// 在设计宽度基础上按需放宽，返回最终宽度
    func widthFitting(atLeast designWidth: CGFloat) -> CGFloat { max(designWidth, fittingWidth) }

    private var autoToolTip: String?
    /// 标题显示不全时自动用完整标题作提示（不覆盖调用方自己设置的提示）
    private func syncTruncationToolTip(fits: Bool) {
        if fits {
            if toolTip != nil, toolTip == autoToolTip { toolTip = nil }
            autoToolTip = nil
        } else if toolTip == nil || toolTip == autoToolTip, !title.isEmpty {
            autoToolTip = title
            toolTip = title
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let alpha: CGFloat = isEnabled ? 1.0 : 0.45
        ctx.saveGState()
        let fg: NSColor
        switch style {
        case .primary:
            ctx.saveGState()
            ctx.setAlpha(alpha)
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: r, radius: 7, hovered: hovered && isEnabled)
            ctx.restoreGState()
            fg = .white
        case .emeraldSoft:
            ctx.drawRoundedRect(r, radius: 7.0, fill: (hovered ? GeekTheme.emerald.withAlphaComponent(0.24) : GeekTheme.emeraldSoft).cgColor,
                                stroke: GeekTheme.emerald.withAlphaComponent(0.38).cgColor)
            fg = GeekTheme.emerald
        case .amberSoft:
            ctx.drawRoundedRect(r, radius: 7.0, fill: GeekTheme.amber.withAlphaComponent(hovered ? 0.24 : 0.14).cgColor,
                                stroke: GeekTheme.amber.withAlphaComponent(0.45).cgColor)
            fg = GeekTheme.amber
        case .dangerSoft:
            ctx.drawRoundedRect(r, radius: 7.0, fill: GeekTheme.danger.withAlphaComponent(hovered ? 0.24 : 0.14).cgColor,
                                stroke: GeekTheme.danger.withAlphaComponent(0.50).cgColor)
            fg = GeekTheme.danger
        case .accent:
            ctx.drawRoundedRect(r, radius: 7.0, fill: (hovered ? GeekTheme.accent.withAlphaComponent(0.26) : GeekTheme.accentSoft).cgColor,
                                stroke: GeekTheme.accent.withAlphaComponent(0.55).cgColor)
            fg = GeekTheme.accent
        case .subtle:
            let lit = hovered && isEnabled
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 0.6), blur: 1.6, color: GeekTheme.softShadow.cgColor)
            ctx.fillRoundedRect(r, radius: 7.0, color: (lit ? GeekTheme.controlHover : GeekTheme.controlBg).cgColor)
            ctx.restoreGState()
            ctx.strokeRoundedRect(r, radius: 7.0, color: (lit ? GeekTheme.borderStrong : GeekTheme.border).cgColor)
            fg = GeekTheme.inkPrimary
        case .ghost:
            if hovered && isEnabled { ctx.fillRoundedRect(r, radius: 7.0, color: GeekTheme.pillSubtle.cgColor) }
            fg = (hovered && isEnabled) ? GeekTheme.inkPrimary : GeekTheme.inkSecondary
        }

        if let drawer = customIconDrawer, title.isEmpty {
            drawer(ctx, bounds.insetBy(dx: 7.5, dy: 7.5), fg.withAlphaComponent(alpha * 0.94))
            ctx.restoreGState()
            return
        }

        let font = titleFont
        let symPt: CGFloat = title.isEmpty ? 12.5 : 11.5
        let symEntry = symbolName.flatMap { GeekTheme.symbolEntry($0, pointSize: symPt, weight: .semibold) }
        let iconW = symEntry?.pointSize.width ?? 0
        let textW = GeekTheme.measureTextWidth(title, font: font)
        let gap = (symEntry != nil && !title.isEmpty) ? iconTitleGap : 0
        let labelW = iconW + gap + textW
        let keysW = shortcutWidth
        let totalW = labelW + keysW + 12 <= bounds.width ? labelW + keysW : labelW
        // 放不下时图标仍留在按钮内（文字随后缩字或截断），并把完整标题放进提示
        var sx: CGFloat = (contentAlignment == .left) ? 8.0 : max(6, GeekTheme.snap((bounds.width - totalW) * 0.5))
        syncTruncationToolTip(fits: fittingWidth <= bounds.width + 0.5 || GeekTheme.fitsWithShrink(title, font: font, width: bounds.width - (totalW - textW) - 14))
        if let sym = symbolName, symEntry != nil {
            GeekTheme.drawSymbol(sym, pointSize: symPt, weight: .semibold, in: CGRect(x: sx, y: 0, width: iconW, height: bounds.height), alpha: alpha * 0.96, tint: fg)
            sx += iconW + gap
        }
        if !title.isEmpty {
            if totalW > labelW, let shortcutHint {
                GeekTheme.drawText(shortcutHint, in: CGRect(x: sx + textW + ResultControlSpacing.shortcut, y: 0, width: keysW, height: bounds.height),
                                   font: shortcutFont, color: fg.withAlphaComponent(alpha * (style == .primary ? 0.82 : 0.7)))
            }
            let maxTextW = max(16, bounds.width - sx - 6)
            GeekTheme.drawText(title, in: CGRect(x: sx, y: 0, width: min(textW + 2, maxTextW), height: bounds.height), font: font, color: fg.withAlphaComponent(alpha))
        }
        ctx.restoreGState()
    }
}

/// 极客暗色下拉选择器（13pt 清晰字号 + 中性灰前缀图标，严格中轴对齐）
final class GeekDropdownPill: NSView {
    var items: [String] = [] { didSet { syncTooltip(); needsDisplay = true } }
    var selectedIndex: Int = 0 { didSet { syncTooltip(); needsDisplay = true } }
    var customDisplayTitle: String? { didSet { syncTooltip(); needsDisplay = true } }
    var helpText: String? { didSet { syncTooltip() } }
    var symbolName: String? { didSet { needsDisplay = true } }
    var onSelect: ((Int) -> Void)?
    var onCustomClick: ((NSView) -> Void)?
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(symbol: String? = nil, items: [String] = [], selectedIndex: Int = 0) {
        self.symbolName = symbol; self.items = items; self.selectedIndex = selectedIndex
        super.init(frame: .zero)
        syncTooltip()
    }
    private func syncTooltip() {
        toolTip = helpText ?? customDisplayTitle ?? (items.indices.contains(selectedIndex) ? items[selectedIndex] : nil)
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseDown(with event: NSEvent) { openMenu() }

    /// 弹出选项列表（鼠标、键盘与旁白共用，复用全软件统一的自定义 Popover 样式）
    func openMenu() {
        if let custom = onCustomClick {
            custom(self)
            return
        }
        guard !items.isEmpty else { return }
        let opts = items.enumerated().map { idx, title in
            MSnipOptionItem(id: "\(idx)", title: title, isSelected: idx == selectedIndex)
        }
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: self,
            dark: GeekTheme.isDark,
            items: opts,
            minWidth: max(180, bounds.width)
        ) { [weak self] idx, _ in
            guard let self, self.items.indices.contains(idx) else { return }
            self.selectedIndex = idx
            self.onSelect?(idx)
            GeekAccessibility.announceValueChange(self)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        ctx.saveGState()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0.6), blur: 1.6, color: GeekTheme.softShadow.cgColor)
        ctx.fillRoundedRect(r, radius: 7.0, color: (hovered ? GeekTheme.controlHover : GeekTheme.controlBg).cgColor)
        ctx.restoreGState()
        ctx.strokeRoundedRect(r, radius: 7.0, color: (hovered ? GeekTheme.borderStrong : GeekTheme.border).cgColor)

        var leftX: CGFloat = 11
        if let sym = symbolName {
            let w = max(14, GeekTheme.symbolEntry(sym, pointSize: 12.0, weight: .medium)?.pointSize.width ?? 14)
            GeekTheme.drawSymbol(sym, pointSize: 12.0, weight: .medium, in: CGRect(x: leftX, y: 0, width: w, height: bounds.height), alpha: 0.86, tint: GeekTheme.inkSecondary)
            leftX += w + 7
        }
        let text = customDisplayTitle ?? (items.indices.contains(selectedIndex) ? items[selectedIndex] : "—")
        GeekTheme.drawText(
            text,
            in: CGRect(x: leftX, y: 0, width: max(20, bounds.width - leftX - 24), height: bounds.height),
            font: .systemFont(ofSize: 12.5, weight: .medium),
            color: GeekTheme.inkPrimary
        )
        let chevronTint = hovered ? GeekTheme.inkPrimary : GeekTheme.inkSecondary
        ctx.setStrokeColor(chevronTint.cgColor)
        ctx.setLineWidth(1.35); ctx.setLineCap(.round); ctx.setLineJoin(.round)
        let cx = bounds.width - 13.5, cy = bounds.midY
        ctx.move(to: CGPoint(x: cx - 3.2, y: cy - 1.6))
        ctx.addLine(to: CGPoint(x: cx, y: cy + 1.6))
        ctx.addLine(to: CGPoint(x: cx + 3.2, y: cy - 1.6))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - 设置页表单行与输入框组件

/// 翻译服务列表行视图（38px 行高 + 悬停柔和底色 + 清晰「使用中 / 已就绪 / 填 Key」状态胶囊）
final class ProviderRowCellView: NSTableCellView {
    let titleText: String
    let badgeText: String
    let isPrimary: Bool
    let isReady: Bool
    private let isRowSelected: Bool
    private let dotColor: NSColor
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(title: String, badge: String, isPrimary: Bool, isReady: Bool, isSelected: Bool, dotColor: NSColor, fullTooltip: String? = nil) {
        self.titleText = title
        self.badgeText = badge
        self.isPrimary = isPrimary
        self.isReady = isReady
        self.isRowSelected = isSelected
        self.dotColor = dotColor
        super.init(frame: .zero)
        self.toolTip = fullTooltip ?? title
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isRowSelected || hovered {
            ctx.drawRoundedRect(bounds.insetBy(dx: 4, dy: 2), radius: 7.5,
                                fill: (isRowSelected ? GeekTheme.controlHover : GeekTheme.hoverSoft).cgColor,
                                stroke: isRowSelected ? GeekTheme.borderStrong.cgColor : nil)
        }
        MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: 14, y: bounds.midY), color: dotColor, halo: isPrimary)

        let showBadge = bounds.width >= 186
        var titleMaxX = bounds.width - 8
        if showBadge {
            let badgeBg: NSColor = isPrimary ? GeekTheme.emeraldSoft : (isReady ? GeekTheme.accentSoft : GeekTheme.pillSubtle)
            let badgeFg: NSColor = isPrimary ? GeekTheme.emerald : (isReady ? GeekTheme.accent : GeekTheme.inkMuted)
            let bw: CGFloat = 44, bh: CGFloat = 20
            let br = CGRect(x: bounds.width - bw - 8, y: GeekTheme.snap((bounds.height - bh) * 0.5), width: bw, height: bh)
            ctx.fillRoundedRect(br, radius: 5.0, color: badgeBg.cgColor)
            GeekTheme.drawText(badgeText, in: br, font: .systemFont(ofSize: 10.5, weight: .semibold), color: badgeFg, align: .center)
            titleMaxX = br.minX - 4
        }

        let titleFont = NSFont.systemFont(ofSize: 13.0, weight: (isRowSelected || isPrimary) ? .semibold : .medium)
        let titleFg = (isRowSelected || hovered) ? GeekTheme.inkPrimary : GeekTheme.inkSecondary
        GeekTheme.drawText(titleText, in: CGRect(x: 24, y: 0, width: max(30, titleMaxX - 24), height: bounds.height), font: titleFont, color: titleFg)
    }
}

/// 极客暗色文本输入壳（即时响应 firstResponder 蓝框焦点反馈 + 悬停显示完整内容提示）
final class GeekInputBox: NSView, NSViewToolTipOwner, SurfaceRefreshable {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    let field: NSTextField
    var hintToolTip: String?
    private var hovered = false { didSet { if oldValue != hovered { refreshBorder() } } }
    private var focused = false { didSet { if oldValue != focused { refreshBorder() } } }
    private var responderObservation: NSKeyValueObservation?
    private var tooltipTag: NSView.ToolTipTag?

    init(frame: NSRect, field: NSTextField, placeholder: String, mono: Bool) {
        self.field = field
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = GeekTheme.inputBg.cgColor
        layer?.cornerRadius = 7.5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1.0
        layer?.borderColor = GeekTheme.border.cgColor

        field.isBordered = false; field.isBezeled = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = mono ? .monospacedSystemFont(ofSize: 12.5, weight: .regular) : .systemFont(ofSize: 13.0, weight: .regular)
        field.textColor = GeekTheme.inkPrimary
        field.setGeekPlaceholder(placeholder)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true; field.cell?.wraps = false
        layoutField()
        addSubview(field)
        refreshTooltipRect()
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private func layoutField() {
        let fh = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 400, height: 40)).height ?? 18)
        // 使用整数点 y：避免 1x 屏下 AppKit _NSKeyboardFocusClipView 在半点坐标编辑态产生 2pt 垂直跳动
        field.frame = NSRect(x: 10, y: floor((bounds.height - fh) * 0.5), width: max(20, bounds.width - 20), height: fh)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutField()
        refreshTooltipRect()
    }

    private func refreshTooltipRect() {
        if let tag = tooltipTag { removeToolTip(tag) }
        tooltipTag = addToolTip(bounds, owner: self, userData: nil)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard !(field is NSSecureTextField) else { return "" }
        if let hint = hintToolTip, !hint.isEmpty { return hint }
        return field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layer?.backgroundColor = GeekTheme.resolvedCGColor(GeekTheme.inputBg, for: self)
        refreshBorder()
        responderObservation?.invalidate()
        responderObservation = nil
        guard let win = window else { focused = false; return }
        responderObservation = win.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let editor = window.firstResponder as? NSTextView, (editor.delegate as AnyObject?) === self.field {
                    self.focused = true
                } else {
                    self.focused = (window.firstResponder === self.field)
                }
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(field) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurfaceAppearance()
        if let ph = field.placeholderAttributedString?.string, !ph.isEmpty { field.setGeekPlaceholder(ph) }
    }

    func refreshSurfaceAppearance() {
        layer?.backgroundColor = GeekTheme.resolvedCGColor(GeekTheme.inputBg, for: self)
        refreshBorder()
    }

    private func refreshBorder() {
        layer?.borderWidth = focused ? 1.25 : 1.0
        let col = focused ? GeekTheme.accent.withAlphaComponent(0.80) : (hovered ? GeekTheme.borderStrong : GeekTheme.border)
        layer?.borderColor = GeekTheme.resolvedCGColor(col, for: self)
    }
}

extension NSTextField {
    @inline(never) func setGeekPlaceholder(_ text: String) {
        placeholderAttributedString = NSAttributedString(
            string: text,
            attributes: [.font: font ?? NSFont.systemFont(ofSize: 13.0), .foregroundColor: GeekTheme.inkMuted]
        )
    }

    @inline(never) func setTextWithTooltip(_ text: String, color: NSColor? = nil) {
        if let color { textColor = color }
        stringValue = text
        toolTip = text.isEmpty ? nil : text
    }
}

/// 权限状态行视图（14pt 主标题 + 右侧或紧邻清晰语义状态）
final class GeekDotLabel: NSView {
    var dotColor: NSColor = GeekTheme.emerald { didSet { needsDisplay = true } }
    var text: String = "" { didSet { needsDisplay = true } }
    var detail: String = "" { didSet { needsDisplay = true } }
    var alignDetailRight: Bool = true
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: 6, y: bounds.midY), color: dotColor, halo: true)

        let titleFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        let tW = GeekTheme.measureTextWidth(text, font: titleFont)
        GeekTheme.drawText(text, in: CGRect(x: 20, y: 0, width: max(20, bounds.width - 22), height: bounds.height), font: titleFont, color: GeekTheme.inkPrimary)

        if !detail.isEmpty {
            let detFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
            if alignDetailRight {
                GeekTheme.drawText(detail, in: CGRect(x: 20 + tW + 8, y: 0, width: max(20, bounds.width - 28 - tW), height: bounds.height), font: detFont, color: dotColor, align: .right)
            } else {
                GeekTheme.drawText(detail, in: CGRect(x: 20 + tW + 12, y: 0, width: max(20, bounds.width - 32 - tW), height: bounds.height), font: detFont, color: dotColor)
            }
        }
    }
}

/// 设置窗口暗黑/明亮/跟随系统外观切换联动与统一竖向滚动容器配置扩展
extension TranslationSettingsWindow {
    @inline(never) func configureVerticalScroll(_ scroll: NSScrollView) {
        scroll.configureOverlayScroll()
    }

    func toggleDarkLightQuick() {
        AppAppearanceCoordinator.shared.toggleDarkLight()
    }

    func applyAppearanceMode(_ mode: AppAppearanceMode, persist: Bool) {
        if !AppAppearanceCoordinator.shared.setMode(mode, persist: persist) {
            refreshSettingsWindowAppearance()
        }
    }

    func applySurfaceStyle(_ style: AppSurfaceStyle, persist: Bool) {
        if !AppAppearanceCoordinator.shared.setSurfaceStyle(style, persist: persist) {
            refreshSettingsWindowAppearance()
        }
    }

    func refreshSettingsWindowAppearance() {
        let mode = GeekTheme.currentMode
        let surface = GeekTheme.currentSurfaceStyle
        let glass = GeekTheme.usesGlassSurface
        HotKeyConflictPopover.shared.closeIfShown()
        ProviderAddAndPresetPopover.shared.closeIfShown()
        LanguagePickerPopover.shared.closeIfShown()
        MSnipOptionPopover.shared.closeIfShown()
        if let win = window {
            win.appearance = GeekTheme.windowAppearance
            win.isOpaque = !glass
            win.backgroundColor = glass ? .clear : GeekTheme.windowBg
            if let root = win.contentView {
                (root as? GeekSurfaceView)?.fillColor = glass ? nil : GeekTheme.windowBg
                MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
                ResultWindowChrome.invalidateSubtree(root)
            }
        }
        tableView?.reloadData()
        if let idx = AppAppearanceMode.allCases.firstIndex(of: mode) {
            modeControls.appearanceSegment?.selectedIndex = idx
        }
        if let sIdx = AppSurfaceStyle.allCases.firstIndex(of: surface) {
            modeControls.surfaceStyleSegment?.selectedIndex = sIdx
        }
        let dark = GeekTheme.isDark
        modeControls.themeToggleBtn?.symbolName = dark ? "sun.max" : "moon"
        modeControls.themeToggleBtn?.toolTip = dark ? L("当前暗黑模式 · 点击一键切换明亮模式") : L("当前明亮模式 · 点击一键切换暗黑模式")
        syncTopBarThemeButtonTitle(for: window?.contentView?.bounds.width ?? Self.defaultWindowSize.width)
    }
}

// MARK: - 极客风格进度滑块控件

/// 极客设置页连续可拖拽进度滑条（`0%` 显示为「关闭」，支持点击/拖拽实时预览、松手提交与双击复位默认；不拦截滚轮，避免滚动设置页时误触）
final class GeekProgressSlider: NSView {
    var value: CGFloat = 0.45 {
        didSet {
            let c = min(1.0, max(0.0, value))
            if abs(c - value) > 0.0001 { value = c; return }
            if abs(oldValue - value) > 0.0005 { needsDisplay = true }
        }
    }
    var defaultValue: CGFloat = 0.45
    var zeroLabel: String = L("关闭")
    var onChange: ((CGFloat) -> Void)?
    var onCommit: ((CGFloat) -> Void)?

    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var dragging = false { didSet { if oldValue != dragging { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(value: CGFloat = 0.45, defaultValue: CGFloat = 0.45, zeroLabel: String = L("关闭")) {
        self.value = min(1.0, max(0.0, value))
        self.defaultValue = defaultValue
        self.zeroLabel = zeroLabel
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private var trackRange: (minX: CGFloat, maxX: CGFloat) {
        let labelW: CGFloat = 44
        let left: CGFloat = 7
        let right = max(left + 40, bounds.width - labelW - 10)
        return (left, right)
    }

    private func valueFromPoint(_ pt: NSPoint) -> CGFloat {
        let r = trackRange
        let raw = (pt.x - r.minX) / max(1, r.maxX - r.minX)
        let pct = (min(1.0, max(0.0, raw)) * 100.0).rounded()
        return pct <= 1.0 ? 0.0 : pct / 100.0
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            value = defaultValue
            onChange?(value)
            onCommit?(value)
            return
        }
        dragging = true
        let next = valueFromPoint(convert(event.locationInWindow, from: nil))
        value = next
        onChange?(next)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        let next = valueFromPoint(convert(event.locationInWindow, from: nil))
        if abs(next - value) > 0.001 {
            value = next
            onChange?(next)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        let next = valueFromPoint(convert(event.locationInWindow, from: nil))
        value = next
        onChange?(next)
        onCommit?(next)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = trackRange
        let trackH: CGFloat = 4.0
        let trackY = GeekTheme.snap((bounds.height - trackH) * 0.5)
        let trackRect = CGRect(x: r.minX, y: trackY, width: r.maxX - r.minX, height: trackH)
        ctx.saveGState()
        // 1) 背景轨道
        ctx.drawRoundedRect(trackRect, radius: 2.0, fill: GeekTheme.segTrackBg.cgColor, stroke: GeekTheme.border.cgColor, lineWidth: 0.75)

        // 2) 默认刻度微提示线（45%）
        let defX = round(r.minX + (r.maxX - r.minX) * defaultValue)
        ctx.setFillColor(GeekTheme.inkMuted.withAlphaComponent(0.32).cgColor)
        ctx.fill(CGRect(x: defX, y: trackY - 2, width: 1, height: trackH + 4))

        // 3) 蓝色高亮进度填充
        let fillW = max(0, (r.maxX - r.minX) * value)
        if fillW > 0.5 {
            ctx.fillRoundedRect(CGRect(x: r.minX, y: trackY, width: fillW, height: trackH), radius: 2.0, color: GeekTheme.accent.cgColor)
        }

        // 4) 圆形滑块手柄
        let knobD: CGFloat = (dragging || hovered) ? 15.0 : 13.5
        let knobX = r.minX + fillW - knobD * 0.5
        let knobY = GeekTheme.snap((bounds.height - knobD) * 0.5)
        let knobRect = CGRect(x: knobX, y: knobY, width: knobD, height: knobD)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.0), blur: 3.0, color: NSColor.black.withAlphaComponent(dragging ? 0.28 : 0.18).cgColor)
        ctx.setFillColor(GeekTheme.segActiveBg.cgColor)
        ctx.fillEllipse(in: knobRect)
        ctx.restoreGState()
        ctx.setStrokeColor((dragging ? GeekTheme.accent : GeekTheme.borderStrong).cgColor)
        ctx.setLineWidth(dragging ? 1.4 : 0.9)
        ctx.strokeEllipse(in: knobRect.insetBy(dx: 0.45, dy: 0.45))

        // 5) 右侧等宽数值读数（0% 显示「关闭」）
        let pct = Int((value * 100.0).rounded())
        let text = pct == 0 ? zeroLabel : "\(pct)%"
        let font: NSFont = pct == 0
            ? .systemFont(ofSize: 12.0, weight: .medium)
            : .monospacedDigitSystemFont(ofSize: 12.0, weight: .semibold)
        let color: NSColor = dragging ? GeekTheme.accent : (pct == 0 ? GeekTheme.inkMuted : GeekTheme.inkPrimary)
        let labelRect = CGRect(x: r.maxX + 6, y: 0, width: bounds.width - r.maxX - 6, height: bounds.height)
        GeekTheme.drawText(text, in: labelRect, font: font, color: color, align: .right)
        ctx.restoreGState()
    }
}
