import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 覆盖层的悬停吸附、后台探测与手动切层过渡。
extension OverlayView {
    func refreshAutoSnapAtCurrentMouse() {
        guard let win = window else { return }
        let winPt = win.convertPoint(fromScreen: NSEvent.mouseLocation)
        let localPt = convert(winPt, from: nil)
        if bounds.contains(localPt) {
            lastMousePoint = localPt
            updateAutoSnap(at: localPt, immediate: true)
        }
    }

    /// 首帧、跨窗、系统栏及已预索引/已缓存的精确控件 0ms 直接上屏；未预索引区域低延迟并行精查补齐。
    func updateAutoSnap(at localPoint: CGPoint, previousPoint: CGPoint? = nil, immediate: Bool = false, fastWindowOnly: Bool? = nil) {
        guard selection == nil else { return }
        guard autoSnapEnabled else {
            if !autoSnap.stack.isEmpty || autoSnap.displayedRect != nil {
                autoSnap.clearTargets()
                syncGPUChromeLayers()
            }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if previousPoint != nil && !immediate {
            let dist = previousPoint.map { hypot(localPoint.x - $0.x, localPoint.y - $0.y) } ?? 0
            let dtMove = max(0.004, min(0.12, now - autoSnap.lastMoveUptime))
            let instSpeed = dist / CGFloat(dtMove)
            autoSnap.smoothedSpeed = (dtMove > 0.06) ? instSpeed : (autoSnap.smoothedSpeed * 0.55 + instSpeed * 0.45)
        } else {
            autoSnap.smoothedSpeed = 0
        }
        autoSnap.lastMoveUptime = now

        let windowOnlyFast = fastWindowOnly == true || !autoSnapControlEnabled
        let targets = autoSnapTargets
        let fast = regionDetector.fastMemoryHierarchy(
            at: localPoint,
            in: snapshot,
            windowOnly: windowOnlyFast,
            panelsOnly: false,
            targets: targets
        )
        let crossedWindow: Bool = {
            switch (autoSnap.activeWindowRect, fast.winRect) {
            case (nil, nil): return false
            case (let a?, let b?): return !Self.isSameRegion(a, b, tol: 8)
            default: return true
            }
        }()
        if let anchor = autoSnap.tierAnchorPoint {
            if !crossedWindow, hoveredAutoRect?.contains(localPoint) == true,
               hypot(localPoint.x - anchor.x, localPoint.y - anchor.y) <= 14 { return }
            autoSnap.tierAnchorPoint = nil
            autoSnap.manualTierIndex = nil
        }

        // 鼠标进入尚未建立空间预索引的外部窗口时，立即在后台建表（完成后自动刷新，后续 120Hz 纯内存命中）
        if autoSnapControlEnabled, snapshot.isSamplerReady, !fast.isComplete, !fast.isIndexed, !windowOnlyFast {
            regionDetector.prepareWindowIndex(at: localPoint, in: snapshot, onReady: makePreindexRefreshHandler())
        }

        let hadBox = (autoSnap.displayedRect != nil)
        if fast.isComplete || hoveredAutoRect == nil || crossedWindow {
            autoSnap.discardHoverProbe()
            autoSnap.activeWindowRect = fast.winRect
            autoSnap.confirmedPoint = (fast.isComplete || (fast.isIndexed && fast.hasLeafHit)) ? localPoint : nil
            autoSnap.stickyTrail.reset(to: fast.hierarchy.preferredRect)
            // 除首帧出框外，跨窗口与快扫全部启用连续临界阻尼弹簧过渡，杜绝生硬瞬移
            applyDetectedSnapStack(fast.hierarchy, animated: hadBox)
        } else if !windowOnlyFast, fast.hasFineHit || fast.isIndexed {
            // 内存空间表/预索引命中：切入子控件或相邻兄弟项时当帧 0ms 切换目标并由弹簧平滑追赶；
            // 若是从小控件滑进 4px 缝隙退回外层大容器，交由下方短暂防闪保护，扫过一排按钮时绝不闪出外层大框。
            var trail = autoSnap.stickyTrail
            let resolved = trail.resolve(fast.hierarchy, at: localPoint)
            if let nextRect = resolved.preferredRect {
                let steppingOutToEnclosing = hoveredAutoRect.map { AutoSnapPolicy.isStrictlyInside($0, nextRect) } ?? false
                if !steppingOutToEnclosing,
                   AutoSnapPolicy.fastCacheMayReplace(current: hoveredAutoRect, fastInnermost: nextRect, point: localPoint) {
                    autoSnap.stickyTrail = trail
                    if fast.isIndexed && fast.hasLeafHit {
                        autoSnap.confirmedPoint = localPoint
                        autoSnap.discardHoverProbe()
                    } else {
                        autoSnap.confirmedPoint = nil
                    }
                    applyDetectedSnapStack(resolved, animated: true)
                }
            }
        }

        if fast.isComplete || windowOnlyFast { return }
        if fast.isIndexed && fast.hasLeafHit {
            if hoveredAutoRect?.contains(localPoint) == true { autoSnap.confirmedPoint = localPoint }
            return
        }
        let current = hoveredAutoRect
        autoSnap.hoverDwell.moved(to: localPoint, current: current)

        let minInterval: TimeInterval = 0.008
        let elapsed = now - autoSnap.lastQueryDispatchUptime
        if immediate || elapsed >= minInterval {
            dispatchRefinedSnapQuery(at: localPoint)
        } else {
            scheduleTrailingSnapSettle(after: max(0.008, minInterval - elapsed))
        }
    }

    private func dispatchRefinedSnapQuery(at localPoint: CGPoint) {
        autoSnap.settleTimer?.invalidate(); autoSnap.settleTimer = nil
        autoSnap.lastQueryDispatchUptime = ProcessInfo.processInfo.systemUptime
        autoSnap.querySeq &+= 1
        let seq = autoSnap.querySeq
        let token = autoSnap.cancelToken
        regionDetector.requestLatestHierarchy(at: localPoint, in: snapshot, targets: autoSnapTargets) { [weak self] refined, winRect in
            guard let self, self.selection == nil, self.dragOp == nil, self.autoSnap.tierAnchorPoint == nil,
                  self.autoSnap.cancelToken == token, seq > self.autoSnap.appliedSeq,
                  let live = self.lastMousePoint else { return }
            let current = self.autoSnap.confirmedPoint == nil ? nil : self.hoveredAutoRect
            let sameWindow = self.isSameSnapWindow(winRect)
            // 同一窗口里光标还在当前框内时不换成更大的外层框（见 AutoSnapStickyTrail）；真正落位后才记下
            var trail = self.autoSnap.stickyTrail
            if !sameWindow { trail.reset() }
            let stable = trail.resolve(refined.stabilizingBoundary(keeping: current, at: live), at: live)
            self.autoSnap.appliedSeq = seq
            guard let target = stable.preferredRect else {
                self.autoSnap.stickyTrail = trail
                self.autoSnap.confirmedPoint = nil
                self.autoSnap.activeWindowRect = winRect
                self.applyDetectedSnapStack(stable, animated: false)
                return
            }
            guard AutoSnapPolicy.refinedResultMayApply(target: target, queryPoint: localPoint, livePoint: live, current: current) else { return }
            // 仅在极慢移动从小控件退回外层大容器时做短暂防闪缝保护；常规与快扫 0ms 立即落位
            if let current, self.autoSnap.smoothedSpeed <= 320, AutoSnapPolicy.isStrictlyInside(current, target) {
                let delay = self.autoSnap.hoverDwell.remainingDelay(for: target, current: current, point: live,
                                                                    now: ProcessInfo.processInfo.systemUptime)
                if delay > 0 {
                    self.scheduleTrailingSnapSettle(after: delay)
                    return
                }
            } else {
                self.autoSnap.hoverDwell.reset()
            }
            self.autoSnap.stickyTrail = trail
            self.autoSnap.confirmedPoint = localPoint
            self.autoSnap.activeWindowRect = winRect
            self.applyDetectedSnapStack(stable, animated: self.autoSnap.displayedRect != nil)
        }
    }

    /// 探测结果所在窗口是否就是当前高亮所在的窗口
    func isSameSnapWindow(_ winRect: CGRect?) -> Bool {
        switch (autoSnap.activeWindowRect, winRect) {
        case (nil, nil): return true
        case (let a?, let b?): return Self.isSameRegion(a, b, tol: 8)
        default: return false
        }
    }

    private func scheduleTrailingSnapSettle(after delay: TimeInterval) {
        if let timer = autoSnap.settleTimer {
            if timer.fireDate.timeIntervalSinceNow <= delay { return }
            timer.invalidate()
        }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.autoSnap.settleTimer = nil
                self.autoSnap.smoothedSpeed = 0
                guard self.selection == nil, self.dragOp == nil, let pt = self.lastMousePoint, self.bounds.contains(pt) else { return }
                self.dispatchRefinedSnapQuery(at: pt)
            }
        }
        RunLoop.main.add(t, forMode: .common)
        autoSnap.settleTimer = t
    }

    /// `animated` 为 false（首帧、跨窗口、系统栏）时直接到位
    private func applyDetectedSnapStack(_ hierarchy: AutoSnapHierarchy, animated: Bool) {
        guard let target = hierarchy.preferredRect else {
            let activeWindowRect = autoSnap.activeWindowRect
            if !autoSnap.stack.isEmpty || autoSnap.displayedRect != nil || autoSnap.confirmedPoint != nil {
                autoSnap.clearTargets()
                // 保留当前窗口身份，避免仅控件模式下光标在窗口空白处移动时反复被当成“跨窗”。
                autoSnap.activeWindowRect = activeWindowRect
                syncGPUChromeLayers()
            }
            return
        }
        if hoveredAutoRect != target { autoSnap.scrollAccumulator = 0 }
        autoSnap.stack = hierarchy.rects
        autoSnap.index = hierarchy.preferredIndex
        glideDisplayedSnap(to: target, kind: animated ? .hover : nil)
    }

    /// 真实目标已立即生效（点击、尺寸标注与截取都用它），这里让画面上的框通过连续二阶临界阻尼弹簧丝滑追过去：
    /// 无论快扫、跨窗口还是大面积缩放，中途换目标都完整继承当前速度（C¹ 连续），彻底杜绝瞬移与折角卡顿。
    private func glideDisplayedSnap(to target: CGRect, kind: SnapGlide.Kind?) {
        let previous = autoSnap.displayedRect
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let from = previous, let kind, !reduceMotion, !from.isEmpty, !target.isEmpty {
            let maxDiff = max(abs(target.minX - from.minX), abs(target.minY - from.minY),
                              abs(target.maxX - from.maxX), abs(target.maxY - from.maxY))
            if maxDiff < 0.75 && !autoSnap.isGliding {
                stopSnapGlide(cancelPendingQuery: false)
                autoSnap.spring.reset(to: target)
                autoSnap.displayedRect = target
                invalidateAutoSnapTransition(from: previous, to: target)
                return
            }
            if !autoSnap.isGliding {
                autoSnap.spring.reset(to: from)
                // 首帧置 0，让当帧 VSync 立即按 1 帧步长起步，零启动停顿
                autoSnap.lastSpringTick = 0
            }
            autoSnap.springOmega = (kind == .tierChange) ? 40.0 : 52.0
            autoSnap.isGliding = true
            if !isOverlayVSyncActive { startOverlayVSync() }
            // 立即刷新 HUD 尺寸与边框颜色，画面框位置交由 120Hz VSync 弹簧平滑推进
            invalidateAutoSnapTransition(from: previous, to: autoSnap.displayedRect)
        } else {
            stopSnapGlide(cancelPendingQuery: false)
            autoSnap.spring.reset(to: target)
            autoSnap.displayedRect = target
            invalidateAutoSnapTransition(from: previous, to: target)
        }
    }

    func stepAutoSnapTier(by step: Int) {
        guard autoSnap.stack.count > 1 else { return }
        let nextIdx = min(max(0, autoSnap.index + step), autoSnap.stack.count - 1)
        guard nextIdx != autoSnap.index else { return }
        autoSnap.discardHoverProbe()
        autoSnap.confirmedPoint = nil
        autoSnap.index = nextIdx
        autoSnap.manualTierIndex = nextIdx
        autoSnap.tierAnchorPoint = lastMousePoint
        if let target = hoveredAutoRect {
            autoSnap.stickyTrail.reset(to: target)
            glideDisplayedSnap(to: target, kind: .tierChange)
        }
    }

    /// 启动统一 VSync 驱动循环（`CADisplayLink` 锁定屏幕最高刷新率，每帧直读实时硬件指针 `NSEvent.mouseLocation`，消除非激活面板事件队列拖尾）
    func startOverlayVSync() {
        guard autoSnap.vsyncLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onOverlayVSyncTick(_:)))
        let maxFPS = Float(max(60, snapshot.screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: maxFPS, maximum: maxFPS, preferred: maxFPS)
        link.add(to: .main, forMode: .common)
        autoSnap.vsyncLink = link
    }

    func stopOverlayVSync() {
        stopSnapGlide(cancelPendingQuery: true)
        autoSnap.vsyncLink?.invalidate()
        autoSnap.vsyncLink = nil
        autoSnap.lastPolledScreenPoint = nil
    }

    var isOverlayVSyncActive: Bool { autoSnap.vsyncLink != nil }

    func stopSnapGlide(cancelPendingQuery: Bool = true) {
        if cancelPendingQuery {
            autoSnap.cancelToken &+= 1
            autoSnap.discardHoverProbe()
        }
        autoSnap.isGliding = false
    }

    func autoSnapHudText(for targetRect: CGRect) -> (primary: String, detail: String?) {
        let pxW = Int((targetRect.width * snapshot.scaleFactor).rounded())
        let pxH = Int((targetRect.height * snapshot.scaleFactor).rounded())
        let prefix = isRecordingMode ? L("录屏 · ") : quickLaunchMode.hudPrefix
        let primary = "\(prefix)\(pxW) × \(pxH)"
        let detail: String? = autoSnap.stack.count > 1
            ? L("· %@ %@/%@ · 滚轮", semanticTierLabel(for: targetRect), autoSnap.index + 1, autoSnap.stack.count)
            : nil
        return (primary, detail)
    }

    private func semanticTierLabel(for rect: CGRect) -> String {
        if Self.isSameRegion(rect, bounds, tol: 4) { return L("全屏") }
        if let winRect = autoSnap.activeWindowRect, Self.isSameRegion(rect, winRect, tol: 6) { return L("窗口") }
        if rect.width <= 160 && rect.height <= 72 { return L("控件") }
        return L("区域")
    }

    private func makePreindexRefreshHandler() -> @MainActor () -> Void {
        { [weak self] in
            guard let self, self.selection == nil, self.dragOp == nil else { return }
            self.refreshAutoSnapAtCurrentMouse()
        }
    }

    @objc private func onOverlayVSyncTick(_ link: CADisplayLink) {
        stepOverlayVSync()
    }

    private func stepOverlayVSync() {
        let screenPt = NSEvent.mouseLocation
        let sf = snapshot.screen.frame
        if sf.contains(screenPt) {
            if !snapshot.isSamplerReady {
                snapshot.preheatSamplerInBackground { [weak self] in
                    guard let self else { return }
                    if self.selection == nil {
                        if self.autoSnapControlEnabled {
                            self.regionDetector.prepareVisibleWindows(in: self.snapshot, onReady: self.makePreindexRefreshHandler())
                        }
                        self.refreshAutoSnapAtCurrentMouse()
                    }
                    self.syncMagnifierView()
                }
            }
            let localPt = CGPoint(x: screenPt.x - sf.minX, y: sf.maxY - screenPt.y)
            if autoSnap.lastPolledScreenPoint != screenPt {
                autoSnap.lastPolledScreenPoint = screenPt
                if dragOp == nil && NSEvent.pressedMouseButtons == 0 {
                    processLiveHoverPoint(localPt)
                } else {
                    lastMousePoint = localPt
                    syncMagnifierView()
                }
            }
        } else if autoSnap.lastPolledScreenPoint != nil {
            autoSnap.lastPolledScreenPoint = nil
            clearAllChromeHover()
        }
        if autoSnap.isGliding {
            advanceSnapGlide()
        }
    }

    private func advanceSnapGlide() {
        guard selection == nil, let target = hoveredAutoRect else {
            stopSnapGlide(cancelPendingQuery: false)
            return
        }
        let previous = autoSnap.displayedRect
        let now = CACurrentMediaTime()
        let fallbackDt = 1.0 / Double(max(60, snapshot.screen.maximumFramesPerSecond))
        let dt = autoSnap.lastSpringTick > 0 ? (now - autoSnap.lastSpringTick) : fallbackDt
        autoSnap.lastSpringTick = now
        let stillMoving = autoSnap.spring.step(toward: target, dt: dt, omega: autoSnap.springOmega)
        autoSnap.displayedRect = autoSnap.spring.rect
        if !stillMoving { stopSnapGlide(cancelPendingQuery: false) }
        invalidateAutoSnapTransition(from: previous, to: autoSnap.displayedRect)
    }

    private static func isSameRegion(_ a: CGRect, _ b: CGRect, tol: CGFloat) -> Bool {
        abs(a.minX - b.minX) <= tol &&
        abs(a.minY - b.minY) <= tol &&
        abs(a.maxX - b.maxX) <= tol &&
        abs(a.maxY - b.maxY) <= tol
    }
}

// MARK: - GPU 图层合成与选区遮罩更新

/// 覆盖层光标形态去重枚举（杜绝 `mouseMoved` 每次触发都发起同步 WindowServer `NSCursor.set()` IPC）
enum OverlayCursorKind: Equatable {
    case crosshair
    case arrow
    case openHand
    case closedHand
    case iBeam
    case pointingHand
    case resizeLeftRight
    case resizeUpDown
    case resizeDiagonalNWSE
    case resizeDiagonalNESW

    func apply() {
        switch self {
        case .crosshair:       NSCursor.crosshair.set()
        case .arrow:           NSCursor.arrow.set()
        case .openHand:        NSCursor.openHand.set()
        case .closedHand:      NSCursor.closedHand.set()
        case .iBeam:           NSCursor.iBeam.set()
        case .pointingHand:    NSCursor.pointingHand.set()
        case .resizeLeftRight: NSCursor.resizeLeftRight.set()
        case .resizeUpDown:    NSCursor.resizeUpDown.set()
        case .resizeDiagonalNWSE:
            if #available(macOS 15.0, *) {
                NSCursor.frameResize(position: .topLeft, directions: .all).set()
            } else {
                NSCursor.pointingHand.set()
            }
        case .resizeDiagonalNESW:
            if #available(macOS 15.0, *) {
                NSCursor.frameResize(position: .topRight, directions: .all).set()
            } else {
                NSCursor.pointingHand.set()
            }
        }
    }

    static func forAnnotationHandle(_ handle: AnnotationHandle) -> OverlayCursorKind {
        switch handle {
        case .left, .right:               return .resizeLeftRight
        case .top, .bottom:               return .resizeUpDown
        case .topLeft, .bottomRight:      return .resizeDiagonalNWSE
        case .topRight, .bottomLeft:      return .resizeDiagonalNESW
        case .stepRadius:                 return .resizeDiagonalNWSE
        case .startPoint, .endPoint, .curveAnchor, .curveInsert, .stepTail, .textTail: return .pointingHand
        }
    }

    static func forSelectionHandle(_ handle: ResizeHandle) -> OverlayCursorKind {
        switch handle {
        case .left, .right:          return .resizeLeftRight
        case .top, .bottom:          return .resizeUpDown
        case .topLeft, .bottomRight: return .resizeDiagonalNWSE
        case .topRight, .bottomLeft: return .resizeDiagonalNESW
        }
    }
}

/// 标注编辑态共享视觉装饰（悬停可抓预览、选中虚线/圆环、悬停放大控制柄与实时缩放读数胶囊，供全屏覆盖层与贴图/拼图画布共用）
enum AnnotationEditChrome {
    /// 绘制未选中但可直接抓取标注的轻柔悬停外框预览
    static func drawHoverPreview(for obj: Annotation, in ctx: CGContext, zoom: CGFloat = 1.0) {
        let z = max(0.05, zoom)
        ctx.saveGState()
        let accent = MSnipUITheme.accent.withAlphaComponent(0.72).cgColor
        if let outline = obj.selectionOutlineRect {
            ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFFA6).cgColor)
            ctx.setLineWidth(2.2 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.stroke(outline)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.25 / z)
            ctx.stroke(outline)
        } else if case .step(let center, _, _) = obj.payload {
            let r = obj.style.stepBadgeRadius + 3.0
            let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setStrokeColor(accent)
            ctx.setLineWidth(1.5 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.strokeEllipse(in: circle)
        } else {
            let hr = 3.2 / z
            for hp in obj.editableHandles() where !hp.handle.isGhostHandle {
                let r = CGRect(x: hp.point.x - hr, y: hp.point.y - hr, width: hr * 2, height: hr * 2)
                ctx.setFillColor(MSnipUITheme.rgba(0xFFFFFFEB).cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor(accent)
                ctx.setLineWidth(1.3 / z)
                ctx.strokeEllipse(in: r)
            }
        }
        ctx.restoreGState()
    }

    /// 绘制已选中标注的虚线框/圆环与可悬停高亮的控制柄
    static func drawSelection(
        for obj: Annotation,
        hoveredHandle: AnnotationHandle?,
        activeHandle: AnnotationHandle?,
        in ctx: CGContext,
        zoom: CGFloat = 1.0
    ) {
        let z = max(0.05, zoom)
        ctx.saveGState()
        if let outline = obj.selectionOutlineRect {
            ctx.setStrokeColor(MSnipUITheme.rgba(0x0000005C).cgColor)
            ctx.setLineWidth(2.2 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.stroke(outline)
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.25 / z)
            ctx.stroke(outline)
            ctx.setLineDash(phase: 0, lengths: [])
        } else if case .step(let center, _, _) = obj.payload {
            let r = obj.style.stepBadgeRadius + 3.0
            let circle = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
            ctx.setStrokeColor(MSnipUITheme.rgba(0x0000005C).cgColor)
            ctx.setLineWidth(2.2 / z)
            ctx.setLineDash(phase: 0, lengths: [4.0 / z, 3.0 / z])
            ctx.strokeEllipse(in: circle)
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.25 / z)
            ctx.strokeEllipse(in: circle)
            ctx.setLineDash(phase: 0, lengths: [])
        }

        for hp in obj.editableHandles() {
            let isHot = (activeHandle == hp.handle || hoveredHandle == hp.handle)
            if hp.handle.isGhostHandle {
                let hr = (isHot ? 5.0 : 3.7) / z
                let r = CGRect(x: hp.point.x - hr, y: hp.point.y - hr, width: hr * 2, height: hr * 2)
                ctx.setFillColor((isHot ? MSnipUITheme.accent : NSColor.white.withAlphaComponent(0.76)).cgColor)
                ctx.fillEllipse(in: r)
                ctx.setStrokeColor((isHot ? NSColor.white : MSnipUITheme.accent.withAlphaComponent(0.78)).cgColor)
                ctx.setLineWidth((isHot ? 1.5 : 1.25) / z)
                ctx.strokeEllipse(in: r)
                let arm = (isHot ? 2.4 : 1.9) / z
                ctx.setStrokeColor((isHot ? NSColor.white : MSnipUITheme.accent).cgColor)
                ctx.setLineWidth(1.2 / z)
                ctx.move(to: CGPoint(x: hp.point.x - arm, y: hp.point.y)); ctx.addLine(to: CGPoint(x: hp.point.x + arm, y: hp.point.y))
                ctx.move(to: CGPoint(x: hp.point.x, y: hp.point.y - arm)); ctx.addLine(to: CGPoint(x: hp.point.x, y: hp.point.y + arm))
                ctx.strokePath()
                continue
            }
            let hr = (isHot ? 5.6 : 4.6) / z
            let r = CGRect(x: hp.point.x - hr, y: hp.point.y - hr, width: hr * 2, height: hr * 2)
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: 1), blur: 2.5, color: MSnipUITheme.rgba(0x00000061).cgColor)
            ctx.setFillColor((isHot ? MSnipUITheme.accent : NSColor.white).cgColor)
            ctx.fillEllipse(in: r)
            ctx.restoreGState()
            ctx.setStrokeColor((isHot ? NSColor.white : MSnipUITheme.accent).cgColor)
            ctx.setLineWidth((isHot ? 1.8 : 1.65) / z)
            ctx.strokeEllipse(in: r)
        }
        ctx.restoreGState()
    }

    /// 缩放标注时在附近绘制轻巧实时尺寸/字号/角度胶囊
    static func drawResizeBadge(
        _ text: String,
        near anchorBox: CGRect,
        containerBounds: CGRect,
        in ctx: CGContext,
        zoom: CGFloat = 1.0
    ) {
        let z = max(0.05, zoom)
        let fontPt = 11.0 / z
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontPt, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let textSz = (text as NSString).size(withAttributes: attrs)
        let padX = 7.0 / z, padY = 3.0 / z
        let w = ceil(textSz.width) + padX * 2
        let h = ceil(textSz.height) + padY * 2
        let gap = 8.0 / z
        let margin = 6.0 / z

        let prefY = anchorBox.minY - h - gap
        let y = (prefY >= containerBounds.minY + margin)
            ? prefY
            : min(containerBounds.maxY - h - margin, anchorBox.maxY + gap)
        let x = min(max(containerBounds.minX + margin, anchorBox.midX - w * 0.5), containerBounds.maxX - w - margin)
        let pill = CGRect(x: x, y: y, width: w, height: h)

        ctx.saveGState()
        let path = CGPath(roundedRect: pill, cornerWidth: 5.5 / z, cornerHeight: 5.5 / z, transform: nil)
        ctx.setFillColor(MSnipUITheme.rgba(0x141A24DB).cgColor)
        ctx.addPath(path); ctx.fillPath()
        ctx.setStrokeColor(MSnipUITheme.rgba(0xFFFFFF2E).cgColor)
        ctx.setLineWidth(1.0 / z)
        ctx.addPath(path); ctx.strokePath()
        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (text as NSString).draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + (h - textSz.height) * 0.5), withAttributes: attrs)
        NSGraphicsContext.current = prev
        ctx.restoreGState()
    }
}

/// 纯 GPU 硬件合成的四边暗化遮罩 + 四角圆角补片 + 自动吸附高亮框（零 CPU 全屏位图重绘、拖拽圆角选区无遮罩切换断层）
final class OverlayDimAndSnapView: NSView {
    private let dimTop = CALayer()
    private let dimBottom = CALayer()
    private let dimLeft = CALayer()
    private let dimRight = CALayer()
    private let dimCornerTL = CAShapeLayer()
    private let dimCornerTR = CAShapeLayer()
    private let dimCornerBL = CAShapeLayer()
    private let dimCornerBR = CAShapeLayer()
    private let snapBorder = CALayer()
    private var cachedCornerParams: (radius: CGFloat, box: CGFloat, scale: CGFloat)?

    private static let dimColor = MSnipUITheme.rgba(0x00000075).cgColor

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let root = layer else { return }
        root.isGeometryFlipped = true
        for l in [dimTop, dimBottom, dimLeft, dimRight] {
            l.backgroundColor = Self.dimColor
            l.isOpaque = false
            root.addSublayer(l)
        }
        for c in [dimCornerTL, dimCornerTR, dimCornerBL, dimCornerBR] {
            c.fillColor = Self.dimColor
            c.isOpaque = false
            c.isHidden = true
            root.addSublayer(c)
        }
        snapBorder.backgroundColor = nil
        snapBorder.borderWidth = 2.0
        snapBorder.isHidden = true
        root.addSublayer(snapBorder)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static func makeCornerSpandrelPath(corner: CGPoint, p1: CGPoint, p2: CGPoint, radius: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: corner)
        p.addLine(to: p1)
        p.addArc(tangent1End: corner, tangent2End: p2, radius: radius)
        p.closeSubpath()
        return p
    }

    private func hideCorners() {
        dimCornerTL.isHidden = true; dimCornerTR.isHidden = true
        dimCornerBL.isHidden = true; dimCornerBR.isHidden = true
    }

    private func updateCorners(in hl: CGRect, radius: CGFloat, scale s: CGFloat) {
        let r = radius > 0.5 ? min(radius, min(hl.width, hl.height) * 0.5) : 0
        guard r > 0.5 else { hideCorners(); return }
        let b = min(ceil(r * s) / s, min(hl.width, hl.height))
        let needsRebuild = cachedCornerParams.map {
            abs($0.radius - r) > 0.001 || abs($0.box - b) > 0.001 || abs($0.scale - s) > 0.001
        } ?? true
        if needsRebuild {
            cachedCornerParams = (r, b, s)
            for c in [dimCornerTL, dimCornerTR, dimCornerBL, dimCornerBR] { c.contentsScale = s }
            dimCornerTL.path = Self.makeCornerSpandrelPath(corner: .zero, p1: CGPoint(x: r, y: 0), p2: CGPoint(x: 0, y: r), radius: r)
            dimCornerTR.path = Self.makeCornerSpandrelPath(corner: CGPoint(x: b, y: 0), p1: CGPoint(x: b - r, y: 0), p2: CGPoint(x: b, y: r), radius: r)
            dimCornerBL.path = Self.makeCornerSpandrelPath(corner: CGPoint(x: 0, y: b), p1: CGPoint(x: r, y: b), p2: CGPoint(x: 0, y: b - r), radius: r)
            dimCornerBR.path = Self.makeCornerSpandrelPath(corner: CGPoint(x: b, y: b), p1: CGPoint(x: b - r, y: b), p2: CGPoint(x: b, y: b - r), radius: r)
        }
        dimCornerTL.frame = CGRect(x: hl.minX, y: hl.minY, width: b, height: b); dimCornerTL.isHidden = false
        dimCornerTR.frame = CGRect(x: hl.maxX - b, y: hl.minY, width: b, height: b); dimCornerTR.isHidden = false
        dimCornerBL.frame = CGRect(x: hl.minX, y: hl.maxY - b, width: b, height: b); dimCornerBL.isHidden = false
        dimCornerBR.frame = CGRect(x: hl.maxX - b, y: hl.maxY - b, width: b, height: b); dimCornerBR.isHidden = false
    }

    func update(highlightRect: CGRect?, showDim: Bool, cornerRadius: CGFloat = 0, showSnapBorder: Bool, borderColor: CGColor, scale: CGFloat = 2.0) {
        let w = bounds.width, h = bounds.height
        let s = max(1.0, scale)
        func snapPx(_ v: CGFloat) -> CGFloat { (v * s).rounded() / s }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let aligned: CGRect? = highlightRect.flatMap { raw in
            guard raw.width > 0, raw.height > 0 else { return nil }
            let clamped = raw.intersection(bounds)
            guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return nil }
            let x0 = snapPx(clamped.minX), y0 = snapPx(clamped.minY)
            let x1 = snapPx(clamped.maxX), y1 = snapPx(clamped.maxY)
            guard x1 > x0, y1 > y0 else { return nil }
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }

        if !showDim {
            dimTop.isHidden = true; dimBottom.isHidden = true
            dimLeft.isHidden = true; dimRight.isHidden = true
            hideCorners()
        } else if let hl = aligned {
            let topH = max(0, hl.minY), botH = max(0, h - hl.maxY)
            let leftW = max(0, hl.minX), rightW = max(0, w - hl.maxX)
            dimTop.isHidden = topH <= 0; dimTop.frame = CGRect(x: 0, y: 0, width: w, height: topH)
            dimBottom.isHidden = botH <= 0; dimBottom.frame = CGRect(x: 0, y: hl.maxY, width: w, height: botH)
            dimLeft.isHidden = leftW <= 0; dimLeft.frame = CGRect(x: 0, y: hl.minY, width: leftW, height: hl.height)
            dimRight.isHidden = rightW <= 0; dimRight.frame = CGRect(x: hl.maxX, y: hl.minY, width: rightW, height: hl.height)
            updateCorners(in: hl, radius: cornerRadius, scale: s)
        } else {
            dimTop.isHidden = false; dimTop.frame = bounds
            dimBottom.isHidden = true; dimLeft.isHidden = true; dimRight.isHidden = true
            hideCorners()
        }

        if showSnapBorder, let hl = aligned {
            snapBorder.isHidden = false
            snapBorder.borderColor = borderColor
            snapBorder.frame = hl.insetBy(dx: -0.5, dy: -0.5)
        } else {
            snapBorder.isHidden = true
        }
    }
}

/// 独立 GPU 缓存的快捷键提示卡（内容仅在模式切换时绘制一次，避让移动零 `blur: 22` 重绘）
final class OverlayShortcutTipsView: GlassOverlayBarView {
    private static let keycapKeyAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .bold),
        .foregroundColor: MSnipUITheme.inkPrimary
    ]
    private static let keycapDescAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
        .foregroundColor: MSnipUITheme.inkPrimary
    ]
    private static var textSizeCache: [String: CGSize] = [:]

    private var rows: [(key: String, desc: String)] = []
    private var hideKey: String = "H"
    private var maxKeyCapW: CGFloat = 0
    private var contentSignature: String = ""

    override var isFlipped: Bool { true }

    init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect, cornerRadius: 12)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.28
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -8)
        isHidden = true
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func cachedSize(_ str: String, isKey: Bool) -> CGSize {
        let token = isKey ? "K:\(str)" : "D:\(str)"
        if let hit = textSizeCache[token] { return hit }
        let sz = (str as NSString).size(withAttributes: isKey ? keycapKeyAttrs : keycapDescAttrs)
        textSizeCache[token] = sz
        return sz
    }

    func updateContentIfNeeded(signature: String, rows: () -> [(key: String, desc: String)], hideKey: String) -> CGSize {
        if signature == contentSignature, frame.width > 10, frame.height > 10 { return frame.size }
        self.contentSignature = signature
        self.rows = rows()
        self.hideKey = hideKey
        var maxCap: CGFloat = 0, maxDesc: CGFloat = 0
        for row in self.rows {
            maxCap = max(maxCap, max(26, ceil(Self.cachedSize(row.key, isKey: true).width + 16)))
            maxDesc = max(maxDesc, ceil(Self.cachedSize(row.desc, isKey: false).width))
        }
        self.maxKeyCapW = maxCap
        let sz = CGSize(width: max(224, ceil(36 + maxCap + 14 + maxDesc)), height: ceil(40 + CGFloat(self.rows.count) * 32 - 6 + 15))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        setFrameSize(sz)
        layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: sz), cornerWidth: 12, cornerHeight: 12, transform: nil)
        CATransaction.commit()
        needsDisplay = true
        return sz
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !rows.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        let useGlass = glassCompanion.sync(for: self)
        if !useGlass {
            ctx.drawRoundedRect(rect.insetBy(dx: 0.5, dy: 0.5), radius: 12, fill: MSnipUITheme.cardBg.cgColor, stroke: MSnipUITheme.borderStrong.cgColor)
        }

        let padX: CGFloat = 18
        let hdrH: CGFloat = 31
        GeekTheme.drawText(L("快捷键操作"), in: CGRect(x: padX, y: 0, width: rect.width * 0.5, height: hdrH), font: .systemFont(ofSize: 12.0, weight: .bold), color: MSnipUITheme.accent)
        GeekTheme.drawText(L("按 %@ 隐藏", hideKey), in: CGRect(x: padX, y: 0, width: rect.width - padX * 2, height: hdrH), font: .systemFont(ofSize: 11.0, weight: .medium), color: MSnipUITheme.inkMuted, align: .right)
        ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
        ctx.fill(CGRect(x: padX, y: 31, width: rect.width - padX * 2, height: 1))

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let capFill = useGlass
            ? (isDark ? MSnipUITheme.rgba(0xFFFFFF24) : MSnipUITheme.rgba(0x00000011))
            : MSnipUITheme.subtleFill
        let keySpineRightX = round(padX + maxKeyCapW), descLeftX = round(keySpineRightX + 14)
        for (idx, row) in rows.enumerated() {
            let rowTopY = round(41 + CGFloat(idx) * 32)
            let kSz = Self.cachedSize(row.key, isKey: true)
            let capW = max(26, ceil(kSz.width + 16))
            let capRect = CGRect(x: keySpineRightX - capW, y: rowTopY, width: capW, height: 24)
            ctx.drawRoundedRect(capRect.insetBy(dx: 0.5, dy: 0.5), radius: 5.5, fill: capFill.cgColor, stroke: MSnipUITheme.borderStrong.cgColor)
            GeekTheme.drawText(row.key, in: capRect.insetBy(dx: 4, dy: 0), font: .systemFont(ofSize: 12.5, weight: .bold), color: MSnipUITheme.inkPrimary, align: .center)
            GeekTheme.drawText(row.desc, in: CGRect(x: descLeftX, y: rowTopY, width: max(40, rect.width - descLeftX - padX), height: 24), font: .systemFont(ofSize: 13.5, weight: .medium), color: MSnipUITheme.inkPrimary)
        }
    }
}
