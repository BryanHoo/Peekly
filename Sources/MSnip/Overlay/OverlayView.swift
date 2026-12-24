import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 单块显示器的全屏冻结覆盖层画布（`isFlipped = true`，左上角为 `(0, 0)`，支持页内识字、双层工具栏与局部脏区重绘）
final class OverlayView: NSView, NSTextFieldDelegate {
    let snapshot: ScreenSnapshot
    let regionDetector: RegionDetector
    let toolbar = ToolbarView()
    let subbar = ToolbarSubbarView()
    let sidePills = OverlaySidePillsView()
    let cornerSlider = OverlayCornerSliderView()
    let watermarkPanel = OverlayWatermarkPanelView()
    var qrBanners: [OverlayQRBannerView] = []
    let saveMenu = OverlaySaveMenuView()
    let caliperView = OverlayCaliperLayerView()
    let magnifierView = OverlayMagnifierLayerView()
    let dimSnapView = OverlayDimAndSnapView()
    let hudPillView = OverlayHudPillView()
    let shortcutTipsView = OverlayShortcutTipsView()
    var inPlaceTranslateView: InPlaceTranslationOverlayView?
    var manualToolbarOrigin: NSPoint?
    var appliedCursorKind: OverlayCursorKind?
    var lastMagnifierKey: String = ""
    var cachedTipsTriggerZone: CGRect = .zero

    // 外部会话回调
    var onSelectionActivated: ((OverlayView) -> Void)?
    var onHoverFocusRequest: ((OverlayView) -> Bool)?
    var onFinishCopy: ((CGImage, CGFloat, CGRect) -> Void)?
    var onFinishCopyWithPath: ((CGImage, CGFloat, CGRect) -> Void)?
    var onFinishSave: ((CGImage, CGFloat, CGRect) -> Void)?
    var onFinishSaveToFolder: ((CGImage, CGFloat, String, CGRect) -> Void)?
    var onQuickSaveInPlace: ((CGImage, CGFloat, CGRect) -> Void)?
    var onFinishPin: ((CGImage, CGFloat, CGPoint, NSScreen, CGRect) -> Void)?
    var onFinishIsolatedWindow: ((CGWindowID, CGFloat, BackdropStyle, Bool, CGPoint, NSScreen) -> Void)?
    var onFinishCopyColor: ((String, RGBAColor, NSPoint) -> Void)?
    var onFinishCopyText: ((String, NSPoint) -> Void)?
    var onFinishExtractText: ((CGImage, CGFloat, NSScreen, CGRect, OCRDualPaneSeed?) -> Void)?
    var onFinishSilentOCR: ((CGImage, CGFloat, NSScreen, CGRect, Bool) -> Void)?
    var onFinishRecognizeLatex: ((CGImage, CGFloat, NSScreen, CGRect) -> Void)?
    var onFinishTranslateWindow: ((CGImage, CGFloat, NSScreen, CGRect, OCRDualPaneSeed?) -> Void)?
    var onFinishOpenBarcodeURL: ((ParsedBarcodePayload, URL) -> Void)?
    var onOpenTranslationSettings: (() -> Void)?
    var onStartLongShot: ((NSScreen, CGRect, CGImage?) -> Void)?
    var onStartRecording: ((NSScreen, CGRect, CGImage?) -> Void)?
    var onCancel: (() -> Void)?
    var onStyleChanged: ((Int, CGFloat) -> Void)?
    var onCapsuleChanged: ((Bool) -> Void)?
    var onPrefsChanged: ((ColorCopyFormat, Bool) -> Void)?
    /// 截图中按键临时开关自动识别后通知其他屏幕同步（不写入设置）
    var onAutoSnapToggled: ((Bool) -> Void)?
    var onRecordingPrefsChanged: ((RecordingFormat, Bool) -> Void)?
    var onRecordingModeChanged: ((Bool) -> Void)?
    var onWatermarkConfigChanged: ((CaptureWatermarkConfig) -> Void)?
    var onCornerRadiusChanged: ((CGFloat) -> Void)?
    var isRecordingMode: Bool { toolbar.isRecordingMode }
    var quickLaunchMode: OverlayQuickLaunchMode = .standard
    var canvasKeyMap: [CanvasAction: String] = CanvasAction.defaultMap
    var activePinCombo: KeyCombo?
    var ocrPresentation: OCRDefaultPresentation = .silentCopy
    var ocrAutoPolicy: OCRAutoOpenPolicy = .defaultPolicy
    var translateAutoOpenDualPane: Bool = false
    var backdropAspectRatio: BackdropAspectRatio = .auto; var backdropWatermark: String = ""
    var watermarkConfig = CaptureWatermarkConfig()
    var activeWatermarkStyle: CollageWatermarkStyle = .none
    var cachedSelectionIsDark: (rect: CGRect, isDark: Bool)?
    var magnifierLegendCache: (key: String, image: CGImage)?; var barcodeScanTask: Task<Void, Never>?
    var detectedBarcodes: [DetectedBarcode] = []
    var dismissedBarcodeIndices: Set<Int> = []
    var hoveredBarcodeIndex: Int?
    var cachedInPlaceTranslate: (rect: CGRect, docCount: Int, seed: OCRDualPaneSeed)?
    var copiedAnnotation: Annotation?; var pasteCascadeCount: Int = 0

    func clearSessionCallbacks() {
        onSelectionActivated = nil; onHoverFocusRequest = nil; onFinishCopy = nil; onFinishCopyWithPath = nil
        onFinishSave = nil; onFinishSaveToFolder = nil; onQuickSaveInPlace = nil; onFinishPin = nil
        onFinishIsolatedWindow = nil; onFinishCopyColor = nil; onFinishCopyText = nil
        onFinishExtractText = nil; onFinishSilentOCR = nil; onFinishRecognizeLatex = nil
        onFinishTranslateWindow = nil; onFinishOpenBarcodeURL = nil; onOpenTranslationSettings = nil; onStartLongShot = nil
        onStartRecording = nil; onCancel = nil; onStyleChanged = nil; onCapsuleChanged = nil
        onPrefsChanged = nil; onRecordingPrefsChanged = nil; onRecordingModeChanged = nil
        onWatermarkConfigChanged = nil; onCornerRadiusChanged = nil; onAutoSnapToggled = nil
    }

    func keyUpper(_ action: CanvasAction) -> String {
        (canvasKeyMap[action] ?? action.defaultKey).uppercased()
    }

    // 自动矩阵识别内聚状态
    var autoSnap = OverlayAutoSnapState()
    var hoveredAutoRect: CGRect? { autoSnap.hoveredRect(hasSelection: selection != nil) }

    // 取色放大镜、快捷键提示与选区增强状态
    var lastMousePoint: CGPoint?
    var colorCopyFormat: ColorCopyFormat { didSet { syncMagnifierView() } }
    var showShortcutTips: Bool { didSet { syncShortcutTipsView() } }
    /// 悬停时分别自动高亮完整窗口和窗口内控件；两者都关闭时只能拖拽框选。
    var autoSnapWindowEnabled = true
    var autoSnapControlEnabled = true
    var configuredAutoSnapWindows = true
    var configuredAutoSnapControls = true
    var autoSnapTargets: AutoSnapTargets {
        AutoSnapTargets(windows: autoSnapWindowEnabled, controls: autoSnapControlEnabled)
    }
    var autoSnapEnabled: Bool { autoSnapWindowEnabled || autoSnapControlEnabled }
    var lastHistorySelection: CGRect?
    var activeSideSlider: OverlaySideSliderMode?
    var isSaveMenuVisible = false
    var saveFolderOptions: [QuickSaveFolder] = []
    /// 记住的用户圆角比例（0–1），跨截图持久保存；仅在录屏模式临时归零，切回截图或换屏重选时自动恢复
    var rememberedCornerRadiusRatio: CGFloat = 0
    var cornerRadiusRatio: CGFloat = 0 {
        didSet {
            toolbar.cornerRadiusPt = cornerRadiusPt
            if activeSideSlider == .corner { cornerSlider.ratio = cornerRadiusRatio }
            syncGPUChromeLayers()
            if let sel = selection { setNeedsDisplay(selectionDirtyBounds(for: sel)) }
        }
    }

    func setUserCornerRadius(_ raw: CGFloat) {
        let clamped: CGFloat = (raw.isFinite && raw >= 0.005) ? min(1.0, raw) : 0
        rememberedCornerRadiusRatio = clamped
        cornerRadiusRatio = clamped
        onCornerRadiusChanged?(clamped)
    }
    var cornerRadiusPt: CGFloat {
        guard let sel = selection ?? hoveredAutoRect, cornerRadiusRatio > 0.005 else { return 0 }
        return min(sel.width, sel.height) * 0.5 * min(1.0, max(0.0, cornerRadiusRatio))
    }
    var backdropStyle: BackdropStyle = .none { didSet { toolbar.backdropStyle = backdropStyle; needsDisplay = true } }
    var customPickedColor: RGBAColor? {
        didSet {
            toolbar.customColor = customPickedColor
            subbar.customColor = customPickedColor
            if let c = customPickedColor { style.color = c }
        }
    }
    var eyedropperActive = false {
        didSet {
            toolbar.eyedropperActive = eyedropperActive
            subbar.eyedropperActive = eyedropperActive
            syncMagnifierView()
        }
    }
    var optionPressed = false { didSet { if oldValue != optionPressed { syncMagnifierView() } } }
    var magnifierVisibilityOverride: Bool? = nil { didSet { syncMagnifierView() } }
    var caliperActive = false {
        didSet {
            if oldValue != caliperActive {
                syncCaliperView(); syncMagnifierView(); syncGPUChromeLayers()
            }
        }
    }
    var useRelativeCoordinates = false { didSet { syncMagnifierView() } }
    var shiftTapCandidate = false

    // 正式选区与标注编辑状态
    var selection: CGRect? {
        didSet {
            if selection != oldValue {
                doubleClickCopyGuard.noteSelectionChanged()
                cachedInPlaceTranslate = nil
                cachedSelectionIsDark = nil
                detectedBarcodes = []
                dismissedBarcodeIndices.removeAll()
                hoveredBarcodeIndex = nil
                hideAllQRBanners(clearItems: true)
            }
            if selection != nil { stopSnapGlide() } else { manualToolbarOrigin = nil }
            updateToolbarLayout()
            invalidateSelectionTransition(from: oldValue, to: selection)
            syncMagnifierView()
        }
    }
    var doc = AnnotationDocument()
    var activeTool: ToolKind? {
        didSet { doubleClickCopyGuard.reset(); toolbar.activeTool = activeTool; subbar.activeTool = activeTool; syncMagnifierView() }
    }
    var colorIndex: Int = 0 {
        didSet {
            if customPickedColor == nil {
                style.color = RGBAColor.presets[min(max(0, colorIndex), RGBAColor.presets.count - 1)]
            }
            toolbar.colorIndex = colorIndex
            subbar.colorIndex = colorIndex
        }
    }
    var style = AnnotationStyle(preferences: .standard)
    var selectedObjectIndex: Int? {
        didSet {
            hoveredAnnotationHandle = nil
            if selectedObjectIndex != nil { syncStyleFromSelectedObject() }
            updateToolbarLayout()
            needsDisplay = true
        }
    }
    var hoveredObjectIndex: Int? {
        didSet {
            guard oldValue != hoveredObjectIndex else { return }
            if let o = oldValue, doc.objects.indices.contains(o) { setNeedsDisplay(doc.objects[o].bounds.insetBy(dx: -18, dy: -18)) }
            if let n = hoveredObjectIndex, doc.objects.indices.contains(n) { setNeedsDisplay(doc.objects[n].bounds.insetBy(dx: -18, dy: -18)) }
        }
    }
    var hoveredAnnotationHandle: AnnotationHandle? {
        didSet {
            guard oldValue != hoveredAnnotationHandle else { return }
            if let idx = selectedObjectIndex, doc.objects.indices.contains(idx) {
                setNeedsDisplay(doc.objects[idx].bounds.insetBy(dx: -24, dy: -24))
            }
        }
    }
    var draftAnnotation: Annotation? {
        didSet {
            let touchesSpotlight: Bool = {
                if case .spotlight = oldValue?.payload { return true }
                if case .spotlight = draftAnnotation?.payload { return true }
                return false
            }()
            if touchesSpotlight, let sel = selection {
                setNeedsDisplay(sel.insetBy(dx: -16, dy: -16))
                return
            }
            if let o = oldValue { setNeedsDisplay(o.bounds.insetBy(dx: -14, dy: -14)) }
            if let n = draftAnnotation { setNeedsDisplay(n.bounds.insetBy(dx: -14, dy: -14)) }
        }
    }
    var dragOp: DragOperation?
    var copyGuard = OverlayDragCopyGuard()
    var hardwareCommandDown: () -> Bool = OverlayView.isHardwareCommandKeyDown
    var doubleClickCopyGuard = OverlayDoubleClickCopyGuard()
    var spacePressed = false

    // 文本输入框状态
    var textField: NSTextField?
    var editingTextOrigin: CGPoint?
    var editingTextTail: CGPoint?
    var editingTextOuterBox: CGRect = .zero
    var editingExistingIndex: Int?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        snapshot: ScreenSnapshot,
        regionDetector: RegionDetector,
        initialColorIndex: Int,
        initialLineWidth: CGFloat,
        colorCopyFormat: ColorCopyFormat,
        showShortcutTips: Bool,
        lastHistorySelection: CGRect?,
        pinHint: String
    ) {
        self.snapshot = snapshot
        self.regionDetector = regionDetector
        self.colorCopyFormat = colorCopyFormat
        self.showShortcutTips = showShortcutTips
        self.lastHistorySelection = lastHistorySelection
        super.init(frame: NSRect(origin: .zero, size: snapshot.screen.frame.size))

        self.colorIndex = initialColorIndex
        self.style.color = RGBAColor.presets[min(max(0, initialColorIndex), RGBAColor.presets.count - 1)]
        let initW = min(ToolbarSubbarView.maxStroke, max(ToolbarSubbarView.minStroke, initialLineWidth.rounded()))
        self.style.lineWidth = initW
        self.style.fontSize = min(64.0, max(12.0, round(10.0 + initW * 3.0)))
        self.style.mosaicBlockSize = min(36.0, max(5.0, round(4.0 + initW * 1.8)))
        setupFloatingControls(initialColorIndex: initialColorIndex, initialLineWidth: initW, pinHint: pinHint)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(options: [.mouseMoved, .activeAlways, .inVisibleRect])
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopOverlayVSync() }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        // 未锁定选区期间：暗化遮罩、蓝框、尺寸胶囊、快捷键提示卡、放大镜与卡尺均由独立 GPU 图层承载，零主画布重绘！
        guard let sel = selection, sel.width >= 1, sel.height >= 1 else { return }
        let clip = dirtyRect.intersection(bounds)
        guard !clip.isNull, clip.width > 0, clip.height > 0,
              let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: clip)

        let activeRadius = (cornerRadiusPt > 0.5) ? min(cornerRadiusPt, min(sel.width, sel.height) * 0.5) : 0
        drawLockedSelectionBody(ctx: ctx, clip: clip, sel: sel, activeRadius: activeRadius)
    }

    private func drawLockedSelectionBody(ctx: CGContext, clip: CGRect, sel: CGRect, activeRadius: CGFloat) {
        if !isRecordingMode, sel.intersects(clip), inPlaceTranslateView == nil {
            ctx.saveGState()
            if activeRadius > 0.5 {
                ctx.addPath(CGPath(roundedRect: sel, cornerWidth: activeRadius, cornerHeight: activeRadius, transform: nil))
                ctx.clip()
            }
            AnnotationRenderer.drawAnnotations(
                in: ctx, annotations: doc.objects, draft: draftAnnotation,
                skipIndex: editingExistingIndex, sampler: snapshot.sampler,
                imageScale: snapshot.scaleFactor, clipRect: sel
            )
            if isEditingText, editingTextOuterBox.width >= 4 {
                AnnotationTextEditorChrome.drawLiveBackdrop(
                    outerBox: editingTextOuterBox, tail: editingTextTail, style: style, in: ctx
                )
            }
            drawLiveWatermarkIfNeeded(in: ctx, sel: sel, cornerRadius: activeRadius)
            ctx.restoreGState()
        }
        drawSelectionChrome(ctx: ctx, sel: sel, cornerRadius: activeRadius)
        drawDetectedBarcodeHighlights(in: ctx, sel: sel)
        if !isRecordingMode, inPlaceTranslateView == nil, dragOp == nil,
           let hIdx = hoveredObjectIndex, hIdx != selectedObjectIndex, hIdx != editingExistingIndex, doc.objects.indices.contains(hIdx) {
            AnnotationEditChrome.drawHoverPreview(for: doc.objects[hIdx], in: ctx)
        }
        if !isRecordingMode, inPlaceTranslateView == nil, let idx = selectedObjectIndex, idx != editingExistingIndex, doc.objects.indices.contains(idx) {
            let activeHandle: AnnotationHandle? = {
                if case .resizingAnnotation(let rIdx, let h, _, let moved) = dragOp, rIdx == idx {
                    if case .curveInsert(let i) = h, moved { return .curveAnchor(i) }
                    return h
                }
                return nil
            }()
            AnnotationEditChrome.drawSelection(
                for: doc.objects[idx],
                hoveredHandle: hoveredAnnotationHandle,
                activeHandle: activeHandle,
                in: ctx
            )
            if case .resizingAnnotation(let rIdx, let h, _, true) = dragOp, rIdx == idx,
               let readout = doc.objects[idx].resizeReadoutText(for: h) {
                AnnotationEditChrome.drawResizeBadge(readout, near: doc.objects[idx].bounds, containerBounds: bounds, in: ctx)
            }
        }
        drawEraserCursorRingIfNeeded(in: ctx, sel: sel)
    }
}

// MARK: - 局部脏矩形增量重绘调度

/// 覆盖层局部脏矩形失效（Partial Dirty-Rect Invalidation）、拖拽期无遮挡隐藏与零拷贝底图切片绘制支持
extension OverlayView {
    var isDraggingSelectionBox: Bool {
        guard let op = dragOp else { return false }
        switch op {
        case .creatingSelection, .movingSelection, .resizingSelection:
            return true
        case .pendingSnapOrCreate, .drawingAnnotation, .erasing, .movingAnnotation, .resizingAnnotation:
            return false
        }
    }

    func autoSnapDirtyBounds(for rect: CGRect) -> CGRect {
        let minX = min(rect.minX - 10, max(0, bounds.width - 390))
        return CGRect(
            x: minX,
            y: rect.minY - 38,
            width: max(rect.maxX - minX + 12, 380),
            height: rect.height + 48
        ).intersection(bounds)
    }

    func selectionDirtyBounds(for rect: CGRect) -> CGRect {
        let pad: CGFloat = 14.0
        return CGRect(
            x: rect.minX - pad,
            y: rect.minY - 40 - pad,
            width: max(rect.width + pad * 2, 340),
            height: rect.height + 50 + pad * 2
        ).intersection(bounds)
    }

    /// 纯 GPU 刷新暗化遮罩四边图层、自动吸附边框、尺寸胶囊与快捷键提示卡（零 CPU 全屏位图重绘）
    func syncGPUChromeLayers() {
        syncSnapOverlayLayersOnly()
        syncShortcutTipsView()
    }

    /// 120Hz 弹簧滑行帧专用极速通道：仅更新四边暗化遮罩、蓝框与尺寸胶囊位置，跳过快捷键提示卡重算
    func syncSnapOverlayLayersOnly() {
        let hideAllForCaliper = (selection == nil && caliperActive)
        let activeRadius = (selection != nil && cornerRadiusPt > 0.5)
            ? min(cornerRadiusPt, min(selection!.width, selection!.height) * 0.5)
            : 0
        let highlightRect = selection ?? autoSnap.displayedRect ?? hoveredAutoRect
        let showGPUDim = !hideAllForCaliper
        let showSnapBorder = !hideAllForCaliper && (selection == nil) && (hoveredAutoRect != nil)
        let borderCol = (isRecordingMode ? MSnipUITheme.danger : MSnipUITheme.accent).withAlphaComponent(0.95).cgColor
        dimSnapView.update(highlightRect: highlightRect, showDim: showGPUDim, cornerRadius: activeRadius, showSnapBorder: showSnapBorder, borderColor: borderCol, scale: snapshot.scaleFactor)

        let topMargin = max(8, snapshot.screen.safeAreaInsets.top + 4)
        if hideAllForCaliper {
            hudPillView.update(primary: nil, anchorRect: nil, containerBounds: bounds)
        } else if let sel = selection, sel.width >= 1, sel.height >= 1 {
            let hud = selectionHudText(for: sel, cornerRadius: activeRadius)
            hudPillView.update(primary: hud.primary, detail: hud.detail, anchorRect: sel,
                               containerBounds: bounds, avoidRects: hudAvoidRects(), topMargin: topMargin)
        } else if let target = hoveredAutoRect {
            let disp = autoSnap.displayedRect ?? target
            let hud = autoSnapHudText(for: target)
            hudPillView.update(primary: hud.primary, detail: hud.detail, anchorRect: disp,
                               containerBounds: bounds, topMargin: topMargin)
        } else {
            hudPillView.update(primary: nil, anchorRect: nil, containerBounds: bounds)
        }
    }

    private func hudAvoidRects() -> [CGRect] {
        var rects: [CGRect] = []
        if !toolbar.isHidden { rects.append(toolbar.frame) }
        if !subbar.isHidden { rects.append(subbar.frame) }
        if !sidePills.isHidden { rects.append(sidePills.frame) }
        if !cornerSlider.isHidden { rects.append(cornerSlider.frame) }
        if !watermarkPanel.isHidden { rects.append(watermarkPanel.frame) }
        for b in qrBanners where !b.isHidden { rects.append(b.frame) }
        return rects
    }

    func invalidateAutoSnapTransition(from oldRect: CGRect?, to newRect: CGRect?) {
        syncSnapOverlayLayersOnly()
    }

    func invalidateSelectionTransition(from oldSel: CGRect?, to newSel: CGRect?) {
        syncGPUChromeLayers()
        if (oldSel == nil) != (newSel == nil) {
            needsDisplay = true
            return
        }
        if let o = oldSel { setNeedsDisplay(selectionDirtyBounds(for: o)) }
        if let n = newSel { setNeedsDisplay(selectionDirtyBounds(for: n)) }
    }

    func invalidateMagnifierMove(from oldPt: CGPoint?, to newPt: CGPoint?) {
        syncMagnifierView()
        syncCaliperView()
        if activeTool == .eraser, selection != nil {
            let pad = style.eraserRadius + 6
            if let o = oldPt { setNeedsDisplay(CGRect(x: o.x - pad, y: o.y - pad, width: pad * 2, height: pad * 2)) }
            if let n = newPt { setNeedsDisplay(CGRect(x: n.x - pad, y: n.y - pad, width: pad * 2, height: pad * 2)) }
        }
        if showShortcutTips, !cachedTipsTriggerZone.isEmpty {
            let wasIn = oldPt.map { cachedTipsTriggerZone.contains($0) } ?? false
            let nowIn = newPt.map { cachedTipsTriggerZone.contains($0) } ?? false
            if wasIn != nowIn {
                syncShortcutTipsView()
            }
        }
    }

    func updateToolbarLayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // PixPin 丝滑交互：拖拽拉框、平移或缩放选区期间暂时隐藏悬浮栏，松手瞬间一步到位呈现，零遮挡零阴影重算卡顿
        if isDraggingSelectionBox {
            toolbar.isHidden = true
            subbar.isHidden = true
            sidePills.isHidden = true
            cornerSlider.isHidden = true
            watermarkPanel.isHidden = true
            hideAllQRBanners()
            saveMenu.isHidden = true
            caliperView.isHidden = true
            if let trV = inPlaceTranslateView, let sel = selection { trV.frame = sel }
            return
        }

        toolbar.canUndo = doc.canUndo
        toolbar.canRedo = doc.canRedo
        toolbar.nextStepNumber = doc.nextStepNumber()
        toolbar.textCapsule = style.textCapsule
        toolbar.cornerRadiusPt = cornerRadiusPt
        let oldUndoLead = toolbar.leadingUndoWidth
        toolbar.refreshState()
        // 拖动过的工具栏以左缘定位：撤销 / 重做出现或收起时同步移动左缘，其余按钮不动
        if let m = manualToolbarOrigin, toolbar.leadingUndoWidth != oldUndoLead {
            manualToolbarOrigin = NSPoint(x: m.x - (toolbar.leadingUndoWidth - oldUndoLead), y: m.y)
        }

        let subbarTool = selectedObjectIndex.flatMap { doc.objects.indices.contains($0) ? doc.objects[$0].sourceTool : nil } ?? activeTool
        subbar.activeTool = subbarTool
        subbar.lineWidth = style.lineWidth
        subbar.colorIndex = colorIndex
        subbar.customColor = customPickedColor
        subbar.eyedropperActive = eyedropperActive
        subbar.textCapsule = style.textCapsule
        subbar.arrowStyle = style.arrowStyle
        subbar.dashed = style.dashed
        subbar.shapeStyle = style.shapeStyle

        guard let sel = selection, sel.width >= 6, sel.height >= 6 else {
            toolbar.isHidden = true
            subbar.isHidden = true
            sidePills.isHidden = true
            activeSideSlider = nil
            cornerSlider.isHidden = true
            watermarkPanel.isHidden = true
            hideAllQRBanners()
            isSaveMenuVisible = false
            saveMenu.isHidden = true
            return
        }
        let wasToolbarHidden = toolbar.isHidden
        toolbar.isHidden = false
        repositionToolbarPanels()
        if wasToolbarHidden { MSnipUITheme.animateFloatingReveal(toolbar, dy: 3.0) }
    }

    /// 手动拖动横条时只更新跟随它的浮层，不重建主工具栏按钮。
    func repositionToolbarPanels(duringDrag: Bool = false) {
        guard let sel = selection, !toolbar.isHidden else { return }
        let sf = snapshot.screen.frame
        let vf = snapshot.screen.visibleFrame
        let safeTop = max(12, sf.maxY - vf.maxY + 8)
        let safeBottom = bounds.height - max(12, vf.minY - sf.minY + 12)
        let safe = CGRect(x: 6, y: safeTop, width: bounds.width - 12, height: safeBottom - safeTop)
        var layout = OverlayToolbarLayout(selection: sel, pillSize: sidePills.frame.size, safeBounds: safe)
        // 拖动时 ToolbarView 已按鼠标位置移动，保留抓取点。
        if !duringDrag {
            let barSize = toolbar.frame.size
            if let manual = manualToolbarOrigin {
                let cx = min(max(safe.minX, manual.x), safe.maxX - barSize.width)
                let cy = min(max(safeTop, manual.y), safeBottom - barSize.height)
                toolbar.setFrameOrigin(NSPoint(x: round(cx), y: round(cy)))
            } else {
                toolbar.setFrameOrigin(layout.automaticOrigin(size: barSize, showPills: !isRecordingMode))
            }
        }
        repositionSubbar()

        if isRecordingMode {
            sidePills.isHidden = true
            activeSideSlider = nil; cornerSlider.isHidden = true
            watermarkPanel.isHidden = true; hideAllQRBanners()
            isSaveMenuVisible = false; saveMenu.isHidden = true
            syncSnapOverlayLayersOnly()
            return
        }

        if isSaveMenuVisible {
            let wasSaveHidden = saveMenu.isHidden
            saveMenu.isHidden = false
            let mSz = saveMenu.frame.size
            let tf = toolbar.frame
            let mx = min(max(8, tf.maxX - mSz.width - 54), bounds.width - mSz.width - 8)
            let belowY = tf.maxY + 6
            let topEdge = (!subbar.isHidden && subbar.frame.maxY <= tf.minY) ? subbar.frame.minY : tf.minY
            let aboveY = topEdge - mSz.height - 6
            let my = (belowY + mSz.height <= safeBottom) ? belowY : max(safeTop, aboveY)
            saveMenu.setFrameOrigin(NSPoint(x: round(mx), y: round(my)))
            if wasSaveHidden { MSnipUITheme.animateFloatingReveal(saveMenu, dy: 3.0) }
        } else {
            saveMenu.isHidden = true
        }

        layout.obstacles.append(toolbar.frame)
        if !subbar.isHidden { layout.obstacles.append(subbar.frame) }
        if !saveMenu.isHidden { layout.obstacles.append(saveMenu.frame) }
        let wasSidePillsHidden = sidePills.isHidden
        sidePills.isHidden = false
        let pills = layout.pills()
        sidePills.setFrameOrigin(pills.origin)
        if wasSidePillsHidden { MSnipUITheme.animateFloatingReveal(sidePills, dy: 2.0) }

        if activeSideSlider == .corner {
            let wasCornerHidden = cornerSlider.isHidden
            cornerSlider.ratio = cornerRadiusRatio
            cornerSlider.isHidden = false
            let panel = layout.panel(beside: pills, slotCenterY: OverlaySidePillsView.slotCenterY(0), size: cornerSlider.frame.size)
            cornerSlider.setFrameOrigin(panel.origin)
            if wasCornerHidden { MSnipUITheme.animateFloatingReveal(cornerSlider, dy: 2.0) }
        } else {
            cornerSlider.isHidden = true
        }
        repositionWatermarkAndQRPanels(sel: sel, layout: layout)
        if let trV = inPlaceTranslateView { trV.frame = sel }
        syncSnapOverlayLayersOnly()
        syncShortcutTipsView()
    }

    func clearSelectionFromSibling() {
        cancelTextEditing()
        barcodeScanTask?.cancel(); barcodeScanTask = nil
        deactivateInPlaceTranslate()
        stopSnapGlide()
        activeSideSlider = nil
        cornerRadiusRatio = isRecordingMode ? 0 : rememberedCornerRadiusRatio
        activeWatermarkStyle = .none
        detectedBarcodes = []
        dismissedBarcodeIndices.removeAll()
        hoveredBarcodeIndex = nil
        cornerSlider.isHidden = true
        watermarkPanel.isHidden = true
        hideAllQRBanners(clearItems: true)
        isSaveMenuVisible = false
        saveMenu.isHidden = true
        caliperActive = false
        doubleClickCopyGuard.reset()
        selection = nil
        lastMousePoint = nil
        syncMagnifierView()
        syncCaliperView()
        eyedropperActive = false
        autoSnap.clearTargets()
        selectedObjectIndex = nil
        hoveredObjectIndex = nil
        hoveredAnnotationHandle = nil
        draftAnnotation = nil
        doc = AnnotationDocument()
    }

    /// 选中已有标注时将二级样式栏颜色、粗细、字号与胶囊状态同步至该对象，避免调大小时从旧工具值跳变
    func syncStyleFromSelectedObject() {
        guard let idx = selectedObjectIndex, doc.objects.indices.contains(idx) else { return }
        let obj = doc.objects[idx]
        style = obj.style
        if case .text = obj.payload {
            let inferredW = min(ToolbarSubbarView.maxStroke, max(ToolbarSubbarView.minStroke, ((obj.style.fontSize - 10.0) / 3.0).rounded()))
            style.lineWidth = inferredW
        }
        if let presetIdx = RGBAColor.presets.firstIndex(of: obj.style.color) {
            customPickedColor = nil
            colorIndex = presetIdx
        } else {
            customPickedColor = obj.style.color
        }
        toolbar.lineWidth = style.lineWidth
        toolbar.textCapsule = style.textCapsule
        subbar.lineWidth = style.lineWidth
        subbar.textCapsule = style.textCapsule
        subbar.arrowStyle = style.arrowStyle
        subbar.dashed = style.dashed
        subbar.shapeStyle = style.shapeStyle
    }

    private func repositionSubbar() {
        let shouldShow = !isRecordingMode && !toolbar.isHidden && !toolbar.inPlaceTranslateActive && (activeTool != nil || selectedObjectIndex != nil)
        guard shouldShow else {
            subbar.isHidden = true
            return
        }
        let wasSubbarHidden = subbar.isHidden
        subbar.refresh()
        subbar.isHidden = false
        let sf = snapshot.screen.frame
        let vf = snapshot.screen.visibleFrame
        let safeTop = max(8, sf.maxY - vf.maxY + 6)
        let safeBottom = bounds.height - max(8, vf.minY - sf.minY + 8)
        let tf = toolbar.frame
        let sz = subbar.frame.size
        let sx = min(max(6, tf.minX + toolbar.leadingUndoWidth), bounds.width - sz.width - 6)
        let aboveY = tf.minY - sz.height - 5
        let belowY = tf.maxY + 5
        let barIsAboveSel = selection.map { tf.maxY <= $0.minY + 1 } ?? false
        let sy: CGFloat
        if barIsAboveSel && aboveY >= safeTop {
            sy = aboveY
        } else if belowY + sz.height <= safeBottom {
            sy = belowY
        } else {
            sy = max(safeTop, aboveY)
        }
        subbar.setFrameOrigin(NSPoint(x: round(sx), y: round(sy)))
        if wasSubbarHidden { MSnipUITheme.animateFloatingReveal(subbar, dy: barIsAboveSel ? -2.0 : 2.0) }
    }
}
