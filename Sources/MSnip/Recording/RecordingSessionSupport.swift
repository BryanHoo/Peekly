import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 选区录屏扩展：录前微调选区交互、麦克风旁白权限切换与 MP4/GIF 统一后期剪辑浮窗交接
extension RegionRecordingSession {
    /// 暂停 3-2-1 倒计时进入「录前微调模式」：边框 8 向手柄可拖拽缩放/移动选区，同时可改 GIF/MP4 与开关麦克风
    func enterPreRecordAdjustMode() {
        guard !controlBar.isRecording, !controlBar.isEncoding, let screen = targetScreen else { return }
        countdownTimer?.invalidate(); countdownTimer = nil
        countdownRemaining = 0
        borderView.countdownNumber = nil
        borderView.countdownProgress = 1.0
        controlBar.countdownNumber = nil
        isAdjustingFrame = true
        borderView.statusStyle = .ready
        borderView.statusText = L("拖动选区或 8 向手柄微调范围 · 按 ↩ 开始录制")
        installFrameAdjustOverlay()
        let screenRect = Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: screen)
        repositionControlWindow(around: screenRect, on: screen)
    }

    func exitPreRecordAdjustMode() {
        isAdjustingFrame = false
        frameAdjustView = nil
        adjustPanel?.orderOut(nil)
        adjustPanel = nil
        borderWindow?.ignoresMouseEvents = true
        borderWindow?.acceptsMouseMovedEvents = false
    }

    private func installFrameAdjustOverlay() {
        guard let bWin = borderWindow else { return }
        exitPreRecordAdjustMode()
        isAdjustingFrame = true

        let panel = RecordingDrawPanel(
            contentRect: bWin.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.animationBehavior = .none
        panel.isFloatingPanel = true
        panel.allowKey = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        AppAppearanceCoordinator.bindFloatingPanelAppearance(panel)

        let overlay = RecordingFrameAdjustView(frame: NSRect(origin: .zero, size: bWin.frame.size))
        overlay.autoresizingMask = [.width, .height]
        overlay.pixelScale = max(1.0, targetScreen?.backingScaleFactor ?? 2.0)
        overlay.onBeginDrag = { [weak self] in
            self?.adjustStartLocalRect = self?.localCaptureRect ?? .zero
        }
        overlay.onApplyDelta = { [weak self] mode, screenDelta in
            self?.applyFrameAdjustDelta(mode: mode, screenDelta: screenDelta)
        }
        overlay.onStartRecording = { [weak self] in
            self?.startCountdownThenRecord()
        }
        panel.contentView = overlay
        self.adjustPanel = panel
        self.frameAdjustView = overlay
        controlWindow?.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
        panel.makeKeyAndOrderFront(nil)
        controlWindow?.orderFrontRegardless()
    }

    private func applyFrameAdjustDelta(mode: RecordingFrameAdjustView.DragMode, screenDelta: CGPoint) {
        guard let screen = targetScreen else { return }
        let start = adjustStartLocalRect
        guard start.width >= 60, start.height >= 60 else { return }
        // screenDelta 使用 AppKit 屏幕坐标（y 向上），转换为 localTopLeft（y 向下）
        let dx = screenDelta.x
        let dy = -screenDelta.y
        let boundsW = screen.frame.width
        let boundsH = screen.frame.height
        let minW: CGFloat = 120, minH: CGFloat = 90

        var next: CGRect
        switch mode {
        case .move:
            let nx = min(max(0, round(start.minX + dx)), max(0, boundsW - start.width))
            let ny = min(max(0, round(start.minY + dy)), max(0, boundsH - start.height))
            next = CGRect(x: nx, y: ny, width: start.width, height: start.height)
        case .handle(let handle):
            var r = handle.resizedRect(from: start, delta: CGPoint(x: dx, y: dy), preserveAspect: false)
            r = CGRect(x: round(r.minX), y: round(r.minY), width: round(r.width), height: round(r.height))
            let left = max(0, min(r.minX, boundsW - minW))
            let top = max(0, min(r.minY, boundsH - minH))
            let right = min(boundsW, max(left + minW, r.maxX))
            let bottom = min(boundsH, max(top + minH, r.maxY))
            next = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        localCaptureRect = next
        initialFrame = nil
        overlayCompositor.setLogicalSize(next.size)
        let screenRect = Self.toAppKitScreenRect(localTopLeft: next, on: screen)
        borderView.pinPillInsideTop = (screenRect.maxY + LongShotBorderView.topBadgeSpace > screen.visibleFrame.maxY)
        let bFrame = NSRect(
            x: screenRect.minX - LongShotBorderView.sidePad,
            y: screenRect.minY - LongShotBorderView.sidePad,
            width: screenRect.width + LongShotBorderView.sidePad * 2,
            height: screenRect.height + LongShotBorderView.sidePad + LongShotBorderView.topBadgeSpace
        )
        borderWindow?.setFrame(bFrame, display: true)
        adjustPanel?.setFrame(bFrame, display: true)
        drawWindow?.setFrame(screenRect, display: true)
        repositionControlWindow(around: screenRect, on: screen)
        frameAdjustView?.needsDisplay = true
    }

    func toggleMicrophonePref() {
        guard !controlBar.isRecording, !controlBar.isEncoding else { return }
        if recordingOptions.captureMicrophone && controlBar.format == .mp4 {
            recordingOptions.captureMicrophone = false
            controlBar.microphoneEnabled = false
            onMicPrefChanged?(false)
            if let scr = targetScreen {
                repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: localCaptureRect, on: scr), on: scr)
            }
            return
        }
        if !MicrophoneCapture.isAuthorized, countdownTimer != nil {
            // 首次弹系统麦克风授权框时先暂停 3-2-1 倒计时，避免用户还没点「允许」就提前开录并丢掉本次开关结果
            enterPreRecordAdjustMode()
        }
        let persistMicPref = self.onMicPrefChanged
        Task { @MainActor [weak self] in
            let granted = await MicrophoneCapture.requestPermissionIfNeeded()
            if granted, (self == nil || self?.closed == true) {
                persistMicPref?(true)
                return
            }
            guard let self, !self.closed, !self.controlBar.isRecording else { return }
            guard granted else {
                ToastHUD.show(
                    message: L("未获得麦克风权限"),
                    subtitle: L("请在「系统设置 › 隐私与安全性 › 麦克风」中允许 Peekly"),
                    actionTitle: L("打开设置 ›"),
                    onAction: {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                )
                return
            }
            let switchedFormat = (self.controlBar.format != .mp4)
            if switchedFormat {
                self.controlBar.format = .mp4
                self.onFormatChanged?(.mp4)
                ToastHUD.show(message: L("已切换为 MP4 并开启麦克风旁白收音"))
            }
            self.recordingOptions.captureMicrophone = true
            self.controlBar.microphoneEnabled = true
            self.onMicPrefChanged?(true)
            if let scr = self.targetScreen {
                self.repositionControlWindow(around: Self.toAppKitScreenRect(localTopLeft: self.localCaptureRect, on: scr), on: scr)
            }
        }
    }

    /// 打开统一录后剪辑窗口（同时支持 MP4 与 GIF，支持格式互转与当前帧抽帧/贴图）
    func presentTrimSheet(videoURL: URL, format: RecordingFormat) {
        FloatingTooltipHUD.hideAll()
        exitPreRecordAdjustMode()
        borderWindow?.orderOut(nil); drawWindow?.orderOut(nil); controlWindow?.orderOut(nil); annotationBarWindow?.orderOut(nil)
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let g = globalKeyMonitor { NSEvent.removeMonitor(g); globalKeyMonitor = nil }
        if let gm = globalMouseMonitor { NSEvent.removeMonitor(gm); globalMouseMonitor = nil }
        let trimmer = RecordingTrimWindowController()
        let scale = max(1.0, targetScreen?.backingScaleFactor ?? 2.0)
        trimmer.onCopySnapshotFrame = { [weak self] cg in
            self?.onSnapshotCopy?(cg, scale)
        }
        trimmer.onPinSnapshotFrame = { [weak self] cg, scr in
            self?.onSnapshotPin?(cg, scale, scr)
        }
        self.trimController = trimmer
        onCaptureStopped?()
        trimmer.present(mediaURL: videoURL, format: format, gifOptions: recordingOptions, on: targetScreen) { [weak self] res in
            guard let self else { return }
            self.trimController = nil
            switch res {
            case .copy(let u, let outFmt):
                ClipboardAndSave.copyMediaFileToClipboard(fileURL: u)
                self.finishSession(.copiedFile(u, outFmt))
            case .quickSave(let u, let outFmt):
                if let saved = self.quickSaveMedia(tempURL: u, format: outFmt) {
                    self.finishSession(.savedFile(saved.url, outFmt, saved.dir))
                } else {
                    ClipboardAndSave.copyMediaFileToClipboard(fileURL: u)
                    self.finishSession(.copiedFile(u, outFmt))
                }
            case .saveAs(let u, let outFmt):
                if let saved = self.promptSaveMedia(tempURL: u, format: outFmt) {
                    self.finishSession(.savedFile(saved.url, outFmt, saved.dir))
                } else {
                    ClipboardAndSave.copyMediaFileToClipboard(fileURL: u)
                    self.finishSession(.copiedFile(u, outFmt))
                }
            case .cancel:
                try? FileManager.default.removeItem(at: videoURL)
                self.finishSession(.cancelled)
            }
        }
    }
}

/// 录前选区微调透明覆盖层：在 `LongShotBorderView` 之上绘制 8 向缩放控制柄与实时尺寸徽标，录制开始后即刻销毁
final class RecordingFrameAdjustView: NSView {
    enum DragMode {
        case move
        case handle(ResizeHandle)
    }

    var pixelScale: CGFloat = 2.0
    var onBeginDrag: (() -> Void)?
    var onApplyDelta: ((DragMode, CGPoint) -> Void)?
    var onStartRecording: (() -> Void)?

    private var activeDrag: DragMode?
    private var dragOriginScreen: CGPoint = .zero
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var captureRectInSelf: CGRect {
        CGRect(
            x: LongShotBorderView.sidePad,
            y: LongShotBorderView.topBadgeSpace,
            width: max(8, bounds.width - LongShotBorderView.sidePad * 2),
            height: max(8, bounds.height - LongShotBorderView.topBadgeSpace - LongShotBorderView.sidePad)
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    private func hitMode(at p: CGPoint) -> DragMode? {
        let r = captureRectInSelf
        for h in ResizeHandle.allCases {
            let c = h.point(in: r)
            if hypot(p.x - c.x, p.y - c.y) <= 12 {
                return .handle(h)
            }
        }
        if r.contains(p) { return .move }
        return nil
    }

    private func cursor(for mode: DragMode?) -> NSCursor {
        guard let mode else { return .arrow }
        switch mode {
        case .move: return .openHand
        case .handle(let h):
            switch h {
            case .left, .right: return .resizeLeftRight
            case .top, .bottom: return .resizeUpDown
            default:            return .crosshair
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        cursor(for: hitMode(at: p)).set()
    }

    override func mouseExited(with event: NSEvent) {
        if activeDrag == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, captureRectInSelf.contains(p) {
            onStartRecording?()
            return
        }
        guard let mode = hitMode(at: p) else { return }
        activeDrag = mode
        dragOriginScreen = NSEvent.mouseLocation
        if case .move = mode { NSCursor.closedHand.set() } else { cursor(for: mode).set() }
        onBeginDrag?()

        // 同步事件追踪循环：非激活透明浮窗缩放/平移期间也能 100% 连续捕获拖拽事件不丢帧
        guard let win = window else { return }
        win.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: .greatestFiniteMagnitude, mode: .eventTracking) { [weak self] ev, stop in
            guard let self, let ev else { stop.pointee = true; return }
            let cur = NSEvent.mouseLocation
            let delta = CGPoint(x: cur.x - self.dragOriginScreen.x, y: cur.y - self.dragOriginScreen.y)
            self.onApplyDelta?(mode, delta)
            if ev.type == .leftMouseUp {
                self.activeDrag = nil
                NSCursor.arrow.set()
                stop.pointee = true
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let mode = activeDrag else { return }
        let cur = NSEvent.mouseLocation
        let delta = CGPoint(x: cur.x - dragOriginScreen.x, y: cur.y - dragOriginScreen.y)
        onApplyDelta?(mode, delta)
    }

    override func mouseUp(with event: NSEvent) {
        activeDrag = nil
        let p = convert(event.locationInWindow, from: nil)
        cursor(for: hitMode(at: p)).set()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = captureRectInSelf
        guard r.width > 12, r.height > 12 else { return }

        // 1) 轻柔内部蓝色高亮（alpha=0.08 高于 WindowServer 0.051 点击穿透阈值，确保框内任意处可直接拖拽平移）
        ctx.saveGState()
        ctx.setFillColor(MSnipUITheme.accent.withAlphaComponent(0.08).cgColor)
        ctx.fill(r)

        // 2) 8 向白芯蓝边控制柄（外圈垫 0.08 透明命中区，边缘偏 2–3pt 也能稳稳抓起）
        for h in ResizeHandle.allCases {
            let c = h.point(in: r)
            ctx.setFillColor(MSnipUITheme.accent.withAlphaComponent(0.08).cgColor)
            ctx.fill(CGRect(x: round(c.x - 6), y: round(c.y - 6), width: 12, height: 12))
            let hr = CGRect(x: round(c.x - 4.5), y: round(c.y - 4.5), width: 9, height: 9)
            let p = CGPath(roundedRect: hr, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.addPath(p); ctx.fillPath()
            ctx.setStrokeColor(MSnipUITheme.accent.cgColor)
            ctx.setLineWidth(1.6)
            ctx.addPath(p); ctx.strokePath()
        }

        // 3) 左下角实时物理像素尺寸微标
        let pxW = Int((r.width * pixelScale).rounded())
        let pxH = Int((r.height * pixelScale).rounded())
        let text = "\(pxW) × \(pxH)"
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let tw = ceil(GeekTheme.measureTextWidth(text, font: font)) + 14
        if r.width > tw + 20 && r.height > 40 {
            let badge = CGRect(x: r.minX + 8, y: r.maxY - 26, width: tw, height: 18)
            let bp = CGPath(roundedRect: badge, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(MSnipUITheme.rgba(0x141A26CC).cgColor)
            ctx.addPath(bp); ctx.fillPath()
            GeekTheme.drawText(text, in: badge, font: font, color: .white, align: .center)
        }
        ctx.restoreGState()
    }
}
