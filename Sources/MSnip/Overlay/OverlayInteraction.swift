import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 覆盖层的智能矩阵移动探测、吸管取色、鼠标绘制与滚轮交互扩展
extension OverlayView {
    // MARK: - Mouse & Auto-Snap Interaction

    private func applyCursor(_ kind: OverlayCursorKind) {
        if appliedCursorKind != kind { appliedCursorKind = kind; kind.apply() }
    }

    override func mouseMoved(with event: NSEvent) {
        if isOverlayVSyncActive { return }
        let p = convert(event.locationInWindow, from: nil)
        processLiveHoverPoint(p)
    }

    /// 120Hz VSync 直推全部悬浮控件的悬停高亮、手型光标与提示气泡（彻底绕开非激活面板 NSTrackingArea 节流迟钝）
    private func dispatchChromeHover(at p: CGPoint) -> Bool {
        func clearQRBanners(except active: OverlayQRBannerView? = nil) {
            for b in qrBanners where b !== active { b.clearHover() }
        }
        if !saveMenu.isHidden, saveMenu.frame.contains(p) {
            saveMenu.updateHover(atLocalPoint: convert(p, to: saveMenu))
            cornerSlider.clearHover(); watermarkPanel.clearHover(); clearQRBanners(); subbar.clearHover(); toolbar.clearHover(); sidePills.clearHover()
            return true
        }
        if !watermarkPanel.isHidden, watermarkPanel.frame.contains(p) {
            watermarkPanel.updateHover(atLocalPoint: convert(p, to: watermarkPanel))
            saveMenu.clearHover(); cornerSlider.clearHover(); clearQRBanners(); subbar.clearHover(); toolbar.clearHover(); sidePills.clearHover()
            return true
        }
        if let activeQR = qrBanners.first(where: { !$0.isHidden && $0.frame.contains(p) }) {
            activeQR.updateHover(atLocalPoint: convert(p, to: activeQR))
            clearQRBanners(except: activeQR)
            saveMenu.clearHover(); cornerSlider.clearHover(); watermarkPanel.clearHover(); subbar.clearHover(); toolbar.clearHover(); sidePills.clearHover()
            return true
        }
        if !cornerSlider.isHidden, cornerSlider.frame.contains(p) {
            cornerSlider.updateHover(atLocalPoint: convert(p, to: cornerSlider))
            saveMenu.clearHover(); watermarkPanel.clearHover(); clearQRBanners(); subbar.clearHover(); toolbar.clearHover(); sidePills.clearHover()
            return true
        }
        if !subbar.isHidden, subbar.frame.contains(p) {
            subbar.updateHover(atLocalPoint: convert(p, to: subbar))
            saveMenu.clearHover(); cornerSlider.clearHover(); watermarkPanel.clearHover(); clearQRBanners(); toolbar.clearHover(); sidePills.clearHover()
            return true
        }
        if !toolbar.isHidden, toolbar.frame.contains(p) {
            toolbar.updateHover(atLocalPoint: convert(p, to: toolbar))
            saveMenu.clearHover(); cornerSlider.clearHover(); watermarkPanel.clearHover(); clearQRBanners(); subbar.clearHover(); sidePills.clearHover()
            return true
        }
        if !sidePills.isHidden, sidePills.frame.contains(p) {
            sidePills.updateHover(atLocalPoint: convert(p, to: sidePills))
            saveMenu.clearHover(); cornerSlider.clearHover(); watermarkPanel.clearHover(); clearQRBanners(); subbar.clearHover(); toolbar.clearHover()
            return true
        }
        clearAllChromeHover()
        return false
    }

    func clearAllChromeHover() {
        saveMenu.clearHover()
        cornerSlider.clearHover()
        watermarkPanel.clearHover()
        for b in qrBanners { b.clearHover() }
        subbar.clearHover()
        toolbar.clearHover()
        sidePills.clearHover()
    }

    /// 统一 VSync / 悬停入口：优先零延迟同步悬浮工具栏悬停与 GPU 放大镜位置，再做光标去重与自动吸附
    func processLiveHoverPoint(_ p: CGPoint) {
        let prevPt = lastMousePoint
        lastMousePoint = p
        if dispatchChromeHover(at: p) {
            appliedCursorKind = nil
            hoveredObjectIndex = nil
            hoveredAnnotationHandle = nil
            invalidateMagnifierMove(from: prevPt, to: p)
            return
        }
        if eyedropperActive {
            hoveredObjectIndex = nil
            hoveredAnnotationHandle = nil
            applyCursor(.crosshair)
            invalidateMagnifierMove(from: prevPt, to: p)
            return
        }
        if let sel = selection {
            let cmdHeld = NSEvent.modifierFlags.contains(.command)
            if !isRecordingMode, let selIdx = selectedObjectIndex, doc.objects.indices.contains(selIdx),
               let ah = doc.objects[selIdx].hitEditableHandle(at: p, radius: 10.0) {
                hoveredAnnotationHandle = ah
                hoveredObjectIndex = nil
                applyCursor(.forAnnotationHandle(ah))
            } else if let sh = Geometry.hitHandle(at: p, in: sel, cornerRadius: cornerRadiusPt) {
                hoveredAnnotationHandle = nil
                hoveredObjectIndex = nil
                applyCursor(.forSelectionHandle(sh))
            } else if !isRecordingMode, sel.contains(p), !spacePressed, !optionPressed,
                      let hitIdx = doc.hitMoveIndex(at: p, selectedIndex: selectedObjectIndex, activeTool: activeTool, commandHeld: cmdHeld, tolerance: 7.0) {
                hoveredAnnotationHandle = nil
                hoveredObjectIndex = (hitIdx == selectedObjectIndex) ? nil : hitIdx
                applyCursor(.openHand)
            } else {
                hoveredAnnotationHandle = nil
                hoveredObjectIndex = nil
                if spacePressed || (activeTool == nil && sel.contains(p) && !optionPressed) {
                    applyCursor(.openHand)
                } else if activeTool == .text && sel.contains(p) && !optionPressed {
                    applyCursor(.iBeam)
                } else {
                    applyCursor(.crosshair)
                }
            }
            invalidateMagnifierMove(from: prevPt, to: p)
            return
        }

        // 多屏下若其他显示器已锁定选区，副屏被动悬停绝不抢焦点或清空主屏标注
        if let allowHover = onHoverFocusRequest, !allowHover(self) {
            if lastMousePoint != nil { lastMousePoint = nil; syncMagnifierView(); syncGPUChromeLayers() }
            return
        }
        // 优先于 autoSnap 更新纯 GPU 放大镜，确保小面板 1:1 紧贴硬件光标零拖尾
        invalidateMagnifierMove(from: prevPt, to: p)
        applyCursor(.crosshair)
        updateAutoSnap(at: p, previousPoint: prevPt)
    }

    // 子视图事件由窗口转交，直接交给画布的事件走同一逻辑。重复记录同一事件不改变结果。
    func noteLeftMouseEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown: copyGuard.begin()
        case .leftMouseDragged: copyGuard.drag()
        case .leftMouseUp: copyGuard.end(at: event.timestamp > 0 ? event.timestamp : ProcessInfo.processInfo.systemUptime)
        default: break
        }
    }

    override func mouseDown(with event: NSEvent) {
        noteLeftMouseEvent(event)
        autoSnap.clickSequence &+= 1
        if let win = window, !win.isKeyWindow { NSApp.activate(ignoringOtherApps: true); win.makeKeyAndOrderFront(nil) }
        window?.makeFirstResponder(self)
        if selection == nil { onSelectionActivated?(self) }
        let p = convert(event.locationInWindow, from: nil)
        lastMousePoint = p

        if isSaveMenuVisible {
            doubleClickCopyGuard.reset()
            isSaveMenuVisible = false
            updateToolbarLayout()
            return
        }
        if isEditingText {
            doubleClickCopyGuard.reset()
            commitTextEditing()
            return
        }
        watermarkPanel.endTextEditingIfNeeded()
        cornerSlider.endTextEditingIfNeeded()

        // 吸管模式或已锁定选区按住 ⌥ 单击：吸取屏幕任意像素作为标注颜色
        if eyedropperActive || (selection != nil && event.modifierFlags.contains(.option)) {
            doubleClickCopyGuard.reset()
            if let sample = samplePixelAtCursor() {
                customPickedColor = sample.color
                eyedropperActive = false
                if let selIdx = selectedObjectIndex {
                    doc.modifyWithHistory(at: selIdx) { $0.style.color = sample.color }
                }
                needsDisplay = true
            }
            return
        }

        // 双击曲线中间锚点或引导线指针端点直接移除；双击已有文字标注直接重编辑（非破坏性）；空白处双击复制延后至 mouseUp 由 doubleClickCopyGuard 校验
        if event.clickCount == 2, !isRecordingMode, let sel = selection, sel.contains(p) {
            if let selIdx = selectedObjectIndex, doc.objects.indices.contains(selIdx) {
                let hitH = doc.objects[selIdx].hitEditableHandle(at: p, radius: 10.0)
                if case .curveAnchor(let anchorIdx) = hitH,
                   let updated = doc.objects[selIdx].removingCurveAnchor(at: anchorIdx) {
                    doubleClickCopyGuard.reset()
                    hoveredAnnotationHandle = nil
                    doc.modifyWithHistory(at: selIdx) { $0 = updated }
                    updateToolbarLayout(); needsDisplay = true
                    return
                }
                if hitH == .textTail, let updated = doc.objects[selIdx].removingTextTail() {
                    doubleClickCopyGuard.reset()
                    hoveredAnnotationHandle = nil
                    doc.modifyWithHistory(at: selIdx) { $0 = updated }
                    updateToolbarLayout(); needsDisplay = true
                    return
                }
            }
            if let hitIdx = doc.hitIndex(at: p), case .text = doc.objects[hitIdx].payload {
                doubleClickCopyGuard.reset()
                beginTextEditing(at: p, existingIndex: hitIdx)
                return
            }
        }

        if selection != nil { onSelectionActivated?(self) }

        guard let sel = selection else {
            doubleClickCopyGuard.reset()
            selectedObjectIndex = nil
            var snapTarget = confirmedClickTarget(at: p)
            if caliperActive, let m = caliperView.measurement {
                let s = max(1.0, snapshot.scaleFactor)
                let r = CGRect(x: CGFloat(m.leftPx) / s, y: CGFloat(m.topPx) / s, width: CGFloat(m.widthPx) / s, height: CGFloat(m.heightPx) / s)
                if r.width >= 8, r.height >= 8 { snapTarget = r }
            }
            if snapTarget == nil && autoSnap.stack.isEmpty { updateAutoSnap(at: p) }
            dragOp = .pendingSnapOrCreate(anchor: p, snapRect: snapTarget)
            return
        }

        // 优先命中当前已选中标注的控制柄与边缘，避免贴近截图选区边缘时被外层选区手柄抢走
        if !isRecordingMode, !toolbar.inPlaceTranslateActive,
           let selIdx = selectedObjectIndex, doc.objects.indices.contains(selIdx),
           let handle = doc.objects[selIdx].hitEditableHandle(at: p, radius: 10.0) {
            doubleClickCopyGuard.reset()
            hoveredObjectIndex = nil
            hoveredAnnotationHandle = handle
            doc.beginTransaction()
            applyCursor(.forAnnotationHandle(handle))
            dragOp = .resizingAnnotation(index: selIdx, handle: handle, initial: doc.objects[selIdx], moved: false)
            return
        }

        if let handle = Geometry.hitHandle(at: p, in: sel, cornerRadius: cornerRadiusPt) {
            doubleClickCopyGuard.reset()
            deactivateInPlaceTranslate()
            selectedObjectIndex = nil
            hoveredObjectIndex = nil
            hoveredAnnotationHandle = nil
            dragOp = .resizingSelection(handle: handle, initialRect: sel, mouseStart: p)
            return
        }

        if toolbar.inPlaceTranslateActive && sel.contains(p) {
            doubleClickCopyGuard.reset()
            return
        }

        if spacePressed && sel.contains(p) {
            doubleClickCopyGuard.reset()
            dragOp = .movingSelection(initialRect: sel, mouseStart: p); return
        }
        if !isRecordingMode, sel.contains(p),
           let hitIdx = doc.hitMoveIndex(
               at: p,
               selectedIndex: selectedObjectIndex,
               activeTool: activeTool,
               commandHeld: event.modifierFlags.contains(.command),
               tolerance: 7.0
           ) {
            doubleClickCopyGuard.reset()
            hoveredObjectIndex = nil
            hoveredAnnotationHandle = nil
            selectedObjectIndex = hitIdx
            doc.beginTransaction()
            applyCursor(.closedHand)
            dragOp = .movingAnnotation(index: hitIdx, startPoint: p, initial: doc.objects[hitIdx], moved: false)
            return
        }

        if sel.contains(p) {
            selectedObjectIndex = nil
            if let tool = activeTool {
                if tool == .eraser { doubleClickCopyGuard.reset(); beginEraserDrag(at: p) }
                else {
                    if tool == .step || tool == .text {
                        doubleClickCopyGuard.reset()
                    } else {
                        doubleClickCopyGuard.noteBlankInteriorMouseDown(
                            at: p, selection: sel, now: ProcessInfo.processInfo.systemUptime,
                            doubleClickInterval: NSEvent.doubleClickInterval
                        )
                    }
                    dragOp = .drawingAnnotation(tool: tool, start: p)
                    draftAnnotation = (tool == .text) ? nil : makeDraft(tool: tool, from: p, to: p, shift: false)
                }
            } else {
                doubleClickCopyGuard.noteBlankInteriorMouseDown(
                    at: p, selection: sel, now: ProcessInfo.processInfo.systemUptime,
                    doubleClickInterval: NSEvent.doubleClickInterval
                )
                dragOp = .movingSelection(initialRect: sel, mouseStart: p)
            }
        } else if activeTool == nil, (doc.isEmpty || isRecordingMode) {
            doubleClickCopyGuard.reset()
            selection = nil
            updateAutoSnap(at: p)
            dragOp = .pendingSnapOrCreate(anchor: p, snapRect: confirmedClickTarget(at: p))
        } else {
            doubleClickCopyGuard.reset()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        noteLeftMouseEvent(event)
        guard let op = dragOp else { return }
        let prevPt = lastMousePoint ?? convert(event.locationInWindow, from: nil)
        let p = convert(event.locationInWindow, from: nil)
        lastMousePoint = p
        doubleClickCopyGuard.noteDragged(to: p)
        shiftTapCandidate = false
        let shift = event.modifierFlags.contains(.shift)

        switch op {
        case .pendingSnapOrCreate(let anchor, _):
            if hypot(p.x - anchor.x, p.y - anchor.y) >= 4.0 {
                if caliperActive { caliperActive = false }
                dragOp = .creatingSelection(anchor: anchor)
                let end = shift ? Geometry.squareConstrainedEnd(from: anchor, to: p) : p
                selection = Geometry.normalizedRect(from: anchor, to: end).intersection(bounds)
            }

        case .creatingSelection(var anchor):
            if spacePressed {
                anchor = CGPoint(x: anchor.x + (p.x - prevPt.x), y: anchor.y + (p.y - prevPt.y))
                dragOp = .creatingSelection(anchor: anchor)
            }
            let end = shift ? Geometry.squareConstrainedEnd(from: anchor, to: p) : p
            selection = Geometry.normalizedRect(from: anchor, to: end).intersection(bounds)

        case .movingSelection(let initial, let start):
            if hypot(p.x - start.x, p.y - start.y) < 1.5, selection == initial { return }
            let moved = initial.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            let clamped = Geometry.clampRect(moved, within: bounds)
            let actualDx = clamped.minX - (selection?.minX ?? initial.minX)
            let actualDy = clamped.minY - (selection?.minY ?? initial.minY)
            if abs(actualDx) > 0.01 || abs(actualDy) > 0.01 {
                for i in doc.objects.indices {
                    doc.updateWithoutHistory(at: i) { $0.translate(dx: actualDx, dy: actualDy) }
                }
            }
            selection = clamped

        case .resizingSelection(let handle, let initial, let start):
            let delta = CGPoint(x: p.x - start.x, y: p.y - start.y)
            selection = handle.resizedRect(from: initial, delta: delta, minSize: 8, preserveAspect: shift).intersection(bounds)

        case .drawingAnnotation(let tool, let start):
            let clampedP = selection.map {
                CGPoint(x: min(max(p.x, $0.minX), $0.maxX), y: min(max(p.y, $0.minY), $0.maxY))
            } ?? p
            if tool == .pen, var existing = draftAnnotation, case .pen(var pts) = existing.payload {
                if let last = pts.last, hypot(clampedP.x - last.x, clampedP.y - last.y) >= 2.0 {
                    pts.append(clampedP)
                    existing.payload = .pen(points: pts)
                    draftAnnotation = existing
                }
            } else if tool == .highlighter, var existing = draftAnnotation, case .highlighter(var pts) = existing.payload {
                if shift {
                    existing.payload = .highlighter(points: [start, Geometry.angleSnappedEnd(from: start, to: clampedP)])
                    draftAnnotation = existing
                } else if let last = pts.last, hypot(clampedP.x - last.x, clampedP.y - last.y) >= 2.0 {
                    pts.append(clampedP)
                    existing.payload = .highlighter(points: pts)
                    draftAnnotation = existing
                }
            } else {
                draftAnnotation = makeDraft(tool: tool, from: start, to: clampedP, shift: shift)
            }
            invalidateMagnifierMove(from: prevPt, to: p)

        case .erasing(let lastPt, let erased):
            continueEraserDrag(from: lastPt, to: p, erased: erased)

        case .movingAnnotation(let index, let startPoint, let initial, let moved):
            let rawDx = p.x - startPoint.x, rawDy = p.y - startPoint.y
            let activeMove = moved || hypot(rawDx, rawDy) >= 2.5
            guard activeMove else { return }
            let lockedDx: CGFloat = (shift && abs(rawDy) > abs(rawDx)) ? 0 : rawDx
            let lockedDy: CGFloat = (shift && abs(rawDx) >= abs(rawDy)) ? 0 : rawDy
            let clamped = selection.map { initial.clampedTranslationDelta(dx: lockedDx, dy: lockedDy, within: $0) }
                ?? CGPoint(x: lockedDx, y: lockedDy)
            let isSpot: Bool = { if case .spotlight = initial.payload { return true } else { return false } }()
            let oldB = doc.objects[index].bounds.insetBy(dx: -20, dy: -20)
            var nextObj = initial
            nextObj.translate(dx: clamped.x, dy: clamped.y)
            doc.updateWithoutHistory(at: index) { $0 = nextObj }
            dragOp = .movingAnnotation(index: index, startPoint: startPoint, initial: initial, moved: true)
            if isSpot, let sel = selection {
                setNeedsDisplay(sel.insetBy(dx: -16, dy: -16).union(oldB).union(nextObj.bounds.insetBy(dx: -20, dy: -20)))
            } else {
                setNeedsDisplay(oldB); setNeedsDisplay(nextObj.bounds.insetBy(dx: -20, dy: -20))
            }
            invalidateMagnifierMove(from: prevPt, to: p)

        case .resizingAnnotation(let index, let handle, let initial, _):
            let clamped = selection.map { CGPoint(x: min(max(p.x, $0.minX), $0.maxX), y: min(max(p.y, $0.minY), $0.maxY)) } ?? p
            let isSpot: Bool = { if case .spotlight = initial.payload { return true } else { return false } }()
            let oldB = doc.objects[index].bounds.insetBy(dx: -110, dy: -48)
            let resized = Annotation.resizedAnnotation(
                from: initial,
                handle: handle,
                to: clamped,
                shift: shift,
                measureText: { text, fontSize, capsule in
                    AnnotationRenderer.measureText(text, fontSize: fontSize, capsule: capsule)
                }
            )
            doc.updateWithoutHistory(at: index) { $0 = resized }
            if case .text = resized.payload { syncStyleFromSelectedObject() }
            else if case .step = resized.payload, handle == .stepRadius { syncStyleFromSelectedObject() }
            dragOp = .resizingAnnotation(index: index, handle: handle, initial: initial, moved: true)
            if isSpot, let sel = selection {
                setNeedsDisplay(sel.insetBy(dx: -110, dy: -48).union(oldB).union(resized.bounds.insetBy(dx: -110, dy: -48)))
            } else {
                setNeedsDisplay(oldB); setNeedsDisplay(resized.bounds.insetBy(dx: -110, dy: -48))
            }
            invalidateMagnifierMove(from: prevPt, to: p)
        }
    }

    override func mouseUp(with event: NSEvent) {
        noteLeftMouseEvent(event)
        guard let op = dragOp else { return }
        dragOp = nil

        switch op {
        case .pendingSnapOrCreate(let anchor, let snapRect):
            if caliperActive { caliperActive = false }
            if let snap = snapRect ?? confirmedClickTarget(at: anchor) {
                selectSnap(snap)
            } else if autoSnapEnabled {
                let token = autoSnap.cancelToken, click = autoSnap.clickSequence
                let prior = autoSnap.confirmedPoint == nil ? nil : hoveredAutoRect
                regionDetector.requestLatestHierarchy(
                    at: anchor,
                    in: snapshot,
                    forClick: true,
                    targets: autoSnapTargets
                ) { [weak self] hierarchy, winRect in
                    guard let self, self.autoSnap.cancelToken == token, self.autoSnap.clickSequence == click,
                          self.selection == nil, self.dragOp == nil else { return }
                    // 点下选中的框要和悬停时看到的一致，同样不换成更大的外层框
                    var trail = self.autoSnap.stickyTrail
                    if !self.isSameSnapWindow(winRect) { trail.reset() }
                    guard let snap = trail.resolve(hierarchy.stabilizingBoundary(keeping: prior, at: anchor), at: anchor).preferredRect else { return }
                    self.onSelectionActivated?(self)
                    self.selectSnap(snap)
                }
            }
        case .creatingSelection:
            if let sel = selection, (sel.width < 6 || sel.height < 6) {
                selection = nil; updateAutoSnap(at: convert(event.locationInWindow, from: nil), immediate: true)
            } else if let sel = selection {
                updateToolbarLayout(); triggerQuickLaunchIfNeeded(); scheduleSilentBarcodeScan(for: sel)
            }
        case .movingSelection:
            let end = convert(event.locationInWindow, from: nil)
            if doubleClickCopyGuard.shouldFinishOnMouseUp(at: end, selection: selection, now: ProcessInfo.processInfo.systemUptime) {
                if isRecordingMode { confirmBeginRegionRecording() } else { exportAndFinish(mode: .copy) }
                return
            }
            updateToolbarLayout(); syncMagnifierView(); if let sel = selection { scheduleSilentBarcodeScan(for: sel) }
        case .resizingSelection:
            doubleClickCopyGuard.reset()
            updateToolbarLayout(); syncMagnifierView(); if let sel = selection { scheduleSilentBarcodeScan(for: sel) }
        case .drawingAnnotation(let tool, let start):
            let end = convert(event.locationInWindow, from: nil)
            if tool == .text {
                let clampedEnd = selection.map {
                    CGPoint(x: min(max(end.x, $0.minX), $0.maxX), y: min(max(end.y, $0.minY), $0.maxY))
                } ?? end
                let dragged = hypot(clampedEnd.x - start.x, clampedEnd.y - start.y) >= AnnotationTextEditorChrome.calloutDragThreshold
                let boxOrigin: CGPoint
                let tail: CGPoint?
                if dragged,
                   case .text(let o, _, _, let t) = makeDraft(tool: .text, from: start, to: clampedEnd, shift: event.modifierFlags.contains(.shift)).payload {
                    boxOrigin = o; tail = t
                } else {
                    boxOrigin = start; tail = nil
                }
                draftAnnotation = nil
                beginTextEditing(at: boxOrigin, tail: tail)
                return
            }
            if let draft = draftAnnotation, !draft.isTrivial {
                doubleClickCopyGuard.reset()
                doc.append(draft)
                if tool != .pen && tool != .highlighter {
                    selectedObjectIndex = doc.objects.count - 1
                }
                updateToolbarLayout()
            } else if hypot(end.x - start.x, end.y - start.y) < 3.5, let hitIdx = doc.hitIndex(at: end, tolerance: 7.0) {
                doubleClickCopyGuard.reset()
                selectedObjectIndex = hitIdx
            } else if doubleClickCopyGuard.shouldFinishOnMouseUp(at: end, selection: selection, now: ProcessInfo.processInfo.systemUptime) {
                draftAnnotation = nil
                exportAndFinish(mode: .copy)
                return
            }
            draftAnnotation = nil
            processLiveHoverPoint(end)
        case .erasing(_, let erased):
            doc.commitTransaction(changed: erased); updateToolbarLayout(); if erased { needsDisplay = true }
        case .movingAnnotation(_, _, _, let moved):
            doc.commitTransaction(changed: moved); updateToolbarLayout()
            processLiveHoverPoint(convert(event.locationInWindow, from: nil))
        case .resizingAnnotation(let idx, _, _, let moved):
            doc.commitTransaction(changed: moved)
            if doc.objects.indices.contains(idx) {
                setNeedsDisplay(doc.objects[idx].bounds.insetBy(dx: -110, dy: -48))
            }
            syncStyleFromSelectedObject()
            updateToolbarLayout()
            processLiveHoverPoint(convert(event.locationInWindow, from: nil))
        }
    }

    private func confirmedClickTarget(at point: CGPoint) -> CGRect? {
        AutoSnapPolicy.clickTarget(preview: hoveredAutoRect, at: point,
                                   confirmedAt: autoSnap.hoverDwell.isPending ? nil : autoSnap.confirmedPoint,
                                   manualAnchor: autoSnap.tierAnchorPoint)
    }

    private func selectSnap(_ rect: CGRect) {
        guard rect.width >= 6, rect.height >= 6 else { return }
        selection = rect
        triggerQuickLaunchIfNeeded()
        scheduleSilentBarcodeScan(for: rect)
    }

    override func scrollWheel(with event: NSEvent) {
        if selection == nil {
            guard autoSnap.stack.count > 1 else { return }
            if event.hasPreciseScrollingDeltas {
                autoSnap.scrollAccumulator += event.scrollingDeltaY
                if abs(autoSnap.scrollAccumulator) >= 16.0 {
                    let step = autoSnap.scrollAccumulator > 0 ? 1 : -1
                    autoSnap.scrollAccumulator = 0
                    stepAutoSnapTier(by: step)
                }
            } else if abs(event.scrollingDeltaY) > 0.01 {
                stepAutoSnapTier(by: event.scrollingDeltaY > 0 ? 1 : -1)
            }
            return
        }

        adjustAnnotationSize(by: event.scrollingDeltaY > 0 ? 1.0 : -1.0)
    }
}

// MARK: - 标注文字内联编辑与输入法处理

/// 覆盖层原位文本标注输入扩展（支持中文输入法、二次双击重编辑及 `⌘B` 一键切换圆角胶囊底色字）
extension OverlayView {
    var isEditingText: Bool { textField != nil }

    func beginTextEditing(at point: CGPoint, existingIndex: Int? = nil, tail: CGPoint? = nil) {
        commitTextEditing()
        editingExistingIndex = existingIndex

        let initialText: String
        let origin: CGPoint
        let resolvedTail: CGPoint?
        if let idx = existingIndex, case .text(let o, let s, _, let existingTail) = doc.objects[idx].payload {
            origin = o
            initialText = s
            resolvedTail = existingTail
            let existingStyle = doc.objects[idx].style
            style.fontSize = existingStyle.fontSize
            style.color = existingStyle.color
            style.textCapsule = existingStyle.textCapsule
            toolbar.textCapsule = style.textCapsule
        } else {
            origin = point
            initialText = ""
            resolvedTail = tail
        }
        editingTextOrigin = origin
        editingTextTail = resolvedTail

        let field = NSTextField(frame: NSRect(x: origin.x, y: origin.y, width: 120, height: 30))
        field.stringValue = initialText
        field.delegate = self
        textField = field
        applyTextFieldVisualStyle()
        addSubview(field)
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        window?.makeFirstResponder(field)
        syncMagnifierView()
        syncShortcutTipsView()
        needsDisplay = true
    }

    func applyTextFieldVisualStyle() {
        guard let field = textField else { return }
        AnnotationTextEditorChrome.styleField(field, style: style, hasTail: editingTextTail != nil)
        resizeTextFieldToFit()
    }

    func resizeTextFieldToFit() {
        guard let field = textField, let origin = editingTextOrigin else { return }
        let frames = AnnotationTextEditorChrome.layoutFrames(
            text: field.stringValue,
            origin: origin,
            tail: editingTextTail,
            style: style,
            limit: selection ?? bounds
        )
        editingTextOuterBox = frames.outerLogical
        field.frame = frames.fieldFrame
        needsDisplay = true
    }

    func controlTextDidChange(_ obj: Notification) {
        resizeTextFieldToFit()
    }

    func commitTextEditing() {
        guard let field = textField, let origin = editingTextOrigin else { return }
        let content = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = editingExistingIndex
        let tail = editingTextTail
        field.removeFromSuperview()
        textField = nil
        editingTextOrigin = nil
        editingTextTail = nil
        editingTextOuterBox = .zero
        editingExistingIndex = nil
        window?.makeFirstResponder(self)

        if !content.isEmpty {
            let measured = AnnotationRenderer.measureText(
                content,
                fontSize: style.fontSize,
                capsule: style.textCapsule
            )
            if let idx = existing {
                doc.modifyWithHistory(at: idx) { obj in
                    obj.style.color = style.color
                    obj.style.fontSize = style.fontSize
                    obj.style.textCapsule = style.textCapsule
                    obj.payload = .text(origin: origin, content: content, measuredSize: measured, tail: tail)
                }
                selectedObjectIndex = idx
            } else {
                let item = Annotation(
                    payload: .text(origin: origin, content: content, measuredSize: measured, tail: tail),
                    style: style
                )
                doc.append(item)
                selectedObjectIndex = doc.objects.count - 1
            }
        } else if let idx = existing {
            doc.remove(at: idx)
            selectedObjectIndex = nil
        }
        updateToolbarLayout()
        syncShortcutTipsView()
        needsDisplay = true
    }

    func cancelTextEditing() {
        let existing = editingExistingIndex
        textField?.removeFromSuperview()
        textField = nil
        editingTextOrigin = nil
        editingTextTail = nil
        editingTextOuterBox = .zero
        editingExistingIndex = nil
        if let idx = existing, doc.objects.indices.contains(idx) {
            let st = doc.objects[idx].style
            style.fontSize = st.fontSize; style.color = st.color; style.textCapsule = st.textCapsule
            toolbar.textCapsule = st.textCapsule; subbar.textCapsule = st.textCapsule
            updateToolbarLayout()
        }
        window?.makeFirstResponder(self)
        syncShortcutTipsView()
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            textView.insertNewlineIgnoringFieldEditor(nil)
            resizeTextFieldToFit()
            return true
        }
        if commandSelector == #selector(insertNewline(_:)) {
            if let flags = NSApp.currentEvent?.modifierFlags, !flags.intersection([.shift, .option]).isEmpty {
                textView.insertNewlineIgnoringFieldEditor(nil)
                resizeTextFieldToFit()
                return true
            }
            commitTextEditing()
            return true
        }
        if commandSelector == #selector(cancelOperation(_:)) {
            cancelTextEditing()
            return true
        }
        return false
    }
}
