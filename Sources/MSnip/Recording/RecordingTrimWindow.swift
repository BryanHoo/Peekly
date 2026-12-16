import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import MSnipCore

/// MP4 与 GIF 统一录后剪映式轻量剪辑浮窗：
/// - 磁吸单轨片段卡片（`⌘B`/`S` 分割、`⌫` 删除自动拼紧、拖拽选中块左右白边无损微调）
/// - 全链路 `⌘Z` / `⇧⌘Z` 撤销重做栈（覆盖分割、删段、边沿裁切、画面裁剪、倍速与静音）
/// - 剪映式画面空间裁剪（14pt 安全边距 + 四角粗白 L 手柄 + 自由/16:9/4:3/1:1 + 裁后净图所见即所得预览）
/// - `←/→` 逐帧步进、倍速、静音、MP4→GIF 互转、GIF 画质挡位与当前帧抽帧/贴图
@MainActor
final class RecordingTrimWindowController: NSObject, NSWindowDelegate {
    enum Result {
        case copy(URL, RecordingFormat)
        case quickSave(URL, RecordingFormat)
        case saveAs(URL, RecordingFormat, destination: URL)
        case cancel
    }

    var onChooseSaveURL: ((RecordingFormat) -> URL?)?
    var onCopySnapshotFrame: ((CGImage) -> Void)?
    var onPinSnapshotFrame: ((CGImage, NSScreen?) -> Void)?

    var window: NSPanel?
    var sourceURL: URL?
    var sourceFormat: RecordingFormat = .mp4
    private var gifOptions = RecordingOptions()
    var targetScreen: NSScreen?
    var history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: 1.0, sourceFormat: .mp4))
    var plan: MediaClipEditPlan {
        get { history.current }
        set { history.current = newValue }
    }
    var hasAudioTrack = false
    var mediaPixelSize = CGSize.zero
    var selectedClipIndex: Int = 0
    var playheadTimelineSec: Double = 0
    var activePlaybackClipIndex: Int = 0

    // 画面裁剪编辑态草稿（点「取消」或 Esc 时回退，点「确定裁剪」才压入撤销栈）
    var isEditingCrop = false
    var cropDraftRect: CGRect?
    var cropBeforeEdit: CGRect?

    // MP4 播放资源
    var player: AVPlayer?
    var playerLayer: AVPlayerLayer?
    var timeObserver: Any?
    var imageGenerator: AVAssetImageGenerator?
    var isSeekInProgress = false
    var pendingSeekSeconds: Double?
    var playAfterSeek = false

    // GIF 播放资源
    var gifImageView: NSImageView?
    var gifSource: CGImageSource?
    var gifTrack: GIFFrameTrack?
    var gifTimer: Timer?
    var gifLastTickAt: TimeInterval = 0
    var gifDisplayedFrameIndex: Int = -1
    var gifDisplayedCropRect: CGRect?
    var isPlaying = false

    // 预览舞台与裁剪覆盖层
    var stageView: GeekCustomDrawView?
    var previewViewport: NSView?
    var cropOverlay: EditorCropOverlayView?
    private let heading = ResultWindowChrome.makeLabel("", size: 13, weight: .semibold, color: ResultTheme.inkPrimary)
    let mediaInfo = ResultWindowChrome.makeLabel("", size: 11, weight: .regular, color: ResultTheme.inkMuted)
    private let formatLabel = ResultWindowChrome.makeLabel(L("导出"), size: 11, weight: .medium, color: ResultTheme.inkMuted)
    private let qualityLabel = ResultWindowChrome.makeLabel(L("画质"), size: 11, weight: .medium, color: ResultTheme.inkMuted)
    private let speedLabel = ResultWindowChrome.makeLabel(L("倍速"), size: 11.5, weight: .medium, color: ResultTheme.inkMuted)
    private let toolSeparators = [NSBox(), NSBox()]

    // 时间轴与常规编辑条
    var appearanceObserver: NSObjectProtocol?
    var timelineView: RecordingTimelineView?
    var undoBtn: GeekButton?
    var redoBtn: GeekButton?
    var splitBtn: GeekButton?
    var deleteClipBtn: GeekButton?
    var cropBtn: GeekButton?
    var snapshotBtn: GeekButton?
    var speedSeg: GeekSegmentControl?
    var muteBtn: GeekButton?
    var gifQualitySeg: GeekSegmentControl?
    var formatSeg: GeekSegmentControl?

    // 裁剪态专属浮条（替换常规编辑条，闭环清晰）
    var cropRatioSeg: GeekSegmentControl?
    var resetCropBtn: GeekButton?
    var cancelCropBtn: GeekButton?
    var confirmCropBtn: GeekButton?

    // 底部播放与导出栏
    var playBtn: GeekButton?
    var stepBackBtn: GeekButton?
    var stepFwdBtn: GeekButton?
    var timeLabel: NSTextField?
    var resetAllBtn: GeekButton?
    var saveBtn: GeekButton?
    var copyBtn: GeekButton?

    var onComplete: ((Result) -> Void)?
    var exportTask: Task<Void, Never>?
    var thumbTask: Task<Void, Never>?
    var isExporting = false
    var completed = false

    static let winW: CGFloat = 840
    static let winH: CGFloat = 536

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func present(
        mediaURL: URL,
        format: RecordingFormat,
        gifOptions: RecordingOptions = RecordingOptions(),
        on screen: NSScreen?,
        completion: @escaping (Result) -> Void
    ) {
        self.sourceURL = mediaURL
        self.sourceFormat = format
        self.gifOptions = gifOptions
        self.targetScreen = screen
        self.onComplete = completion

        let defaultQuality: GIFExportQuality = gifOptions.gifMaxLongSide <= 760 ? .compact
            : (gifOptions.gifMaxLongSide >= 1080 ? .crisp : .balanced)

        switch format {
        case .mp4:
            let asset = AVURLAsset(url: mediaURL)
            Task { @MainActor [weak self] in
                guard let self, !self.completed else { return }
                let dur = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 1.0
                let audio = await MediaClipExporter.hasAudioTrack(url: mediaURL)
                let size = await MediaClipExporter.videoPixelSize(url: mediaURL) ?? .zero
                self.hasAudioTrack = audio
                self.mediaPixelSize = size
                self.history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: dur, sourceFormat: .mp4, gifQuality: defaultQuality))
                self.buildEditorWindow(mp4Asset: asset, on: screen)
            }
        case .gif:
            Task { @MainActor [weak self] in
                guard let self, !self.completed else { return }
                let loaded = await Task.detached(priority: .userInitiated) {
                    (MediaClipExporter.loadGIFTrack(from: mediaURL), CGImageSourceCreateWithURL(mediaURL as CFURL, nil))
                }.value
                guard !self.completed, let track = loaded.0, let src = loaded.1 else {
                    self.finishWith(.cancel)
                    return
                }
                self.gifTrack = track
                self.gifSource = src
                self.mediaPixelSize = track.pixelSize
                self.hasAudioTrack = false
                self.history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: track.totalDuration, sourceFormat: .gif, gifQuality: defaultQuality))
                self.buildEditorWindow(mp4Asset: nil, on: screen)
            }
        }
    }

    @inline(never)
    private func addTrimBtn(
        _ title: String, symbol: String? = nil, style: GeekButton.Style = .ghost,
        a11y: String? = nil, tip: String? = nil, in root: NSView, onClick: @escaping () -> Void
    ) -> GeekButton {
        let b = GeekButton(title: title, symbol: symbol, style: style)
        b.usesCompactSpacing = true
        if let a11y { b.setAccessibilityLabel(a11y) }
        if let tip { b.toolTip = tip }
        b.onClick = onClick; root.addSubview(b); return b
    }

    @inline(never)
    private func addTrimSeg(
        _ items: [String], sel: Int, mono: Bool = false, a11y: String, tip: String, in root: NSView,
        onSelect: @escaping (Int) -> Void
    ) -> GeekSegmentControl {
        let s = GeekSegmentControl(items: items, selectedIndex: sel, mono: mono)
        s.fontSize = 11
        s.isBorderless = true
        s.setAccessibilityLabel(a11y); s.toolTip = tip; s.onSelect = onSelect; root.addSubview(s); return s
    }

    private func buildEditorWindow(mp4Asset: AVURLAsset?, on screen: NSScreen?) {
        let W = Self.winW, H = Self.winH
        let vf = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: round(vf.midX - W * 0.5), y: round(vf.midY - H * 0.5), width: W, height: H)
        let win = TrimPanel(contentRect: frame, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.hidesOnDeactivate = false
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.appearance = GeekTheme.windowAppearance
        win.backgroundColor = GeekTheme.windowBg
        win.level = .floating
        win.delegate = self
        win.onEscapePressed = { [weak self] in self?.handleEscapePriority() ?? false }
        win.onSpacePressed = { [weak self] in self?.togglePlay() }
        win.onSplitPressed = { [weak self] in self?.splitAtPlayhead() }
        win.onDeletePressed = { [weak self] in self?.deleteSelectedClip() }
        win.onUndoPressed = { [weak self] in self?.performUndo() }
        win.onRedoPressed = { [weak self] in self?.performRedo() }
        win.onReturnPressed = { [weak self] in self?.handleReturnKey() }
        win.onStepFrame = { [weak self] dir, large in self?.stepPlayhead(direction: dir, largeStep: large) }

        let root = NSView(frame: NSRect(origin: .zero, size: frame.size))
        root.wantsLayer = true
        win.contentView = root
        self.window = win
        applyWindowSurfaceAppearance()
        ResultWindowChrome.alignTrafficLights(in: win, barHeight: 36)
        mediaInfo.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        mediaInfo.lineBreakMode = .byTruncatingTail
        for label in [heading, mediaInfo, formatLabel, qualityLabel, speedLabel] { root.addSubview(label) }
        for line in toolSeparators { line.boxType = .separator; root.addSubview(line) }

        // 1) 预览舞台 + 所见即所得裁切视口 + 剪映式 L 型手柄裁剪覆盖层
        let stageFrame = NSRect(x: 16, y: 178, width: W - 32, height: H - 214)
        let stage = GeekCustomDrawView(frame: stageFrame, flipped: false, allowWindowDrag: false)
        stage.styleRoundedLayer(radius: 10, fill: MSnipUITheme.rgba(0x0E1116FF).cgColor, border: MSnipUITheme.rgba(0xFFFFFF14).cgColor)
        stage.layer?.masksToBounds = true
        stage.onMouseDown = { [weak self] in self?.togglePlay() }
        root.addSubview(stage)
        self.stageView = stage

        let viewport = NSView(frame: stage.bounds)
        viewport.wantsLayer = true
        viewport.layer?.masksToBounds = true
        stage.addSubview(viewport)
        self.previewViewport = viewport

        if let asset = mp4Asset {
            let avPlayer = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            avPlayer.actionAtItemEnd = .pause
            let layer = AVPlayerLayer(player: avPlayer)
            layer.frame = viewport.bounds
            layer.videoGravity = .resizeAspect
            viewport.layer?.addSublayer(layer)
            self.player = avPlayer
            self.playerLayer = layer
        } else {
            let iv = NSImageView(frame: viewport.bounds)
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.imageAlignment = .alignCenter
            viewport.addSubview(iv)
            self.gifImageView = iv
        }

        let cropView = EditorCropOverlayView(frame: stage.bounds)
        cropView.mediaPixelSize = mediaPixelSize
        cropView.isEditingCrop = false
        cropView.onCropChanged = { [weak self] norm in
            guard let self else { return }
            self.cropDraftRect = norm
            self.syncMediaInfo()
        }
        stage.addSubview(cropView)
        self.cropOverlay = cropView

        // 2) 剪映式时间轴顶部操作条（紧贴时间轴上方 y = 138）
        let undo = addTrimBtn("", symbol: "arrow.uturn.backward", style: .ghost, a11y: L("撤销"), tip: L("撤销上一步编辑 (⌘Z)"), in: root) { [weak self] in self?.performUndo() }
        let redo = addTrimBtn("", symbol: "arrow.uturn.forward", style: .ghost, a11y: L("重做"), tip: L("重做上一步撤销 (⇧⌘Z)"), in: root) { [weak self] in self?.performRedo() }
        let split = addTrimBtn(L("分割"), symbol: "scissors", tip: L("在当前指针处将片段切开，随后可点选任意块按 ⌫ 删除 (⌘B / S)"), in: root) { [weak self] in self?.splitAtPlayhead() }
        let del = addTrimBtn("", symbol: "trash", a11y: L("删除片段"), tip: L("删除当前选中的片段，前后片段自动磁吸拼接 (⌫)"), in: root) { [weak self] in self?.deleteSelectedClip() }
        let crop = addTrimBtn(L("裁剪画面"), symbol: "crop", tip: L("裁切画面多余边缘，支持比例锁定与裁后所见即所得预览"), in: root) { [weak self] in self?.enterCropMode() }
        let snap = addTrimBtn(L("截当前帧"), symbol: "camera", tip: L("复制当前画面为 PNG 静图（按住 ⌥ 点击直接贴图到桌面）"), in: root) { [weak self] in self?.captureCurrentFrameSnapshot() }

        let speed = addTrimSeg(MediaEditSpeed.allCases.map(\.label), sel: 1, mono: true, a11y: L("播放倍速"), tip: L("调整预览与导出倍速"), in: root) { [weak self] idx in self?.handleSpeedSelected(index: idx) }
        let qIdx = GIFExportQuality.allCases.firstIndex(of: plan.gifQuality) ?? 1
        let gifQ = addTrimSeg(GIFExportQuality.allCases.map(\.title), sel: qIdx, a11y: L("GIF 清晰度"), tip: L("控制导出 GIF 的尺寸与帧率（轻巧 ≤640px · 标准 ≤960px · 清晰 ≤1280px）"), in: root) { [weak self] idx in self?.handleGIFQualitySelected(index: idx) }

        var mute: GeekButton?
        var fmtSeg: GeekSegmentControl?
        if sourceFormat == .mp4 {
            mute = addTrimBtn(L("静音"), symbol: "speaker.wave.2", in: root) { [weak self] in self?.toggleMute() }
            fmtSeg = addTrimSeg(["MP4", "GIF"], sel: 0, mono: true, a11y: L("导出格式"), tip: L("切换导出格式：保留 MP4 或直接转换为动图 GIF"), in: root) { [weak self] idx in self?.handleOutputFormatSelected(index: idx) }
        }

        // 裁剪模式专属条（进入裁剪模式时替换常规编辑条）
        let ratioSeg = addTrimSeg(CropAspectPreset.allCases.map(\.title), sel: 0, a11y: L("裁剪比例"), tip: L("切换自由裁剪或常用画面比例"), in: root) { [weak self] idx in self?.handleCropAspectSelected(index: idx) }
        ratioSeg.fontSize = 11.5
        let resetCrop = addTrimBtn(L("还原全画面"), symbol: "arrow.counterclockwise", in: root) { [weak self] in self?.resetDraftCrop() }
        let cancelCrop = addTrimBtn(L("取消"), tip: L("放弃本次画面裁切修改 (Esc)"), in: root) { [weak self] in self?.exitCropMode(commit: false) }
        let confirmCrop = addTrimBtn(L("确定裁剪"), symbol: "checkmark", style: .primary, tip: L("确认裁剪并直接预览裁后画面 (↩)"), in: root) { [weak self] in self?.exitCropMode(commit: true) }

        confirmCrop.shortcutHint = "↩"

        // 3) 剪映式磁吸片段时间轴（y = 62, h = 68）
        let bar = RecordingTimelineView(frame: NSRect(x: 16, y: 62, width: W - 32, height: 68))
        bar.totalSourceDuration = plan.totalDuration
        bar.onSelectClip = { [weak self] idx in
            guard let self else { return }
            self.selectedClipIndex = idx
            self.syncEditingControlsState()
        }
        bar.onScrubTimeline = { [weak self] tlSec, clipIdx in
            self?.handleScrubTimeline(seconds: tlSec, clipIndex: clipIdx)
        }
        bar.onBeginEdgeTrim = { [weak self] in
            self?.pausePlayback()
            self?.history.beginTransaction()
        }
        bar.onEdgeTrimChanged = { [weak self] idx, isStart, rawSourceSec in
            self?.handleClipEdgeTrim(clipIndex: idx, isStart: isStart, rawSourceSec: rawSourceSec)
        }
        bar.onEndEdgeTrim = { [weak self] in
            guard let self else { return }
            self.history.commitTransaction()
            self.syncTimelineAndReadouts()
            self.syncEditingControlsState()
        }
        root.addSubview(bar)
        self.timelineView = bar

        // 4) 底部播放、逐帧微调、重置与导出行（y = 16, h = 30）
        let play = addTrimBtn(L("暂停"), symbol: "pause.fill", tip: L("播放 / 暂停 (Space)"), in: root) { [weak self] in self?.togglePlay() }
        let back = addTrimBtn("", symbol: "chevron.left", style: .ghost, a11y: L("后退一帧"), tip: L("后退一帧 / 0.1s（← 键，按住 ⇧ 步进 1s）"), in: root) { [weak self] in self?.stepPlayhead(direction: -1, largeStep: NSEvent.modifierFlags.contains(.shift)) }
        let fwd = addTrimBtn("", symbol: "chevron.right", style: .ghost, a11y: L("前进一帧"), tip: L("前进一帧 / 0.1s（→ 键，按住 ⇧ 步进 1s）"), in: root) { [weak self] in self?.stepPlayhead(direction: 1, largeStep: NSEvent.modifierFlags.contains(.shift)) }

        let lbl = NSTextField(labelWithString: "")
        lbl.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        lbl.textColor = ResultTheme.inkMuted
        lbl.lineBreakMode = .byTruncatingTail
        root.addSubview(lbl)

        let resetAll = addTrimBtn(L("重置"), style: .ghost, tip: L("恢复为原始未剪辑状态（可 ⌘Z 撤回）"), in: root) { [weak self] in self?.performResetAll() }
        let save = addTrimBtn(L("保存"), style: .subtle, tip: L("保存成品到默认目录（按住 ⌥ 点击另存为）"), in: root) { [weak self] in self?.exportSave() }
        let copy = addTrimBtn(L("复制成品"), symbol: "doc.on.doc", style: .primary, tip: L("导出并复制到剪贴板 (↩)"), in: root) { [weak self] in self?.exportCopy() }

        self.undoBtn = undo; self.redoBtn = redo; self.splitBtn = split; self.deleteClipBtn = del
        self.cropBtn = crop; self.snapshotBtn = snap
        self.speedSeg = speed; self.muteBtn = mute; self.gifQualitySeg = gifQ; self.formatSeg = fmtSeg
        self.cropRatioSeg = ratioSeg; self.resetCropBtn = resetCrop; self.cancelCropBtn = cancelCrop; self.confirmCropBtn = confirmCrop
        self.playBtn = play; self.stepBackBtn = back; self.stepFwdBtn = fwd
        self.timeLabel = lbl; self.resetAllBtn = resetAll; self.saveBtn = save; self.copyBtn = copy

        layoutControlRows()
        updatePreviewViewportLayout()
        syncTimelineAndReadouts()
        syncEditingControlsState()
        installAppearanceObserver()

        if let asset = mp4Asset {
            installMP4TimeObserver()
            loadMP4Filmstrip(from: asset, count: 16)
        } else {
            renderGIFFrame(atSourceSeconds: 0, force: true)
            loadGIFFilmstrip(count: 16)
        }

        if sourceURL != nil {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            startPlayback()
        }
    }

    func layoutControlRows() {
        let W = Self.winW, pad: CGFloat = 16, gap = ResultControlSpacing.actions, rowH: CGFloat = 30
        let barY: CGFloat = 138
        let cropMode = isEditingCrop

        // 常规编辑条与裁剪专属条按当前模式切换可见性
        let normalLeft = [undoBtn, redoBtn, splitBtn, deleteClipBtn, cropBtn, snapshotBtn]
        normalLeft.forEach { $0?.isHidden = cropMode }
        toolSeparators.forEach { $0.isHidden = cropMode }
        speedLabel.isHidden = cropMode
        speedSeg?.isHidden = cropMode
        formatSeg?.isHidden = cropMode || sourceFormat != .mp4
        let showGIFQuality = !cropMode && (plan.outputFormat == .gif)
        gifQualitySeg?.isHidden = !showGIFQuality
        muteBtn?.isHidden = cropMode || showGIFQuality || sourceFormat != .mp4

        [cropRatioSeg, resetCropBtn, cancelCropBtn, confirmCropBtn].forEach { $0?.isHidden = !cropMode }

        // 元信息、导出格式和画质留在标题栏，画面与裁剪控制柄始终无遮挡。
        heading.stringValue = cropMode ? L("裁剪画面") : (sourceFormat == .mp4 ? L("录屏剪辑") : L("动图剪辑"))
        window?.title = heading.stringValue
        let cy = Self.winH - 18
        ResultWindowChrome.placeCenteredNonFlipped(heading, x: 78, width: ceil(heading.intrinsicContentSize.width), centerY: cy)
        var end = W - pad
        func placeSegment(_ control: GeekSegmentControl?, label: NSTextField, minimum: CGFloat) {
            label.isHidden = control?.isHidden != false
            guard let control, !control.isHidden else { return }
            let w = max(minimum, control.proportionalFittingWidth)
            end -= w
            control.frame = NSRect(x: end, y: cy - 12, width: w, height: 24)
            let labelW = ceil(label.intrinsicContentSize.width)
            end -= labelW + 6
            ResultWindowChrome.placeCenteredNonFlipped(label, x: end, width: labelW, centerY: cy)
            end -= 14
        }
        placeSegment(formatSeg, label: formatLabel, minimum: 90)
        placeSegment(gifQualitySeg, label: qualityLabel, minimum: 141)
        let infoX = heading.frame.maxX + 10
        ResultWindowChrome.placeCenteredNonFlipped(mediaInfo, x: infoX, width: max(0, end - infoX), centerY: cy)

        if cropMode {
            var lx = pad
            if let r = cropRatioSeg {
                let w = max(172, r.proportionalFittingWidth)
                r.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
                lx += w + 8
            }
            if let rc = resetCropBtn {
                let w = rc.widthFitting(atLeast: 92)
                rc.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
            }
            var rx = W - pad
            if let ok = confirmCropBtn {
                let w = ok.widthFitting(atLeast: 104)
                rx -= w
                ok.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
                rx -= gap
            }
            if let cc = cancelCropBtn {
                let w = cc.widthFitting(atLeast: 56)
                rx -= w
                cc.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
            }
        } else {
            var lx = pad
            for (i, button) in normalLeft.enumerated() {
                guard let button else { continue }
                if i == 2 || i == 4 {
                    toolSeparators[i / 2 - 1].frame = NSRect(x: lx + 4, y: barY + 7, width: 1, height: 16)
                    lx += 9
                }
                let w = button.title.isEmpty ? 30 : button.fittingWidth
                button.frame = NSRect(x: lx, y: barY, width: w, height: rowH)
                lx += w + 2
            }

            var rx = W - pad
            if let muteBtn, !muteBtn.isHidden {
                let w = muteBtn.widthFitting(atLeast: 64)
                rx -= w
                muteBtn.frame = NSRect(x: rx, y: barY, width: w, height: rowH)
                rx -= 8
            }
            if let speedSeg {
                let w = max(154, speedSeg.proportionalFittingWidth)
                rx -= w
                speedSeg.frame = NSRect(x: rx, y: barY + 2, width: w, height: 26)
                let labelW = ceil(speedLabel.intrinsicContentSize.width)
                ResultWindowChrome.placeCenteredNonFlipped(speedLabel, x: rx - 8 - labelW, width: labelW, centerY: barY + 15)
            }
        }

        // 底部播放与导出行
        let footY: CGFloat = 16
        var flx = pad
        if let p = playBtn {
            let orig = p.title
            p.title = L("播放"); let w1 = p.fittingWidth
            p.title = L("暂停"); let w2 = p.fittingWidth
            p.title = orig
            let playW = max(66, max(w1, w2))
            p.frame = NSRect(x: flx, y: footY, width: playW, height: rowH)
            flx += playW + ResultControlSpacing.tools
        }
        if let back = stepBackBtn { back.frame = NSRect(x: flx, y: footY, width: 26, height: rowH); flx += 28 }
        if let fwd = stepFwdBtn { fwd.frame = NSRect(x: flx, y: footY, width: 26, height: rowH); flx += 34 }

        var rightX = W - pad
        if let c = copyBtn {
            c.style = cropMode ? .ghost : .primary
            c.shortcutHint = cropMode ? nil : "↩"
            c.title = (sourceFormat == .mp4 && plan.outputFormat == .gif)
                ? L("转 GIF 并复制") : L("复制成品")
            c.toolTip = cropMode ? c.title : L("导出并复制到剪贴板 (↩)")
            let w = c.widthFitting(atLeast: 100)
            rightX -= w
            c.frame = NSRect(x: rightX, y: footY, width: w, height: rowH)
            rightX -= gap
        }
        if let s = saveBtn {
            let w = s.widthFitting(atLeast: 62)
            rightX -= w
            s.frame = NSRect(x: rightX, y: footY, width: w, height: rowH)
            rightX -= gap
        }
        if let ra = resetAllBtn {
            let w = ra.widthFitting(atLeast: 50)
            rightX -= w
            ra.frame = NSRect(x: rightX, y: footY, width: w, height: rowH)
            rightX -= 10
        }
        if let lbl = timeLabel {
            ResultWindowChrome.placeCenteredNonFlipped(lbl, x: flx, width: max(120, rightX - flx), centerY: footY + rowH * 0.5)
        }
    }

    /// 预览视口布局：裁剪编辑态按 14pt 留白展示原画面；普通态按裁剪框所见即所得放大居中显示净图
    func updatePreviewViewportLayout() {
        guard let stage = stageView, let viewport = previewViewport else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if isEditingCrop {
            let mr = cropOverlay?.fittedMediaRect ?? stage.bounds.insetBy(dx: EditorCropOverlayView.editStageInset, dy: EditorCropOverlayView.editStageInset)
            // stage 是非翻转视图（原点左下），cropOverlay 是翻转视图（原点左上），需做 y 翻转对齐
            let nonFlippedY = stage.bounds.height - mr.maxY
            viewport.frame = CGRect(x: mr.minX, y: nonFlippedY, width: mr.width, height: mr.height)
            if let layer = playerLayer {
                layer.videoGravity = .resize
                layer.frame = viewport.bounds
            }
            gifImageView?.frame = viewport.bounds
        } else if let crop = MediaClipEditPlan.sanitizedCropRect(plan.normalizedCropRect),
                  mediaPixelSize.width >= 2, mediaPixelSize.height >= 2 {
            let croppedSize = CGSize(width: crop.width * mediaPixelSize.width, height: crop.height * mediaPixelSize.height)
            let unit = Geometry.aspectFitUnitRect(content: croppedSize, container: stage.bounds.size)
            let vp = CGRect(
                x: round(unit.minX * stage.bounds.width),
                y: round(unit.minY * stage.bounds.height),
                width: round(unit.width * stage.bounds.width),
                height: round(unit.height * stage.bounds.height)
            )
            viewport.frame = vp
            if let layer = playerLayer {
                let fullW = vp.width / crop.width
                let fullH = vp.height / crop.height
                let lx = -crop.minX * fullW
                let ly = -(1.0 - crop.maxY) * fullH
                layer.videoGravity = .resize
                layer.frame = CGRect(x: lx, y: ly, width: fullW, height: fullH)
            }
            gifImageView?.frame = viewport.bounds
        } else {
            viewport.frame = stage.bounds
            if let layer = playerLayer {
                layer.videoGravity = .resizeAspect
                layer.frame = viewport.bounds
            }
            gifImageView?.frame = viewport.bounds
        }

        if sourceFormat == .gif {
            let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
            renderGIFFrame(atSourceSeconds: pos.sourceTime, force: true)
        }
    }

    private func applyWindowSurfaceAppearance() {
        guard let win = window, let root = win.contentView else { return }
        ResultWindowChrome.applyAppearance(to: win, dark: GeekTheme.isDark)
        ResultWindowChrome.invalidateSubtree(root)
        timelineView?.needsDisplay = true
        cropOverlay?.needsDisplay = true
    }

    private func installAppearanceObserver() {
        guard appearanceObserver == nil else { return }
        appearanceObserver = NotificationCenter.default.addObserver(forName: .msnipAppearanceDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyWindowSurfaceAppearance()
            }
        }
    }

    func bringToFront() {
        guard let win = window else { return }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func cancelAndClose() { finishWith(.cancel) }

    func windowWillClose(_ notification: Notification) {
        if !completed { finishWith(.cancel) }
    }

    #if DEBUG
    func debugPrepareForAudit(format: RecordingFormat, sampleImage: CGImage, enterCrop: Bool = false) {
        self.sourceURL = nil
        self.sourceFormat = format
        self.hasAudioTrack = (format == .mp4)
        self.mediaPixelSize = CGSize(width: sampleImage.width, height: sampleImage.height)
        self.history = MediaClipEditHistory(initial: MediaClipEditPlan(totalDuration: 6.4, sourceFormat: format))
        _ = self.history.commit { p in
            p.setOuterTrim(start: 0.4, end: 5.8)
            _ = p.split(atTimelineSeconds: 2.2)
            _ = p.split(atTimelineSeconds: 3.4)
            _ = p.deleteClip(at: 1)
            if format == .gif {
                p.speed = .fast15
                p.normalizedCropRect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            }
            return true
        }
        self.selectedClipIndex = 1
        self.playheadTimelineSec = 1.6
        self.buildEditorWindow(mp4Asset: nil, on: nil)
        self.gifImageView?.image = NSImage(cgImage: sampleImage, size: NSSize(width: sampleImage.width, height: sampleImage.height))
        self.timelineView?.sourceThumbnails = Array(repeating: sampleImage, count: 16)
        self.speedSeg?.selectedIndex = MediaEditSpeed.allCases.firstIndex(of: plan.speed) ?? 1
        if enterCrop { self.enterCropMode() }
        self.layoutControlRows()
        self.updatePreviewViewportLayout()
        self.syncPlayButton()
        self.syncTimelineAndReadouts()
        self.syncEditingControlsState()
    }
    #endif
}
