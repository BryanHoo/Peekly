import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 贴图原位无损二次圈记画布（坐标自动按 `zoomFactor` 映射回 `baseSize`，缩放贴图下依旧像素级精准）
final class PinAnnotationCanvasView: NSView, NSTextFieldDelegate {
    let baseSampler: PixelSampler
    let baseSize: NSSize
    let imageScale: CGFloat
    var zoomProvider: () -> CGFloat = { 1.0 }
    var onCommit: ((AnnotationDocument) -> Void)?
    var onCancel: (() -> Void)?
    var onDocStateChanged: (() -> Void)?

    var doc = AnnotationDocument()
    var activeTool: ToolKind? = .rect {
        didSet {
            if activeTool != nil, activeTool != oldValue { selectedIndex = nil }
            needsDisplay = true
            if dragState == nil, let p = lastHoverPoint { updateHoverCursor(at: p) }
        }
    }
    var style = AnnotationStyle(preferences: .standard)
    var colorIndex: Int = 0 {
        didSet { style.color = RGBAColor.presets[min(max(0, colorIndex), RGBAColor.presets.count - 1)] }
    }

    private enum CanvasDrag {
        case drawing(tool: ToolKind, start: CGPoint)
        case erasing(lastPt: CGPoint, erased: Bool)
        case moving(index: Int, startPt: CGPoint, initial: Annotation, moved: Bool)
        case resizing(index: Int, handle: AnnotationHandle, initial: Annotation, moved: Bool)
    }

    private var dragState: CanvasDrag?
    private var lastHoverPoint: CGPoint?
    private var appliedCursorKind: OverlayCursorKind?
    private var hoveredIndex: Int? { didSet { if oldValue != hoveredIndex { needsDisplay = true } } }
    private var hoveredHandle: AnnotationHandle? { didSet { if oldValue != hoveredHandle { needsDisplay = true } } }
    var draft: Annotation? { didSet { needsDisplay = true } }
    var selectedIndex: Int? {
        didSet {
            hoveredHandle = nil
            if selectedIndex != nil { syncStyleFromSelectedObject() }
            needsDisplay = true
            if oldValue != selectedIndex { onDocStateChanged?() }
            if dragState == nil, let p = lastHoverPoint { updateHoverCursor(at: p) }
        }
    }
    var activeStyleTool: ToolKind? {
        selectedIndex.flatMap { doc.objects.indices.contains($0) ? doc.objects[$0].sourceTool : nil } ?? activeTool
    }
    var copiedAnnotation: Annotation?
    var pasteCascadeCount: Int = 0
    var textField: NSTextField?
    var editingOrigin: CGPoint?
    var editingTail: CGPoint?
    var editingOuterBox: CGRect = .zero
    var editingIndex: Int?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    init(baseSampler: PixelSampler, baseSize: NSSize, imageScale: CGFloat) {
        self.baseSampler = baseSampler
        self.baseSize = baseSize
        self.imageScale = imageScale
        super.init(frame: NSRect(origin: .zero, size: baseSize))
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func applyCursor(_ kind: OverlayCursorKind) {
        if appliedCursorKind != kind { appliedCursorKind = kind; kind.apply() }
    }

    private func updateHoverCursor(at p: CGPoint) {
        let z = max(0.05, zoomProvider())
        if textField != nil {
            hoveredHandle = nil
            hoveredIndex = nil
            applyCursor(.iBeam)
            return
        }
        if let selIdx = selectedIndex, doc.objects.indices.contains(selIdx),
           let handle = doc.objects[selIdx].hitEditableHandle(at: p, radius: 10.0 / z) {
            hoveredHandle = handle
            hoveredIndex = nil
            applyCursor(.forAnnotationHandle(handle))
        } else if let hit = doc.hitMoveIndex(
            at: p,
            selectedIndex: selectedIndex,
            activeTool: activeTool,
            commandHeld: NSEvent.modifierFlags.contains(.command),
            tolerance: 7.0 / z
        ) {
            hoveredHandle = nil
            hoveredIndex = (hit == selectedIndex) ? nil : hit
            applyCursor(.openHand)
        } else {
            hoveredHandle = nil
            hoveredIndex = nil
            if activeTool == .text {
                applyCursor(.iBeam)
            } else if activeTool == nil {
                applyCursor(.arrow)
            } else {
                applyCursor(.crosshair)
            }
        }
    }

    func logicalPoint(for event: NSEvent) -> CGPoint {
        let raw = convert(event.locationInWindow, from: nil)
        let z = max(0.05, zoomProvider())
        return CGPoint(
            x: min(max(0, raw.x / z), baseSize.width),
            y: min(max(0, raw.y / z), baseSize.height)
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let z = max(0.05, zoomProvider())
        ctx.saveGState()
        ctx.scaleBy(x: z, y: z)
        let canvasRect = CGRect(origin: .zero, size: baseSize)
        AnnotationRenderer.drawAnnotations(
            in: ctx,
            annotations: doc.objects,
            draft: draft,
            skipIndex: editingIndex,
            sampler: baseSampler,
            imageScale: imageScale,
            clipRect: canvasRect
        )
        if textField != nil, editingOuterBox.width >= 4 {
            AnnotationTextEditorChrome.drawLiveBackdrop(outerBox: editingOuterBox, tail: editingTail, style: style, in: ctx, zoom: z)
        }
        if dragState == nil, let hIdx = hoveredIndex, hIdx != selectedIndex, hIdx != editingIndex, doc.objects.indices.contains(hIdx) {
            AnnotationEditChrome.drawHoverPreview(for: doc.objects[hIdx], in: ctx, zoom: z)
        }
        if let idx = selectedIndex, idx != editingIndex, doc.objects.indices.contains(idx) {
            let activeHandle: AnnotationHandle? = {
                if case .resizing(let rIdx, let h, _, let moved) = dragState, rIdx == idx {
                    if case .curveInsert(let i) = h, moved { return .curveAnchor(i) }
                    return h
                }
                return nil
            }()
            AnnotationEditChrome.drawSelection(
                for: doc.objects[idx],
                hoveredHandle: hoveredHandle,
                activeHandle: activeHandle,
                in: ctx,
                zoom: z
            )
            if case .resizing(let rIdx, let h, _, true) = dragState, rIdx == idx,
               let readout = doc.objects[idx].resizeReadoutText(for: h) {
                AnnotationEditChrome.drawResizeBadge(readout, near: doc.objects[idx].bounds, containerBounds: canvasRect, in: ctx, zoom: z)
            }
        }
        if activeTool == .eraser, let pt = lastHoverPoint {
            let r = style.eraserRadius
            let circle = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(MSnipUITheme.rgba(0xFFFFFF29).cgColor); ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(MSnipUITheme.rgba(0x0000008C).cgColor); ctx.setLineWidth(2.0 / z); ctx.strokeEllipse(in: circle)
            ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFFF2).cgColor); ctx.setLineWidth(1.2 / z); ctx.setLineDash(phase: 0, lengths: [3 / z, 2.5 / z]); ctx.strokeEllipse(in: circle)
        }
        ctx.restoreGState()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect])
    }

    override func mouseEntered(with event: NSEvent) {
        let p = logicalPoint(for: event)
        lastHoverPoint = p
        if dragState == nil { updateHoverCursor(at: p) }
        if activeTool == .eraser { needsDisplay = true }
    }

    override func cursorUpdate(with event: NSEvent) {
        let p = logicalPoint(for: event)
        lastHoverPoint = p
        if dragState == nil { updateHoverCursor(at: p) }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = logicalPoint(for: event)
        lastHoverPoint = p
        if dragState == nil { updateHoverCursor(at: p) }
        if activeTool == .eraser { needsDisplay = true }
    }

    override func mouseExited(with event: NSEvent) {
        lastHoverPoint = nil
        appliedCursorKind = nil
        hoveredIndex = nil
        hoveredHandle = nil
        NSCursor.arrow.set()
        if activeTool == .eraser { needsDisplay = true }
    }

    // MARK: - Mouse Drawing & Hit-Testing

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if textField != nil {
            commitTextField()
            return
        }
        let z = max(0.05, zoomProvider())
        let p = logicalPoint(for: event)
        if event.clickCount == 2 {
            if let selIdx = selectedIndex, doc.objects.indices.contains(selIdx) {
                let hitH = doc.objects[selIdx].hitEditableHandle(at: p, radius: 10.0 / z)
                if case .curveAnchor(let anchorIdx) = hitH,
                   let updated = doc.objects[selIdx].removingCurveAnchor(at: anchorIdx) {
                    hoveredHandle = nil; doc.modifyWithHistory(at: selIdx) { $0 = updated }
                    onDocStateChanged?(); needsDisplay = true; return
                }
                if hitH == .textTail, let updated = doc.objects[selIdx].removingTextTail() {
                    hoveredHandle = nil; doc.modifyWithHistory(at: selIdx) { $0 = updated }
                    onDocStateChanged?(); needsDisplay = true; return
                }
            }
            if let hit = doc.hitIndex(at: p, tolerance: 7.0 / z), case .text = doc.objects[hit].payload {
                startTextField(at: p, existing: hit)
                return
            }
        }
        if let selIdx = selectedIndex, doc.objects.indices.contains(selIdx),
           let handle = doc.objects[selIdx].hitEditableHandle(at: p, radius: 10.0 / z) {
            hoveredIndex = nil
            hoveredHandle = handle
            doc.beginTransaction()
            applyCursor(.forAnnotationHandle(handle))
            dragState = .resizing(index: selIdx, handle: handle, initial: doc.objects[selIdx], moved: false)
            return
        }

        if let hit = doc.hitMoveIndex(
            at: p,
            selectedIndex: selectedIndex,
            activeTool: activeTool,
            commandHeld: event.modifierFlags.contains(.command),
            tolerance: 7.0 / z
        ) {
            hoveredIndex = nil
            hoveredHandle = nil
            selectedIndex = hit
            doc.beginTransaction()
            applyCursor(.closedHand)
            dragState = .moving(index: hit, startPt: p, initial: doc.objects[hit], moved: false)
            return
        }

        selectedIndex = nil
        guard let tool = activeTool else { return }
        if tool == .eraser {
            lastHoverPoint = p
            doc.beginTransaction()
            let hit = doc.eraseAlongSegment(from: p, to: p, radius: style.eraserRadius)
            dragState = .erasing(lastPt: p, erased: hit)
            if hit { needsDisplay = true }
        } else {
            dragState = .drawing(tool: tool, start: p)
            draft = (tool == .text) ? nil : buildDraft(tool: tool, from: p, to: p, shift: false)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let state = dragState else { return }
        let p = logicalPoint(for: event)
        let shift = event.modifierFlags.contains(.shift)
        switch state {
        case .drawing(let tool, let start):
            if tool == .pen, var cur = draft, case .pen(var pts) = cur.payload {
                if let last = pts.last, hypot(p.x - last.x, p.y - last.y) >= 2.0 {
                    pts.append(p); cur.payload = .pen(points: pts); draft = cur
                }
            } else if tool == .highlighter, var cur = draft, case .highlighter(var pts) = cur.payload {
                if shift {
                    cur.payload = .highlighter(points: [start, Geometry.angleSnappedEnd(from: start, to: p)])
                    draft = cur
                } else if let last = pts.last, hypot(p.x - last.x, p.y - last.y) >= 2.0 {
                    pts.append(p); cur.payload = .highlighter(points: pts); draft = cur
                }
            } else {
                draft = buildDraft(tool: tool, from: start, to: p, shift: shift)
            }
        case .erasing(let lastPt, let erased):
            lastHoverPoint = p
            let hit = doc.eraseAlongSegment(from: lastPt, to: p, radius: style.eraserRadius)
            dragState = .erasing(lastPt: p, erased: erased || hit)
            needsDisplay = true
        case .moving(let index, let startPt, let initial, let moved):
            let rawDx = p.x - startPt.x, rawDy = p.y - startPt.y
            let z = max(0.05, zoomProvider())
            guard moved || hypot(rawDx, rawDy) >= 2.5 / z else { return }
            let lockedDx: CGFloat = (shift && abs(rawDy) > abs(rawDx)) ? 0 : rawDx
            let lockedDy: CGFloat = (shift && abs(rawDx) >= abs(rawDy)) ? 0 : rawDy
            let clamped = initial.clampedTranslationDelta(dx: lockedDx, dy: lockedDy, within: CGRect(origin: .zero, size: baseSize))
            var next = initial
            next.translate(dx: clamped.x, dy: clamped.y)
            doc.updateWithoutHistory(at: index) { $0 = next }
            dragState = .moving(index: index, startPt: startPt, initial: initial, moved: true)
            needsDisplay = true
        case .resizing(let index, let handle, let initial, _):
            let resized = Annotation.resizedAnnotation(
                from: initial,
                handle: handle,
                to: p,
                shift: shift,
                measureText: { AnnotationRenderer.measureText($0, fontSize: $1, capsule: $2) }
            )
            doc.updateWithoutHistory(at: index) { $0 = resized }
            if case .text = resized.payload { syncStyleFromSelectedObject(); onDocStateChanged?() }
            else if case .step = resized.payload, handle == .stepRadius { syncStyleFromSelectedObject(); onDocStateChanged?() }
            dragState = .resizing(index: index, handle: handle, initial: initial, moved: true)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let state = dragState else { return }
        dragState = nil
        let p = logicalPoint(for: event)
        lastHoverPoint = p
        switch state {
        case .drawing(let tool, let start):
            if tool == .text {
                let threshold = AnnotationTextEditorChrome.calloutDragThreshold / max(0.05, zoomProvider())
                let dragged = hypot(p.x - start.x, p.y - start.y) >= threshold
                let origin: CGPoint; let tail: CGPoint?
                if dragged,
                   case .text(let o, _, _, let t) = buildDraft(tool: .text, from: start, to: p, shift: event.modifierFlags.contains(.shift)).payload {
                    origin = o; tail = t
                } else { origin = start; tail = nil }
                draft = nil
                startTextField(at: origin, existing: nil, tail: tail)
                return
            }
            if let d = draft, !d.isTrivial {
                doc.append(d)
                if tool != .pen && tool != .highlighter {
                    selectedIndex = doc.objects.count - 1
                }
                onDocStateChanged?()
            } else if hypot(p.x - start.x, p.y - start.y) < 3.5,
                      let hit = doc.hitIndex(at: p, tolerance: 7.0 / max(0.05, zoomProvider())) {
                selectedIndex = hit
            }
            draft = nil
        case .erasing(_, let erased):
            doc.commitTransaction(changed: erased)
            onDocStateChanged?()
            if erased { needsDisplay = true }
        case .moving(_, _, _, let moved):
            doc.commitTransaction(changed: moved)
            onDocStateChanged?()
        case .resizing(_, _, _, let moved):
            doc.commitTransaction(changed: moved)
            syncStyleFromSelectedObject()
            onDocStateChanged?()
            needsDisplay = true
        }
        updateHoverCursor(at: p)
    }
}

// MARK: - 贴图二次标注控制条

/// 贴图窗口伴随悬浮标注工具栏面板（自动吸附在贴图下方或上方，不受小尺寸贴图边框裁切）
final class PinToolbarPanel: NSPanel {
    let barView = ToolbarView()
    let subbarView = ToolbarSubbarView()
    private let container = NSView()
    private var manualBarScreenOrigin: NSPoint?
    private var lastPinFrame: NSRect = .zero
    private weak var lastScreen: NSScreen?

    init() {
        barView.isPinEditorMode = true
        barView.activeTool = .rect
        barView.refreshState()
        subbarView.isPinEditorMode = true
        subbarView.activeTool = .rect
        subbarView.refresh()

        let w = max(barView.frame.width, subbarView.frame.width)
        let h = ToolbarView.barHeight + 6 + ToolbarSubbarView.subHeight
        container.frame = NSRect(x: 0, y: 0, width: w, height: h)

        super.init(
            contentRect: container.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // 必须严格高于 PinWindow（.floating），否则大图内嵌底边停靠时会被贴图窗口盖住
        self.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        self.animationBehavior = .none
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = GeekTheme.usesGlassSurface
        self.acceptsMouseMovedEvents = true
        AppAppearanceCoordinator.bindFloatingPanelAppearance(self)
        container.addSubview(subbarView)
        container.addSubview(barView)
        self.contentView = container
        barView.onDraggedOrigin = { [weak self] barOrigin in
            guard let self else { return }
            self.manualBarScreenOrigin = barOrigin
            self.reposition(anchoringTo: self.lastPinFrame, on: self.lastScreen)
        }
    }

    override var canBecomeKey: Bool { false }

    func reposition(anchoringTo pinFrame: NSRect, on screen: NSScreen?) {
        self.hasShadow = GeekTheme.usesGlassSurface
        lastPinFrame = pinFrame
        lastScreen = screen
        let oldUndoLead = barView.leadingUndoWidth
        barView.refreshState()
        let lead = barView.leadingUndoWidth
        if lead != oldUndoLead, let m = manualBarScreenOrigin {
            manualBarScreenOrigin = NSPoint(x: m.x - (lead - oldUndoLead), y: m.y)
        }
        let showSub = (subbarView.activeTool != nil || barView.activeTool != nil)
        subbarView.isHidden = !showSub
        if showSub { subbarView.refresh() }

        let barH = ToolbarView.barHeight
        let subH = ToolbarSubbarView.subHeight
        // 撤销 / 重做在最左端伸出，样式栏对齐它们右边的第一个工具
        let pairW = lead + barView.hiddenUndoWidth
        let stableBarW = barView.frame.width - lead
        let rightExtent = showSub ? max(stableBarW, subbarView.frame.width) : stableBarW
        let totalW = lead + rightExtent
        let totalH = showSub ? (barH + 6 + subH) : barH
        container.setFrameSize(NSSize(width: totalW, height: totalH))

        let visible = (screen ?? NSScreen.screens.first(where: { $0.frame.intersects(pinFrame) }) ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelX: CGFloat
        let panelY: CGFloat
        let subbarAbove: Bool
        if let manual = manualBarScreenOrigin {
            let clampedX = min(max(visible.minX + 6, manual.x), visible.maxX - totalW - 6)
            let clampedBarY = min(max(visible.minY + 6, manual.y), visible.maxY - barH - 6)
            manualBarScreenOrigin = NSPoint(x: clampedX, y: clampedBarY)
            panelX = clampedX
            if showSub {
                if clampedBarY - 6 - subH >= visible.minY + 4 {
                    subbarAbove = false
                    panelY = clampedBarY - 6 - subH
                } else {
                    subbarAbove = true
                    panelY = min(clampedBarY, visible.maxY - totalH - 4)
                }
            } else {
                subbarAbove = false
                panelY = clampedBarY
            }
        } else {
            // 按撤销 / 重做显示时的整体宽度居中，它们收起时其余按钮也停在同一位置
            panelX = min(max(visible.minX + 8, pinFrame.midX - (pairW + rightExtent) * 0.5 + pairW - lead), visible.maxX - totalW - 8)
            let belowY = pinFrame.minY - totalH - 8
            let aboveY = pinFrame.maxY + 8
            if belowY >= visible.minY + 4 {
                subbarAbove = false
                panelY = belowY
            } else if aboveY + totalH <= visible.maxY - 4 {
                subbarAbove = true
                panelY = aboveY
            } else {
                subbarAbove = true
                panelY = min(max(visible.minY + 12, pinFrame.minY + 10), visible.maxY - totalH - 6)
            }
        }

        if showSub && subbarAbove {
            barView.setFrameOrigin(NSPoint(x: 0, y: 0))
            subbarView.setFrameOrigin(NSPoint(x: lead, y: barH + 6))
        } else {
            barView.setFrameOrigin(NSPoint(x: 0, y: totalH - barH))
            subbarView.setFrameOrigin(NSPoint(x: lead, y: 0))
        }
        setFrame(NSRect(origin: NSPoint(x: round(panelX), y: round(panelY)), size: NSSize(width: totalW, height: totalH)), display: true)
    }
}

/// 贴图内联标注画布的样式同步、键盘快捷键与文本输入框扩展
extension PinAnnotationCanvasView {
    func syncStyleFromSelectedObject() {
        guard let idx = selectedIndex, doc.objects.indices.contains(idx) else { return }
        let obj = doc.objects[idx]
        if let presetIdx = RGBAColor.presets.firstIndex(of: obj.style.color) {
            colorIndex = presetIdx
        }
        style = obj.style
        if case .text = obj.payload {
            style.lineWidth = min(ToolbarSubbarView.maxStroke, max(ToolbarSubbarView.minStroke, ((obj.style.fontSize - 10.0) / 3.0).rounded()))
        }
    }

    func applyStyleColor(_ idx: Int) {
        colorIndex = idx
        if textField != nil { refreshLiveTextField(); return }
        if let sel = selectedIndex {
            doc.modifyWithHistory(at: sel) { $0.style.color = style.color }
            onDocStateChanged?()
            needsDisplay = true
        }
    }

    func applyStrokeWidth(_ w: CGFloat) {
        let clamped = min(ToolbarSubbarView.maxStroke, max(ToolbarSubbarView.minStroke, w.rounded()))
        style.lineWidth = clamped
        style.fontSize = min(64.0, max(12.0, round(10.0 + clamped * 3.0)))
        style.mosaicBlockSize = min(36.0, max(5.0, round(4.0 + clamped * 1.8)))
        if textField != nil { refreshLiveTextField(); onDocStateChanged?(); return }
        if let sel = selectedIndex {
            doc.modifyWithHistory(at: sel) {
                $0.style.lineWidth = style.lineWidth
                $0.style.fontSize = style.fontSize
                $0.style.mosaicBlockSize = style.mosaicBlockSize
                if case .text(let origin, let content, _, let tail) = $0.payload {
                    let sz = AnnotationRenderer.measureText(content, fontSize: $0.style.fontSize, capsule: $0.style.textCapsule)
                    $0.payload = .text(origin: origin, content: content, measuredSize: sz, tail: tail)
                }
            }
            onDocStateChanged?()
            needsDisplay = true
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if textField != nil, !isHidden, event.modifierFlags.intersection([.shift, .control, .option, .command]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "b" {
            togglePinTextCapsule(); return true
        }
        guard textField == nil, !isHidden else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command), !flags.contains(.control), !flags.contains(.option),
           handlePinCommandShortcut(event, shift: flags.contains(.shift)) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handlePinCommandShortcut(_ event: NSEvent, shift: Bool) -> Bool {
        let chars = CanvasAction.singleKeyToken(for: event.keyCode) ?? (event.charactersIgnoringModifiers?.lowercased() ?? "")
        if chars == "z" || chars == "y" {
            selectedIndex = nil
            _ = ((chars == "y") || shift) ? doc.redo() : doc.undo()
            onDocStateChanged?(); needsDisplay = true; return true
        }
        if chars == "c", let idx = selectedIndex, doc.objects.indices.contains(idx) {
            copiedAnnotation = doc.objects[idx]; pasteCascadeCount = 0
            ToastHUD.show(message: L("已复制标注图形 · 按 ⌘V 粘贴")); return true
        }
        if chars == "v", let copied = copiedAnnotation {
            pasteCascadeCount += 1
            let off = CGFloat(pasteCascadeCount) * 14.0
            if let newIdx = doc.pasteClone(of: copied, offset: CGPoint(x: off, y: off), within: CGRect(origin: .zero, size: baseSize)) {
                selectedIndex = newIdx; onDocStateChanged?(); needsDisplay = true
            }
            return true
        }
        if chars == "d", let idx = selectedIndex, doc.objects.indices.contains(idx) {
            if let newIdx = doc.duplicate(at: idx, offset: CGPoint(x: 14, y: 14), within: CGRect(origin: .zero, size: baseSize)) {
                selectedIndex = newIdx; copiedAnnotation = doc.objects[newIdx]; pasteCascadeCount = 0
                onDocStateChanged?(); needsDisplay = true
            }
            return true
        }
        if chars == "b" { togglePinTextCapsule(); return true }
        if event.keyCode == 33 || event.keyCode == 30 || chars == "[" || chars == "]" {
            guard let idx = selectedIndex,
                  let nextIdx = doc.reorder(at: idx, forward: event.keyCode == 30 || chars == "]", toExtreme: shift) else { return false }
            selectedIndex = nextIdx; onDocStateChanged?(); needsDisplay = true; return true
        }
        return false
    }

    override func keyDown(with event: NSEvent) {
        if textField != nil { return }
        let cmd = event.modifierFlags.contains(.command)
        let shift = event.modifierFlags.contains(.shift)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if event.keyCode == 53 {
            if selectedIndex != nil { selectedIndex = nil } else { onCancel?() }
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { commitTextField(); onCommit?(doc); return }
        if cmd, handlePinCommandShortcut(event, shift: shift) { return }
        if event.keyCode == 51 || event.keyCode == 117, let idx = selectedIndex {
            doc.remove(at: idx); selectedIndex = nil; onDocStateChanged?(); needsDisplay = true; return
        }
        if let idx = selectedIndex, doc.objects.indices.contains(idx) {
            let step: CGFloat = shift ? 5.0 : 1.0
            let raw: CGPoint? = event.keyCode == 123 ? CGPoint(x: -step, y: 0) : event.keyCode == 124 ? CGPoint(x: step, y: 0)
                : event.keyCode == 125 ? CGPoint(x: 0, y: step) : event.keyCode == 126 ? CGPoint(x: 0, y: -step) : nil
            if let raw {
                let d = doc.objects[idx].clampedTranslationDelta(dx: raw.x, dy: raw.y, within: CGRect(origin: .zero, size: baseSize))
                doc.modifyWithHistory(at: idx) { $0.translate(dx: d.x, dy: d.y) }
                onDocStateChanged?(); needsDisplay = true; return
            }
        }
        if activeTool != nil, selectedIndex == nil {
            let step: CGFloat = shift ? 3.0 : 1.0
            if event.keyCode == 126 || event.keyCode == 124 { applyStrokeWidth(style.lineWidth + step); onDocStateChanged?(); return }
            if event.keyCode == 125 || event.keyCode == 123 { applyStrokeWidth(style.lineWidth - step); onDocStateChanged?(); return }
        }
        if !cmd, chars == "k" { togglePinTextCapsule(); return }
        if !cmd, chars == "e" { activeTool = (activeTool == .eraser) ? nil : .eraser; onDocStateChanged?(); return }
        if !cmd, let n = Int(chars), let tool = ToolKind(rawValue: n) { activeTool = (activeTool == tool) ? nil : tool; onDocStateChanged?() }
    }

    func togglePinTextCapsule() {
        style.textCapsule.toggle()
        if textField != nil { refreshLiveTextField(); onDocStateChanged?(); return }
        if let idx = selectedIndex, case .text(let o, let c, _, let tail) = doc.objects[idx].payload {
            let newCap = !doc.objects[idx].style.textCapsule
            style.textCapsule = newCap
            let sz = AnnotationRenderer.measureText(c, fontSize: doc.objects[idx].style.fontSize, capsule: newCap)
            doc.modifyWithHistory(at: idx) { $0.style.textCapsule = newCap; $0.payload = .text(origin: o, content: c, measuredSize: sz, tail: tail) }
        }
        onDocStateChanged?(); needsDisplay = true
    }

    func handleEditorToolbarAction(_ act: ToolbarView.Action, baseImage: CGImage?) -> Bool {
        switch act {
        case .toggleTextCapsule: togglePinTextCapsule(); return true
        case .selectColor(let c): applyStyleColor(c); onDocStateChanged?(); return true
        case .selectStroke(let w): applyStrokeWidth(w); onDocStateChanged?(); return true
        default: break
        }
        commitTextField()
        switch act {
        case .selectTool(let t): activeTool = t; onDocStateChanged?()
        case .selectArrowStyle, .toggleDashed, .selectShapeStyle:
            act.applyStyle(to: &style, document: &doc, selection: selectedIndex)
            onDocStateChanged?()
            needsDisplay = true
        case .undo: selectedIndex = nil; _ = doc.undo(); needsDisplay = true; onDocStateChanged?()
        case .redo: selectedIndex = nil; _ = doc.redo(); needsDisplay = true; onDocStateChanged?()
        case .clearAnnotations: doc.clearAll(); selectedIndex = nil; needsDisplay = true; onDocStateChanged?()
        case .autoRedact:
            guard let img = baseImage else { return true }
            let useBlur = (activeTool == .gaussianBlur), st = style, area = CGRect(origin: .zero, size: baseSize)
            ToastHUD.show(message: L("正在离线扫描隐私敏感信息…"))
            Task { @MainActor [weak self] in
                let boxes = await VisionTextExtractor.detectSensitiveBoxesOffMain(cgImage: img)
                guard let self else { return }
                guard !boxes.isEmpty else { ToastHUD.show(message: L("未检测到隐私敏感信息")); return }
                self.doc.appendRedactionBoxes(boxes, in: area, useBlur: useBlur, style: st)
                self.needsDisplay = true; self.onDocStateChanged?()
                ToastHUD.show(message: L("✓ 已一键遮盖 %@ 处隐私敏感信息", boxes.count))
            }
        default: return false
        }
        return true
    }

    func buildDraft(tool: ToolKind, from a: CGPoint, to b: CGPoint, shift: Bool) -> Annotation {
        let existingStep: Int? = if case .step(_, _, let n) = draft?.payload { n } else { nil }
        return Annotation.makeDraft(
            tool: tool, from: a, to: b, shift: shift, style: style,
            limit: CGRect(origin: .zero, size: baseSize), nextStepNumber: doc.nextStepNumber(),
            existingStepNumber: existingStep, calloutThreshold: AnnotationTextEditorChrome.calloutDragThreshold / max(0.05, zoomProvider())
        )
    }

    func startTextField(at pt: CGPoint, existing: Int?, tail: CGPoint? = nil) {
        commitTextField()
        var origin = pt; var text = ""; var resolvedTail = tail
        if let idx = existing, doc.objects.indices.contains(idx), case .text(let o, let c, _, let t) = doc.objects[idx].payload {
            origin = o; text = c; resolvedTail = t; editingIndex = idx
            let st = doc.objects[idx].style
            style.fontSize = st.fontSize; style.color = st.color; style.textCapsule = st.textCapsule
        }
        editingOrigin = origin; editingTail = resolvedTail
        let tf = NSTextField(frame: .zero)
        tf.stringValue = text; tf.delegate = self
        addSubview(tf); textField = tf
        refreshLiveTextField(); window?.makeFirstResponder(tf)
    }

    func refreshLiveTextField() {
        guard let tf = textField else { return }
        AnnotationTextEditorChrome.styleField(tf, style: style, hasTail: editingTail != nil, zoom: zoomProvider())
        resizePinTextField()
    }

    private func resizePinTextField() {
        guard let tf = textField, let origin = editingOrigin else { return }
        let frames = AnnotationTextEditorChrome.layoutFrames(
            text: tf.stringValue, origin: origin, tail: editingTail, style: style,
            limit: CGRect(origin: .zero, size: baseSize), zoom: zoomProvider()
        )
        editingOuterBox = frames.outerLogical; tf.frame = frames.fieldFrame; needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) { resizePinTextField() }

    func commitTextField() {
        guard let tf = textField, let origin = editingOrigin else { return }
        let content = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = editingTail
        tf.removeFromSuperview()
        textField = nil; editingOrigin = nil; editingTail = nil; editingOuterBox = .zero
        let editIdx = editingIndex; editingIndex = nil
        if !content.isEmpty {
            let sz = AnnotationRenderer.measureText(content, fontSize: style.fontSize, capsule: style.textCapsule)
            if let idx = editIdx, doc.objects.indices.contains(idx) {
                doc.modifyWithHistory(at: idx) {
                    $0.style.color = style.color; $0.style.fontSize = style.fontSize; $0.style.textCapsule = style.textCapsule
                    $0.payload = .text(origin: origin, content: content, measuredSize: sz, tail: tail)
                }
                selectedIndex = idx
            } else {
                doc.append(Annotation(payload: .text(origin: origin, content: content, measuredSize: sz, tail: tail), style: style))
                selectedIndex = doc.objects.count - 1
            }
            onDocStateChanged?()
        } else if let idx = editIdx, doc.objects.indices.contains(idx) {
            doc.remove(at: idx); selectedIndex = nil; onDocStateChanged?()
        }
        needsDisplay = true
    }

    func cancelTextField() {
        guard let tf = textField else { return }
        tf.removeFromSuperview()
        textField = nil; editingOrigin = nil; editingTail = nil; editingOuterBox = .zero
        let editIdx = editingIndex; editingIndex = nil
        if let idx = editIdx, doc.objects.indices.contains(idx) {
            selectedIndex = idx; syncStyleFromSelectedObject(); onDocStateChanged?()
        }
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            textView.insertNewlineIgnoringFieldEditor(nil); resizePinTextField(); return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if let flags = NSApp.currentEvent?.modifierFlags, !flags.intersection([.shift, .option]).isEmpty {
                textView.insertNewlineIgnoringFieldEditor(nil); resizePinTextField(); return true
            }
            commitTextField()
            window?.makeFirstResponder(self)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelTextField()
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }
}
