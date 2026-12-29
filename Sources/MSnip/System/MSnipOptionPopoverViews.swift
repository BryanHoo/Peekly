import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 轻量通用自绘视图：合并全应用多处仅需自定义 draw / 点击穿透 / 禁拖窗的微型 NSView 子类
final class GeekCustomDrawView: NSView {
    private let flippedFlag: Bool
    private let passThrough: Bool
    private let allowWindowDrag: Bool
    var onDraw: ((GeekCustomDrawView, CGContext, CGRect) -> Void)?
    var onMouseDown: (() -> Void)?

    override var isFlipped: Bool { flippedFlag }
    override var mouseDownCanMoveWindow: Bool { allowWindowDrag }
    override func hitTest(_ point: NSPoint) -> NSView? { passThrough ? nil : super.hitTest(point) }
    override func isAccessibilityElement() -> Bool { !passThrough && super.isAccessibilityElement() }
    override func accessibilityChildren() -> [Any]? { passThrough ? [] : super.accessibilityChildren() }
    override func mouseDown(with event: NSEvent) {
        if let onMouseDown { onMouseDown() } else { super.mouseDown(with: event) }
    }

    init(
        frame: NSRect = .zero,
        flipped: Bool = true,
        passThrough: Bool = false,
        allowWindowDrag: Bool = true,
        onDraw: ((GeekCustomDrawView, CGContext, CGRect) -> Void)? = nil
    ) {
        self.flippedFlag = flipped
        self.passThrough = passThrough
        self.allowWindowDrag = allowWindowDrag
        self.onDraw = onDraw
        super.init(frame: frame)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        onDraw?(self, ctx, bounds)
    }

    static func symbol(_ symbol: String, pointSize: CGFloat = 12.5, alpha: CGFloat = 0.9, tint: NSColor, frame: NSRect = .zero) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, _, b in
            GeekTheme.drawSymbol(symbol, pointSize: pointSize, weight: .semibold, in: b, alpha: alpha, tint: tint)
        }
    }

    static func listHeader(_ title: String, color: NSColor = GeekTheme.inkMuted, insetX: CGFloat = 12, topPad: CGFloat = 4) -> GeekCustomDrawView {
        GeekCustomDrawView { _, _, b in
            GeekTheme.drawText(
                title, in: CGRect(x: insetX, y: topPad, width: max(40, b.width - insetX * 2), height: b.height - topPad),
                font: .systemFont(ofSize: 11.0, weight: .semibold), color: color
            )
        }
    }

    static func statusDot(color: NSColor, frame: NSRect) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, ctx, b in
            MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: b.midX, y: b.midY), color: color, halo: color != GeekTheme.inkMuted)
        }
    }

    static func keyCap(text: String, highlight: NSColor?, frame: NSRect) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, ctx, b in
            ctx.drawRoundedRect(
                b.insetBy(dx: 0.5, dy: 0.5), radius: 5.5,
                fill: (highlight?.withAlphaComponent(0.14) ?? GeekTheme.inputBg).cgColor,
                stroke: (highlight?.withAlphaComponent(0.55) ?? GeekTheme.borderStrong).cgColor
            )
            GeekTheme.drawText(text, in: b.insetBy(dx: 4, dy: 0), font: .monospacedSystemFont(ofSize: 12.0, weight: .semibold), color: highlight ?? GeekTheme.inkPrimary, align: .center)
        }
    }

    static func shortcutBadge(symbol: String, pointSize: CGFloat = 13.0, frame: NSRect) -> GeekCustomDrawView {
        GeekCustomDrawView(frame: frame) { _, ctx, b in
            ctx.drawRoundedRect(b.insetBy(dx: 0.5, dy: 0.5), radius: 7.5, fill: GeekTheme.controlBg.cgColor, stroke: GeekTheme.border.cgColor)
            GeekTheme.drawSymbol(symbol, pointSize: pointSize, weight: .medium, in: b, alpha: 0.94, tint: GeekTheme.inkPrimary)
        }
    }
}

/// 服务和语言两种行沿用各自的绘制样式，悬停位置由整张表统一维护。
class PickerRowView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    var hovered: Bool {
        guard let table = enclosingScrollView?.documentView as? GeekClickableTableView,
              table.hoveredRow >= 0 else { return false }
        return table.row(for: self) == table.hoveredRow
    }
}

final class GeekClickableTableView: NSTableView {
    var onRowClicked: ((Int) -> Void)?
    private(set) var hoveredRow = -1
    private var scrollObserver: NSObjectProtocol?

    convenience init(in scroll: NSScrollView, columnID: String, rowSpacing: CGFloat) {
        self.init(frame: NSRect(origin: .zero, size: scroll.contentSize))
        style = .plain
        headerView = nil
        backgroundColor = .clear
        intercellSpacing = NSSize(width: 0, height: rowSpacing)
        selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(columnID))
        column.width = scroll.contentSize.width
        addTableColumn(column)

        // 滚动时旧行可能收不到 mouseExited。整张表只跟踪一个落点，惯性滚动也按当前视口重新命中。
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited, .mouseMoved],
                                       owner: self, userInfo: nil))
        scroll.contentView.postsBoundsChangedNotifications = true
        // NSTableView 离开窗口时会移除自身的滚动观察，使用独立的观察对象以便重新挂载。
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshHover() }
        }
    }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshHover()
    }

    override func reloadData() {
        super.reloadData()
        refreshHover()
    }

    private func refreshHover() {
        updateHover(at: window?.mouseLocationOutsideOfEventStream)
    }

    override func mouseEntered(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateHover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { updateHover(at: nil) }

    private func updateHover(at location: NSPoint?) {
        var next = -1
        if let location {
            let point = convert(location, from: nil)
            if visibleRect.contains(point) { next = row(at: point) }
        }
        guard next != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = next
        for index in [previous, next] where index >= 0 && index < numberOfRows {
            view(atColumn: 0, row: index, makeIfNecessary: false)?.needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        let r = row(at: convert(event.locationInWindow, from: nil))
        if r >= 0 { onRowClicked?(r) }
    }
}

final class OptionPopoverTableView: NSTableView {
    var onRowClicked: ((Int) -> Bool)?
    var onReorder: ((Int, Int) -> Void)?
    var onMoveHighlight: ((Int, Bool) -> Void)?
    var onConfirmHighlight: (() -> Void)?
    var onCancel: (() -> Void)?

    var multiSelect = false
    var isDark = true
    var reorderableCount = 0
    var options: [MSnipOptionItem] = [] {
        willSet { cancelReorder() }
        didSet { choices = nil }
    }
    private var choices: [OptionAXChoice]?
    private var press: (row: Int, start: NSPoint)?
    private var preview: OptionReorderPreview?

    // NSTableView 的 AXRow 是 AppKit 生成的代理，不会转发行视图的标签与按下动作。
    // 直接把逻辑选项暴露为单选 / 复选按钮；只在辅助工具请求时生成，无需实例化屏幕外的行视图。
    override func accessibilityRole() -> NSAccessibility.Role? { multiSelect ? .list : .radioGroup }
    override func accessibilityChildren() -> [Any]? {
        if choices == nil { choices = options.indices.map { OptionAXChoice(table: self, row: $0) } }
        return choices
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let window else { return self }
        let row = row(at: convert(window.convertPoint(fromScreen: point), from: nil))
        guard options.indices.contains(row) else { return self }
        return accessibilityChildren()?[row]
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // 拖动时原行会暂时隐藏，让表格持有从按下到松开的整次手势。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return reorderableCount > 0 ? self : hit
    }

    @discardableResult
    func moveOption(from row: Int, to target: Int) -> Bool {
        guard let onReorder, press == nil, row != target,
              (0..<reorderableCount).contains(row), (0..<reorderableCount).contains(target),
              options.indices.contains(row), options[row].isEnabled else { return false }
        onReorder(row, target)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = row(at: point)
        guard options.indices.contains(index), options[index].isEnabled else { return }
        guard index < reorderableCount else {
            _ = onRowClicked?(index)
            return
        }
        press = (index, point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let dy = convert(event.locationInWindow, from: nil).y - press.start.y
        if preview == nil {
            guard abs(dy) >= 4 else { return }
            let overlay = OptionReorderPreview(table: self, source: press.row)
            preview = overlay
            addSubview(overlay, positioned: .above, relativeTo: nil)
            NSCursor.closedHand.push()
        }
        guard let preview else { return }
        preview.update(offset: dy)
        if !visibleRect.contains(rect(ofRow: preview.destination)) {
            scrollRowToVisible(preview.destination)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        let point = convert(event.locationInWindow, from: nil)
        let target = preview?.destination
        cancelReorder()
        if let target {
            moveOption(from: press.row, to: target)
            return
        }
        // 重排后行视图可能还未重建，直接用列的几何范围判断，按下或松开在手柄上都不切换勾选。
        let frame = frameOfCell(atColumn: 0, row: press.row)
        guard row(at: point) == press.row, abs(point.x - press.start.x) < 5,
              max(press.start.x, point.x) < OptionRowView.gripFrame(in: frame).minX else { return }
        _ = onRowClicked?(press.row)
    }

    func cancelReorder() {
        press = nil
        guard let preview else { return }
        preview.removeFromSuperview()
        self.preview = nil
        NSCursor.pop()
        for row in 0..<reorderableCount {
            view(atColumn: 0, row: row, makeIfNecessary: false)?.isHidden = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelReorder() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func keyDown(with event: NSEvent) {
        if press != nil {
            if event.keyCode == 53 { cancelReorder() }
            return
        }
        switch event.keyCode {
        case 125, 126: onMoveHighlight?(event.keyCode == 125 ? 1 : -1, event.modifierFlags.contains(.option))
        case 36, 76, 49: onConfirmHighlight?()
        case 53: onCancel?()
        default: super.keyDown(with: event)
        }
    }
}

/// 拖动中只挪动已选服务的临时行。松手前不重排数据源，也不触发翻译或写设置。
private final class OptionReorderPreview: GeekFlippedView {
    private let source: Int
    private let step: CGFloat
    private let accent: NSColor
    private var cells: [OptionRowView] = []
    private(set) var destination: Int

    init(table: OptionPopoverTableView, source: Int) {
        self.source = source
        destination = source
        let count = table.reorderableCount
        let first = table.rect(ofRow: 0)
        step = table.rect(ofRow: 1).minY - first.minY
        accent = table.isDark ? GeekTheme.accent : MSnipUITheme.accent
        super.init(frame: first.union(table.rect(ofRow: count - 1)))
        wantsLayer = true
        for index in 0..<count {
            table.view(atColumn: 0, row: index, makeIfNecessary: true)?.isHidden = true
            let cell = OptionRowView(item: table.options[index], multiSelect: true, showLeadingGutter: true,
                                     keyboardFocused: false, dark: table.isDark, showsGrip: true, preview: true)
            cell.frame = CGRect(x: 0, y: CGFloat(index) * step, width: bounds.width, height: first.height)
            cells.append(cell)
            if index != source { addSubview(cell) }
        }
        let lifted = cells[source]
        lifted.floatingPosition = source + 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(table.isDark ? 0.5 : 0.23)
        shadow.shadowBlurRadius = 5
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        lifted.shadow = shadow
        addSubview(lifted)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(offset: CGFloat) {
        let y = min(max(0, CGFloat(source) * step + offset), CGFloat(cells.count - 1) * step)
        cells[source].setFrameOrigin(NSPoint(x: 0, y: GeekTheme.snap(y)))
        let target = Int((y / step).rounded())
        guard target != destination else { return }
        destination = target
        cells[source].floatingPosition = target + 1
        needsDisplay = true
        let animate = window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for (index, cell) in cells.enumerated() where index != source {
                let slot = index - (index > source ? 1 : 0)
                let row = slot + (slot >= target ? 1 : 0)
                let origin = NSPoint(x: 0, y: CGFloat(row) * step)
                if animate { cell.animator().setFrameOrigin(origin) } else { cell.setFrameOrigin(origin) }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let slot = CGRect(x: 6, y: CGFloat(destination) * step + 2, width: bounds.width - 12, height: step - 5)
        ctx.fillRoundedRect(slot, radius: 7, color: accent.withAlphaComponent(0.1).cgColor)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.strokeRoundedRect(slot, radius: 7, color: accent.withAlphaComponent(0.75).cgColor)
    }
}

private final class OptionAXChoice: NSAccessibilityElement {
    private weak var table: OptionPopoverTableView?
    private let row: Int
    private let id: String

    init(table: OptionPopoverTableView, row: Int) {
        self.table = table; self.row = row; id = table.options[row].id
        super.init()
    }
    private var item: MSnipOptionItem? {
        guard let table, table.options.indices.contains(row), table.options[row].id == id else { return nil }
        return table.options[row]
    }
    override func isAccessibilityElement() -> Bool { item != nil }
    override func accessibilityParent() -> Any? { table }
    override func accessibilityRole() -> NSAccessibility.Role? {
        if item?.isSectionHeader == true { return .staticText }
        return table?.multiSelect == true ? .checkBox : .radioButton
    }
    override func accessibilityLabel() -> String? { item?.title }
    override func accessibilityHelp() -> String? { item?.subtitle }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let table, row < table.reorderableCount, isAccessibilityEnabled() else { return nil }
        return [-1, 1].compactMap { delta in
            guard (0..<table.reorderableCount).contains(row + delta) else { return nil }
            return NSAccessibilityCustomAction(name: delta < 0 ? L("上移") : L("下移")) { [weak self] in
                guard let self, self.item != nil else { return false }
                return self.table?.moveOption(from: self.row, to: self.row + delta) == true
            }
        }
    }
    override func isAccessibilityEnabled() -> Bool { item?.isEnabled == true }
    override func accessibilityValue() -> Any? {
        item?.isSectionHeader == true ? nil : NSNumber(value: item?.isSelected == true)
    }
    override func accessibilityFrame() -> NSRect {
        guard item != nil, let table, let window = table.window else { return .zero }
        return window.convertToScreen(table.convert(table.rect(ofRow: row), to: nil))
    }
    override func accessibilityPerformPress() -> Bool { isAccessibilityEnabled() && table?.onRowClicked?(row) == true }
}

final class OptionRowView: NSView {
    let item: MSnipOptionItem
    let multiSelect: Bool
    let showLeadingGutter: Bool
    let keyboardFocused: Bool
    let dark: Bool
    let isFirstRow: Bool
    let showsGrip: Bool
    var floatingPosition = 0 { didSet { needsDisplay = true } }
    static let gripWidth: CGFloat = 24
    // 浮起的行使用白色前景，深色外观下也要保证底色足够深。
    private static let dragFill = MSnipUITheme.rgba(0x1365D6FF)
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    private var gripHovered = false { didSet { if oldValue != gripHovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(
        item: MSnipOptionItem, multiSelect: Bool, showLeadingGutter: Bool,
        keyboardFocused: Bool, dark: Bool, isFirstRow: Bool = false,
        showsGrip: Bool = false, preview: Bool = false
    ) {
        self.item = item
        self.multiSelect = multiSelect
        self.showLeadingGutter = showLeadingGutter
        self.keyboardFocused = keyboardFocused
        self.dark = dark
        self.isFirstRow = isFirstRow
        self.showsGrip = showsGrip
        super.init(frame: .zero)
        guard !preview else { return }
        toolTip = item.isSectionHeader ? nil : rowTip
        var opts: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        if showsGrip { opts.insert(.mouseMoved) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: opts, owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    private var rowTip: String {
        guard let sub = item.subtitle, !sub.isEmpty else { return item.title }
        return "\(item.title) · \(sub)"
    }

    private var subtitleColor: NSColor {
        if multiSelect && item.isEnabled { return dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary }
        return dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
    }

    static func gripFrame(in row: CGRect) -> CGRect {
        CGRect(x: row.maxX - 6 - gripWidth, y: row.minY, width: gripWidth, height: row.height)
    }
    var gripRect: CGRect { Self.gripFrame(in: bounds) }

    override func resetCursorRects() {
        guard item.isEnabled else { return }
        guard showsGrip else { addCursorRect(bounds, cursor: .pointingHand); return }
        let (body, handle) = bounds.divided(atDistance: gripRect.minX, from: .minXEdge)
        addCursorRect(body, cursor: .pointingHand)
        addCursorRect(handle, cursor: .openHand)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) {
        if item.isEnabled { hovered = true; mouseMoved(with: event) }
    }
    override func mouseMoved(with event: NSEvent) {
        guard showsGrip else { return }
        let onGrip = convert(event.locationInWindow, from: nil).x >= gripRect.minX
        guard onGrip != gripHovered else { return }
        gripHovered = onGrip
        toolTip = onGrip ? L("拖动排序") + "  ⌥↑ / ⌥↓" : rowTip
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        if gripHovered { gripHovered = false; toolTip = rowTip }
    }

    private func drawGrip(_ ctx: CGContext, accent: NSColor) {
        let grip = gripRect
        if floatingPosition > 0 {
            GeekTheme.drawText("#\(floatingPosition)", in: grip, font: .monospacedDigitSystemFont(ofSize: 11, weight: .bold),
                               color: .white, align: .center)
            return
        }
        let ink = dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary
        if gripHovered {
            ctx.fillRoundedRect(grip.insetBy(dx: 3, dy: 4), radius: 5, color: accent.withAlphaComponent(0.16).cgColor)
        }
        ctx.setFillColor((gripHovered ? accent : ink).cgColor)
        for dx: CGFloat in [-2.25, 2.25] {
            for dy: CGFloat in [-4.5, 0, 4.5] {
                ctx.fillEllipse(in: CGRect(x: grip.midX + dx - 1.25, y: grip.midY + dy - 1.25, width: 2.5, height: 2.5))
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if item.isSectionHeader {
            if !isFirstRow {
                ctx.setFillColor((dark ? GeekTheme.divider : MSnipUITheme.borderHairline).cgColor)
                ctx.fill(CGRect(x: 12, y: 2.5, width: max(0, bounds.width - 24), height: 0.75))
            }
            let textY: CGFloat = isFirstRow ? 3 : 6
            GeekTheme.drawText(
                item.title,
                in: CGRect(x: 13, y: textY, width: max(20, bounds.width - 26), height: bounds.height - textY),
                font: .systemFont(ofSize: 10.5, weight: .semibold),
                color: dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
            )
            return
        }
        let r = bounds.insetBy(dx: 6, dy: 1.5)
        let accent = dark ? GeekTheme.accent : MSnipUITheme.accent
        let showHover = hovered || keyboardFocused

        let lifted = floatingPosition > 0
        if lifted {
            ctx.fillRoundedRect(r, radius: 7, color: Self.dragFill.cgColor)
        } else if item.isEnabled && (item.isSelected || showHover) {
            let fill: NSColor
            if item.isSelected && !multiSelect {
                fill = dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill
            } else if showHover {
                fill = dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill
            } else {
                fill = (dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill).withAlphaComponent(dark ? 0.11 : 0.08)
            }
            ctx.fillRoundedRect(r, radius: 7.0, color: fill.cgColor)
            if keyboardFocused && showsGrip {
                ctx.strokeRoundedRect(r, radius: 7, color: accent.withAlphaComponent(0.65).cgColor)
            }
        }

        var leftX: CGFloat = showLeadingGutter ? 32 : 14
        if multiSelect {
            let boxSize: CGFloat = 14
            let boxRect = CGRect(x: 13, y: round((bounds.height - boxSize) * 0.5), width: boxSize, height: boxSize)
            if item.isSelected {
                ctx.fillRoundedRect(boxRect, radius: 4.0, color: (lifted ? NSColor.white : accent).cgColor)
                GeekTheme.drawSymbol("checkmark", pointSize: 8.5, weight: .bold, in: boxRect, alpha: 1.0, tint: lifted ? Self.dragFill : .white)
            } else {
                let stroke: NSColor = !item.isEnabled
                    ? (dark ? GeekTheme.divider : MSnipUITheme.borderHairline)
                    : (showHover ? accent.withAlphaComponent(0.65) : (dark ? GeekTheme.borderStrong : MSnipUITheme.borderStrong))
                ctx.strokeRoundedRect(boxRect, radius: 4.0, color: stroke.cgColor, lineWidth: 1.1)
            }
            leftX = 33
        } else if item.isSelected {
            GeekTheme.drawSymbol("checkmark", pointSize: 11.0, weight: .bold, in: CGRect(x: 13, y: 0, width: 14, height: bounds.height), alpha: 1.0, tint: accent)
        } else if let sym = item.symbol {
            let tint = item.isEnabled ? (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary) : (dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted)
            GeekTheme.drawSymbol(sym, pointSize: 11.5, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: bounds.height), alpha: 0.9, tint: tint)
        }

        let titleColor: NSColor
        if lifted {
            titleColor = .white
        } else if !item.isEnabled {
            titleColor = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        } else if item.isSelected {
            titleColor = accent
        } else {
            titleColor = dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
        }

        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: item.isSelected ? .semibold : .medium)
        if showsGrip { drawGrip(ctx, accent: accent) }
        let rightEdge = showsGrip ? gripRect.minX - 4 : bounds.width - 14
        var maxTitleRight = rightEdge
        if let sub = item.subtitle, !sub.isEmpty {
            let subFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
            let subW = GeekTheme.measureTextWidth(sub, font: subFont)
            let titleW = GeekTheme.measureTextWidth(item.title, font: titleFont)
            if leftX + min(titleW, 176) + 10 + subW <= rightEdge + 2 {
                GeekTheme.drawText(
                    sub,
                    in: CGRect(x: rightEdge - subW, y: 0, width: subW + 2, height: bounds.height),
                    font: subFont,
                    color: lifted ? .white : subtitleColor,
                    align: .right
                )
                maxTitleRight = rightEdge - subW - 8
            }
        }
        GeekTheme.drawText(
            item.title,
            in: CGRect(x: leftX, y: 0, width: max(36, maxTitleRight - leftX), height: bounds.height),
            font: titleFont,
            color: titleColor
        )
    }
}

final class OptionFooterRowView: NSView {
    let dark: Bool
    var onClick: (() -> Void)?
    private var title: String = ""
    private var symbol: String?
    private var isDestructive = false
    private var isEnabled = true
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(dark: Bool) {
        self.dark = dark
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    func configure(title: String, symbol: String?, isDestructive: Bool, isEnabled: Bool) {
        self.title = title
        self.symbol = symbol
        self.isDestructive = isDestructive
        self.isEnabled = isEnabled
        if !isEnabled { hovered = false }
        window?.invalidateCursorRects(for: self)
        needsDisplay = true
    }

    override func resetCursorRects() { if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if isEnabled && hovered {
            let r = bounds.insetBy(dx: 6, dy: 1.5)
            let fill = isDestructive
                ? (dark ? GeekTheme.danger : MSnipUITheme.danger).withAlphaComponent(0.12)
                : (dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill)
            ctx.fillRoundedRect(r, radius: 7.0, color: fill.cgColor)
        }
        let fg: NSColor
        if !isEnabled {
            fg = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        } else if isDestructive {
            fg = hovered ? (dark ? GeekTheme.danger : MSnipUITheme.danger) : (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
        } else {
            fg = hovered ? (dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary) : (dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
        }
        var leftX: CGFloat = 14
        if let sym = symbol {
            GeekTheme.drawSymbol(sym, pointSize: 11.0, weight: .medium, in: CGRect(x: 13, y: 0, width: 15, height: bounds.height), alpha: isEnabled ? 0.92 : 0.65, tint: fg)
            leftX = 33
        }
        GeekTheme.drawText(
            title,
            in: CGRect(x: leftX, y: 0, width: max(40, bounds.width - leftX - 14), height: bounds.height),
            font: .systemFont(ofSize: isEnabled ? 12.0 : 11.0, weight: isEnabled ? .medium : .regular),
            color: fg
        )
    }
}
