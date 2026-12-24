import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 紧凑单行主工具栏组装扩展（分组工具带 `▾` 二级样式弹出指示，复刻参考图清爽白底工具条布局）
extension ToolbarView {
    func rebuildItems() {
        var list: [HitItem] = []
        var x: CGFloat = showsDragHandle ? (Self.gripWidth + 1) : 4
        let h: CGFloat = 26
        let y: CGFloat = (Self.barHeight - h) * 0.5

        if isRecordingMode && !isPinEditorMode {
            buildRecordingSetupItems(x: &x, y: y, h: h, into: &list)
            leadingUndoWidth = 0; hiddenUndoWidth = 0
            items = list
            let totalW = x + 4
            if abs(frame.width - totalW) > 0.5 { setFrameSize(NSSize(width: totalW, height: Self.barHeight)) }
            return
        }

        // 0) 撤销 / 重做：有可撤销或可重做的步骤时才显示，放在最左端。工具栏靠选区右缘对齐，
        // 它们出现时只向左伸出，其余按钮不挪位置（居中或拖动过的工具栏由放置方按 leadingUndoWidth 补偿）
        var pairEnd = x
        var pair: [HitItem] = []
        pair.append(iconAction(x: &pairEnd, y: y, h: h, symbol: "arrow.uturn.backward", tip: L("撤销 (⌘Z)"), enabled: canUndo, action: .undo))
        pair.append(iconAction(x: &pairEnd, y: y, h: h, symbol: "arrow.uturn.forward", tip: L("重做 (⌘⇧Z)"), enabled: canRedo, action: .redo))
        pairEnd = appendDivider(at: pairEnd, into: &pair)
        if canUndo || canRedo {
            list += pair
            leadingUndoWidth = pairEnd - x; hiddenUndoWidth = 0
            x = pairEnd
        } else {
            leadingUndoWidth = 0; hiddenUndoWidth = pairEnd - x
        }

        // 1) 6 组精简核心标注工具（形状▾ / 画笔▾ / 箭头 / 文字▾ / 序号① / 打码▾）
        let shapeActive = (activeTool == .rect || activeTool == .ellipse || activeTool == .spotlight)
        let curShape = shapeActive ? activeTool! : lastShapeTool
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: curShape.sfSymbolName,
            hasChevron: true,
            active: shapeActive,
            tip: L("形状：矩形 (%@) / 椭圆 (⇧%@) / 聚光灯高亮", keyUpper(.rect), keyUpper(.rect)),
            targetTool: shapeActive ? nil : curShape
        ))

        let brushActive = (activeTool == .pen || activeTool == .highlighter || activeTool == .line)
        let curBrush = brushActive ? activeTool! : lastBrushTool
        let brushSym = (curBrush == .pen) ? "pencil" : curBrush.sfSymbolName
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: brushSym,
            hasChevron: true,
            active: brushActive,
            tip: L("画笔 (%@) / 荧光笔 (⇧%@) / 直线 (4)", keyUpper(.pen), keyUpper(.pen)),
            targetTool: brushActive ? nil : curBrush
        ))

        let arrowActive = (activeTool == .arrow)
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: ToolKind.arrow.sfSymbolName,
            hasChevron: true,
            active: arrowActive,
            tip: L("箭头指示 (%@)", keyUpper(.arrow)),
            targetTool: arrowActive ? nil : .arrow
        ))

        let textActive = (activeTool == .text)
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: "character",
            hasChevron: true,
            active: textActive,
            tip: L("文字标注 (%@ · 拖拽可拉出引导线 · %@ 切胶囊底)", keyUpper(.text), keyUpper(.textCapsule)),
            targetTool: textActive ? nil : .text
        ))

        let stepActive = (activeTool == .step)
        let clampedStep = min(50, max(1, nextStepNumber))
        let stepSym = NSImage(systemSymbolName: "\(clampedStep).circle", accessibilityDescription: nil) != nil
            ? "\(clampedStep).circle"
            : "1.circle"
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: stepSym,
            hasChevron: false,
            active: stepActive,
            tip: L("步骤序号 ①②③ (%@ · 拖拽可拉出箭头)", keyUpper(.step)),
            targetTool: stepActive ? nil : .step
        ))

        let redactActive = (activeTool == .mosaic || activeTool == .gaussianBlur)
        let curRedact = redactActive ? activeTool! : lastRedactTool
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: curRedact.sfSymbolName,
            hasChevron: true,
            active: redactActive,
            tip: L("马赛克 (%@) / 高斯毛玻璃 (⇧%@)", keyUpper(.mosaic), keyUpper(.mosaic)),
            targetTool: redactActive ? nil : curRedact
        ))

        let eraserActive = (activeTool == .eraser)
        list.append(groupedToolItem(
            x: &x, y: y, h: h,
            symbol: "eraser",
            hasChevron: false,
            active: eraserActive,
            tip: L("橡皮擦：点击或涂抹擦除标注 (%@)", keyUpper(.eraser)),
            targetTool: eraserActive ? nil : .eraser
        ))

        if isPinEditorMode {
            if showsPinEditorActions {
                x = appendDivider(at: x, into: &list)
                list.append(iconAction(x: &x, y: y, h: h, symbol: "xmark", tip: L("放弃修改 (Esc)"), enabled: true, tint: MSnipUITheme.danger, action: .cancel))
                list.append(primaryConfirmItem(x: &x, y: y, h: h, label: L("完成"), tip: L("更新贴图 (↩)")))
            }
        } else {
            x = appendDivider(at: x, into: &list)
            // 3) 页面内交互与多模态功能键（长截图 / 录视频 / 页内实况识字 / 页内翻译）
            list.append(iconAction(x: &x, y: y, h: h, symbol: "msnip.longshot", tip: L("滚动长截图 (%@)", keyUpper(.longShot)), enabled: true, action: .startLongShot))
            list.append(iconAction(x: &x, y: y, h: h, symbol: "video", tip: L("选区录制 GIF / MP4 视频 (%@)", keyUpper(.record)), enabled: true, action: .startRecording))
            let ocrTip: String = switch ocrPresentation {
            case .auto:       L("提取文字：小块区域直接复制，大区域打开双栏对照 (%@ · ⌥+点击换另一种)", keyUpper(.ocr))
            case .dualPane:   L("提取文字：打开双栏对照面板 (%@ · ⌥+点击静默复制)", keyUpper(.ocr))
            case .silentCopy: L("提取文字：关闭截图并静默识别复制 (%@ · ⌥+点击打开双栏面板)", keyUpper(.ocr))
            }
            list.append(iconAction(
                x: &x, y: y, h: h,
                symbol: "text.viewfinder",
                tip: ocrTip,
                enabled: true,
                tint: Self.inkDark,
                action: .ocr(optionHeld: false)
            ))
            list.append(iconAction(
                x: &x, y: y, h: h,
                symbol: "function",
                tip: L("识别 LaTeX 数学公式与实时预览 (⇧%@)", keyUpper(.ocr)),
                enabled: true,
                tint: Self.inkDark,
                action: .recognizeLatex
            ))
            let trTip: String = inPlaceTranslateActive
                ? L("正在页内原位翻译：按住画面对比原图，按 ↩ 复制翻译图（再次点击还原 · ⌥+点击打开双栏面板）")
                : (translateAutoOpenDualPane
                    ? L("截图翻译：直接打开双栏流式翻译面板 (%@ · ⌥+点击原位译文)", keyUpper(.translate))
                    : L("截图翻译：原位替换译文 (%@ · ⌥+点击打开双栏流式面板)", keyUpper(.translate)))
            list.append(iconAction(
                x: &x, y: y, h: h,
                symbol: "character.bubble",
                tip: trTip,
                enabled: true,
                active: inPlaceTranslateActive,
                tint: inPlaceTranslateActive ? Self.accentBlue : Self.inkDark,
                action: .toggleInPlaceTranslate
            ))

            x = appendDivider(at: x, into: &list)

            // 4) 终态输出组：贴图 / 保存 / 关闭 / 醒目蓝色复制主胶囊
            let pinTip = pinHint.isEmpty ? L("贴到桌面 (%@)", keyUpper(.pin)) : L("贴到桌面 (%@ / %@)", keyUpper(.pin), pinHint)
            list.append(iconAction(x: &x, y: y, h: h, symbol: "pin", tip: pinTip, enabled: true, action: .pin))
            let saveIconRect = CGRect(x: x, y: y, width: 24, height: h)
            x += 24
            list.append(HitItem(
                rect: saveIconRect,
                tooltip: L("一键保存到默认目录 (%@ · ⌘S 另存为)", keyUpper(.quickSave)),
                enabled: true,
                visual: .icon(symbol: "square.and.arrow.down", active: false, tint: Self.inkDark, hoverTint: nil),
                action: .quickSave
            ))
            let saveMenuRect = CGRect(x: x, y: y, width: 13, height: h)
            x += 15
            list.append(HitItem(
                rect: saveMenuRect,
                tooltip: L("选择其他保存目录 / 另存为 (⌘S)"),
                enabled: true,
                visual: .saveChevron,
                action: .save
            ))
            list.append(iconAction(x: &x, y: y, h: h, symbol: "xmark", tip: L("直接退出截图 (%@)", keyUpper(.cancel)), enabled: true, tint: MSnipUITheme.inkSecondary, action: .cancel))
            list.append(primaryConfirmItem(x: &x, y: y, h: h, label: L("复制"), tip: L("复制到剪贴板 (%@ / ↩ / 双击选区)", keyUpper(.copy))))
        }

        items = list
        let totalW = x + 4
        if abs(frame.width - totalW) > 0.5 {
            setFrameSize(NSSize(width: totalW, height: Self.barHeight))
        }
    }

    private func groupedToolItem(
        x: inout CGFloat,
        y: CGFloat,
        h: CGFloat,
        symbol: String,
        hasChevron: Bool,
        active: Bool,
        tip: String,
        targetTool: ToolKind?
    ) -> HitItem {
        let w: CGFloat = hasChevron ? 36 : 27
        let rect = CGRect(x: x, y: y, width: w, height: h)
        x += w + 2
        return HitItem(
            rect: rect,
            tooltip: tip,
            enabled: true,
            visual: .groupedTool(symbol: symbol, hasChevron: hasChevron, active: active),
            action: .selectTool(targetTool)
        )
    }

    func appendDivider(at x: CGFloat, into list: inout [HitItem]) -> CGFloat {
        let divRect = CGRect(x: x + 2, y: 7, width: 1, height: Self.barHeight - 14)
        list.append(HitItem(rect: divRect, tooltip: "", enabled: false, visual: .divider, action: .cancel))
        return x + 7
    }

    func iconAction(
        x: inout CGFloat,
        y: CGFloat,
        h: CGFloat,
        symbol: String,
        tip: String,
        enabled: Bool,
        active: Bool = false,
        tint: NSColor = ToolbarView.inkDark,
        prominent: Bool = false,
        action: Action
    ) -> HitItem {
        let w: CGFloat = prominent ? 31 : 27
        let rect = CGRect(x: x, y: y, width: w, height: h)
        x += w + 2
        return HitItem(
            rect: rect,
            tooltip: tip,
            enabled: enabled,
            visual: .icon(symbol: symbol, active: active || prominent, tint: tint, hoverTint: nil),
            action: action
        )
    }

    private func primaryConfirmItem(
        x: inout CGFloat,
        y: CGFloat,
        h: CGFloat,
        label: String,
        tip: String
    ) -> HitItem {
        let font = NSFont.systemFont(ofSize: 12.0, weight: .medium)
        let symW = GeekTheme.symbolEntry("checkmark", pointSize: 10.5, weight: .semibold)?.pointSize.width ?? 10
        let textW = GeekTheme.measureTextWidth(label, font: font)
        let w: CGFloat = max(62, ceil(symW + 4.5 + textW + 20))
        let rect = CGRect(x: x + 2, y: y + 0.5, width: w, height: h - 1.0)
        x += 2 + w
        return HitItem(
            rect: rect,
            tooltip: tip,
            enabled: true,
            visual: .primaryConfirm(label: label, symW: symW, textW: textW),
            action: .confirmCopy
        )
    }
}

// MARK: - 二级属性工具栏视图

/// 二级标注样式悬浮子栏：承载「子形态切换 + 连续可拖拽大小进度条（支持方向键/滚轮同步）+ 预设颜色 + 吸管」
final class ToolbarSubbarView: NSView, SurfaceRefreshable {
    var onAction: ((ToolbarView.Action) -> Void)?

    var activeTool: ToolKind? { didSet { if oldValue != activeTool { refresh() } } }
    var lineWidth: CGFloat = 3.0 {
        didSet {
            let clamped = min(Self.maxStroke, max(Self.minStroke, lineWidth))
            if abs(lineWidth - clamped) > 0.001 { lineWidth = clamped }
            if abs(oldValue - lineWidth) > 0.001 { needsDisplay = true }
        }
    }
    var colorIndex: Int = 0 { didSet { if oldValue != colorIndex { refresh() } } }
    var customColor: RGBAColor? { didSet { if oldValue != customColor { refresh() } } }
    var eyedropperActive: Bool = false { didSet { if oldValue != eyedropperActive { refresh() } } }
    var textCapsule: Bool = false { didSet { if oldValue != textCapsule { refresh() } } }
    var arrowStyle: ArrowStyle = .classic { didSet { if oldValue != arrowStyle { refresh() } } }
    var dashed: Bool = false { didSet { if oldValue != dashed { refresh() } } }
    var shapeStyle: ShapeStyle = .stroke { didSet { if oldValue != shapeStyle { refresh() } } }
    var isPinEditorMode: Bool = false { didSet { if oldValue != isPinEditorMode { refresh() } } }

    static let minStroke: CGFloat = 1.0
    static let maxStroke: CGFloat = 18.0
    static let subHeight: CGFloat = 32

    private enum SlotVisual {
        case toolSymbol(String, Bool)
        case shapeStyle(ShapeStyle, Bool, Bool)
        case arrowStyle(ArrowStyle, Bool)
        case dashed(Bool)
        case capsule(String, Bool)
        case sizeDot(CGFloat, CGFloat)
        case badge(String, String, NSColor, CGFloat, CGFloat)
        case swatch(RGBAColor, Bool)
        case eyedropper(Bool, RGBAColor?)
    }

    private struct Slot {
        let rect: CGRect
        let tip: String
        let action: ToolbarView.Action
        let visual: SlotVisual
    }

    private var slots: [Slot] = []
    private var sepXs: [CGFloat] = []
    private var sliderHitRect: CGRect = .zero
    private var sliderTrackMinX: CGFloat = 0
    private var sliderTrackMaxX: CGFloat = 0
    private var sliderLabelX: CGFloat = 0
    private var hoveredIndex: Int?
    private var hoveredSlider = false { didSet { if oldValue != hoveredSlider { needsDisplay = true } } }
    private var isDraggingSlider = false { didSet { if oldValue != isDraggingSlider { needsDisplay = true } } }
    private let glassCompanion = MSnipGlassCompanion(role: .overlayBar, cornerRadius: 8.0)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: Self.subHeight))
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 7
        layer?.shadowOffset = CGSize(width: 0, height: 2)
        refresh()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override var isHidden: Bool {
        didSet {
            if isHidden { clearHover() }
            _ = glassCompanion.sync(for: self)
        }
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

    override func mouseMoved(with event: NSEvent) {
        updateHover(atLocalPoint: convert(event.locationInWindow, from: nil))
    }

    func updateHover(atLocalPoint p: CGPoint) {
        guard !isDraggingSlider else { return }
        let onSlider = sliderHitRect.contains(p)
        let idx = onSlider ? nil : slots.firstIndex(where: { $0.rect.contains(p) })
        if onSlider || idx != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if hoveredSlider != onSlider || idx != hoveredIndex {
            hoveredSlider = onSlider
            hoveredIndex = idx
            needsDisplay = true
        }
        if onSlider {
            FloatingTooltipHUD.show(L("拖动进度条调节大小（方向键 ↑↓←→ 或滚轮也可快速调大缩小）"), anchorRectInView: sliderHitRect, of: self)
        } else if let i = idx, slots.indices.contains(i) {
            FloatingTooltipHUD.show(slots[i].tip, anchorRectInView: slots[i].rect, of: self)
        } else {
            FloatingTooltipHUD.hide(for: self)
        }
    }

    func clearHover() {
        FloatingTooltipHUD.hide(for: self)
        if hoveredIndex != nil || hoveredSlider {
            hoveredIndex = nil; hoveredSlider = false; needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) { clearHover() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { clearHover(); glassCompanion.detach() }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        let p = convert(event.locationInWindow, from: nil)
        if sliderHitRect.contains(p) {
            isDraggingSlider = true
            updateStroke(atX: p.x)
            return
        }
        if let hit = slots.first(where: { $0.rect.contains(p) }) {
            onAction?(hit.action)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingSlider else { return }
        let p = convert(event.locationInWindow, from: nil)
        updateStroke(atX: p.x)
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingSlider = false
    }

    override func scrollWheel(with event: NSEvent) {
        let delta: CGFloat = event.scrollingDeltaY > 0 ? 1.0 : (event.scrollingDeltaY < 0 ? -1.0 : 0)
        guard abs(delta) > 0.01 else { return }
        let next = min(Self.maxStroke, max(Self.minStroke, (lineWidth + delta).rounded()))
        lineWidth = next
        onAction?(.selectStroke(next))
    }

    private func updateStroke(atX x: CGFloat) {
        let span = max(1, sliderTrackMaxX - sliderTrackMinX)
        let t = min(1.0, max(0.0, (x - sliderTrackMinX) / span))
        let raw = Self.minStroke + t * (Self.maxStroke - Self.minStroke)
        let snapped = raw.rounded()
        if abs(snapped - lineWidth) > 0.01 {
            lineWidth = snapped
            onAction?(.selectStroke(snapped))
        } else {
            needsDisplay = true
        }
    }

    func refresh() {
        sepXs.removeAll()
        var list: [Slot] = []
        var x: CGFloat = 4
        let h: CGFloat = 24
        let y: CGFloat = (Self.subHeight - h) * 0.5

        // 1) 同组工具二级子形态切换（形状组 / 画笔组 / 打码组 / 文字胶囊开关）
        if let tool = activeTool {
            let variants: [(ToolKind, String, String)] = {
                switch tool {
                case .rect, .ellipse, .spotlight:
                    return [(.rect, "rectangle", L("矩形框 (R)")), (.ellipse, "circle", L("椭圆圈记 (⇧R)")), (.spotlight, "light.max", L("聚光灯高亮（框内清晰、框外柔和压暗）"))]
                case .pen, .highlighter, .line:
                    return [(.pen, "pencil", L("自由画笔 (D)")), (.highlighter, "highlighter", L("荧光马克笔 (⇧D)")), (.line, "line.diagonal", L("直线 (4)"))]
                case .mosaic, .gaussianBlur:
                    return [(.mosaic, "checkerboard.rectangle", L("像素马赛克 (M)")), (.gaussianBlur, "drop.circle", L("高斯毛玻璃 (⇧M)"))]
                default:
                    return []
                }
            }()

            for (vTool, sym, tip) in variants {
                let r = CGRect(x: x, y: y, width: 25, height: h); x += 26
                list.append(Slot(rect: r, tip: tip, action: .selectTool(vTool), visual: .toolSymbol(sym, tool == vTool)))
            }

            var hasLeadingVariant = !variants.isEmpty

            if tool == .rect || tool == .ellipse {
                x = addSeparator(at: x)
                let isEll = (tool == .ellipse)
                let modes: [(ShapeStyle, String)] = [(.stroke, L("实线空心框")), (.dashed, L("虚线框")), (.filled, L("半透明填充"))]
                for (mode, tip) in modes {
                    let r = CGRect(x: x, y: y, width: 23, height: h); x += 24
                    list.append(Slot(rect: r, tip: tip, action: .selectShapeStyle(mode), visual: .shapeStyle(mode, isEll, shapeStyle == mode)))
                }
                hasLeadingVariant = true
            } else if tool == .arrow {
                let styles: [(ArrowStyle, String)] = [
                    (.classic, L("经典实心箭头（选中后拖中点可弯成曲线）")),
                    (.tapered, L("渐宽实心箭头（选中后拖中点可弯成曲线）")),
                    (.openV, L("纤细开放箭头（选中后拖中点可弯成曲线）")),
                    (.double, L("双向箭头（选中后拖中点可弯成曲线）"))
                ]
                for (st, tip) in styles {
                    let r = CGRect(x: x, y: y, width: 24, height: h); x += 25
                    list.append(Slot(rect: r, tip: tip, action: .selectArrowStyle(st), visual: .arrowStyle(st, arrowStyle == st)))
                }
                let dr = CGRect(x: x, y: y, width: 22, height: h); x += 23
                list.append(Slot(rect: dr, tip: L("切换实线 / 虚线箭杆"), action: .toggleDashed, visual: .dashed(dashed)))
                hasLeadingVariant = true
            } else if tool == .line {
                let dr = CGRect(x: x, y: y, width: 22, height: h); x += 23
                list.append(Slot(rect: dr, tip: L("切换实线 / 虚线（选中后拖中点可弯成曲线）"), action: .toggleDashed, visual: .dashed(dashed)))
                hasLeadingVariant = true
            } else if tool == .text {
                let capLabel = L("胶囊底")
                let capW = max(54, ceil(GeekTheme.measureTextWidth(capLabel, font: .systemFont(ofSize: 11, weight: .semibold)) + 14))
                let r = CGRect(x: x, y: y, width: capW, height: h); x += capW + 2
                list.append(Slot(rect: r, tip: L("切换圆角胶囊底色标签 (K / ⌘B)"), action: .toggleTextCapsule, visual: .capsule(capLabel, textCapsule)))
                hasLeadingVariant = true
            }

            if hasLeadingVariant {
                x = addSeparator(at: x)
            }
        }

        let quickSizes: [(CGFloat, CGFloat, String)] = [(2.0, 2.3, L("小号 (2)")), (5.0, 3.8, L("中号 (5)")), (10.0, 5.4, L("大号 (10)"))]
        for (presetW, dotR, tip) in quickSizes {
            let r = CGRect(x: x, y: y, width: 18, height: h); x += 18
            list.append(Slot(rect: r, tip: tip, action: .selectStroke(presetW), visual: .sizeDot(presetW, dotR)))
        }
        x += 2
        let sliderW: CGFloat = 86
        sliderHitRect = CGRect(x: x, y: 2, width: sliderW, height: Self.subHeight - 4)
        sliderTrackMinX = x + 5
        sliderTrackMaxX = x + 59
        sliderLabelX = x + 65
        x += sliderW

        // 马赛克/毛玻璃/橡皮擦/聚光灯无需选颜色；马赛克/毛玻璃右侧提供「一键隐码」，橡皮擦右侧提供「清空」
        let usesColor = (activeTool != .mosaic && activeTool != .gaussianBlur && activeTool != .eraser && activeTool != .spotlight)
        if activeTool == .mosaic || activeTool == .gaussianBlur {
            x = addSeparator(at: x)
            let redLabel = L("一键隐码")
            let symW = GeekTheme.symbolEntry("eye.slash", pointSize: 13.0, weight: .medium)?.pointSize.width ?? 15
            let textW = GeekTheme.measureTextWidth(redLabel, font: .systemFont(ofSize: 11.5, weight: .semibold))
            let redW = max(78, ceil(symW + 5 + textW + 14))
            let redRect = CGRect(x: x, y: y, width: redW, height: h); x += redW
            list.append(Slot(
                rect: redRect,
                tip: L("一键智能隐私打码：自动识别并遮盖 API Key、邮箱、手机号、身份证与 IP"),
                action: .autoRedact,
                visual: .badge("eye.slash", redLabel, ToolbarView.accentBlue, symW, textW)
            ))
        } else if activeTool == .eraser {
            x = addSeparator(at: x)
            let clrLabel = L("清空")
            let symW = GeekTheme.symbolEntry("trash", pointSize: 13.0, weight: .medium)?.pointSize.width ?? 14
            let textW = GeekTheme.measureTextWidth(clrLabel, font: .systemFont(ofSize: 11.5, weight: .semibold))
            let clrW = max(64, ceil(symW + 5 + textW + 14))
            let clrRect = CGRect(x: x, y: y, width: clrW, height: h); x += clrW
            list.append(Slot(
                rect: clrRect,
                tip: L("清空当前全部标注（可用 ⌘Z 撤销）"),
                action: .clearAnnotations,
                visual: .badge("trash", clrLabel, MSnipUITheme.danger, symW, textW)
            ))
        } else if usesColor {
            x = addSeparator(at: x)
            for (idx, color) in RGBAColor.presets.enumerated() {
                let r = CGRect(x: x, y: y, width: 19, height: h); x += 19
                list.append(Slot(rect: r, tip: L("切换标注颜色"), action: .selectColor(idx), visual: .swatch(color, customColor == nil && colorIndex == idx)))
            }
            if !isPinEditorMode {
                let pr = CGRect(x: x + 2, y: y, width: 27, height: h); x += 29
                list.append(Slot(rect: pr, tip: L("屏幕取色吸管 (I / ⌥+点击)"), action: .toggleEyedropper, visual: .eyedropper(eyedropperActive, customColor)))
            }
        }
        slots = list; setFrameSize(NSSize(width: x + 4, height: Self.subHeight)); needsDisplay = true
    }

    private func addSeparator(at x: CGFloat) -> CGFloat { sepXs.append(x + 2); return x + 7 }

    private func formattedSizeReadout() -> String {
        switch activeTool {
        case .text: return "\(Int(min(64.0, max(12.0, round(10.0 + lineWidth * 3.0)))))"
        case .mosaic, .gaussianBlur, .eraser: return "\(Int(min(36.0, max(6.0, round(4.0 + lineWidth * 1.8)))))"
        default: return "\(Int(lineWidth.rounded()))"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !glassCompanion.sync(for: self) {
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: bounds, radius: 8.0)
        }
        ctx.saveGState()
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        for sx in sepXs {
            ctx.fill(CGRect(x: sx, y: 7, width: 1, height: Self.subHeight - 14))
        }
        ctx.restoreGState()

        for (i, s) in slots.enumerated() {
            drawSlot(s, hovered: hoveredIndex == i, in: ctx)
        }
        drawSizeSlider(in: ctx)
    }

    @inline(never)
    private func drawSlot(_ s: Slot, hovered hov: Bool, in ctx: CGContext) {
        let rect = s.rect
        switch s.visual {
        case .toolSymbol(let sym, let sel):
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: sel, hovered: hov)
            ToolbarView.drawToolbarIcon(sym, in: rect, baseSize: 13.0, alpha: 0.96, tint: sel ? ToolbarView.accentBlue : ToolbarView.inkDark)
        case .shapeStyle(let mode, let isEll, let sel):
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: sel, hovered: hov)
            ToolbarView.drawShapeStyleGlyph(mode, isEllipse: isEll, in: rect, tint: sel ? ToolbarView.accentBlue : ToolbarView.inkDark, ctx: ctx)
        case .arrowStyle(let st, let sel):
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: sel, hovered: hov)
            ToolbarView.drawArrowStyleGlyph(st, in: rect, tint: sel ? ToolbarView.accentBlue : ToolbarView.inkDark, ctx: ctx)
        case .dashed(let on):
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: on, hovered: hov)
            ToolbarView.drawDashGlyph(in: rect, tint: on ? ToolbarView.accentBlue : ToolbarView.inkDark, ctx: ctx)
        case .capsule(let label, let on):
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: on, hovered: hov)
            GeekTheme.drawText(label, in: rect.insetBy(dx: 4, dy: 0), font: .systemFont(ofSize: 11, weight: .semibold), color: on ? ToolbarView.accentBlue : ToolbarView.inkDark, align: .center)
        case .sizeDot(let presetW, let dotR):
            let sel = abs(lineWidth - presetW) < 0.6
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: sel, hovered: hov)
            ctx.setFillColor((sel ? ToolbarView.accentBlue : ToolbarView.inkDark.withAlphaComponent(0.65)).cgColor)
            ctx.fillEllipse(in: CGRect(x: rect.midX - dotR, y: rect.midY - dotR, width: dotR * 2, height: dotR * 2))
        case .badge(let sym, let label, let tint, let symW, let textW):
            ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: false, hovered: hov)
            let sx = GeekTheme.snap(rect.midX - (symW + 5 + textW) * 0.5)
            GeekTheme.drawSymbol(sym, pointSize: 13.0, weight: .medium, in: CGRect(x: sx, y: rect.minY, width: symW, height: rect.height), alpha: 0.94, tint: tint)
            GeekTheme.drawText(label, in: CGRect(x: sx + symW + 5, y: rect.minY, width: textW + 2, height: rect.height), font: .systemFont(ofSize: 11.5, weight: .semibold), color: tint)
        case .swatch(let color, let sel):
            let side: CGFloat = sel ? 14 : (hov ? 13 : 11.5)
            let sw = CGRect(x: rect.midX - side * 0.5, y: rect.midY - side * 0.5, width: side, height: side)
            ctx.setFillColor(color.cgColor); ctx.fillEllipse(in: sw)
            ctx.setStrokeColor(MSnipUITheme.borderStrong.cgColor); ctx.setLineWidth(1.0); ctx.strokeEllipse(in: sw)
            if sel { ctx.setStrokeColor(ToolbarView.accentBlue.cgColor); ctx.setLineWidth(1.8); ctx.strokeEllipse(in: sw.insetBy(dx: -2.2, dy: -2.2)) }
        case .eyedropper(let on, let picked):
            ToolbarView.drawEyedropperItem(ctx: ctx, rect: rect, active: on, customColor: picked, hovered: hov)
        }
    }

    private func drawSizeSlider(in ctx: CGContext) {
        let ratio = min(1.0, max(0.0, (lineWidth - Self.minStroke) / (Self.maxStroke - Self.minStroke)))
        ToolbarView.drawSubbarSizeSlider(
            ctx: ctx, boundsH: bounds.height,
            trackMinX: sliderTrackMinX, trackMaxX: sliderTrackMaxX, labelX: sliderLabelX,
            ratio: ratio, readout: formattedSizeReadout(), highlighted: isDraggingSlider || hoveredSlider
        )
    }
}
