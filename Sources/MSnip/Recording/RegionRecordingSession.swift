import AppKit
import Carbon
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import MSnipCore
import QuartzCore
import UniformTypeIdentifiers

/// 选区动图 / 视频录制会话控制器（复用镂空鼠标穿透取景框与 `SCStream` 局部采样流）
@MainActor
final class RegionRecordingSession {
    enum Outcome {
        case copiedFile(URL, RecordingFormat)
        case savedFile(URL, RecordingFormat, String)
        case cancelled
    }

    var onFormatChanged: ((RecordingFormat) -> Void)?
    var onHUDPrefChanged: ((Bool) -> Void)?
    var onMicPrefChanged: ((Bool) -> Void)?
    var onSnapshotCopy: ((CGImage, CGFloat) -> Void)?
    var onSnapshotPin: ((CGImage, CGFloat, NSScreen?) -> Void)?
    var onCaptureStopped: (() -> Void)?
    var onComplete: ((Outcome) -> Void)?

    var borderWindow: NSPanel?
    var adjustPanel: RecordingDrawPanel?
    var drawWindow: RecordingDrawPanel?
    var controlWindow: NSPanel?
    var annotationBarWindow: NSPanel?
    var trimController: RecordingTrimWindowController?
    var frameAdjustView: RecordingFrameAdjustView?
    var isAdjustingFrame = false
    var adjustStartLocalRect: CGRect = .zero
    let borderView = LongShotBorderView()
    let drawOverlayView = RecordingDrawOverlayView()
    let controlBar = RecordingControlBarView()
    let annotationBar = RecordingAnnotationBarView()
    let streamSampler = RegionStreamSampler()
    let microphoneCapture = MicrophoneCapture()
    let overlayCompositor = RecordingOverlayCompositor(isEnabled: true)
    var recordingOptions = RecordingOptions()

    var encoder: MediaClipEncoder?
    var initialFrame: CGImage?
    var targetScreen: NSScreen?
    var localCaptureRect: CGRect = .zero
    var saveDirHint: String?

    var countdownTimer: Timer?
    var countdownRemaining: Int = 0
    var countdownStartedAt: TimeInterval = 0
    var tickTimer: Timer?
    var localKeyMonitor: Any?
    var globalKeyMonitor: Any?
    var globalMouseMonitor: Any?
    var accumulatedActiveTime: TimeInterval = 0
    var segmentStartMediaTime: TimeInterval?
    var paused = false
    var closed = false

    private var clockBox: RecordingClockBox?

    func start(
        screen: NSScreen,
        selectionLocalTopLeft: CGRect,
        initialCroppedFrame: CGImage?,
        defaultFormat: RecordingFormat,
        interactionHUD: Bool = true,
        recordingOptions: RecordingOptions = RecordingOptions(),
        initialSaveDirectory: String?,
        autoStartCountdown: Bool = false
    ) {
        self.targetScreen = screen
        self.localCaptureRect = selectionLocalTopLeft
        self.initialFrame = initialCroppedFrame
        self.recordingOptions = recordingOptions
        self.saveDirHint = initialSaveDirectory

        controlBar.format = defaultFormat
        controlBar.microphoneEnabled = recordingOptions.captureMicrophone
        controlBar.interactionHUDEnabled = interactionHUD
        overlayCompositor.isEnabled = interactionHUD
        overlayCompositor.setLogicalSize(selectionLocalTopLeft.size)
        borderView.statusStyle = .ready
        borderView.statusText = L("选区录屏就绪 · 选择 GIF/MP4 后点击开始录制")

        let screenRect = Self.toAppKitScreenRect(localTopLeft: selectionLocalTopLeft, on: screen)
        borderView.pinPillInsideTop = (screenRect.maxY + LongShotBorderView.topBadgeSpace > screen.visibleFrame.maxY)
        let bFrame = NSRect(
            x: screenRect.minX - LongShotBorderView.sidePad,
            y: screenRect.minY - LongShotBorderView.sidePad,
            width: screenRect.width + LongShotBorderView.sidePad * 2,
            height: screenRect.height + LongShotBorderView.sidePad + LongShotBorderView.topBadgeSpace
        )
        let bWin = Self.makePanel(frame: bFrame, ignoresMouse: true, contentView: borderView)
        let dWin = Self.makeDrawPanel(frame: screenRect, contentView: drawOverlayView)
        controlBar.isHostedOverGlassBackdrop = true
        annotationBar.isHostedOverGlassBackdrop = true
        let wrapGlass: (NSView, CGFloat, CGFloat) -> MSnipGlassPanelHostView = { bar, pad, r in
            MSnipGlassPanelHostView(frame: bar.frame, content: bar, cardRectProvider: { [weak bar] in (bar?.bounds ?? .zero).insetBy(dx: pad, dy: pad) }, radiusProvider: { r })
        }
        let cWin = Self.makePanel(frame: controlBar.frame, ignoresMouse: false, aboveCanvas: true, contentView: wrapGlass(controlBar, RecordingControlBarView.shadowPad, 12.0))
        let aWin = Self.makePanel(frame: annotationBar.frame, ignoresMouse: false, aboveCanvas: true, contentView: wrapGlass(annotationBar, RecordingAnnotationBarView.shadowPad, 11.0))
        self.borderWindow = bWin; self.drawWindow = dWin; self.controlWindow = cWin; self.annotationBarWindow = aWin
        setupDrawOverlayCallbacks()
        repositionControlWindow(around: screenRect, on: screen)
        controlBar.onAction = { [weak self] act in self?.handleBarAction(act) }
        installKeyMonitors()
        if autoStartCountdown { startCountdownThenRecord() }
        else { enterPreRecordAdjustMode() }
        bWin.orderFrontRegardless(); dWin.orderFrontRegardless(); cWin.orderFrontRegardless()
    }

    private func handleBarAction(_ action: RecordingControlBarView.Action) {
        switch action {
        case .selectFormat(let fmt):
            guard !controlBar.isRecording else { return }
            controlBar.format = fmt
            onFormatChanged?(fmt)
            if let scr = targetScreen {
                repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: scr), on: scr)
            }
        case .toggleMicrophone: toggleMicrophonePref()
        case .pauseToAdjust:    enterPreRecordAdjustMode()
        case .toggleInteractionHUD:
            let next = !controlBar.interactionHUDEnabled
            controlBar.interactionHUDEnabled = next; overlayCompositor.isEnabled = next; onHUDPrefChanged?(next)
            if let scr = targetScreen { repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: scr), on: scr) }
        case .toggleDrawing:  toggleLiveDrawingMode()
        case .clearDrawings:  drawOverlayView.clearAll(notify: true)
        case .startRecording: if countdownTimer != nil { skipCountdownAndRecord() } else { startCountdownThenRecord() }
        case .togglePause:    togglePause()
        case .finishTrim:     finalizeRecording(saveMode: .trim)
        case .finishCopy:     finalizeRecording(saveMode: .copy)
        case .finishSave:     finalizeRecording(saveMode: .quickSave)
        case .finishSaveAs:   finalizeRecording(saveMode: .saveAs)
        case .cancel:         cancel()
        }
    }

    func beginStreamRecording() {
        guard !controlBar.isRecording, let screen = targetScreen else { return }
        exitPreRecordAdjustMode()
        countdownTimer?.invalidate(); countdownTimer = nil
        borderView.countdownNumber = nil
        controlBar.countdownNumber = nil
        let fmt = controlBar.format
        var activeOptions = recordingOptions
        let wantMic = (fmt == .mp4 && recordingOptions.captureMicrophone && MicrophoneCapture.isAuthorized)
        activeOptions.captureMicrophone = wantMic
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("PeeklyClips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Self.pruneStaleTempClips(in: dir)
        let stamp = Int(Date().timeIntervalSince1970 * 1000)
        let outURL = dir.appendingPathComponent("Peekly-\(stamp).\(fmt.rawValue)")

        let scale = max(1.0, screen.backingScaleFactor)
        let mp4Size = activeOptions.mp4Resolution.scaledEvenSize(
            width: max(64, Int((localCaptureRect.width * scale).rounded())),
            height: max(64, Int((localCaptureRect.height * scale).rounded()))
        )
        let resolvedMP4FPS = activeOptions.mp4FPSMode.resolveFPS(
            displayMaxFPS: screen.maximumFramesPerSecond, outputWidth: mp4Size.width, outputHeight: mp4Size.height
        )
        let enc = MediaClipEncoder(format: fmt, outputURL: outURL, options: activeOptions, targetMP4FPS: resolvedMP4FPS)
        MSnipLog.info(.recording, "Recording start \(fmt.rawValue) \(Int(localCaptureRect.width))×\(Int(localCaptureRect.height))pt @\(Int(scale))x fps=\(fmt == .mp4 ? resolvedMP4FPS : activeOptions.clampedGifFPS) audio=\(fmt == .mp4 && activeOptions.captureSystemAudio) mic=\(wantMic)")
        self.encoder = enc; self.accumulatedActiveTime = 0; self.paused = false
        let now = CACurrentMediaTime(); self.segmentStartMediaTime = now

        controlBar.isRecording = true; controlBar.isPaused = false; controlBar.elapsedSeconds = 0
        borderView.statusStyle = .recording
        let fpsTag = fmt == .mp4 ? " \(resolvedMP4FPS)fps" : " \(activeOptions.clampedGifFPS)fps"
        borderView.statusText = L("正在录制 %@%@ · 框内可直接点击操作", fmt.badgeTitle, fpsTag)
        repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: screen), on: screen)

        let clock = RecordingClockBox(offset: accumulatedActiveTime, segStart: now)
        self.clockBox = clock

        let compositor = self.overlayCompositor
        var mp4FrameCallback: (@Sendable (CVPixelBuffer) -> Void)?
        if fmt == .mp4 {
            mp4FrameCallback = { pb in
                guard let virtualTime = clock.sampleTimeIfActive(marksVideoFrame: true) else { return }
                enc.appendCapturedPixelBuffer(pb, at: virtualTime, compositor: compositor)
            }
        }
        let wantAudio = (fmt == .mp4 && activeOptions.captureSystemAudio)
        var audioCB: (@Sendable (CMSampleBuffer) -> Void)?
        if wantAudio {
            audioCB = { sb in
                guard let virtualTime = clock.sampleTimeIfActive(marksVideoFrame: false) else { return }
                enc.appendAudioSampleBuffer(sb, at: virtualTime)
            }
        }
        if wantMic {
            _ = microphoneCapture.start { sb in
                guard let virtualTime = clock.sampleTimeIfActive(marksVideoFrame: false) else { return }
                enc.appendMicrophoneSampleBuffer(sb, at: virtualTime)
            }
        }
        streamSampler.start(
            screen: screen,
            localTopLeftRect: localCaptureRect,
            fps: fmt == .gif ? activeOptions.clampedGifFPS : resolvedMP4FPS,
            showsCursor: activeOptions.showsCursor,
            maxLongSide: fmt == .mp4 ? activeOptions.mp4Resolution.maxLongSide : nil,
            capturesAudio: wantAudio,
            onFrameBackground: { frame in
                guard let virtualTime = clock.sampleTimeIfActive(marksVideoFrame: true) else { return }
                enc.appendFrame(compositor.compositeIfNeeded(onto: frame, at: virtualTime), at: virtualTime)
            },
            onPixelBufferBackground: mp4FrameCallback,
            onAudioSampleBackground: audioCB,
            onError: { [weak self] msg in
                MSnipLog.error(.recording, "Recording aborted by capture error")
                ToastHUD.show(message: msg)
                self?.cancel()
            }
        )

        guard !closed else { return }
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }
        }
    }

    func currentActiveDuration() -> TimeInterval {
        if paused { return accumulatedActiveTime }
        let seg = segmentStartMediaTime.map { max(0, CACurrentMediaTime() - $0) } ?? 0
        return accumulatedActiveTime + seg
    }

    func togglePause() {
        guard controlBar.isRecording, !controlBar.isEncoding else { return }
        if !paused {
            accumulatedActiveTime = currentActiveDuration()
            segmentStartMediaTime = nil
            paused = true
            clockBox?.pause(accumulated: accumulatedActiveTime)
            controlBar.isPaused = true
            borderView.statusStyle = .warning
            borderView.statusText = L("录制已暂停 · 点击继续或完成导出")
        } else {
            let now = CACurrentMediaTime()
            segmentStartMediaTime = now
            paused = false
            clockBox?.resume(at: now)
            controlBar.isPaused = false
            borderView.statusStyle = .recording
            if controlBar.isDrawingActive {
                refreshDrawingStatusTextIfActive()
            } else {
                borderView.statusText = L("正在录制 %@ · 框内可直接点击操作", controlBar.format.badgeTitle)
            }
        }
    }

    enum RecordingSaveMode: String { case copy, quickSave, saveAs, trim }

    private func onTick() {
        let dur = currentActiveDuration()
        controlBar.elapsedSeconds = dur
        if !paused, overlayCompositor.pollTransientHUD(at: dur) {
            clockBox?.markOverlayDirty()
            requestOverlayReplay()
        }
        if dur >= controlBar.format.maxDurationSeconds {
            finalizeRecording(saveMode: .copy)
        }
    }

    func finalizeRecording(saveMode: RecordingSaveMode) {
        guard let enc = encoder, !controlBar.isEncoding else { return }
        drawOverlayView.prepareForExitDrawingMode()
        if controlBar.isDrawingActive {
            controlBar.isDrawingActive = false
            drawOverlayView.keepPanelKeyWhenIdle = false
            drawWindow?.ignoresMouseEvents = true
            drawWindow?.allowKey = false
            drawWindow?.resignKey()
            annotationBarWindow?.orderOut(nil)
        }
        let finalDur = max(0.15, currentActiveDuration())
        let flushOverlay = clockBox?.takeNeedsFinalFlush() ?? false
        if flushOverlay { enc.allowImmediateNextFrame() }
        tickTimer?.invalidate(); tickTimer = nil
        controlBar.isEncoding = true
        borderView.statusStyle = .stitching
        borderView.statusText = L("正在封装 %@…", controlBar.format.badgeTitle)

        let fallback = initialFrame
        let fmt = controlBar.format
        microphoneCapture.stop()
        streamSampler.stop(replayLastFrame: flushOverlay) { [weak self] in
            Task { @MainActor [weak self] in
                if enc.capturedFrameCount == 0, let fallback {
                    enc.appendFrame(fallback, at: 0.0)
                }
                let url = await enc.finish(finalTimestamp: finalDur)
                let stats = enc.mp4FrameStatistics
                let counts = fmt == .mp4 ? "received=\(stats.received) written=\(stats.written) backpressure=\(stats.backpressureDrops) failed=\(stats.failures)" : "frames=\(enc.capturedFrameCount)"
                MSnipLog.info(.recording, "Recording finish \(fmt.rawValue) duration=\(String(format: "%.1f", finalDur))s \(counts) mode=\(saveMode.rawValue)")
                guard let self, !self.closed else { return }
                guard let url else {
                    MSnipLog.error(.recording, "Recording produced no output file (\(fmt.rawValue), frames=\(enc.capturedFrameCount))")
                    ToastHUD.show(message: L("录制时间过短或未采集到有效画面"))
                    self.finishSession(.cancelled)
                    return
                }
                switch saveMode {
                case .trim:      self.presentTrimSheet(videoURL: url, format: fmt); return
                case .quickSave: if let s = self.quickSaveMedia(tempURL: url, format: fmt) { self.finishSession(.savedFile(s.url, fmt, s.dir)); return }
                case .saveAs:    if let s = self.promptSaveMedia(tempURL: url, format: fmt) { self.finishSession(.savedFile(s.url, fmt, s.dir)); return }
                case .copy:      break
                }
                ClipboardAndSave.copyMediaFileToClipboard(fileURL: url)
                self.finishSession(.copiedFile(url, fmt))
            }
        }
    }

    func cancel() {
        encoder?.cancel()
        encoder = nil
        finishSession(.cancelled)
    }

    var isShowingTrimWindow: Bool { trimController != nil }

    @discardableResult
    func focusTrimWindowIfNeeded() -> Bool {
        guard let trimmer = trimController else { return false }
        trimmer.bringToFront()
        return true
    }

    func finishActiveRecordingFromMenu() {
        if focusTrimWindowIfNeeded() { return }
        if controlBar.isRecording {
            finalizeRecording(saveMode: .copy)
        } else {
            cancel()
        }
    }
}

// MARK: - 录屏事件监听、帧同步与状态封装

/// 选区录制会话的倒计时驱动、窗口布局、全局点击/快捷键回显监听、保存面板与跨线程状态原子盒扩展
extension RegionRecordingSession {
    func startCountdownThenRecord() {
        guard !controlBar.isRecording, countdownTimer == nil, let screen = targetScreen else { return }
        exitPreRecordAdjustMode()
        countdownRemaining = 3
        countdownStartedAt = CACurrentMediaTime()
        borderView.countdownFormatBadge = controlBar.format.badgeTitle
        borderView.countdownProgress = 1.0
        applyCountdownDisplay(3, on: screen)
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advanceCountdown() }
        }
    }

    func skipCountdownAndRecord() {
        countdownTimer?.invalidate(); countdownTimer = nil
        countdownRemaining = 0
        borderView.countdownNumber = nil
        borderView.countdownProgress = 1.0
        controlBar.countdownNumber = nil
        beginStreamRecording()
    }

    private func advanceCountdown() {
        guard !closed, let screen = targetScreen else { return }
        let totalDur: TimeInterval = 2.55
        let elapsed = max(0, CACurrentMediaTime() - countdownStartedAt)
        let remain = totalDur - elapsed
        if remain <= 0 { skipCountdownAndRecord(); return }
        borderView.countdownProgress = CGFloat(remain / totalDur)
        let sec = min(3, max(1, Int(ceil(remain / 0.85))))
        if sec != countdownRemaining {
            countdownRemaining = sec
            applyCountdownDisplay(sec, on: screen)
        }
    }

    private func applyCountdownDisplay(_ n: Int, on screen: NSScreen) {
        borderView.countdownNumber = n
        borderView.statusStyle = .warning
        borderView.statusText = L("即将录制 %@ · %@ 秒后开始（↩ 立即开始 · Esc 取消）", controlBar.format.badgeTitle, n)
        controlBar.countdownNumber = n
        repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: screen), on: screen)
    }

    func finishSession(_ outcome: Outcome) {
        guard !closed else { return }
        closed = true
        countdownTimer?.invalidate(); countdownTimer = nil
        tickTimer?.invalidate(); tickTimer = nil
        exitPreRecordAdjustMode()
        microphoneCapture.stop()
        streamSampler.stop()
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let g = globalKeyMonitor { NSEvent.removeMonitor(g); globalKeyMonitor = nil }
        if let gm = globalMouseMonitor { NSEvent.removeMonitor(gm); globalMouseMonitor = nil }
        FloatingTooltipHUD.hideAll()
        borderWindow?.orderOut(nil); borderWindow = nil
        drawWindow?.orderOut(nil); drawWindow = nil
        controlWindow?.orderOut(nil); controlWindow = nil
        annotationBarWindow?.orderOut(nil); annotationBarWindow = nil
        drawOverlayView.resetSession()
        trimController?.cancelAndClose()
        trimController = nil
        initialFrame = nil
        MemoryRelief.schedule()
        onComplete?(outcome)
    }

    private func requestOverlayReplay() {
        guard controlBar.isRecording, !controlBar.isEncoding, !paused else { return }
        let minAge = controlBar.format == .gif ? max(0.055, 1.0 / Double(recordingOptions.clampedGifFPS)) : 1.0 / 32.0
        streamSampler.requestReplay(minAge: minAge)
    }

    func setupDrawOverlayCallbacks() {
        drawOverlayView.timeProvider = { [weak self] in
            self?.currentActiveDuration() ?? CACurrentMediaTime()
        }
        drawOverlayView.onAnnotationsChanged = { [weak self] items in
            guard let self else { return }
            self.overlayCompositor.setAnnotations(items)
            self.clockBox?.markOverlayDirty()
            self.requestOverlayReplay()
        }
        drawOverlayView.onActiveFadeTick = { [weak self] in
            self?.requestOverlayReplay()
        }
        drawOverlayView.onStateChanged = { [weak self] in
            self?.syncAnnotationBarState()
        }
        annotationBar.onAction = { [weak self] action in
            guard let self else { return }
            switch action {
            case .selectTool(let tool):     self.drawOverlayView.activeTool = tool
            case .toggleAutoFade:           self.drawOverlayView.autoFade.toggle()
            case .selectStrokeWidth(let w): self.drawOverlayView.lineWidth = w
            case .selectColor(let idx):     self.drawOverlayView.colorIndex = idx
            case .undo:                     self.drawOverlayView.undo()
            case .redo:                     self.drawOverlayView.redo()
            case .clearAll:                 self.drawOverlayView.clearAll(notify: true)
            }
            if self.controlBar.isDrawingActive, !self.drawOverlayView.isEditingText,
               let dWin = self.drawWindow, !dWin.isKeyWindow {
                dWin.makeKey()
            }
            self.refreshDrawingStatusTextIfActive()
        }
    }

    func syncAnnotationBarState() {
        annotationBar.activeTool = drawOverlayView.activeTool
        annotationBar.autoFade = drawOverlayView.autoFade
        annotationBar.lineWidth = drawOverlayView.lineWidth
        annotationBar.colorIndex = drawOverlayView.colorIndex
        annotationBar.nextStepNumber = drawOverlayView.nextStepNumber
        annotationBar.canUndo = drawOverlayView.canUndo
        annotationBar.canRedo = drawOverlayView.canRedo
        annotationBar.canClear = drawOverlayView.hasAnnotations
        if controlBar.isDrawingActive, let scr = targetScreen {
            repositionAnnotationBarWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: scr), on: scr)
        }
    }

    func refreshDrawingStatusTextIfActive() {
        guard controlBar.isDrawingActive else { return }
        let modeText = drawOverlayView.autoFade ? L("渐隐 2.6s") : L("常驻")
        borderView.statusText = L("标注模式（%@）· 滚轮调粗细 · 右键撤销 · Esc 退出标注", modeText)
    }

    func toggleLiveDrawingMode() {
        let next = !controlBar.isDrawingActive
        if !next { drawOverlayView.prepareForExitDrawingMode() }
        controlBar.isDrawingActive = next
        drawOverlayView.keepPanelKeyWhenIdle = next
        drawWindow?.ignoresMouseEvents = !next
        drawWindow?.allowKey = next
        if next {
            syncAnnotationBarState()
            refreshDrawingStatusTextIfActive()
            drawWindow?.makeFirstResponder(drawOverlayView)
            drawWindow?.makeKey()
        } else {
            drawWindow?.makeFirstResponder(nil)
            drawWindow?.resignKey()
            annotationBarWindow?.orderOut(nil)
            borderView.statusText = paused
                ? L("录制已暂停 · 点击继续或完成导出")
                : L("正在录制 %@ · 框内可直接点击操作", controlBar.format.badgeTitle)
        }
        if let scr = targetScreen {
            let sr = Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: scr)
            repositionControlWindow(around: sr, on: scr)
            if next {
                repositionAnnotationBarWindow(around: sr, on: scr)
                annotationBarWindow?.orderFrontRegardless()
            }
        }
    }

    func quickSaveMedia(tempURL: URL, format: RecordingFormat) -> (url: URL, dir: String)? {
        let dirURL = ClipboardAndSave.resolveQuickSaveDirectory(preferred: saveDirHint)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let dst = dirURL.appendingPathComponent("Peekly-\(df.string(from: Date())).\(format.rawValue)")
        do {
            try FileManager.default.copyItem(at: tempURL, to: dst)
        } catch {
            MSnipLog.error(.recording, "Quick save \(format.rawValue) failed", error: error)
            return nil
        }
        try? FileManager.default.removeItem(at: tempURL)
        return (dst, dirURL.standardizedFileURL.path)
    }

    func promptSaveMedia(tempURL: URL, format: RecordingFormat) -> (url: URL, dir: String)? {
        let panel = NSSavePanel()
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"
        panel.nameFieldStringValue = "Peekly-\(df.string(from: Date())).\(format.rawValue)"
        panel.allowedContentTypes = [format == .gif ? .gif : .mpeg4Movie]
        panel.canCreateDirectories = true
        panel.level = .modalPanel
        if let dir = saveDirHint, FileManager.default.fileExists(atPath: dir) {
            panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dst = panel.url else { return nil }
        // 先复制为目标同目录隐藏副本再原子替换：复制失败时用户原有同名文件不受影响，临时录屏也仍保留给剪贴板兜底
        let fm = FileManager.default
        let staging = dst.deletingLastPathComponent()
            .appendingPathComponent(".msnip-saving-\(UUID().uuidString).\(format.rawValue)")
        do {
            try fm.copyItem(at: tempURL, to: staging)
            if fm.fileExists(atPath: dst.path) {
                _ = try fm.replaceItemAt(dst, withItemAt: staging)
            } else {
                try fm.moveItem(at: staging, to: dst)
            }
        } catch {
            MSnipLog.error(.recording, "Save-as \(format.rawValue) failed; temp clip kept for clipboard", error: error)
            try? fm.removeItem(at: staging)
            return nil
        }
        try? fm.removeItem(at: tempURL)
        return (dst, dst.deletingLastPathComponent().path)
    }

    /// 清理超过 2 小时的历史临时录屏文件，避免仅复制不另存的 GIF/MP4 长期堆积
    static func pruneStaleTempClips(in dir: URL, maxAgeSeconds: TimeInterval = 7200) {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-maxAgeSeconds)
        for u in urls {
            if let mtime = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               mtime < cutoff {
                try? fm.removeItem(at: u)
            }
        }
    }

    func installKeyMonitors() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self else { return ev }
            if self.drawOverlayView.isEditingText { return ev }
            if ev.keyCode == 53 {
                if self.controlBar.isDrawingActive { self.toggleLiveDrawingMode() }
                else { self.cancel() }
                return nil
            }
            if self.controlBar.isDrawingActive, self.handleDrawingKeyEvent(ev) { return nil }
            if ev.keyCode == 49, self.controlBar.isRecording { self.togglePause(); return nil }
            if ev.keyCode == 36 || ev.keyCode == 76 {
                if self.controlBar.isRecording { self.finalizeRecording(saveMode: .copy) }
                else if self.countdownTimer != nil { self.skipCountdownAndRecord() }
                else { self.startCountdownThenRecord() }
                return nil
            }
            return ev
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            if ev.keyCode == 53 {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.drawOverlayView.isEditingText { self.drawOverlayView.cancelInlineText(); return }
                    if self.controlBar.isDrawingActive { self.toggleLiveDrawingMode() }
                    else { self.cancel() }
                }
                return
            }
            let badge = Self.formatSafeShortcutBadge(event: ev)
            guard let badge else { return }
            Task { @MainActor [weak self] in
                guard let self, self.controlBar.isRecording, !self.paused,
                      !self.controlBar.isDrawingActive, !self.drawOverlayView.isEditingText else { return }
                self.overlayCompositor.recordKeyBadge(badge, at: self.currentActiveDuration())
                self.clockBox?.markOverlayDirty()
                self.requestOverlayReplay()
            }
        }
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] ev in
            let isRight = (ev.type == .rightMouseDown)
            let pt = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.controlBar.isRecording, !self.paused, !self.controlBar.isDrawingActive, let scr = self.targetScreen else { return }
                if let cWin = self.controlWindow, cWin.frame.contains(pt) { return }
                if let aWin = self.annotationBarWindow, aWin.isVisible, aWin.frame.contains(pt) { return }
                let capScreen = Self.toAppKitScreenRect(localTopLeft: self.localCaptureRect, on: scr)
                guard capScreen.width > 1, capScreen.height > 1, capScreen.contains(pt) else { return }
                let nx = (pt.x - capScreen.minX) / capScreen.width
                let ny = (capScreen.maxY - pt.y) / capScreen.height
                self.overlayCompositor.recordClick(
                    normalizedX: nx,
                    normalizedY: ny,
                    isRightClick: isRight,
                    at: self.currentActiveDuration()
                )
                self.clockBox?.markOverlayDirty()
                self.requestOverlayReplay()
            }
        }
    }

    private func handleDrawingKeyEvent(_ ev: NSEvent) -> Bool {
        let flags = ev.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ch = ev.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command && ch == "z" {
            drawOverlayView.undo(); return true
        }
        if flags == [.command, .shift] && ch == "z" {
            drawOverlayView.redo(); return true
        }
        guard flags.isEmpty else { return false }
        if let digit = Int(ch), digit >= 1, digit <= RecordingAnnotationTool.allCases.count,
           let tool = RecordingAnnotationTool(rawValue: digit - 1) {
            drawOverlayView.activeTool = tool
            refreshDrawingStatusTextIfActive()
            return true
        }
        if ch == "f" {
            drawOverlayView.autoFade.toggle()
            refreshDrawingStatusTextIfActive()
            return true
        }
        if ch == "c" {
            drawOverlayView.clearAll(notify: true)
            return true
        }
        return false
    }

    /// 仅格式化带修饰符（⌘/⌃/⌥）的组合快捷键或特殊功能键，绝不回显普通打字字符以保护密码隐私
    private static func formatSafeShortcutBadge(event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var mods = ""
        if flags.contains(.control) { mods += "⌃" }
        if flags.contains(.option)  { mods += "⌥" }
        if flags.contains(.shift)   { mods += "⇧" }
        if flags.contains(.command) { mods += "⌘" }

        let specialKey: String? = {
            switch Int(event.keyCode) {
            case kVK_Return, kVK_ANSI_KeypadEnter: return "↩"
            case kVK_Tab:           return "⇥"
            case kVK_Delete:        return "⌫"
            case kVK_ForwardDelete: return "⌦"
            case kVK_LeftArrow:     return "←"
            case kVK_RightArrow:    return "→"
            case kVK_UpArrow:       return "↑"
            case kVK_DownArrow:     return "↓"
            default:                return nil
            }
        }()

        if let sp = specialKey {
            return mods + sp
        }
        return KeyCombo.from(event: event)?.displayString
    }

    func repositionControlWindow(around screenRect: NSRect, on screen: NSScreen) {
        guard let cWin = controlWindow else { return }
        let sz = controlBar.frame.size
        let pad = RecordingControlBarView.shadowPad
        let barW = sz.width - pad * 2
        let barH = sz.height - pad * 2
        let vis = screen.visibleFrame
        let barX = min(max(vis.minX + 8, screenRect.maxX - barW), vis.maxX - barW - 8)
        let gap: CGFloat = isAdjustingFrame ? 18 : 10
        let belowY = screenRect.minY - barH - gap
        let barY = belowY >= vis.minY + 6 ? belowY : min(screenRect.maxY + 36, vis.maxY - barH - 6)
        cWin.setFrame(NSRect(origin: NSPoint(x: round(barX - pad), y: round(barY - pad)), size: sz), display: true)
        if controlBar.isDrawingActive {
            repositionAnnotationBarWindow(around: screenRect, on: screen)
        }
    }

    func repositionAnnotationBarWindow(around screenRect: NSRect, on screen: NSScreen) {
        guard let aWin = annotationBarWindow, let cWin = controlWindow else { return }
        let sz = annotationBar.frame.size
        let pad = RecordingAnnotationBarView.shadowPad
        let barW = sz.width - pad * 2
        let barH = sz.height - pad * 2
        let cPad = RecordingControlBarView.shadowPad
        let ctrlVisible = cWin.frame.insetBy(dx: cPad, dy: cPad)
        let vis = screen.visibleFrame
        let barX = min(max(vis.minX + 8, ctrlVisible.maxX - barW), vis.maxX - barW - 8)
        let belowCtrlY = ctrlVisible.minY - barH - 6
        let aboveCtrlY = ctrlVisible.maxY + 6
        let abovePillY = screenRect.maxY + 36
        let barY: CGFloat
        if ctrlVisible.maxY <= screenRect.minY + 1 {
            if belowCtrlY >= vis.minY + 6 {
                barY = belowCtrlY
            } else if abovePillY + barH <= vis.maxY - 6 {
                barY = abovePillY
            } else {
                barY = max(vis.minY + 6, min(screenRect.minY + 10, vis.maxY - barH - 6))
            }
        } else if aboveCtrlY + barH <= vis.maxY - 6 {
            barY = aboveCtrlY
        } else {
            let avoidsPill = belowCtrlY + barH >= screenRect.maxY - 2 ? min(belowCtrlY, screenRect.maxY - barH - 10) : belowCtrlY
            barY = max(vis.minY + 6, avoidsPill)
        }
        aWin.setFrame(NSRect(origin: NSPoint(x: round(barX - pad), y: round(barY - pad)), size: sz), display: true)
    }

    static func toAppKitScreenRect(localTopLeft r: CGRect, on screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.minX + r.minX, y: screen.frame.maxY - r.maxY, width: r.width, height: r.height)
    }

    static func makeDrawPanel(frame: NSRect, contentView: NSView) -> RecordingDrawPanel {
        let p = RecordingDrawPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.animationBehavior = .none; p.isFloatingPanel = true; p.level = .screenSaver
        p.becomesKeyOnlyIfNeeded = false
        p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = true; p.acceptsMouseMovedEvents = true
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)
        p.contentView = contentView
        return p
    }

    static func makePanel(frame: NSRect, ignoresMouse: Bool, aboveCanvas: Bool = false, contentView: NSView) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.animationBehavior = .none; p.isFloatingPanel = true
        p.level = aboveCanvas ? NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1) : .screenSaver
        p.hidesOnDeactivate = false; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = false
        p.ignoresMouseEvents = ignoresMouse; p.acceptsMouseMovedEvents = !ignoresMouse
        AppAppearanceCoordinator.bindFloatingPanelAppearance(p)
        p.contentView = contentView
        return p
    }
}

private final class RecordingClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false
    private var offset: TimeInterval
    private var segStart: TimeInterval
    private var sawFrameAfterOverlayChange = true
    init(offset: TimeInterval, segStart: TimeInterval) { self.offset = offset; self.segStart = segStart }
    func pause(accumulated: TimeInterval) { lock.lock(); paused = true; offset = accumulated; lock.unlock() }
    func resume(at now: TimeInterval) { lock.lock(); segStart = now; paused = false; lock.unlock() }
    func markOverlayDirty() { lock.lock(); sawFrameAfterOverlayChange = false; lock.unlock() }
    func takeNeedsFinalFlush() -> Bool { lock.lock(); defer { lock.unlock() }; return !paused && !sawFrameAfterOverlayChange }
    func sampleTimeIfActive(marksVideoFrame: Bool) -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard !paused else { return nil }
        if marksVideoFrame { sawFrameAfterOverlayChange = true }
        return offset + max(0, CACurrentMediaTime() - segStart)
    }
}
