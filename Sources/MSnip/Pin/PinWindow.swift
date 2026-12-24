import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 单个置顶贴图窗口：
/// - 原图直接支持实况文本 `I` 光标划词复制，无右下角系统冗余角标；
/// - 悬停时在贴图外框上方浮出微操作条（含「✥ 按住拖动」手柄，满屏文字时也可轻松挪动且零遮挡画面）；
/// - 点击贴图任意位置即选中聚焦，按 `Esc` 立即关闭贴图。
final class PinWindow: NSPanel {
    var onClose: ((PinWindow) -> Void)?
    var onCloseAll: (() -> Void)?
    var onStateChanged: (() -> Void)?
    var onSavePNG: ((CGImage, CGFloat) -> Void)?
    var onQuickSavePNG: ((CGImage, CGFloat) -> Void)?
    var onExtractOCR: ((CGImage, CGFloat, NSScreen) -> Void)?
    var onTranslateImage: ((CGImage, CGFloat, NSScreen) -> Void)?
    var onSnapOrigin: ((NSPoint, NSSize, PinWindow) -> NSPoint)?
    var onGlowStrengthChanged: ((CGFloat) -> Void)?

    var baseCGImage: CGImage
    var activeBaseSampler: PixelSampler?
    var currentCGImage: CGImage
    let imageScale: CGFloat
    var baseSize: NSSize
    var zoomFactor: CGFloat = 1.0
    var glowStrength: CGFloat = 0.45
    var preGhostAlpha: CGFloat = 1.0
    var isClickThrough: Bool = false

    var annotationDoc = AnnotationDocument()
    var editorCanvas: PinAnnotationCanvasView?
    var cropOverlay: PinCropOverlayView?
    var toolbarPanel: PinToolbarPanel?
    let hoverBarPanel = PinHoverBarPanel()

    var isMouseInPin = false
    var isMouseInHoverBar = false
    var isDraggingFromBar = false
    var hideHoverWorkItem: DispatchWorkItem?
    var hasRequestedLiveText = false
    var liveTextDwellWorkItem: DispatchWorkItem?

    private var isDraggingWindow = false
    private var dragMouseStart: NSPoint = .zero
    private var dragOriginStart: NSPoint = .zero
    private var doubleClickGuard = PinDoubleClickCloseGuard()
    private var middleDownPoint: NSPoint?
    var resizeState = PinResizeDragState()
    let pinContentView: PinContentView
    let glowContainer: PinGlowContainerView
    var highlightMenuItem: NSMenuItem?

    var isActivelyDraggingOrResizing: Bool { isDraggingWindow || isDraggingFromBar || resizeState.activeEdge != nil }
    var imageScreenFrame: NSRect { frame.insetBy(dx: PinGlowContainerView.glowPadding, dy: PinGlowContainerView.glowPadding) }
    func setImageScreenFrame(_ imgFrame: NSRect) { let p = PinGlowContainerView.glowPadding; setFrame(imgFrame.insetBy(dx: -p, dy: -p), display: true) }

    init(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        screenOriginTopLeft: CGPoint?,
        on screen: NSScreen,
        cascadeOffset: CGPoint = .zero,
        glowStrength: CGFloat = 0.45
    ) {
        self.baseCGImage = cgImage
        self.currentCGImage = cgImage
        self.glowStrength = min(1.0, max(0.0, glowStrength))
        let s = max(1.0, scaleFactor)
        self.imageScale = s
        let initialBaseSize = NSSize(
            width: max(8, CGFloat(cgImage.width) / s),
            height: max(8, CGFloat(cgImage.height) / s)
        )
        self.baseSize = initialBaseSize

        let snapPx: (CGFloat) -> CGFloat = { v in (v * s).rounded() / s }
        let preferredOrigin: CGPoint? = screenOriginTopLeft.map { topLeft in
            CGPoint(x: snapPx(screen.frame.minX + topLeft.x), y: snapPx(screen.frame.maxY - topLeft.y - initialBaseSize.height))
        }
        let fit = ImageTransform.fittedPinRect(
            baseSize: initialBaseSize,
            visibleBounds: screen.visibleFrame,
            preferredOrigin: preferredOrigin,
            cascadeOffset: cascadeOffset
        )
        self.zoomFactor = fit.zoom
        let initialImgFrame = NSRect(x: snapPx(fit.frame.origin.x), y: snapPx(fit.frame.origin.y), width: fit.frame.width, height: fit.frame.height)
        let pad = PinGlowContainerView.glowPadding
        let content = PinContentView(cgImage: cgImage, baseSize: initialBaseSize, initialSize: initialImgFrame.size)
        self.pinContentView = content
        let detectedCorner = ImageTransform.detectRoundedCornerRadiusRatio(in: cgImage)
        self.glowContainer = PinGlowContainerView(contentView: content, glowStrength: self.glowStrength, cornerRadiusRatio: detectedCorner)

        let initialWindowFrame = initialImgFrame.insetBy(dx: -pad, dy: -pad)
        super.init(
            contentRect: initialWindowFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        // 显式按全局坐标落位，防止多屏场景下 AppKit 构造期将非主屏坐标自动夹回主屏
        self.setFrame(initialWindowFrame, display: false)

        self.level = .floating
        self.animationBehavior = .none
        self.becomesKeyOnlyIfNeeded = false
        self.isFloatingPanel = true
        self.hidesOnDeactivate = false
        self.acceptsMouseMovedEvents = true
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.contentView = glowContainer

        pinContentView.onHoverChanged = { [weak self] inside in self?.updatePinHover(inside) }
        attachResizeChrome()
        hoverBarPanel.barView.onHoverChanged = { [weak self] inside in self?.updateHoverBarHover(inside) }
        hoverBarPanel.barView.onAction = { [weak self] act in
            guard let self else { return }
            switch act {
            case .annotate:  self.beginAnnotationEditing()
            case .ocr:       self.openOCRPanel()
            case .translate: self.openTranslatePanel()
            case .copy:      self.copyImage(); ToastHUD.show(message: L("已复制贴图图像"))
            case .save:      if NSEvent.modifierFlags.contains(.shift) { self.saveImage() } else { self.quickSaveImage() }
            case .close:     self.closePin()
            }
        }
        hoverBarPanel.barView.onDragStart = { [weak self] in
            guard let self else { return }
            self.makeKeyAndOrderFront(nil)
            self.isDraggingFromBar = true
            self.dragMouseStart = NSEvent.mouseLocation
            self.dragOriginStart = self.imageScreenFrame.origin
        }
        hoverBarPanel.barView.onDragMove = { [weak self] in
            guard let self, self.isDraggingFromBar else { return }
            let now = NSEvent.mouseLocation
            self.applyDraggedOrigin(raw: NSPoint(
                x: self.dragOriginStart.x + (now.x - self.dragMouseStart.x),
                y: self.dragOriginStart.y + (now.y - self.dragMouseStart.y)
            ), disableSnap: NSEvent.modifierFlags.contains(.option))
            self.hoverBarPanel.reposition(anchoringTo: self.imageScreenFrame, on: self.screen)
        }
        hoverBarPanel.barView.onDragEnd = { [weak self] in
            guard let self else { return }
            self.isDraggingFromBar = false
            self.settleAfterUserMove()
            self.reconcileHoverFromCurrentMouse()
        }

        let menu = buildContextMenu()
        pinContentView.menu = menu
        pinContentView.liveTextView.menu = menu
    }

    /// 拖动、拉伸贴图时不让 AppKit 把顶边夹回菜单栏下方：系统只在竖直方向做这个约束，
    /// 上下排列的两块屏之间往上拖时贴图会卡在下屏菜单栏处，鼠标到了上屏贴图也过不去（左右排列不受影响）
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        isActivelyDraggingOrResizing ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    /// 松手后按落点补做一次系统约束：顶边停在菜单栏里时现在就挪下来，免得下次点贴图（会重新置前）时才突然跳一下
    func settleAfterUserMove() {
        let settled = constrainFrameRect(frame, to: screen)
        if settled != frame { setFrame(settled, display: true) }
    }

    func resetPointerClickState() {
        doubleClickGuard.reset()
        middleDownPoint = nil
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func becomeKey() { super.becomeKey(); pinContentView.isSelectedKey = true; syncGlowState(); ensureLiveTextAnalyzedIfNeeded() }
    override func resignKey() { super.resignKey(); resetPointerClickState(); pinContentView.isSelectedKey = false; syncGlowState() }

    func syncGlowState() {
        glowContainer.glowStrength = glowStrength
        glowContainer.isHoveredOrFocused = isMouseInPin || isMouseInHoverBar || isKeyWindow || resizeState.activeEdge != nil
        glowContainer.isAnnotating = (editorCanvas != nil || cropOverlay != nil)
        glowContainer.isGhostMode = isClickThrough
    }

    // MARK: - Event Routing (Direct Text Selection + Blank/Handle Drag + Guaranteed Esc)

    override func sendEvent(_ event: NSEvent) {
        if editorCanvas != nil || cropOverlay != nil { super.sendEvent(event); return }
        switch event.type {
        case .mouseMoved:
            let cp = pinContentView.convert(event.locationInWindow, from: nil)
            let edge = PinResizeEdge.hitTest(point: cp, in: pinContentView.bounds, outerSlop: PinGlowContainerView.outerResizeReach, cornerRadiusRatio: glowContainer.cornerRadiusRatio)
            if (edge != nil || pinContentView.bounds.contains(cp)), !isMouseInPin { updatePinHover(true) }
            if handleResizeHover(contentPoint: cp) { return }
            super.sendEvent(event)

        case .cursorUpdate:
            let cp = pinContentView.convert(event.locationInWindow, from: nil)
            if let edge = resizeState.activeEdge ?? PinResizeEdge.hitTest(point: cp, in: pinContentView.bounds, outerSlop: PinGlowContainerView.outerResizeReach, cornerRadiusRatio: glowContainer.cornerRadiusRatio) {
                PinResizeCursorFactory.cursor(for: edge).set(); return
            }
            super.sendEvent(event)

        case .leftMouseDown:
            let cp = pinContentView.convert(event.locationInWindow, from: nil)
            let hitEdge = PinResizeEdge.hitTest(point: cp, in: pinContentView.bounds, outerSlop: PinGlowContainerView.outerResizeReach, cornerRadiusRatio: glowContainer.cornerRadiusRatio)
            guard hitEdge != nil || pinContentView.bounds.contains(cp) else { return }
            if !isKeyWindow { makeKeyAndOrderFront(nil) }
            ensureLiveTextAnalyzedIfNeeded()
            if event.modifierFlags.contains(.command) {
                doubleClickGuard.reset()
                pinContentView.startPNGFileDrag(with: event, cgImage: currentCGImage, scaleFactor: imageScale); return
            }
            if let edge = hitEdge {
                doubleClickGuard.reset()
                isDraggingWindow = false; beginResizeDrag(edge: edge); return
            }
            let forceBypass = event.modifierFlags.contains(.option)
            let hadSelection = pinContentView.liveTextView.hasSelection
            let hitExactText = !forceBypass && pinContentView.liveTextView.hasInteractiveItem(atWindowPoint: event.locationInWindow)
            let nearText = hitExactText || (!forceBypass && pinContentView.liveTextView.hasInteractiveItemNear(atWindowPoint: event.locationInWindow, radius: 6))
            doubleClickGuard.noteMouseDown(
                at: NSEvent.mouseLocation,
                clickCount: event.clickCount,
                nearText: nearText,
                hadActiveSelection: hadSelection,
                analysisSettled: pinContentView.liveTextView.isAnalysisSettled,
                forceBypassText: forceBypass
            )
            if hitExactText {
                isDraggingWindow = false; super.sendEvent(event); return
            }
            pinContentView.liveTextView.clearSelection()
            isDraggingWindow = true
            dragMouseStart = NSEvent.mouseLocation
            dragOriginStart = imageScreenFrame.origin

        case .leftMouseDragged:
            doubleClickGuard.noteDragged(to: NSEvent.mouseLocation)
            if resizeState.activeEdge != nil { updateResizeDrag(); return }
            if isDraggingWindow {
                let now = NSEvent.mouseLocation
                applyDraggedOrigin(raw: NSPoint(x: dragOriginStart.x + (now.x - dragMouseStart.x), y: dragOriginStart.y + (now.y - dragMouseStart.y)), disableSnap: event.modifierFlags.contains(.option))
                if hoverBarPanel.isVisible { hoverBarPanel.reposition(anchoringTo: imageScreenFrame, on: screen) }
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            if resizeState.activeEdge != nil { doubleClickGuard.reset(); endResizeDrag(); return }
            if isDraggingWindow {
                isDraggingWindow = false
                if doubleClickGuard.shouldCloseOnMouseUp(at: NSEvent.mouseLocation) {
                    closePin(); return
                }
                settleAfterUserMove(); reconcileHoverFromCurrentMouse(); return
            }
            super.sendEvent(event)

        case .otherMouseDown:
            if event.buttonNumber == 2 {
                let cp = pinContentView.convert(event.locationInWindow, from: nil)
                middleDownPoint = pinContentView.bounds.contains(cp) ? NSEvent.mouseLocation : nil
                return
            }
            super.sendEvent(event)

        case .otherMouseUp:
            if event.buttonNumber == 2 {
                if let start = middleDownPoint {
                    middleDownPoint = nil
                    let now = NSEvent.mouseLocation
                    if hypot(now.x - start.x, now.y - start.y) < 6.0 { closePin(); return }
                }
                return
            }
            super.sendEvent(event)

        case .keyDown:
            if handlePinKeyDown(event) { return }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if editorCanvas != nil { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if (flags == .command || flags == .control) && chars == "c" {
            if pinContentView.liveTextView.copySelectionIfActive() { ToastHUD.show(message: L("已复制贴图划选文字")); return true }
            copyImage(); ToastHUD.show(message: L("已复制贴图图像")); return true
        }
        if flags == .command && chars == "o" { openOCRPanel(); return true }
        return super.performKeyEquivalent(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        if let canvas = editorCanvas {
            let d: CGFloat = delta > 0 ? 1.0 : -1.0
            let nextW = min(ToolbarSubbarView.maxStroke, max(ToolbarSubbarView.minStroke, (canvas.style.lineWidth + d).rounded()))
            canvas.applyStrokeWidth(nextW)
            toolbarPanel?.barView.lineWidth = nextW; toolbarPanel?.subbarView.lineWidth = nextW
            return
        }
        let step: CGFloat = event.hasPreciseScrollingDeltas ? delta * 0.004 : (delta > 0 ? 0.08 : -0.08)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            alphaValue = min(1.0, max(0.2, alphaValue + step))
        } else if event.modifierFlags.contains(.option) {
            glowStrength = min(1.0, max(0.0, glowStrength + step))
            syncGlowState()
            onGlowStrengthChanged?(glowStrength)
        } else {
            applyZoom(newZoom: min(maxAllowedZoom, max(minAllowedZoom, zoomFactor * (1.0 + step))))
        }
    }

    private func handlePinKeyDown(_ event: NSEvent) -> Bool {
        // 方向键自带 numericPad / function，只看用户显式按下的修饰键。
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode == 53 { closePin(); return true }
        if flags.contains(.command), chars == "s" {
            if flags.contains(.shift) { saveImage() } else { quickSaveImage() }
            return true
        }
        if flags.isEmpty || flags == .shift {
            let step: CGFloat = flags.contains(.shift) ? 10 : 1
            switch event.keyCode {
            case 123: nudgeBy(dx: -step, dy: 0); return true
            case 124: nudgeBy(dx: step, dy: 0); return true
            case 125: nudgeBy(dx: 0, dy: -step); return true
            case 126: nudgeBy(dx: 0, dy: step); return true
            default: break
            }
        }
        if flags.isEmpty {
            switch chars {
            case "e": beginAnnotationEditing(); return true
            case "c": beginCropEditing(); return true
            case "p": enableClickThrough(); return true
            case "t": openOCRPanel(); return true
            case "y": openTranslatePanel(); return true
            case "r": rotateClockwise90(); return true
            case "h": flipHorizontal(); return true
            default: break
            }
        }
        return false
    }

    private func nudgeBy(dx: CGFloat, dy: CGFloat) {
        guard !isClickThrough, editorCanvas == nil, cropOverlay == nil else { return }
        let current = imageScreenFrame
        let nextOrigin = ImageTransform.nudgedPinOrigin(
            origin: current.origin,
            size: current.size,
            delta: CGPoint(x: dx, y: dy),
            visibleBounds: NSScreen.screens.map(\.visibleFrame),
            scale: imageScale
        )
        let pad = PinGlowContainerView.glowPadding
        let proposed = NSRect(origin: NSPoint(x: nextOrigin.x - pad, y: nextOrigin.y - pad), size: frame.size)
        let constrained = constrainFrameRect(proposed, to: screen)
        guard constrained.origin != frame.origin else { return }
        setFrameOrigin(constrained.origin)
        if hoverBarPanel.isVisible { hoverBarPanel.reposition(anchoringTo: imageScreenFrame, on: screen) }
        reconcileHoverFromCurrentMouse()
    }

    func applyDraggedOrigin(raw: NSPoint, disableSnap: Bool) {
        let imgSz = imageScreenFrame.size
        let target = (!disableSnap ? onSnapOrigin?(raw, imgSz, self) : nil) ?? raw
        let s = imageScale
        let pad = PinGlowContainerView.glowPadding
        setFrameOrigin(NSPoint(x: (target.x * s).rounded() / s - pad, y: (target.y * s).rounded() / s - pad))
    }
}

// MARK: - 贴图快捷键、复制保存与翻转操作

/// 贴图窗口的外置悬浮条联动、鼠标穿透对照、无损二次标注与右键菜单扩展
extension PinWindow {
    func syncHoverBarVisibility() {
        hideHoverWorkItem?.cancel()
        hideHoverWorkItem = nil

        if !isHoverBarAllowed {
            hoverBarPanel.hideCleanly()
            return
        }

        if isMouseInPin || isMouseInHoverBar || isDraggingFromBar {
            hoverBarPanel.reposition(anchoringTo: imageScreenFrame, on: screen)
            if !hoverBarPanel.isVisible || !hoverBarPanel.isOnActiveSpace {
                hoverBarPanel.orderFrontRegardless()
                if let edge = resizeState.activeEdge ?? resizeState.hoveredEdge {
                    PinResizeCursorFactory.cursor(for: edge).set()
                }
            }
        } else {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isMouseInPin, !self.isMouseInHoverBar, !self.isDraggingFromBar else { return }
                    if self.shouldKeepHoverBarAliveNow() { return }
                    self.hoverBarPanel.hideCleanly()
                }
            }
            hideHoverWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24, execute: work)
        }
    }

    @objc func enableClickThrough() { setClickThrough(true) }

    func setClickThrough(_ enabled: Bool) {
        guard isClickThrough != enabled else { return }
        if enabled { resetPointerClickState(); endAnnotationEditing(commit: false) }
        isClickThrough = enabled
        ignoresMouseEvents = enabled
        pinContentView.isGhostMode = enabled
        syncHoverBarVisibility()
        if enabled {
            preGhostAlpha = alphaValue
            if alphaValue > 0.82 { alphaValue = 0.68 }
            ToastHUD.show(message: L("已开启贴图鼠标穿透对照 · 可在顶部菜单栏一键恢复"))
        } else {
            alphaValue = preGhostAlpha
        }
        onStateChanged?()
    }

    private func acquireBaseSampler() -> PixelSampler {
        if let existing = activeBaseSampler { return existing }
        let created = PixelSampler(cgImage: baseCGImage)
        activeBaseSampler = created
        return created
    }

    func scheduleLazyLiveTextIfNeeded() {
        guard !hasRequestedLiveText, liveTextDwellWorkItem == nil, isHoverBarAllowed else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.liveTextDwellWorkItem = nil
                guard self.isMouseInPin, !self.isActivelyDraggingOrResizing, self.isHoverBarAllowed else { return }
                self.ensureLiveTextAnalyzedIfNeeded()
            }
        }
        liveTextDwellWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    func cancelPendingLiveTextDwell() {
        liveTextDwellWorkItem?.cancel()
        liveTextDwellWorkItem = nil
    }

    func ensureLiveTextAnalyzedIfNeeded() {
        cancelPendingLiveTextDwell()
        guard !hasRequestedLiveText, editorCanvas == nil, cropOverlay == nil, !isClickThrough else { return }
        hasRequestedLiveText = true
        pinContentView.liveTextView.configure(
            cgImage: currentCGImage,
            logicalSize: baseSize,
            highlightBlocks: pinContentView.liveTextView.highlightBlocks
        )
    }

    func markLiveTextDirty() {
        cancelPendingLiveTextDwell()
        hasRequestedLiveText = false
        let hl = pinContentView.liveTextView.highlightBlocks
        pinContentView.liveTextView.setPreviewImageOnly(cgImage: currentCGImage, logicalSize: baseSize, highlightBlocks: hl)
        if hl { ensureLiveTextAnalyzedIfNeeded() }
    }

    @objc func beginAnnotationEditing() {
        guard editorCanvas == nil, !isClickThrough else { return }
        resetPointerClickState()
        cancelPendingLiveTextDwell()
        hasRequestedLiveText = false
        pinContentView.liveTextView.clearSelection()
        pinContentView.liveTextView.setPreviewImageOnly(cgImage: baseCGImage, logicalSize: baseSize)
        pinContentView.isAnnotating = true
        syncGlowState()
        syncHoverBarVisibility()

        let canvas = PinAnnotationCanvasView(baseSampler: acquireBaseSampler(), baseSize: baseSize, imageScale: imageScale)
        canvas.frame = pinContentView.bounds
        canvas.autoresizingMask = [.width, .height]
        canvas.doc = annotationDoc
        canvas.zoomProvider = { [weak self] in self?.zoomFactor ?? 1.0 }
        canvas.onCommit = { [weak self] updatedDoc in
            self?.annotationDoc = updatedDoc
            self?.endAnnotationEditing(commit: true)
        }
        canvas.onCancel = { [weak self] in self?.endAnnotationEditing(commit: false) }

        let panel = PinToolbarPanel()
        canvas.onDocStateChanged = { [weak self, weak panel, weak canvas] in
            guard let self, let panel, let canvas else { return }
            panel.barView.activeTool = canvas.activeTool
            panel.barView.textCapsule = canvas.style.textCapsule
            panel.barView.canUndo = canvas.doc.canUndo
            panel.barView.canRedo = canvas.doc.canRedo
            panel.barView.nextStepNumber = canvas.doc.nextStepNumber()
            panel.subbarView.activeTool = canvas.activeStyleTool
            panel.subbarView.lineWidth = canvas.style.lineWidth
            panel.subbarView.colorIndex = canvas.colorIndex
            panel.subbarView.textCapsule = canvas.style.textCapsule
            panel.reposition(anchoringTo: self.imageScreenFrame, on: self.screen)
        }
        let handleBarAct: (ToolbarView.Action) -> Void = { [weak self, weak canvas, weak panel] act in
            guard let self, let canvas, let panel else { return }
            canvas.commitTextField()
            switch act {
            case .selectTool(let t):
                canvas.activeTool = t; panel.barView.activeTool = t; panel.subbarView.activeTool = t
                panel.reposition(anchoringTo: self.imageScreenFrame, on: self.screen)
            case .toggleTextCapsule: canvas.togglePinTextCapsule()
            case .selectColor(let c):
                canvas.applyStyleColor(c); panel.barView.colorIndex = c; panel.subbarView.colorIndex = c
            case .selectStroke(let w):
                canvas.applyStrokeWidth(w); panel.barView.lineWidth = w; panel.subbarView.lineWidth = w
            case .undo: canvas.selectedIndex = nil; _ = canvas.doc.undo(); canvas.needsDisplay = true; canvas.onDocStateChanged?()
            case .redo: canvas.selectedIndex = nil; _ = canvas.doc.redo(); canvas.needsDisplay = true; canvas.onDocStateChanged?()
            case .clearAnnotations: canvas.doc.clearAll(); canvas.selectedIndex = nil; canvas.needsDisplay = true; canvas.onDocStateChanged?()
            case .autoRedact:
                let useBlur = (canvas.activeTool == .gaussianBlur), st = canvas.style, img = self.baseCGImage, bSz = self.baseSize
                ToastHUD.show(message: L("正在离线扫描隐私敏感信息…"))
                Task { @MainActor [weak canvas] in
                    let boxes = await VisionTextExtractor.detectSensitiveBoxesOffMain(cgImage: img)
                    guard let canvas, !boxes.isEmpty else { ToastHUD.show(message: L("未检测到隐私敏感信息")); return }
                    canvas.doc.beginTransaction()
                    var objs = canvas.doc.objects
                    for nb in boxes {
                        let r = CGRect(x: nb.minX * bSz.width, y: (1 - nb.maxY) * bSz.height, width: nb.width * bSz.width, height: nb.height * bSz.height).insetBy(dx: -3, dy: -2).intersection(CGRect(origin: .zero, size: bSz))
                        if r.width >= 4, r.height >= 4 { objs.append(Annotation(payload: useBlur ? .gaussianBlur(r) : .mosaic(r), style: st)) }
                    }
                    canvas.doc.replaceObjectsWithoutHistory(objs); canvas.doc.commitTransaction(changed: true)
                    canvas.needsDisplay = true; canvas.onDocStateChanged?()
                    ToastHUD.show(message: L("✓ 已一键遮盖 %@ 处隐私敏感信息", boxes.count))
                }
            case .cancel: self.endAnnotationEditing(commit: false)
            case .confirmCopy: self.annotationDoc = canvas.doc; self.endAnnotationEditing(commit: true)
            default: break
            }
        }
        panel.barView.onAction = handleBarAct
        panel.subbarView.onAction = handleBarAct

        pinContentView.addSubview(canvas)
        editorCanvas = canvas
        toolbarPanel = panel
        panel.reposition(anchoringTo: imageScreenFrame, on: screen)
        makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        makeFirstResponder(canvas)
        canvas.onDocStateChanged?()
    }

    func endAnnotationEditing(commit: Bool, reanalyzeLiveText: Bool = true) {
        guard editorCanvas != nil || toolbarPanel != nil else { return }
        editorCanvas?.commitTextField()
        let cornerPt = glowContainer.cornerRadiusRatio > 0.005
            ? min(baseSize.width, baseSize.height) * 0.5 * glowContainer.cornerRadiusRatio
            : 0
        if commit, let baked = AnnotationRenderer.bakeExportImage(
            sampler: acquireBaseSampler(), selection: CGRect(origin: .zero, size: baseSize),
            imageScale: imageScale, annotations: annotationDoc.objects,
            cornerRadiusPt: cornerPt
        ) {
            currentCGImage = baked
            ToastHUD.show(message: L("已更新贴图标注"))
        }
        editorCanvas?.removeFromSuperview(); editorCanvas = nil
        toolbarPanel?.barView.clearHover()
        toolbarPanel?.subbarView.clearHover()
        toolbarPanel?.orderOut(nil); toolbarPanel = nil
        activeBaseSampler = nil
        pinContentView.isAnnotating = false
        if reanalyzeLiveText {
            markLiveTextDirty()
            reconcileHoverFromCurrentMouse()
        } else {
            syncHoverBarVisibility()
        }
        AnnotationRenderer.purgeCaches()
    }

    @objc func copyImage() { ClipboardAndSave.copyToClipboard(cgImage: currentCGImage, scaleFactor: imageScale) }
    @objc func copyImageWithPath() {
        ClipboardAndSave.copyToClipboard(cgImage: currentCGImage, scaleFactor: imageScale, forceIncludePath: true)
        ToastHUD.show(message: L("已复制贴图与临时文件路径 · 可直接粘贴到任意终端"))
    }
    @objc func openOCRPanel() { if let scr = screen ?? NSScreen.main ?? NSScreen.screens.first { onExtractOCR?(currentCGImage, imageScale, scr) } }
    @objc func openTranslatePanel() { if let scr = screen ?? NSScreen.main ?? NSScreen.screens.first { onTranslateImage?(currentCGImage, imageScale, scr) } }
    @objc func scanBarcodeInPin() {
        let img = currentCGImage
        Task { @MainActor in
            let items = await VisionTextExtractor.detectBarcodeItemsOffMain(cgImage: img)
            BarcodeResultPresenter.presentStandalone(items: items, emptyMessage: L("贴图中未检测到二维码或条形码"))
        }
    }
    @objc func toggleTextHighlights() {
        pinContentView.liveTextView.highlightBlocks.toggle()
        highlightMenuItem?.state = pinContentView.liveTextView.highlightBlocks ? .on : .off
        if pinContentView.liveTextView.highlightBlocks {
            ensureLiveTextAnalyzedIfNeeded()
        }
    }
    @objc func saveImage() { onSavePNG?(currentCGImage, imageScale) }
    @objc func quickSaveImage() { onQuickSavePNG?(currentCGImage, imageScale) }
    @objc func resetZoom() { applyZoom(newZoom: 1.0); alphaValue = 1.0 }
    @objc func toggleHalfOpacity() { alphaValue = alphaValue < 0.95 ? 1.0 : 0.55 }
    @objc func rotateClockwise90() { applyImageTransform(ImageTransform.rotateClockwise90, toast: L("已顺时针旋转 90°")) }
    @objc func flipHorizontal() { applyImageTransform(ImageTransform.flipHorizontal, toast: L("已水平镜像翻转")) }

    func syncGlowCornerRadius() {
        let ratio = ImageTransform.detectRoundedCornerRadiusRatio(in: currentCGImage)
        glowContainer.cornerRadiusRatio = ratio
        syncResizeChromeCornerRadius(ratio)
    }

    private func applyImageTransform(_ transform: (CGImage) -> CGImage?, toast: String) {
        guard editorCanvas == nil, !isClickThrough else { return }
        guard let nextCG = transform(currentCGImage) else { return }
        baseCGImage = nextCG
        currentCGImage = nextCG
        syncGlowCornerRadius()
        activeBaseSampler = nil
        annotationDoc = AnnotationDocument()
        let nextBase = NSSize(
            width: max(8, CGFloat(nextCG.width) / imageScale),
            height: max(8, CGFloat(nextCG.height) / imageScale)
        )
        baseSize = nextBase
        let scr = screen ?? NSScreen.main ?? NSScreen.screens.first
        let vf = scr?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var sz = NSSize(width: round(nextBase.width * zoomFactor), height: round(nextBase.height * zoomFactor))
        if sz.width > vf.width - 24 || sz.height > vf.height - 48 {
            let fit = ImageTransform.fittedPinRect(baseSize: nextBase, visibleBounds: vf)
            zoomFactor = fit.zoom
            sz = fit.frame.size
        }
        let old = imageScreenFrame
        let nx = ((old.midX - sz.width * 0.5) * imageScale).rounded() / imageScale
        let ny = ((old.midY - sz.height * 0.5) * imageScale).rounded() / imageScale
        setImageScreenFrame(NSRect(origin: NSPoint(x: nx, y: ny), size: sz))
        markLiveTextDirty()
        if hoverBarPanel.isVisible { hoverBarPanel.reposition(anchoringTo: imageScreenFrame, on: screen) }
        reconcileHoverFromCurrentMouse()
        ToastHUD.show(message: toast)
    }

    @objc func closePin() {
        cancelPendingLiveTextDwell()
        hideHoverWorkItem?.cancel(); hideHoverWorkItem = nil
        hoverBarPanel.hideCleanly()
        endCropEditing()
        endAnnotationEditing(commit: false, reanalyzeLiveText: false)
        activeBaseSampler = nil
        pinContentView.liveTextView.clearAll()
        pinContentView.menu = nil
        pinContentView.liveTextView.menu = nil
        orderOut(nil)
        onClose?(self)
    }

    @objc func closeAllPins() { onCloseAll?() }

    func applyZoom(newZoom: CGFloat) {
        guard abs(newZoom - zoomFactor) > 0.001 else { return }
        let mouse = NSEvent.mouseLocation, old = imageScreenFrame
        let rx = old.width > 0 ? (mouse.x - old.minX) / old.width : 0.5
        let ry = old.height > 0 ? (mouse.y - old.minY) / old.height : 0.5
        zoomFactor = newZoom
        let sz = NSSize(width: round(baseSize.width * zoomFactor), height: round(baseSize.height * zoomFactor))
        let ax = ((old.contains(mouse) ? mouse.x - sz.width * rx : old.midX - sz.width * 0.5) * imageScale).rounded() / imageScale
        let ay = ((old.contains(mouse) ? mouse.y - sz.height * ry : old.midY - sz.height * 0.5) * imageScale).rounded() / imageScale
        setImageScreenFrame(NSRect(origin: NSPoint(x: ax, y: ay), size: sz))
        toolbarPanel?.reposition(anchoringTo: imageScreenFrame, on: screen)
        if hoverBarPanel.isVisible { hoverBarPanel.reposition(anchoringTo: imageScreenFrame, on: screen) }
        reconcileHoverFromCurrentMouse()
    }

    func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let entries: [(String?, Selector?, String, NSEvent.ModifierFlags?, Bool)] = [
            (L("编辑 / 二次标注贴图 (E)…"), #selector(beginAnnotationEditing), "", nil, false),
            (L("二次裁剪贴图 (C)…"), #selector(beginCropEditing), "", nil, false),
            (L("开启鼠标穿透对照 (P)"), #selector(enableClickThrough), "", nil, false),
            (nil, nil, "", nil, false),
            (L("提取图中文字 (T)…"), #selector(openOCRPanel), "o", nil, false),
            (L("翻译图中文字 (Y)…"), #selector(openTranslatePanel), "", nil, false),
            (L("扫描二维码 / 条形码"), #selector(scanBarcodeInPin), "", nil, false),
            (L("高亮图中可划选文字块"), #selector(toggleTextHighlights), "", nil, true),
            (nil, nil, "", nil, false),
            (L("复制贴图图像 (按住 ⌘ 可拖拽成文件)"), #selector(copyImage), "c", nil, false),
            (L("复制临时文件路径 (供 IDE / 终端粘贴)"), #selector(copyImageWithPath), "", nil, false),
            (L("一键保存到默认目录"), #selector(quickSaveImage), "s", nil, false),
            (L("另存为…"), #selector(saveImage), "s", [.command, .shift], false),
            (nil, nil, "", nil, false),
            (L("顺时针旋转 90° (R)"), #selector(rotateClockwise90), "", nil, false),
            (L("水平镜像翻转 (H)"), #selector(flipHorizontal), "", nil, false),
            (L("自适应屏幕大小"), #selector(fitToScreen), "", nil, false),
            (L("重置 100% 大小与不透明"), #selector(resetZoom), "0", nil, false),
            (L("切换半透明对照 (55%)"), #selector(toggleHalfOpacity), "", nil, false),
            (nil, nil, "", nil, false),
            (L("关闭此贴图 (Esc / 空白处双击)"), #selector(closePin), "", nil, false),
            (L("关闭全部贴图"), #selector(closeAllPins), "", nil, false)
        ]
        for (title, action, key, mods, isHighlight) in entries {
            guard let title else { menu.addItem(.separator()); continue }
            let item = menu.addActionItem(title, target: self, action: action, key: key, mods: mods)
            if isHighlight { self.highlightMenuItem = item }
        }
        return menu
    }
}
