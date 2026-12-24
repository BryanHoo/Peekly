import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 拼图工作室原窗口内嵌图片编辑器（零新开窗口：复用工作室顶栏与主舞台，支持单张素材与合成拼图的裁剪/旋转/翻转/11种标注/隐私打码）
@MainActor
final class CollageInlineEditorView: NSView {
    enum Mode {
        case sourceItem(index: Int, hasBackup: Bool)
        case stitchedCollage(hasRevert: Bool)
    }

    var onBack: (() -> Void)?
    var onApplySourceItem: ((Int, CGImage) -> Void)?
    var onRevertSourceItem: ((Int) -> Void)?
    var onCommitStitched: ((CGImage, CGImage, AnnotationDocument, Bool) -> Void)?
    var onRevertStitched: (() -> Void)?
    var onExportStitched: ((CGImage, CGFloat, CollageStudioController.ExportAction) -> Void)?

    let topControlsView = GeekFlippedView(frame: .zero)
    var backBtn, cropBtn, rotateBtn, flipBtn, revertBtn: GeekButton?
    var copyOutBtn, pinOutBtn, saveOutBtn, primaryBtn: GeekButton?
    var titleLabel: NSTextField?
    private var titlePrefix = ""

    var stageWell: GeekCustomDrawView?
    var imageStageView: GeekCustomDrawView?
    private var stageImageFrame: NSRect = .zero
    var annotationCanvas: PinAnnotationCanvasView?
    var cropOverlay: PinCropOverlayView?
    var bottomDock: GeekSurfaceView?
    let toolbarView = ToolbarView()
    let subbarView = ToolbarSubbarView()

    private(set) var isActive = false
    var mode: Mode = .stitchedCollage(hasRevert: false)
    var baseImage: CGImage?
    var imageScale: CGFloat = 2.0
    var fitZoom: CGFloat = 1.0
    var geometryModified = false

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isHidden = true
        topControlsView.isHidden = true
        buildUI()
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    private func buildUI() {
        let tLbl = NSTextField(labelWithString: "")
        tLbl.font = .systemFont(ofSize: 11.5, weight: .medium)
        tLbl.lineBreakMode = .byTruncatingTail
        topControlsView.addSubview(tLbl)
        titleLabel = tLbl

        func tBtn(_ title: String, sym: String? = nil, style: GeekButton.Style = .ghost, tip: String? = nil, action: @escaping () -> Void) -> GeekButton {
            let b = GeekButton(title: title, symbol: sym, style: style)
            b.usesCompactSpacing = true
            b.toolTip = tip; b.onClick = action
            topControlsView.addSubview(b); return b
        }
        backBtn = tBtn(L("返回"), sym: "chevron.left", tip: L("返回拼图工作台 (Esc)")) { [weak self] in self?.cancelAndExit() }
        cropBtn = tBtn(L("裁剪"), sym: "crop", tip: L("自由框选裁剪画面")) { [weak self] in self?.toggleCropMode() }
        rotateBtn = tBtn(L("旋转"), sym: "rotate.right", tip: L("顺时针无损旋转 90°")) { [weak self] in self?.applyGeometryTransform(ImageTransform.rotateClockwise90) }
        flipBtn = tBtn(L("翻转"), sym: "arrow.left.and.right.righttriangle.left.righttriangle.right", tip: L("水平镜像翻转")) { [weak self] in self?.applyGeometryTransform(ImageTransform.flipHorizontal) }
        revertBtn = tBtn(L("还原"), sym: "arrow.uturn.backward", tip: L("恢复编辑前初始图像")) { [weak self] in self?.handleRevertAction() }

        copyOutBtn = tBtn(L("复制"), sym: "doc.on.doc", tip: L("复制标注后的成品到剪贴板 (⌘C)")) { [weak self] in self?.finishWithExport(.copy) }
        pinOutBtn = tBtn(L("贴图"), sym: "pin", tip: L("将标注后的成品贴到桌面")) { [weak self] in self?.finishWithExport(.pin) }
        saveOutBtn = tBtn(L("保存"), sym: "square.and.arrow.down", tip: L("保存标注后的高清图片 (⌘S)")) { [weak self] in self?.finishWithExport(.save) }
        primaryBtn = tBtn(L("完成"), style: .primary, tip: L("应用当前修改并返回 (↩)")) { [weak self] in self?.commitPrimaryAction() }

        primaryBtn?.shortcutHint = "↩"
        let well = GeekCustomDrawView(allowWindowDrag: false) { [weak self] _, ctx, b in
            CollagePreviewCanvasView.drawBoard(in: b, ctx: ctx, shadow: self?.stageImageFrame)
        }
        addSubview(well)
        let imgV = GeekCustomDrawView(allowWindowDrag: false) { [weak self] _, ctx, b in
            guard let cg = self?.baseImage else { return }
            ctx.saveGState()
            ctx.clip(to: b)
            CollagePreviewCanvasView.drawCheckerboard(in: b, ctx: ctx, isDark: GeekTheme.isDark)
            NSImage(cgImage: cg, size: b.size).draw(in: b, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            ctx.restoreGState()
        }
        well.addSubview(imgV)

        let bDock = GeekSurfaceView(frame: .zero); addSubview(bDock)
        toolbarView.showsPinEditorActions = false
        toolbarView.isPinEditorMode = true; toolbarView.showsDragHandle = false; toolbarView.activeTool = .arrow
        subbarView.isPinEditorMode = true; subbarView.activeTool = .arrow
        bDock.addSubview(toolbarView); bDock.addSubview(subbarView)

        let handleBar: (ToolbarView.Action) -> Void = { [weak self] act in self?.handleToolbarAction(act) }
        toolbarView.onAction = handleBar; subbarView.onAction = handleBar

        stageWell = well; imageStageView = imgV; bottomDock = bDock
    }

    func enter(
        title: String,
        cgImage: CGImage,
        scaleFactor: CGFloat,
        mode: Mode,
        initialDoc: AnnotationDocument = AnnotationDocument(),
        alreadyModifiedGeometry: Bool = false
    ) {
        self.isActive = true
        self.mode = mode
        self.imageScale = max(1.0, scaleFactor)
        self.geometryModified = alreadyModifiedGeometry
        self.isHidden = false
        self.topControlsView.isHidden = false
        titleLabel?.textColor = ResultTheme.inkMuted

        if toolbarView.activeTool == nil {
            toolbarView.activeTool = .arrow; subbarView.activeTool = .arrow
        }
        loadBaseImage(cgImage, titlePrefix: title, initialDoc: initialDoc)
        configureHeaderButtons()
        layoutEditor()
        if let canvas = annotationCanvas { window?.makeFirstResponder(canvas) }
    }

    func dismissInline() {
        guard isActive || baseImage != nil else { return }
        isActive = false
        isHidden = true
        topControlsView.isHidden = true
        cropOverlay?.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
        annotationCanvas?.commitTextField()
        annotationCanvas?.removeFromSuperview(); annotationCanvas = nil
        baseImage = nil
        imageStageView?.needsDisplay = true
        AnnotationRenderer.purgeCaches()
    }

    func cancelAndExit() {
        if let ov = cropOverlay {
            ov.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
            return
        }
        dismissInline()
        onBack?()
    }

    // 窄窗和较长译文优先保留操作区，先缩短中间标题，再收紧按钮间距。
    private func layoutHeaderActions(left: CGFloat, end: CGFloat) {
        let buttons = [primaryBtn, saveOutBtn, pinOutBtn, copyOutBtn, revertBtn, flipBtn, rotateBtn, cropBtn]
            .compactMap { $0 }.filter { !$0.isHidden }
        let total = buttons.reduce(CGFloat.zero) { $0 + $1.fittingWidth + ResultControlSpacing.tools }
        let compact = total > end - left - 72
        var x = end
        for button in buttons {
            let width = button === primaryBtn ? max(80, button.fittingWidth) : button.fittingWidth - (compact ? 4 : 0)
            x -= width
            button.frame = NSRect(x: x, y: 6, width: width, height: 26)
            x -= compact ? 2 : ResultControlSpacing.tools
        }
        if let titleLabel, let image = baseImage {
            let width = max(0, x - left)
            let size = "\(image.width) × \(image.height)"
            let full = titlePrefix + " · " + size
            let font = titleLabel.font ?? NSFont.systemFont(ofSize: 11.5)
            let text = [full, titlePrefix, size].first { GeekTheme.measureTextWidth($0, font: font) + 5 <= width }
            titleLabel.isHidden = text == nil
            titleLabel.stringValue = text ?? ""
            titleLabel.toolTip = text == full ? nil : full
            GeekTheme.placeCentered(titleLabel, x: left, width: width, centerY: 19)
        }
    }

    func layoutEditor() {
        let tw = topControlsView.bounds.width, th = topControlsView.bounds.height
        let btnH: CGFloat = 26
        let cy = round((th - btnH) * 0.5)
        // 按钮宽度取设计宽度与文字所需宽度的较大者（英文等较长译文不截断）
        let backW = backBtn?.widthFitting(atLeast: 56) ?? 56
        backBtn?.frame = NSRect(x: 2, y: cy, width: backW, height: btnH)

        layoutHeaderActions(left: backW + 8, end: tw - 12)

        let w = bounds.width, h = bounds.height
        let showSub = (annotationCanvas?.activeStyleTool != nil)
        let dockH: CGFloat = showSub
            ? (ToolbarView.barHeight + ToolbarSubbarView.subHeight + 16)
            : (ToolbarView.barHeight + 12)
        bottomDock?.frame = NSRect(x: 0, y: h - dockH, width: w, height: dockH)
        // 按撤销 / 重做显示时的宽度居中：它们出现或收起时其余按钮不挪位置
        let undoReserve = toolbarView.hiddenUndoWidth
        toolbarView.frame.origin = NSPoint(x: round((w - toolbarView.frame.width - undoReserve) * 0.5 + undoReserve), y: 6)
        if showSub {
            subbarView.frame.origin = NSPoint(x: round((w - subbarView.frame.width) * 0.5), y: 6 + ToolbarView.barHeight + 4)
        }

        let wellRect = NSRect(x: 10, y: 9, width: max(120, w - 20), height: max(120, h - dockH - 18))
        stageWell?.frame = wellRect
        if baseImage != nil, let canvas = annotationCanvas {
            let availW = max(40, wellRect.width - 20), availH = max(40, wellRect.height - 20)
            fitZoom = max(0.05, min(availW / max(1, canvas.baseSize.width), availH / max(1, canvas.baseSize.height)))
            let dw = round(canvas.baseSize.width * fitZoom), dh = round(canvas.baseSize.height * fitZoom)
            let imgR = NSRect(x: round((wellRect.width - dw) * 0.5), y: round((wellRect.height - dh) * 0.5), width: dw, height: dh)
            if stageImageFrame != imgR { stageImageFrame = imgR; stageWell?.needsDisplay = true }
            imageStageView?.frame = imgR; canvas.frame = imgR; cropOverlay?.frame = imgR
        }
    }
}

// MARK: - 内嵌二次标注操作与工具栏

/// 拼图原窗口内嵌编辑器操作扩展：自由裁剪、90°旋转/翻转、11 种标注工具联动与离线隐私敏感信息遮盖
extension CollageInlineEditorView {
    func loadBaseImage(_ cg: CGImage, titlePrefix: String? = nil, initialDoc: AnnotationDocument = AnnotationDocument()) {
        cropOverlay?.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
        annotationCanvas?.removeFromSuperview(); annotationCanvas = nil

        baseImage = cg
        imageStageView?.needsDisplay = true
        if let titlePrefix { self.titlePrefix = titlePrefix }

        let baseSz = NSSize(width: max(8, CGFloat(cg.width) / imageScale), height: max(8, CGFloat(cg.height) / imageScale))
        let canvas = PinAnnotationCanvasView(baseSampler: PixelSampler(cgImage: cg), baseSize: baseSz, imageScale: imageScale)
        canvas.doc = initialDoc
        canvas.activeTool = toolbarView.activeTool
        canvas.zoomProvider = { [weak self] in self?.fitZoom ?? 1.0 }
        canvas.onCommit = { [weak self] _ in self?.commitPrimaryAction() }
        canvas.onCancel = { [weak self] in self?.cancelAndExit() }
        canvas.onDocStateChanged = { [weak self] in self?.syncToolbarFromCanvas() }
        stageWell?.addSubview(canvas)
        annotationCanvas = canvas
        syncToolbarFromCanvas()
        layoutEditor()
    }

    func bakeCurrentImage() -> CGImage? {
        guard let canvas = annotationCanvas, let base = baseImage else { return baseImage }
        canvas.commitTextField()
        if canvas.doc.isEmpty { return base }
        return AnnotationRenderer.bakeExportImage(
            sampler: canvas.baseSampler, selection: CGRect(origin: .zero, size: canvas.baseSize),
            imageScale: imageScale, annotations: canvas.doc.objects
        ) ?? base
    }

    func applyGeometryTransform(_ fn: (CGImage) -> CGImage?) {
        guard let cur = bakeCurrentImage(), let transformed = fn(cur) else { return }
        geometryModified = true
        loadBaseImage(transformed)
        configureHeaderButtons()
        if let c = annotationCanvas { window?.makeFirstResponder(c) }
    }

    func toggleCropMode() {
        if let ov = cropOverlay {
            ov.removeFromSuperview(); cropOverlay = nil; cropBtn?.style = .ghost
            if let c = annotationCanvas { window?.makeFirstResponder(c) }
            return
        }
        guard let cur = bakeCurrentImage(), let imgV = imageStageView else { return }
        if annotationCanvas?.doc.isEmpty == false { loadBaseImage(cur) }
        cropBtn?.style = .accent
        let ov = PinCropOverlayView(frame: imgV.frame)
        ov.onCancelCrop = { [weak self] in
            guard let self else { return }
            self.cropOverlay?.removeFromSuperview(); self.cropOverlay = nil; self.cropBtn?.style = .ghost
            if let c = self.annotationCanvas { self.window?.makeFirstResponder(c) }
        }
        ov.onCommitCrop = { [weak self] norm in
            guard let self, let src = self.baseImage else { return }
            let px = max(0, Int((norm.minX * CGFloat(src.width)).rounded()))
            let py = max(0, Int((norm.minY * CGFloat(src.height)).rounded()))
            let pw = max(16, min(src.width - px, Int((norm.width * CGFloat(src.width)).rounded())))
            let ph = max(16, min(src.height - py, Int((norm.height * CGFloat(src.height)).rounded())))
            if let sub = src.cropping(to: CGRect(x: px, y: py, width: pw, height: ph)) {
                self.geometryModified = true
                self.loadBaseImage(ImageTransform.detachedCopy(sub))
                self.configureHeaderButtons()
                if let c = self.annotationCanvas { self.window?.makeFirstResponder(c) }
            }
        }
        stageWell?.addSubview(ov)
        cropOverlay = ov; window?.makeFirstResponder(ov)
    }

    func handleToolbarAction(_ act: ToolbarView.Action) {
        guard let canvas = annotationCanvas else { return }
        if canvas.handleEditorToolbarAction(act, baseImage: baseImage) { return }
        switch act {
        case .cancel: cancelAndExit()
        case .confirmCopy: commitPrimaryAction()
        default: break
        }
    }

    func syncToolbarFromCanvas() {
        guard let c = annotationCanvas else { return }
        toolbarView.activeTool = c.activeTool; toolbarView.textCapsule = c.style.textCapsule
        toolbarView.canUndo = c.doc.canUndo; toolbarView.canRedo = c.doc.canRedo
        toolbarView.nextStepNumber = c.doc.nextStepNumber(); toolbarView.colorIndex = c.colorIndex; toolbarView.lineWidth = c.style.lineWidth
        let oldBarW = toolbarView.frame.width
        toolbarView.refreshState()
        let subTool = c.activeStyleTool
        let wasHidden = subbarView.isHidden, oldSubWidth = subbarView.frame.width
        subbarView.activeTool = subTool; subbarView.lineWidth = c.style.lineWidth
        subbarView.colorIndex = c.colorIndex; subbarView.textCapsule = c.style.textCapsule
        subbarView.arrowStyle = c.style.arrowStyle
        subbarView.shapeStyle = c.style.shapeStyle
        subbarView.dashed = c.style.dashed
        subbarView.isHidden = (subTool == nil); subbarView.refresh()
        if wasHidden != subbarView.isHidden || toolbarView.frame.width != oldBarW || subbarView.frame.width != oldSubWidth {
            layoutEditor()
        }
        configureHeaderButtons()
    }

    func configureHeaderButtons() {
        let hasDoc = (annotationCanvas?.doc.isEmpty == false)
        switch mode {
        case .sourceItem(_, let hasBackup):
            primaryBtn?.title = L("应用修改")
            [copyOutBtn, pinOutBtn, saveOutBtn].forEach { $0?.isHidden = true }
            revertBtn?.isHidden = !(hasBackup || geometryModified || hasDoc)
        case .stitchedCollage(let hasRevert):
            primaryBtn?.title = L("完成")
            [copyOutBtn, pinOutBtn, saveOutBtn].forEach { $0?.isHidden = false }
            revertBtn?.isHidden = !(hasRevert || geometryModified || hasDoc)
        }
        layoutHeaderActions(left: (backBtn?.frame.maxX ?? 0) + 6, end: topControlsView.bounds.width - 12)
    }

    func handleRevertAction() {
        switch mode {
        case .sourceItem(let idx, let hasBackup):
            if hasBackup { dismissInline(); onRevertSourceItem?(idx) }
            else { cancelAndExit() }
        case .stitchedCollage:
            dismissInline(); onRevertStitched?()
        }
    }

    func commitPrimaryAction() {
        switch mode {
        case .sourceItem(let idx, _):
            guard let baked = bakeCurrentImage() else { return }
            dismissInline(); onApplySourceItem?(idx, baked)
        case .stitchedCollage:
            guard let base = baseImage, let baked = bakeCurrentImage() else { return }
            let doc = annotationCanvas?.doc ?? AnnotationDocument()
            let geoMod = geometryModified
            dismissInline(); onCommitStitched?(baked, base, doc, geoMod)
        }
    }

    func finishWithExport(_ action: CollageStudioController.ExportAction) {
        guard let base = baseImage, let baked = bakeCurrentImage() else { return }
        let sc = imageScale
        let doc = annotationCanvas?.doc ?? AnnotationDocument()
        let geoMod = geometryModified
        if action != .copy {
            dismissInline()
        }
        onCommitStitched?(baked, base, doc, geoMod)
        onExportStitched?(baked, sc, action)
    }
}

/// 拼图工作室主控制器与原窗口内嵌编辑器的状态桥接扩展
extension CollageStudioController {
    func wireInlineEditorCallbacks() {
        inlineEditor.onBack = { [weak self] in self?.layoutUI() }
        inlineEditor.onApplySourceItem = { [weak self] idx, updated in self?.applyEditedSourceItem(at: idx, cgImage: updated) }
        inlineEditor.onRevertSourceItem = { [weak self] idx in self?.revertSourceItem(at: idx) }
        inlineEditor.onCommitStitched = { [weak self] baked, base, doc, geoMod in
            guard let self else { return }
            if !doc.isEmpty || geoMod {
                self.editedCollageOverride = baked; self.collageEditorBase = base
                self.collageEditorDoc = doc; self.collageEditorGeoModified = geoMod
            } else { self.resetCollageEdits() }
            self.syncAnnotateButtonBadge(); self.layoutUI(); self.schedulePreviewRender()
        }
        inlineEditor.onRevertStitched = { [weak self] in
            guard let self else { return }
            self.resetCollageEdits(); self.layoutUI(); self.schedulePreviewRender()
        }
        inlineEditor.onExportStitched = { [weak self] img, scale, act in self?.deliverStitchedExport(img, scale: scale, action: act) }
    }

    func resetCollageEdits() {
        editedCollageOverride = nil; collageEditorBase = nil
        collageEditorDoc = AnnotationDocument(); collageEditorGeoModified = false
        syncAnnotateButtonBadge()
    }

    func clearDiscardedBackup() {
        backupExpireWork?.cancel(); backupExpireWork = nil
        lastDiscardedCollageBackup = nil
    }

    func invalidateCollageEditsAndRender() {
        if items.isEmpty {
            clearDiscardedBackup(); resetCollageEdits(); schedulePreviewRender(); return
        }
        if let ov = editedCollageOverride, let base = collageEditorBase {
            clearDiscardedBackup()
            lastDiscardedCollageBackup = (ov, base, collageEditorDoc, collageEditorGeoModified)
            let expire = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.clearDiscardedBackup() } }
            backupExpireWork = expire
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.5, execute: expire)
            resetCollageEdits()
            ToastHUD.show(message: L("拼图参数已调整，原合成标注已暂存"), actionTitle: L("恢复标注 ›")) { [weak self] in
                self?.restoreDiscardedCollageEdits()
            }
        } else {
            resetCollageEdits()
        }
        schedulePreviewRender()
    }

    func restoreDiscardedCollageEdits() {
        guard !items.isEmpty, let bak = lastDiscardedCollageBackup else { clearDiscardedBackup(); return }
        editedCollageOverride = bak.override; collageEditorBase = bak.base
        collageEditorDoc = bak.doc; collageEditorGeoModified = bak.geoMod
        clearDiscardedBackup()
        syncAnnotateButtonBadge(); schedulePreviewRender()
    }

    func syncAnnotateButtonBadge() {
        let active = (editedCollageOverride != nil)
        annotateBtn?.title = active ? L("已标注") : L("标注")
        annotateBtn?.style = active ? .amberSoft : .ghost
    }

    func openSourceEditor(at index: Int) {
        guard items.indices.contains(index) else { return }
        colorPopover.closeIfShown()
        let it = items[index]
        inlineEditor.enter(title: L("素材 #%@", index + 1), cgImage: it.cgImage, scaleFactor: it.scaleFactor,
                           mode: .sourceItem(index: index, hasBackup: it.originalBackup != nil))
        layoutUI()
    }

    func openCollageEditor() {
        colorPopover.closeIfShown()
        let refScale = items.last?.scaleFactor ?? 2.0
        if let existingBase = collageEditorBase {
            inlineEditor.enter(title: L("标注合成拼图"), cgImage: existingBase, scaleFactor: refScale,
                               mode: .stitchedCollage(hasRevert: editedCollageOverride != nil),
                               initialDoc: collageEditorDoc, alreadyModifiedGeometry: collageEditorGeoModified)
            layoutUI(); return
        }
        let imgs = items.map(\.cgImage), opts = options
        guard !imgs.isEmpty else { return }
        Task { @MainActor [weak self] in
            let hd = await Task.detached(priority: .userInitiated) { ImageCollageStitcher.stitch(images: imgs, options: opts, maxRefSide: 2400) }.value
            guard let self, let hd else { return }
            self.inlineEditor.enter(title: L("标注合成拼图"), cgImage: hd, scaleFactor: refScale, mode: .stitchedCollage(hasRevert: false))
            self.layoutUI()
        }
    }

    func applyEditedSourceItem(at index: Int, cgImage: CGImage) {
        guard items.indices.contains(index) else { layoutUI(); return }
        if items[index].originalBackup == nil { items[index].originalBackup = items[index].cgImage }
        items[index].cgImage = cgImage
        items[index].thumbnail = ImageOrientationLoader.makeThumbnailNSImage(from: cgImage, maxPixelSize: 240)
        reloadFilmstrip(); layoutUI(); invalidateCollageEditsAndRender()
    }

    func transformSourceItem(at index: Int, using fn: (CGImage) -> CGImage?) {
        guard items.indices.contains(index), let next = fn(items[index].cgImage) else { return }
        applyEditedSourceItem(at: index, cgImage: next)
    }

    func revertSourceItem(at index: Int) {
        guard items.indices.contains(index), let orig = items[index].originalBackup else { layoutUI(); return }
        items[index].cgImage = orig; items[index].originalBackup = nil
        items[index].thumbnail = ImageOrientationLoader.makeThumbnailNSImage(from: orig, maxPixelSize: 240)
        reloadFilmstrip(); layoutUI(); invalidateCollageEditsAndRender()
    }
}
