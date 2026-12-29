import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 长截图实时滚动拼接会话控制器：
/// 管理穿透取景框、实时预览栏（标出当前截到的位置）、底部非抢焦操作栏、`SCStream` 采样流与自动滚轮。
/// 从开始位置往上、往下滚都能拼接（双向拼接器）
@MainActor
final class LongShotSession {
    enum Outcome {
        case copied(CGImage, CGFloat)
        case quickSaved(CGImage, CGFloat)
        case saved(CGImage, CGFloat)
        case pinned(CGImage, CGFloat, CGPoint, NSScreen)
        case pinAndAnnotate(CGImage, CGFloat, CGPoint, NSScreen)
        case extractText(CGImage, CGFloat, NSScreen)
        case translateText(CGImage, CGFloat, NSScreen)
        case cancelled
    }

    var onComplete: ((Outcome) -> Void)?

    private(set) var stitcher = ScrollContextStitcher()
    var previewSize = (crossPx: 0, longPx: 0)
    private var previewTask: Task<Void, Never>?
    private var previewPending = false
    let sampler = RegionStreamSampler()
    let autoScroller = AutoScroller()
    /// 用户闲置时页面自己的变化（广告撑开、收到新消息）不写进长图
    let inputGate = LongShotInputGate()

    var borderPanel: NSPanel?
    var previewPanel: NSPanel?
    var controlPanel: NSPanel?
    var borderView: LongShotBorderView?
    var previewView: LongShotPreviewView?
    var controlView: LongShotControlBarView?
    /// 控制栏和采集计划在切轴时一起更新。拖动中读取界面方向，不等后台拼接锁。
    private(set) var captureAxis: ScrollStitchAxis = .vertical

    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var wheelMonitor: Any?
    /// 用户往长图一端外推的这一阵（atEnd：往下）：开头取的标记、开始与最近一次滚动的时间、累计滚动量（点）
    private final class EdgePush {
        let atEnd: Bool
        var mark: ScrollContextStitcher.EdgeMark
        let since: TimeInterval
        var last: TimeInterval
        private var amount: CGFloat = 0
        var afterMovement: CGFloat?
        var sufficient: Bool { mark.visual || amount >= 24 }
        /// 精确滚轮的点数与实际位移至少两次吻合，才用末步剩余的输入复核页端。
        /// 不用这个差额决定拼接位置。逐格滚轮、失步、折返时只认停住后的新输入。
        var remaining: CGFloat? = 0
        private var matches = 0
        var shortStep: Bool { matches >= 2 && (remaining ?? 0) >= 24 }

        func add(_ input: CGFloat, precise: Bool, now: TimeInterval) {
            // 已有画面响应，却没走满就又来了输入，可能是页面变速，不能把几次差额相加。
            if !precise || (afterMovement == 0 && remaining != 0) { remaining = nil }
            remaining? += input
            afterMovement? += input
            amount += input
            last = now
        }

        func moved(_ pixels: Int, scale: CGFloat) {
            afterMovement = atEnd == (pixels > 0) ? 0 : nil
            guard afterMovement != nil, let pending = remaining else { remaining = nil; return }
            let rest = pending - CGFloat(abs(pixels)) / scale
            if abs(rest) < 0.5 { matches += 1; remaining = 0 }
            else { remaining = rest > 0 ? rest : nil }
        }

        init(atEnd: Bool, mark: ScrollContextStitcher.EdgeMark, now: TimeInterval) {
            self.atEnd = atEnd
            self.mark = mark
            since = now
            last = now
        }
    }
    private var edgePush: EdgePush?
    /// 最近一次没取到标记（画面不在这一端附近）的方向与时间
    private var edgeMarkMissed: (atEnd: Bool, at: TimeInterval)?
    private var edgeCheckPending = false
    /// 刚往外推过就要导出：等这次判定有了结果再导出
    private var exportAfterEdge: (mode: ExportMode, deadline: TimeInterval)?
    private var waitingForOverlap = false
    /// 手动折返时总长不变，按实际视口位置决定再点自动时的方向。
    private var lastPosition: ScrollContextStitcher.Position?
    private var direction = ScrollAutoPilot.Direction()
    private var latestTotalPx = 0

    var targetScreen: NSScreen!
    var captureLocalRect: CGRect = .zero
    private var scrollWindow: CGRect?
    var scaleFactor: CGFloat = 2.0
    private var selectionImage: CGImage?
    private enum Phase { case capturing, exporting, finished }
    private var phase: Phase = .capturing

    init(snapshot: CGImage? = nil) {
        selectionImage = snapshot
    }

    func start(
        screen: NSScreen,
        selectionLocalTopLeft: CGRect,
        pinHint: String
    ) {
        self.targetScreen = screen
        self.scaleFactor = max(1.0, screen.backingScaleFactor)
        // 入口已经按屏幕边界和长截图最小尺寸校验。
        self.captureLocalRect = selectionLocalTopLeft

        setupPanels(pinHint: pinHint)
        borderPanel?.orderFrontRegardless()
        previewPanel?.orderFrontRegardless()
        controlPanel?.orderFrontRegardless()
        borderView?.beginEditing()
        setupInputMonitors()

        autoScroller.onStateChanged = { [weak self] running in
            guard let self else { return }
            self.controlView?.isAutoScrolling = running
            self.inputGate.setAutoScrolling(running)
            if running {
                self.lockSelection()
                self.clearScrollState()
            } else {
                self.direction.stopped(at: ProcessInfo.processInfo.systemUptime)
                if self.borderView?.statusStyle == .warning {
                    self.showStitchingStatus(self.stitcher.progress)
                }
            }
        }
        autoScroller.onPausedByCursorChanged = { [weak self] paused in
            guard let self, self.phase == .capturing else { return }
            if paused {
                self.setStatus(.warning, L("自动滚动已暂停 · 光标移回框内继续"))
            } else {
                self.showStitchingStatus(self.stitcher.progress)
            }
        }
        autoScroller.progress = { [weak self] in self?.latestTotalPx ?? 0 }
        autoScroller.onFinished = { [weak self] end in self?.autoScrollFinished(end) }

        startSampling(axis: .vertical)
    }

    /// 改选区和切轴都以新起点开始。拖动中只移动面板，放手后才重建一次采集流。
    func selectionChanged() {
        guard phase == .capturing, borderView?.editor != nil else { return }
        if borderPanel?.isVisible == true { OverlaySession.rememberLongShotSelection(captureLocalRect, on: targetScreen) }
        startSampling(axis: captureAxis)
    }

    func lockSelection() {
        guard let borderView, borderView.editor != nil else { return }
        borderView.endEditingSelection()
        selectionImage = nil
        previewView?.placeholderImage = nil
    }

    /// 拖动只裁首帧的视图，预览和尺寸立即跟随取景框，不逐次重启采集流。
    func previewSelection() {
        guard let view = previewView else { return }
        cancelPreview()
        view.preview = nil
        let scale = CGAffineTransform(scaleX: scaleFactor, y: scaleFactor)
        let image = selectionImage?.cropping(to: captureLocalRect.applying(scale))
        view.placeholderImage = image
        let size = (image?.width ?? 0, image?.height ?? 0)
        guard view.pixelSize != size else { return }
        view.pixelSize = size
        if let image { showReadySize(image.width, image.height) }
    }

    private func showReadySize(_ w: Int, _ h: Int) {
        setStatus(.ready, captureAxis == .horizontal
            ? L("横向长截图 · 在框内左右滚动 (%@ × %@)", w, h)
            : L("长截图 · 在框内上下滚动 (%@ × %@)", w, h))
    }

    private func startSampling(axis: ScrollStitchAxis) {
        let screen = targetScreen!, selection = captureLocalRect
        clearScrollState()
        latestTotalPx = 0; lastPosition = nil; direction = .init()
        captureAxis = axis
        controlView?.axis = axis
        controlView?.canUndoLast = false
        let scale = CGAffineTransform(scaleX: scaleFactor, y: scaleFactor)
        setStatus(.ready, axis == .horizontal
            ? L("横向长截图 · 在框内左右滑动页面拼接")
            : L("纵向长截图 · 在框内上下滚动拼接"))
        inputGate.begin()
        let live = borderPanel?.isVisible == true
        scrollWindow = live ? Self.windowFrame(containing: selection, screen: screen) : nil
        let plan = ScrollCapturePlan(selection: selection, within: scrollWindow ?? selection, scale: scaleFactor, axis: axis)
        stitcher = ScrollContextStitcher(capture: plan)
        let stitcherRef = stitcher, gateRef = inputGate
        let receive: @Sendable (CGImage) -> Void = { [weak self] frame in
            let step = stitcherRef.ingest(frame: frame, userScrolling: gateRef.userScrolling)
            guard step != .unchanged else { return }
            let progress = stitcherRef.progress
            Task { @MainActor [weak self] in
                guard let self, self.stitcher === stitcherRef, self.borderView?.drag == nil else { return }
                self.applyStitchResult(step, progress: progress)
            }
        }
        // 首帧、实时帧和完成操作在同一条串行队列上排队。立即滚动或完成时也保留起点。
        let first = selectionImage?.cropping(to: plan.captureRect.applying(scale))
        sampler.stop {
            if let first { receive(ImageTransform.detachedCopy(first)) }
        }
        guard live else { return }
        sampler.start(
            screen: screen,
            localTopLeftRect: plan.captureRect,
            fps: 36,
            losslessBGRA: true,
            onFrameBackground: receive,
            onError: { [weak self] msg in
                guard let self, self.stitcher === stitcherRef, self.phase == .capturing else { return }
                ToastHUD.show(message: msg)
                self.finish(.cancelled)
            }
        )
    }

    func pinCurrentIfPossible() -> Bool {
        finishWithExport(mode: .pin)
        return true
    }

    func cancel() { finish(.cancelled) }

    // MARK: - Actions & Stitch Updates

    private enum ExportMode { case copy, quickSave, save, pin, pinAndAnnotate, extractText, translateText }

    func handleControlAction(_ action: LongShotControlBarView.Action) {
        guard phase == .capturing else { return }
        switch action {
        case .toggleAutoScroll:
            guard exportAfterEdge == nil else { return }
            if autoScroller.isRunning { autoScroller.stop(); return }
            let primaryH = NSScreen.screens.first?.frame.height ?? targetScreen.frame.height
            let screenOriginQuartz = CGPoint(x: targetScreen.frame.minX, y: primaryH - targetScreen.frame.maxY)
            let targets = ScrollAutoPilot.targetPoints(selection: captureLocalRect, window: scrollWindow).map {
                CGPoint(x: screenOriginQuartz.x + $0.x, y: screenOriginQuartz.y + $0.y)
            }
            let scrollAreaLocal: CGRect = {
                guard let win = scrollWindow else { return captureLocalRect }
                if captureAxis == .vertical {
                    let top = min(captureLocalRect.minY, win.minY)
                    let bottom = max(captureLocalRect.maxY, win.maxY)
                    return CGRect(x: captureLocalRect.minX, y: top, width: captureLocalRect.width, height: bottom - top)
                }
                let left = min(captureLocalRect.minX, win.minX)
                let right = max(captureLocalRect.maxX, win.maxX)
                return CGRect(x: left, y: captureLocalRect.minY, width: right - left, height: captureLocalRect.height)
            }()
            let scrollAreaQuartz = CGRect(
                x: screenOriginQuartz.x + scrollAreaLocal.minX,
                y: screenOriginQuartz.y + scrollAreaLocal.minY,
                width: scrollAreaLocal.width,
                height: scrollAreaLocal.height
            )
            // 仅排除实际拦截鼠标事件的 controlPanel；previewPanel 已设 ignoresMouseEvents=true，滚轮可直接穿透
            let excludedQuartz: () -> [CGRect] = { [weak self] in
                guard let self, let panel = self.controlPanel, panel.isVisible else { return [] }
                let r = panel.frame
                return [CGRect(x: r.minX, y: primaryH - r.maxY, width: r.width, height: r.height)]
            }
            autoScroller.start(targetQuartzPoints: targets, scrollAreaQuartzRect: scrollAreaQuartz,
                               excludedQuartzRects: excludedQuartz,
                               windowPx: stitcher.viewportLengthPx, pxPerUnit: Double(scaleFactor), axis: captureAxis, towardEnd: direction.towardEnd) {
                // 只提示不调起系统授权框：系统框会和这条提示同时出现，还可能被拼进长图
                let message = InputEventAccess.shared.applicationReplaced || AXIsProcessTrusted()
                    ? L("自动滚动暂不可用，请手动滚动继续长截图")
                    : L("开启「辅助功能」后可用自动滚动，当前可直接手动滚轮")
                ToastHUD.show(message: message)
            }
            // 手动滚动时已在等画面重新对齐，本轮不会再收到首次失步通知。
            if waitingForOverlap { autoScroller.note(.lost) }
        case .toggleAxis:
            guard exportAfterEdge == nil else { return }
            autoScroller.stop()
            startSampling(axis: captureAxis == .vertical ? .horizontal : .vertical)
            layoutSelection()
        case .undoLast:
            performUndoLastAppend()
        case .annotate:      finishWithExport(mode: .pinAndAnnotate)
        case .extractText:   finishWithExport(mode: .extractText)
        case .translateText: finishWithExport(mode: .translateText)
        case .pin:           finishWithExport(mode: .pin)
        case .save:          finishWithExport(mode: .quickSave)
        case .saveAs:        finishWithExport(mode: .save)
        case .cancel:        finish(.cancelled)
        case .finishCopy:    finishWithExport(mode: .copy)
        }
    }

    private func performUndoLastAppend() {
        guard phase == .capturing, exportAfterEdge == nil else { return }
        autoScroller.stop()
        guard stitcher.undoLastAppend() else {
            ToastHUD.show(message: L("暂无可撤回的上一段拼接"))
            return
        }
        let sz = refreshCanvas()
        setStatus(.ready, L("已撤回上一段 · %@ × %@ px · 可继续滚动", sz.width, sz.height))
    }

    private func clearScrollState() {
        edgePush = nil; edgeMarkMissed = nil
        waitingForOverlap = false
    }

    /// 回弹和撤回都可能缩短画布，不一定会再收到一帧拼接结果。
    private func refreshCanvas() -> (width: Int, height: Int) {
        clearScrollState()
        cancelPreview()
        requestPreview()
        let progress = stitcher.progress
        lastPosition = progress.position
        updateSize(progress)
        return progress.size
    }

    private func updateSize(_ progress: ScrollContextStitcher.Progress) {
        previewView?.pixelSize = progress.size
        controlView?.canUndoLast = progress.canUndo
        latestTotalPx = progress.axis == .vertical ? progress.size.height : progress.size.width
    }

    private func cancelPreview() {
        previewTask?.cancel()
        previewTask = nil
        previewPending = false
    }

    /// 一次只渲染一张预览。绘制和节流期间的更新合并，停滚后仍能看到最后一帧。
    private func requestPreview() {
        previewPending = true
        guard previewTask == nil else { return }
        previewTask = Task { [weak self, stitcher] in
            while !Task.isCancelled, self?.previewPending == true, let size = self?.previewSize {
                self?.previewPending = false
                let preview = await Task.detached(priority: .userInitiated) {
                    stitcher.renderPreview(crossPx: size.crossPx, longPx: size.longPx)
                }.value
                if !Task.isCancelled, let preview { self?.previewView?.preview = preview }
                try? await Task.sleep(for: .milliseconds(60))
            }
            if !Task.isCancelled { self?.previewTask = nil }
        }
    }

    private func setStatus(_ style: LongShotBorderView.StatusStyle, _ text: String) {
        borderView?.statusStyle = style
        borderView?.statusText = text
        borderView?.setAccessibilityValue(text)
        previewView?.accent = LongShotBorderView.accent(for: style)
    }

    private func applyStitchResult(_ step: ScrollStitchStepResult, progress: ScrollContextStitcher.Progress) {
        guard phase == .capturing, step != .unchanged else { return }
        if !step.lostOverlap || !waitingForOverlap { requestPreview() }
        if step.lostOverlap {
            edgePush?.remaining = nil
            if !waitingForOverlap { autoScroller.note(.lost) }
            waitingForOverlap = true
            return
        }
        guard step != .refreshed else { return }
        let sz = progress.size, position = progress.position
        updateSize(progress)
        // 新段从零计数。跨段瞬间只报告重新锁定，分隔线与未知缺口不参与滚轮步长换算。
        var movement = 0
        if let position, let lastPosition, position.origin == lastPosition.origin { movement = position.top - lastPosition.top }
        if let position { lastPosition = position }
        defer { waitingForOverlap = position == nil }

        switch step {
        case .initialized(let w, let h):
            showReadySize(w, h)
        case .appended, .scrolledBackward:
            if movement != 0 || progress.canUndo { lockSelection() }
            let now = ProcessInfo.processInfo.systemUptime
            if step == .scrolledBackward, movement != 0, edgePush == nil, !autoScroller.isRunning,
               now - (edgeMarkMissed?.at ?? 0) >= 0.6, let mark = stitcher.reboundMark(atEnd: movement < 0) {
                edgePush = EdgePush(atEnd: movement < 0, mark: mark, now: now)
                scheduleEdgeCheck(after: 0.4)
            }
            if movement != 0 { edgePush?.moved(movement, scale: scaleFactor) }
            if autoScroller.isRunning {
                if position != nil {
                    autoScroller.note(waitingForOverlap ? .realigned : .moved, movementPx: movement, viewportPx: progress.viewport)
                } else {
                    // 只补到了中间的缺口，还没有跟上最外端。
                    autoScroller.note(.lost)
                }
            }
            if !autoScroller.isRunning { direction.moved(movement, at: now) }
            showStitchingStatus(progress)
        case .reachedHeightLimit:
            autoScroller.stop()
            setStatus(.finishedBottom, L("已达最大拼接长度 (%@ × %@ px)，请点击完成", sz.width, sz.height))
        default: break
        }
    }

    private func showStitchingStatus(_ progress: ScrollContextStitcher.Progress) {
        let sz = progress.size
        guard progress.canUndo || sz.height > 0 && latestTotalPx > 0 else {
            showReadySize(sz.width, sz.height)
            return
        }
        let tip = progress.hasFixedSidePanel
            ? L("正在拼接 · %@ × %@ px · 含非滚动区会重复，只框滚动区更干净", sz.width, sz.height)
            : L("正在拼接 · %@ × %@ px · ⌘Z 撤回 · ⌘↩ 完成", sz.width, sz.height)
        setStatus(.stitching, tip)
    }

    private func autoScrollFinished(_ end: ScrollAutoPilot.End) {
        guard phase == .capturing else { return }
        MSnipLog.info(.capture, "Auto-scroll finished: \(end.rawValue)")
        if end == .notScrolling {
            setStatus(.warning, L("当前方向未检测到滚动 · 可先手动轻滚确定方向"))
            return
        }
        guard end == .edge else { return }
        let towardEnd = direction.towardEnd
        if case .reached(let new) = stitcher.confirmEdge(atEnd: towardEnd) {
            edgeReached(atEnd: towardEnd, new: new)
        }
    }

    // MARK: - 滚到页顶 / 页底

    /// 页面到头时继续往外推，画面不再移动。每一阵滚动只在开头取一次标记：标记要等采集队列处理完手上那一帧，
    /// 触控板每秒上百个事件都去取会卡住主线程
    private func noteEdgePush(atEnd: Bool, amount: CGFloat, precise: Bool) {
        guard phase == .capturing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let p = edgePush, !p.mark.visual, p.atEnd == atEnd, now - p.last < 0.6 {
            p.add(amount, precise: precise, now: now)
            return
        }
        edgePush = nil
        if let miss = edgeMarkMissed, miss.atEnd == atEnd, now - miss.at < 0.2 { return }
        guard let mark = stitcher.edgeMark(atEnd: atEnd) else { edgeMarkMissed = (atEnd, now); return }
        edgeMarkMissed = nil
        edgePush = EdgePush(atEnd: atEnd, mark: mark, now: now)
        edgePush?.add(amount, precise: precise, now: now)
        scheduleEdgeCheck(after: 0.4)
    }

    private func scheduleEdgeCheck(after delay: TimeInterval) {
        guard !edgeCheckPending else { return }
        edgeCheckPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.edgeCheckPending = false
            self.checkEdgePush(at: ProcessInfo.processInfo.systemUptime)
        }
    }

    /// 惯性滚动末尾只有零星小量，累计不到 24 点不算。第一下之后至少等 0.35 秒，采集帧要在这段时间里送到；
    /// 回弹的画面要等它弹回原处，最多等到最后一次滚动后 1.5 秒
    private func checkEdgePush(at now: TimeInterval) {
        guard phase == .capturing else { return }
        guard let p = edgePush else { exportIfDeferred(); return }
        if now >= min(exportAfterEdge?.deadline ?? .infinity, p.last + 1.5) { edgePush = nil; exportIfDeferred(); return }
        guard p.sufficient else {
            if now - p.last >= 0.6 { edgePush = nil; exportIfDeferred() } else { scheduleEdgeCheck(after: 0.15) }
            return
        }
        guard now - p.since >= 0.35 else { scheduleEdgeCheck(after: 0.37 - (now - p.since)); return }
        // 同一阵滚动从页中直达末端时，原标记可能已因接长或重拼失效。
        // 末步没走满时多等一会儿，让平滑滚动和采集队列追上。回弹不在过冲位置重取标记。
        if let rest = p.afterMovement, rest >= 24 || p.shortStep {
            let wait = (rest >= 24 ? 0.1 : 0.35) - (now - p.last)
            if wait > 0 { scheduleEdgeCheck(after: wait); return }
            if let mark = stitcher.edgeMark(atEnd: p.atEnd) {
                p.mark = mark
                p.afterMovement = nil
                p.remaining = nil
            }
        }
        switch stitcher.checkEdge(p.mark) {
        case .waiting:
            scheduleEdgeCheck(after: 0.15)
            return
        case .reached(let new):
            edgePush = nil
            if new { edgeReached(atEnd: p.atEnd, new: true) }
        case .stale:
            // 画面已滚离旧标记时，等这一阵输入结束再丢掉已核准的滚轮比例。
            let quiet = exportAfterEdge == nil && p.remaining != nil ? 0.6 : 0.2
            if now - p.last < quiet { scheduleEdgeCheck(after: 0.15); return }
            edgePush = nil
        }
        exportIfDeferred()
    }

    private func exportIfDeferred() {
        guard let pending = exportAfterEdge else { return }
        exportAfterEdge = nil
        finishWithExport(mode: pending.mode)
    }

    private func edgeReached(atEnd: Bool, new: Bool) {
        if new { MSnipLog.info(.capture, "Long screenshot reached page edge, axis=\(stitcher.axis.rawValue), end=\(atEnd)") }
        let sz = refreshCanvas()
        direction = .init(towardEnd: atEnd)
        if stitcher.axis == .horizontal {
            setStatus(.finishedBottom, atEnd
                ? L("✓ 已滚动到最右侧 · %@ × %@ px", sz.width, sz.height)
                : L("✓ 已滚动到最左侧 · %@ × %@ px", sz.width, sz.height))
            return
        }
        setStatus(.finishedBottom, atEnd
            ? L("✓ 已滚动到底部 · %@ × %@ px", sz.width, sz.height)
            : L("✓ 已滚动到顶部 · %@ × %@ px", sz.width, sz.height))
    }

    // 框内首个同轴滚轮锁定范围。面板边缘与穿透到目标应用的事件走同一路径。
    func handleWheel(_ event: NSEvent) {
        guard phase == .capturing, borderView?.drag == nil, !AutoScroller.isSynthetic(event),
              event.scrollingDeltaY != 0 || event.scrollingDeltaX != 0 else { return }
        inputGate.noteWheel()
        if autoScroller.isRunning {
            // 用户的第一下真实滚动就交还控制权，此前手势的惯性尾巴不算操作。
            guard event.momentumPhase.isEmpty else { return }
            autoScroller.stop(restoreCursor: false)
        }
        let delta = captureAxis == .horizontal ? event.scrollingDeltaX : event.scrollingDeltaY
        let point = event.cgEvent?.unflippedLocation ?? NSEvent.mouseLocation
        let local = CGPoint(x: point.x - targetScreen.frame.minX, y: targetScreen.frame.maxY - point.y)
        guard delta != 0, (scrollWindow ?? captureLocalRect).contains(local) else { return }
        lockSelection()
        if event.momentumPhase.isEmpty {
            direction.wheel(towardEnd: delta < 0, at: ProcessInfo.processInfo.systemUptime)
        }
        let precise = event.hasPreciseScrollingDeltas
        noteEdgePush(atEnd: delta < 0, amount: abs(delta) * (precise ? 1 : 40), precise: precise)
    }

    private func setupInputMonitors() {
        wheelMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] ev in
            self?.handleWheel(ev)
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            _ = self?.handleKey(ev, local: false)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            self?.handleKey(ev, local: true) == true ? nil : ev
        }
    }

    private func handleKey(_ event: NSEvent, local: Bool) -> Bool {
        if event.keyCode == 53 { cancel(); return true }
        let command = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
        if (local || command) && (event.keyCode == 36 || event.keyCode == 76) {
            finishWithExport(mode: .copy)
        } else if command && event.charactersIgnoringModifiers?.lowercased() == "z" {
            performUndoLastAppend()
        } else { return false }
        return true
    }

    private func finishWithExport(mode: ExportMode) {
        guard phase == .capturing, exportAfterEdge == nil else { return }
        // 鼠标尚未松开就按完成快捷键，也要按眼前的选区导出。
        if let drag = borderView?.drag, drag.rect != captureLocalRect { selectionChanged() }
        if let p = edgePush, p.sufficient {
            // 至多再等 0.8 秒，否则刚推到页端就按完成，这一端来不及补上框外的行
            exportAfterEdge = (mode, ProcessInfo.processInfo.systemUptime + 0.8)
            scheduleEdgeCheck(after: 0.05)
            return
        }
        phase = .exporting
        lockSelection()
        cancelPreview()
        autoScroller.stop()
        FloatingTooltipHUD.hideAll()
        borderPanel?.orderOut(nil); previewPanel?.orderOut(nil); controlPanel?.orderOut(nil)
        previewView?.preview = nil; previewView?.placeholderImage = nil
        sampler.stop { [weak self, stitcher] in
            let image = stitcher.finishAndRender()
            Task { @MainActor [weak self] in self?.deliverExport(image, mode: mode) }
        }
    }

    private func deliverExport(_ image: CGImage?, mode: ExportMode) {
        guard phase == .exporting else { return }
        guard let finalImg = image else {
            finish(.cancelled)
            return
        }
        switch mode {
        case .copy:           finish(.copied(finalImg, scaleFactor))
        case .quickSave:      finish(.quickSaved(finalImg, scaleFactor))
        case .save:           finish(.saved(finalImg, scaleFactor))
        case .pin:            finish(.pinned(finalImg, scaleFactor, captureLocalRect.origin, targetScreen))
        case .pinAndAnnotate: finish(.pinAndAnnotate(finalImg, scaleFactor, captureLocalRect.origin, targetScreen))
        case .extractText:    finish(.extractText(finalImg, scaleFactor, targetScreen))
        case .translateText:  finish(.translateText(finalImg, scaleFactor, targetScreen))
        }
    }

    private func finish(_ outcome: Outcome) {
        guard phase != .finished else { return }
        phase = .finished
        lockSelection()
        cancelPreview()
        FloatingTooltipHUD.hideAll()
        autoScroller.stop()
        sampler.stop()
        if let gm = globalKeyMonitor { NSEvent.removeMonitor(gm); globalKeyMonitor = nil }
        if let lm = localKeyMonitor { NSEvent.removeMonitor(lm); localKeyMonitor = nil }
        if let wm = wheelMonitor { NSEvent.removeMonitor(wm); wheelMonitor = nil }
        edgePush = nil; exportAfterEdge = nil

        borderPanel?.orderOut(nil); previewPanel?.orderOut(nil); controlPanel?.orderOut(nil)
        borderPanel = nil; previewPanel = nil; controlPanel = nil
        borderView = nil; previewView = nil; controlView = nil; selectionImage = nil
        MemoryRelief.schedule()
        onComplete?(outcome)
    }

    /// 取景、手动滚轮与自动落点共用选区所在的最前窗口。跨窗时只用选区。
    private static func windowFrame(containing sel: CGRect, screen: NSScreen) -> CGRect? {
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let originY = primaryH - screen.frame.maxY
        let center = CGPoint(x: screen.frame.minX + sel.midX, y: originY + sel.midY)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == NSWindow.Level.normal.rawValue || layer == NSWindow.Level.floating.rawValue,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(center) else { continue }
            let local = bounds.offsetBy(dx: -screen.frame.minX, dy: -originY)
                .intersection(CGRect(origin: .zero, size: screen.frame.size))
            return ScrollContextGeometry.fits(sel, in: local) ? local : nil
        }
        return nil
    }
}

#if DEBUG
extension LongShotSession {
    /// 经过实际的滚轮判定、延迟完成和采集队列，离屏检查一次手势从中间一直滚到页端。
    /// 不向系统发滚轮，也不写剪贴板。
    static func auditEdgeExport() -> [String] {
        let w = 128, h = 600
        guard let ctx = CGContext(data: nil, width: w, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return ["Missing page edge fixture"] }
        for y in 0..<1000 {
            for x in stride(from: 0, to: w, by: 8) {
                let v = UInt8(truncatingIfNeeded: (y * 19 + x / 3) ^ ((x * y + y * y) >> 4))
                ctx.setFillColor(gray: CGFloat(v) / 255, alpha: 1)
                ctx.fill(CGRect(x: x, y: y, width: 8, height: 1))
            }
        }
        guard let page = ctx.makeImage() else { return ["Missing edge image"] }
        let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: 240, width: w, height: 120),
                                     within: CGRect(x: 0, y: 0, width: w, height: h), scale: 1)
        let middle = LongShotSession(), end = LongShotSession(), partial = LongShotSession()
        let upward = LongShotSession(), scaled = LongShotSession(), slower = LongShotSession(), lines = LongShotSession()
        let sessions = [middle, end, partial, upward, scaled, slower, lines]
        middle.previewView = LongShotPreviewView(frame: .zero)
        middle.previewSize = (64, 320)
        var results = [Int](repeating: 0, count: sessions.count)
        for (index, session) in sessions.enumerated() {
            session.stitcher = ScrollContextStitcher(capture: plan)
            session.onComplete = { if case .copied(let image, _) = $0 { results[index] = image.height } }
            let atEnd = session !== upward
            // Retina 上连续输入 45 点，末步只剩 40 px，滚到页端就松手。非等速页面不可凭差额判定。
            let fullStep = session === end || session === middle
            let offsets: [Int]
            if fullStep { offsets = [0, 80, 160, 240, 320, 400] }
            else if session === slower { offsets = [0, 90, 180, 240, 300, 360] }
            else { offsets = [0, 90, 180, 270, 360, 400] }
            for offset in offsets {
                let y = atEnd ? offset : 400 - offset
                guard let frame = page.cropping(to: CGRect(x: 0, y: y, width: w, height: h)) else { return ["Invalid edge frame"] }
                let step = session.stitcher.ingest(frame: frame)
                session.applyStitchResult(step, progress: session.stitcher.progress)
                if offset == 270 && session === partial {
                    // 已经滚过起点的回弹范围。两次输入之间旧标记会失效，但仍属同一阵滚动。
                    session.checkEdgePush(at: ProcessInfo.processInfo.systemUptime + 0.44)
                }
                if offset != offsets.last || session === end {
                    session.noteEdgePush(atEnd: atEnd, amount: fullStep ? 40 : (session === scaled ? 60 : 45), precise: session !== lines)
                }
            }
            if session === middle {
                // 快速结束一阵滚动后不再送帧，预览也必须追到最后的画布位置。
                let deadline = Date().addingTimeInterval(1)
                while middle.previewView?.preview?.totalLengthPx != 520 && Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                guard middle.previewView?.preview?.viewStartPx == 400 else { return ["Long screenshot preview missed last frame"] }
            }
            session.handleControlAction(.finishCopy)
        }
        let deadline = Date().addingTimeInterval(2)
        while results.contains(0) && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return results == [520, 760, 760, 760, 520, 480, 520] ? [] : ["Long screenshot middle/end delivery mismatch \(results)"]
    }
}
#endif
