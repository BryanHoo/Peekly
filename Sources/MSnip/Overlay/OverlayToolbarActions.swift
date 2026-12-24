import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 覆盖层响应悬浮工具栏、二级样式栏及页内功能动作扩展
extension OverlayView {
    func handleToolbarAction(_ action: ToolbarView.Action) {
        switch action {
        case .toggleTextCapsule, .selectColor, .selectStroke: break
        default: commitTextEditing()
        }
        if case .save = action {} else if isSaveMenuVisible {
            isSaveMenuVisible = false
        }
        switch action {
        case .selectTool(let tool):
            eyedropperActive = false
            if tool != nil {
                deactivateInPlaceTranslate()
                selectedObjectIndex = nil
            }
            activeTool = tool
            updateToolbarLayout()
        case .toggleTextCapsule:
            toggleTextCapsuleMode()
        case .selectArrowStyle, .toggleDashed, .selectShapeStyle:
            action.applyStyle(to: &style, document: &doc, selection: selectedObjectIndex)
            updateToolbarLayout()
            needsDisplay = true
        case .selectColor(let idx):
            eyedropperActive = false
            customPickedColor = nil
            colorIndex = idx
            if !isEditingText, let selIdx = selectedObjectIndex {
                doc.modifyWithHistory(at: selIdx) { $0.style.color = style.color }
            }
            applyTextFieldVisualStyle()
            updateToolbarLayout()
            onStyleChanged?(colorIndex, style.lineWidth)
            needsDisplay = true
        case .toggleEyedropper:
            eyedropperActive.toggle()
            updateToolbarLayout()
        case .selectStroke(let w):
            applyAnnotationSize(w)
        case .undo:
            selectedObjectIndex = nil
            if doc.undo() { updateToolbarLayout(); needsDisplay = true }
        case .redo:
            selectedObjectIndex = nil
            if doc.redo() { updateToolbarLayout(); needsDisplay = true }
        case .clearAnnotations:
            selectedObjectIndex = nil
            doc.clearAll()
            updateToolbarLayout()
            needsDisplay = true
        case .autoRedact:
            performAutoRedactSensitiveText()
        case .cycleCornerRadius:
            toggleCornerRadiusSlider()
        case .captureWindow:
            if NSEvent.modifierFlags.contains(.option) {
                captureCurrentWindowAndFinish(pin: false)
            } else {
                snapSelectionToUnderlyingWindow()
            }
        case .ocr(let optionHeld):
            runOCR(optionHeld: optionHeld)
        case .recognizeLatex:
            exportAndFinish(mode: .recognizeLatex)
        case .toggleInPlaceTranslate:
            toggleInPlaceTranslate()
        case .translateWindow:
            exportAndFinish(mode: .translateWindow)
        case .startLongShot:
            beginLongShot()
        case .startRecording:
            setRecordingMode(true, notifySiblings: true)
        case .selectRecordingFormat(let fmt):
            toolbar.recordingFormat = fmt
            onRecordingPrefsChanged?(fmt, toolbar.recordingHUDEnabled)
            updateToolbarLayout()
            syncGPUChromeLayers()
            needsDisplay = true
        case .toggleRecordingHUD:
            toolbar.recordingHUDEnabled.toggle()
            onRecordingPrefsChanged?(toolbar.recordingFormat, toolbar.recordingHUDEnabled)
            updateToolbarLayout()
        case .confirmBeginRecording:
            confirmBeginRegionRecording()
        case .exitRecordingMode:
            setRecordingMode(false, notifySiblings: true)
        case .pin:
            exportAndFinish(mode: .pin)
        case .save:
            toggleSaveDirectoryMenu()
        case .quickSave:
            quickSaveInPlace()
        case .cancel:
            onCancel?()
        case .confirmCopy:
            exportAndFinish(mode: .copy)
        }
    }

    func quickSaveInPlace() {
        commitTextEditing()
        guard let targetRect = selection ?? hoveredAutoRect,
              targetRect.width >= 2, targetRect.height >= 2,
              let baked = currentExportableImage(for: targetRect, plainForOCR: false) else { return }
        onQuickSaveInPlace?(baked, snapshot.scaleFactor, targetRect)
    }

    func beginLongShot() {
        commitTextEditing()
        deactivateInPlaceTranslate()
        guard let raw = selection ?? hoveredAutoRect else {
            ToastHUD.show(message: L("请先框选或悬停要滚动截取的区域"))
            return
        }
        let rect = CGRect(
            x: round(raw.minX), y: round(raw.minY),
            width: round(raw.width), height: round(raw.height)
        ).intersection(bounds)
        guard rect.width >= 48, rect.height >= 64 else {
            ToastHUD.show(message: L("长截图区域至少需 48 × 64 pt"))
            return
        }
        // 长截图滚动前仍可移动选区，交给会话按最终范围取首帧。
        onStartLongShot?(snapshot.screen, rect, snapshot.cgImage)
    }

    func toggleSaveDirectoryMenu() {
        if selection == nil, let snap = hoveredAutoRect { selection = snap }
        if !isSaveMenuVisible {
            saveMenu.reload(folders: saveFolderOptions)
            isSaveMenuVisible = true
        } else {
            isSaveMenuVisible = false
        }
        updateToolbarLayout()
    }

    func toggleTextCapsuleMode() {
        style.textCapsule.toggle()
        toolbar.textCapsule = style.textCapsule
        subbar.textCapsule = style.textCapsule
        applyTextFieldVisualStyle()
        if !isEditingText, let idx = selectedObjectIndex, case .text(let origin, let content, _, let tail) = doc.objects[idx].payload {
            let newCap = !doc.objects[idx].style.textCapsule
            style.textCapsule = newCap
            toolbar.textCapsule = newCap
            subbar.textCapsule = newCap
            let sz = AnnotationRenderer.measureText(content, fontSize: doc.objects[idx].style.fontSize, capsule: newCap)
            doc.modifyWithHistory(at: idx) {
                $0.style.textCapsule = newCap
                $0.payload = .text(origin: origin, content: content, measuredSize: sz, tail: tail)
            }
        }
        onCapsuleChanged?(style.textCapsule)
        needsDisplay = true
    }

    func toggleRecordingMode() {
        setRecordingMode(!isRecordingMode, notifySiblings: true)
    }

    func setRecordingMode(_ enabled: Bool, notifySiblings: Bool) {
        commitTextEditing()
        if enabled {
                deactivateInPlaceTranslate()
            eyedropperActive = false
            activeTool = nil
            selectedObjectIndex = nil
            activeSideSlider = nil
            isSaveMenuVisible = false
            cornerRadiusRatio = 0
            backdropStyle = .none
        } else {
            cornerRadiusRatio = rememberedCornerRadiusRatio
        }
        toolbar.isRecordingMode = enabled
        updateToolbarLayout()
        syncGPUChromeLayers()
        needsDisplay = true
        if notifySiblings { onRecordingModeChanged?(enabled) }
    }

    func triggerQuickLaunchIfNeeded() {
        switch quickLaunchMode {
        case .standard, .quickRecord: break
        case .quickSilentOCR:
            exportAndFinish(mode: .silentOCR(reviewsLongResult: false))
        case .quickOCR:
            runOCR(optionHeld: false)
        case .quickTranslate:
            if translateAutoOpenDualPane { exportAndFinish(mode: .translateWindow) } else { activateInPlaceTranslate() }
        case .quickLongShot:  beginLongShot()
        case .quickLatex:     exportAndFinish(mode: .recognizeLatex)
        }
    }

    func confirmBeginRegionRecording() {
        commitTextEditing()
        deactivateInPlaceTranslate()
        guard let raw = selection ?? hoveredAutoRect else {
            ToastHUD.show(message: L("请先点击窗口或拖拽框选要录制的区域"))
            return
        }
        let rect = CGRect(
            x: round(raw.minX), y: round(raw.minY),
            width: round(raw.width), height: round(raw.height)
        ).intersection(bounds)
        guard rect.width >= 48, rect.height >= 48 else {
            ToastHUD.show(message: L("录屏选区至少需 48 × 48 pt"))
            return
        }
        let s = snapshot.scaleFactor
        let pxRect = CGRect(
            x: round(rect.minX * s), y: round(rect.minY * s),
            width: CGFloat(Int((rect.width * s).rounded()) & ~1),
            height: CGFloat(Int((rect.height * s).rounded()) & ~1)
        )
        onStartRecording?(snapshot.screen, rect, snapshot.cgImage.cropping(to: pxRect).map(ImageTransform.detachedCopy))
    }

    /// 离线一键隐私智能打码：扫描选区敏感字段并合并为单步 Undo 事务批量添加马赛克/毛玻璃遮罩
    func performAutoRedactSensitiveText() {
        commitTextEditing()
        if selection == nil, let snap = hoveredAutoRect { selection = snap }
        guard let sel = selection, sel.width >= 16, sel.height >= 16 else {
            ToastHUD.show(message: L("请先框选需要智能打码的区域"))
            return
        }
        guard let cropped = AnnotationRenderer.bakeExportImage(
            sampler: snapshot.sampler, selection: sel, imageScale: snapshot.scaleFactor, annotations: []
        ) else { return }
        let useBlur = (activeTool == .gaussianBlur)
        let curStyle = self.style
        ToastHUD.show(message: L("正在离线扫描隐私敏感信息…"))
        Task { @MainActor [weak self] in
            let normBoxes = await VisionTextExtractor.detectSensitiveBoxesOffMain(cgImage: cropped)
            guard let self, let activeSel = self.selection, activeSel == sel else { return }
            guard !normBoxes.isEmpty else {
                ToastHUD.show(message: L("选区内未检测到 API Key、邮箱、手机号、身份证或 IP"))
                return
            }
            self.doc.appendRedactionBoxes(normBoxes, in: activeSel, useBlur: useBlur, style: curStyle)
            self.updateToolbarLayout()
            self.needsDisplay = true
            ToastHUD.show(message: L("✓ 已一键遮盖 %@ 处隐私敏感信息（可按 ⌘Z 撤回）", normBoxes.count))
        }
    }
}

// MARK: - 选区圆角调节滑条

/// 选区右侧悬浮面板模式（圆角比例 / 快捷水印）
enum OverlaySideSliderMode: Equatable {
    case corner
    case watermark
}

extension OverlayView {
    func setupFloatingControls(initialColorIndex: Int, initialLineWidth: CGFloat, pinHint: String) {
        toolbar.colorIndex = initialColorIndex
        toolbar.lineWidth = initialLineWidth
        toolbar.pinHint = pinHint
        toolbar.isHidden = true
        toolbar.onAction = { [weak self] action in self?.handleToolbarAction(action) }
        toolbar.onDraggedOrigin = { [weak self] origin in
            self?.manualToolbarOrigin = origin
            self?.repositionToolbarPanels(duringDrag: true)
        }

        subbar.colorIndex = initialColorIndex
        subbar.lineWidth = initialLineWidth
        subbar.isHidden = true
        subbar.onAction = { [weak self] action in self?.handleToolbarAction(action) }

        sidePills.isHidden = true
        sidePills.onAction = { [weak self] act in
            guard let self else { return }
            switch act {
            case .cycleCorner(let opt):     self.toggleCornerRadiusSlider(resetOnly: opt)
            case .toggleWatermark(let opt): self.toggleWatermarkPanel(resetOnly: opt)
            case .snapWindow(let opt):
                if opt { self.captureCurrentWindowAndFinish(pin: false) }
                else { self.snapSelectionToUnderlyingWindow() }
            }
        }
        sidePills.onScrollAdjust = { [weak self] slotIdx, delta, optHeld in
            guard let self else { return }
            if slotIdx == 0 {
                if self.selection == nil, let snap = self.hoveredAutoRect { self.selection = snap }
                self.activeSideSlider = .corner
                self.setUserCornerRadius(self.cornerRadiusRatio + delta)
                self.updateToolbarLayout()
            } else if slotIdx == 1 {
                if self.selection == nil, let snap = self.hoveredAutoRect { self.selection = snap }
                if self.activeWatermarkStyle == .none { self.activeWatermarkStyle = self.watermarkConfig.preferredStyle }
                if optHeld {
                    self.watermarkConfig.opacity = CaptureWatermarkConfig.clampedOpacity(self.watermarkConfig.opacity + delta)
                } else {
                    let rawStep = Int((delta * 60).rounded())
                    let step = rawStep != 0 ? rawStep : (delta > 0 ? 1 : -1)
                    self.watermarkConfig.sizeLevel = CaptureWatermarkConfig.clampedSizeLevel(self.watermarkConfig.sizeLevel + step)
                }
                self.onWatermarkConfigChanged?(self.watermarkConfig)
                self.updateToolbarLayout()
                self.needsDisplay = true
            }
        }

        cornerSlider.isHidden = true
        cornerSlider.onRatioChanged = { [weak self] r in
            self?.setUserCornerRadius(r)
        }
        cornerSlider.onRequestClose = { [weak self] in
            self?.activeSideSlider = nil
            self?.updateToolbarLayout()
        }

        watermarkPanel.isHidden = true
        watermarkPanel.onStyleChanged = { [weak self] st in
            guard let self else { return }
            self.activeWatermarkStyle = st
            if st != .none {
                self.watermarkConfig.preferredStyle = st
                self.onWatermarkConfigChanged?(self.watermarkConfig)
            }
            self.updateToolbarLayout()
            self.needsDisplay = true
        }
        watermarkPanel.onTextChanged = { [weak self] txt in
            guard let self else { return }
            self.watermarkConfig.text = txt
            if self.activeWatermarkStyle == .none && !txt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.activeWatermarkStyle = self.watermarkConfig.preferredStyle
                self.watermarkPanel.activeStyle = self.activeWatermarkStyle
            }
            self.onWatermarkConfigChanged?(self.watermarkConfig)
            self.needsDisplay = true
        }
        watermarkPanel.onSizeScaleChanged = { [weak self] sz in
            guard let self else { return }
            self.watermarkConfig.sizeScale = sz
            if self.activeWatermarkStyle == .none {
                self.activeWatermarkStyle = self.watermarkConfig.preferredStyle
                self.watermarkPanel.activeStyle = self.activeWatermarkStyle
            }
            self.onWatermarkConfigChanged?(self.watermarkConfig)
            self.needsDisplay = true
        }
        watermarkPanel.onOpacityChanged = { [weak self] op in
            guard let self else { return }
            self.watermarkConfig.opacity = op
            if self.activeWatermarkStyle == .none {
                self.activeWatermarkStyle = self.watermarkConfig.preferredStyle
                self.watermarkPanel.activeStyle = self.activeWatermarkStyle
            }
            self.onWatermarkConfigChanged?(self.watermarkConfig)
            self.needsDisplay = true
        }
        watermarkPanel.onIncludeDateChanged = { [weak self] on in
            guard let self else { return }
            self.watermarkConfig.includeDate = on
            if on && self.activeWatermarkStyle == .none {
                self.activeWatermarkStyle = self.watermarkConfig.preferredStyle
                self.watermarkPanel.activeStyle = self.activeWatermarkStyle
            }
            self.onWatermarkConfigChanged?(self.watermarkConfig)
            self.needsDisplay = true
        }
        watermarkPanel.onRequestClose = { [weak self] in
            guard let self else { return }
            if self.activeSideSlider == .watermark { self.activeSideSlider = nil }
            self.updateToolbarLayout()
        }

        saveMenu.isHidden = true
        saveMenu.onChoice = { [weak self] choice in
            guard let self else { return }
            self.isSaveMenuVisible = false
            self.updateToolbarLayout()
            switch choice {
            case .folder(let dir): self.exportAndFinish(mode: .saveToFolder(dir))
            case .saveAsPanel:     self.exportAndFinish(mode: .save)
            }
        }

        caliperView.ownerOverlay = self
        caliperView.frame = bounds

        addSubview(hudPillView)
        addSubview(shortcutTipsView)
        addSubview(sidePills)
        addSubview(cornerSlider)
        addSubview(watermarkPanel)
        addSubview(toolbar)
        addSubview(subbar)
        addSubview(saveMenu)
        addSubview(caliperView)
        addSubview(magnifierView)
    }

    /// 按需扩容并绑定第 `index` 个二维码原位气泡视图（始终置于工具栏与弹窗下方，避免遮挡操作面板）
    func ensureQRBanner(at index: Int) -> OverlayQRBannerView {
        while qrBanners.count <= index {
            let idx = qrBanners.count
            let banner = OverlayQRBannerView()
            banner.isHidden = true
            banner.onCopy = { parsed in
                ClipboardAndSave.copyText(parsed.primaryCopyValue)
                ToastHUD.show(
                    message: parsed.copiedToastMessage,
                    subtitle: OverlayQRBannerView.compactDisplayTitle(for: parsed),
                    compact: true
                )
            }
            banner.onOpen = { [weak self] parsed, url in
                self?.onFinishOpenBarcodeURL?(parsed, url)
            }
            banner.onDismiss = { [weak self] in
                guard let self else { return }
                self.dismissedBarcodeIndices.insert(idx)
                if self.hoveredBarcodeIndex == idx { self.hoveredBarcodeIndex = nil }
                self.updateToolbarLayout()
                self.needsDisplay = true
            }
            banner.onHoverChanged = { [weak self] hovering in
                guard let self else { return }
                let next = hovering ? idx : (self.hoveredBarcodeIndex == idx ? nil : self.hoveredBarcodeIndex)
                if self.hoveredBarcodeIndex != next {
                    self.hoveredBarcodeIndex = next
                    self.needsDisplay = true
                }
            }
            addSubview(banner, positioned: .below, relativeTo: toolbar)
            qrBanners.append(banner)
        }
        return qrBanners[index]
    }

    func toggleWatermarkPanel(resetOnly: Bool = false) {
        if selection == nil, let snap = hoveredAutoRect { selection = snap }
        if resetOnly {
            activeWatermarkStyle = .none
            if activeSideSlider == .watermark { activeSideSlider = nil }
            updateToolbarLayout()
            needsDisplay = true
            return
        }
        if activeSideSlider != .watermark {
            activeSideSlider = .watermark
            if activeWatermarkStyle == .none {
                activeWatermarkStyle = watermarkConfig.preferredStyle
            }
        } else {
            activeSideSlider = nil
        }
        updateToolbarLayout()
        needsDisplay = true
    }

    func toggleCornerRadiusSlider(resetOnly: Bool = false) {
        if selection == nil, let snap = hoveredAutoRect { selection = snap }
        if resetOnly { setUserCornerRadius(0); if activeSideSlider == .corner { activeSideSlider = nil }; updateToolbarLayout(); return }
        activeSideSlider = (activeSideSlider == .corner) ? nil : .corner
        updateToolbarLayout()
    }
}
