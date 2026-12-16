import AppKit
import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import MSnipCore

/// 录屏剪辑窗口扩展：磁吸单轨无缝回放（自动跨段跳播 + 所见即所得裁帧预览）、胶片缩略图加载、状态同步与导出收尾
extension RecordingTrimWindowController {
    func installMP4TimeObserver() {
        guard let avPlayer = player else { return }
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, !self.isSeekInProgress, let bar = self.timelineView else { return }
                let sec = CMTimeGetSeconds(t)
                guard sec.isFinite else { return }
                if self.isPlaying {
                    guard let next = self.plan.nextPlayableSourcePosition(from: sec, currentClipIndex: self.activePlaybackClipIndex) else {
                        self.pausePlayback()
                        self.playheadTimelineSec = self.plan.sourceKeptDuration
                        bar.playheadTimelineSec = self.playheadTimelineSec
                        self.updateTimeLabel()
                        return
                    }
                    self.activePlaybackClipIndex = next.clipIndex
                    if abs(next.sourceTime - sec) > 0.03 {
                        if let tl = self.plan.timelineSeconds(forSourceTime: next.sourceTime, preferredClipIndex: next.clipIndex) {
                            self.playheadTimelineSec = tl
                            bar.playheadTimelineSec = tl
                            self.updateTimeLabel()
                        }
                        self.seekSmoothly(toSourceSeconds: next.sourceTime, clipIndex: next.clipIndex, playWhenDone: true)
                        return
                    }
                }
                if let tl = self.plan.timelineSeconds(forSourceTime: sec, preferredClipIndex: self.activePlaybackClipIndex) {
                    self.playheadTimelineSec = tl
                    bar.playheadTimelineSec = tl
                    self.updateTimeLabel()
                }
            }
        }
    }

    func startPlayback() {
        guard !isExporting, !isEditingCrop else { return }
        if playheadTimelineSec >= plan.sourceKeptDuration - 0.04 {
            playheadTimelineSec = 0
        }
        let startPos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        activePlaybackClipIndex = startPos.clipIndex
        isPlaying = true
        syncPlayButton()

        if sourceFormat == .mp4 {
            player?.isMuted = plan.muteAudio
            let curSrc = player.map { CMTimeGetSeconds($0.currentTime()) } ?? -1
            if !curSrc.isFinite || abs(startPos.sourceTime - curSrc) > 0.05 || isSeekInProgress {
                timelineView?.playheadTimelineSec = playheadTimelineSec
                seekSmoothly(toSourceSeconds: startPos.sourceTime, clipIndex: startPos.clipIndex, playWhenDone: true)
            } else {
                player?.playImmediately(atRate: Float(plan.speed.rawValue))
            }
        } else {
            gifLastTickAt = CACurrentMediaTime()
            timelineView?.playheadTimelineSec = playheadTimelineSec
            renderGIFFrame(atSourceSeconds: startPos.sourceTime, force: false)
            gifTimer?.invalidate()
            gifTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.advanceGIFPlayback() }
            }
        }
    }

    func pausePlayback() {
        isPlaying = false
        playAfterSeek = false
        player?.pause()
        gifTimer?.invalidate(); gifTimer = nil
        syncPlayButton()
    }

    func advanceGIFPlayback() {
        guard isPlaying, !completed else { return }
        let now = CACurrentMediaTime()
        let dt = min(0.1, max(0, now - gifLastTickAt))
        gifLastTickAt = now
        let nextTL = playheadTimelineSec + dt * plan.speed.rawValue
        if nextTL >= plan.sourceKeptDuration - 0.01 {
            // GIF 默认无缝循环回起点，方便核验动图衔接
            playheadTimelineSec = 0
        } else {
            playheadTimelineSec = nextTL
        }
        let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        activePlaybackClipIndex = pos.clipIndex
        timelineView?.playheadTimelineSec = playheadTimelineSec
        renderGIFFrame(atSourceSeconds: pos.sourceTime, force: false)
        updateTimeLabel()
    }

    func renderGIFFrame(atSourceSeconds seconds: Double, force: Bool) {
        guard let track = gifTrack, let src = gifSource else { return }
        let idx = track.frameIndex(at: seconds)
        let activeCrop: CGRect? = isEditingCrop ? nil : MediaClipEditPlan.sanitizedCropRect(plan.normalizedCropRect)
        if !force && idx == gifDisplayedFrameIndex && activeCrop == gifDisplayedCropRect { return }
        gifDisplayedFrameIndex = idx
        gifDisplayedCropRect = activeCrop
        guard var cg = MediaClipExporter.decodeGIFFrame(from: src, at: idx) else { return }
        if let norm = activeCrop {
            let x = max(0, min(cg.width - 2, Int((norm.minX * Double(cg.width)).rounded())))
            let y = max(0, min(cg.height - 2, Int((norm.minY * Double(cg.height)).rounded())))
            let w = max(2, min(cg.width - x, Int((norm.width * Double(cg.width)).rounded())))
            let h = max(2, min(cg.height - y, Int((norm.height * Double(cg.height)).rounded())))
            if let cropped = cg.cropping(to: CGRect(x: x, y: y, width: w, height: h)) {
                cg = cropped
            }
        }
        gifImageView?.image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    func seekSmoothly(toSourceSeconds seconds: Double, clipIndex: Int, playWhenDone: Bool = false) {
        activePlaybackClipIndex = clipIndex
        let clamped = min(plan.totalDuration, max(0, seconds))
        if sourceFormat == .gif {
            renderGIFFrame(atSourceSeconds: clamped, force: false)
            return
        }
        if playWhenDone { playAfterSeek = true }
        if isSeekInProgress {
            pendingSeekSeconds = clamped
            return
        }
        performMP4Seek(to: clamped)
    }

    func performMP4Seek(to seconds: Double) {
        guard let p = player else { isSeekInProgress = false; pendingSeekSeconds = nil; playAfterSeek = false; return }
        isSeekInProgress = true
        pendingSeekSeconds = nil
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        p.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.completed else { return }
                if let next = self.pendingSeekSeconds {
                    self.performMP4Seek(to: next)
                } else {
                    self.isSeekInProgress = false
                    if self.playAfterSeek && !self.isExporting {
                        self.playAfterSeek = false
                        self.isPlaying = true
                        self.syncPlayButton()
                        self.player?.playImmediately(atRate: Float(self.plan.speed.rawValue))
                    }
                }
            }
        }
    }

    func loadMP4Filmstrip(from asset: AVAsset, count: Int) {
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 120, height: 80)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
        self.imageGenerator = gen

        let n = max(4, count)
        let dur = plan.totalDuration
        let times: [NSValue] = (0..<n).map { i in
            let sec = dur * (Double(i) + 0.5) / Double(n)
            return NSValue(time: CMTime(seconds: min(dur, max(0, sec)), preferredTimescale: 600))
        }
        var slots = Array<CGImage?>(repeating: nil, count: n)
        var finishedCount = 0
        let lock = NSLock()
        timelineView?.sourceThumbnails = slots

        gen.generateCGImagesAsynchronously(forTimes: times) { [weak self] reqTime, cgImage, _, _, _ in
            let reqSec = CMTimeGetSeconds(reqTime)
            let idx = min(n - 1, max(0, Int((reqSec / max(0.001, dur)) * Double(n))))
            lock.lock()
            if let cg = cgImage { slots[idx] = cg }
            finishedCount += 1
            let shouldPush = (finishedCount == n) || (finishedCount % 4 == 0)
            let snapshot = shouldPush ? slots : nil
            lock.unlock()
            if let snapshot {
                Task { @MainActor [weak self] in
                    guard let self, !self.completed else { return }
                    self.timelineView?.sourceThumbnails = snapshot
                }
            }
        }
    }

    func loadGIFFilmstrip(count: Int) {
        guard let url = sourceURL, let track = gifTrack else { return }
        let n = max(4, count)
        timelineView?.sourceThumbnails = Array(repeating: nil, count: n)
        thumbTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            var slots = Array<CGImage?>(repeating: nil, count: n)
            for i in 0..<n {
                if Task.isCancelled { return }
                let sec = track.totalDuration * (Double(i) + 0.5) / Double(n)
                slots[i] = MediaClipExporter.decodeGIFFrame(from: src, at: track.frameIndex(at: sec), maxPixelSize: 140)
            }
            let finalSlots = slots
            await MainActor.run { [weak self] in
                guard let self, !self.completed else { return }
                self.timelineView?.sourceThumbnails = finalSlots
            }
        }
    }

    // MARK: - 控件状态同步、当前帧抽帧与导出

    func captureCurrentFrameSnapshot() {
        guard !isExporting, let url = sourceURL else { return }
        let pinToDesktop = NSEvent.modifierFlags.contains(.option)
        let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        let fmt = sourceFormat
        let crop = plan.normalizedCropRect
        let scr = targetScreen ?? window?.screen
        Task { @MainActor [weak self] in
            guard let self, !self.completed else { return }
            guard let cg = await MediaClipExporter.extractFrame(from: url, format: fmt, at: pos.sourceTime, normalizedCropRect: crop) else {
                ToastHUD.show(message: L("抓取当前帧失败"))
                return
            }
            if pinToDesktop, let onPin = self.onPinSnapshotFrame {
                onPin(cg, scr)
                ToastHUD.show(message: L("已将当前帧贴图到桌面 (%@×%@)", cg.width, cg.height))
            } else if let onCopy = self.onCopySnapshotFrame {
                onCopy(cg)
                ToastHUD.show(message: L("已复制当前帧 PNG (%@×%@)", cg.width, cg.height))
            } else {
                ClipboardAndSave.copyToClipboard(cgImage: cg, scaleFactor: scr?.backingScaleFactor ?? 2.0)
                ToastHUD.show(message: L("已复制当前帧 PNG (%@×%@)", cg.width, cg.height))
            }
        }
    }

    func syncPlayButton() {
        playBtn?.title = isPlaying ? L("暂停") : L("播放")
        playBtn?.symbolName = isPlaying ? "pause.fill" : "play.fill"
    }

    func syncTimelineAndReadouts() {
        timelineView?.totalSourceDuration = max(0.1, plan.totalDuration)
        timelineView?.clips = plan.clips
        timelineView?.speedMultiplier = plan.speed.rawValue
        timelineView?.selectedClipIndex = min(max(0, selectedClipIndex), max(0, plan.clips.count - 1))
        timelineView?.playheadTimelineSec = min(plan.sourceKeptDuration, max(0, playheadTimelineSec))
        updateTimeLabel()
        syncMediaInfo()
    }

    func syncEditingControlsState() {
        let interactive = !isExporting && !isEditingCrop
        undoBtn?.isEnabled = interactive && history.canUndo
        redoBtn?.isEnabled = interactive && history.canRedo
        splitBtn?.isEnabled = interactive
        deleteClipBtn?.isEnabled = interactive && plan.clips.count > 1
        cropBtn?.isEnabled = interactive
        cropBtn?.style = plan.hasCrop ? .accent : .ghost
        snapshotBtn?.isEnabled = interactive

        playBtn?.isEnabled = interactive
        stepBackBtn?.isEnabled = interactive
        stepFwdBtn?.isEnabled = interactive
        resetAllBtn?.isEnabled = interactive && history.hasEdits
        saveBtn?.isEnabled = !isExporting
        copyBtn?.isEnabled = !isExporting

        if let m = muteBtn {
            let canMute = interactive && hasAudioTrack
            m.isEnabled = canMute
            m.style = plan.muteAudio ? .amberSoft : .ghost
            m.symbolName = plan.muteAudio ? "speaker.slash.fill" : "speaker.wave.2"
            m.toolTip = hasAudioTrack
                ? (plan.muteAudio ? L("已静音：导出将移除音轨（点击恢复声音）") : L("点击一键静音并移除导出音轨"))
                : L("当前视频不含音轨")
        }
    }

    func updateTimeLabel() {
        let fmtSec = { (v: Double) in String(format: "%.1fs", v) }
        let curOut = playheadTimelineSec / max(0.25, plan.speed.rawValue)
        let totalOut = plan.outputDuration
        if plan.clips.count > 1 {
            timeLabel?.stringValue = L("%@ / %@ · %@ 段", fmtSec(curOut), fmtSec(totalOut), plan.clips.count)
        } else {
            timeLabel?.stringValue = "\(fmtSec(curOut)) / \(fmtSec(totalOut))"
        }
    }

    func syncMediaInfo() {
        var parts: [String] = [sourceFormat.badgeTitle]
        if mediaPixelSize.width >= 2 && mediaPixelSize.height >= 2 {
            var tempPlan = plan
            if isEditingCrop { tempPlan.normalizedCropRect = cropDraftRect }
            let outSize = tempPlan.pixelCropRect(for: mediaPixelSize, evenAligned: true).size
            parts.append("\(Int(outSize.width)) × \(Int(outSize.height))")
        }
        if let track = gifTrack { parts.append(L("%@ 帧", track.frameCount)) }
        if plan.speed != .normal { parts.append(plan.speed.label) }
        if plan.muteAudio && plan.outputFormat == .mp4 { parts.append(L("静音")) }
        if sourceFormat == .mp4 && plan.outputFormat == .gif { parts.append("→ GIF") }
        mediaInfo.stringValue = parts.joined(separator: " · ")
    }

    enum ExportTarget { case copy, quickSave, saveAs(URL) }

    func exportCopy() { runExport(mode: .copy) }
    func exportSave(chooseLocation: Bool = NSEvent.modifierFlags.contains(.option)) {
        guard !completed, !isExporting, sourceURL != nil else { return }
        guard chooseLocation else { runExport(mode: .quickSave); return }
        // 先确认路径再提交裁剪、导出和回收原片，取消面板时保留整个编辑会话。
        guard let destination = onChooseSaveURL?(plan.outputFormat), !completed else { return }
        runExport(mode: .saveAs(destination))
    }

    private func runExport(mode: ExportTarget) {
        guard !isExporting, let srcURL = sourceURL else { return }
        if isEditingCrop { exitCropMode(commit: true) }
        let outFormat = plan.outputFormat
        if plan.isIdentityExport {
            deliverResult(mode: mode, url: srcURL, format: outFormat)
            return
        }
        isExporting = true
        pausePlayback()
        timelineView?.isInteractive = false
        syncEditingControlsState()
        timeLabel?.stringValue = (sourceFormat == .mp4 && outFormat == .gif)
            ? L("正在转换为 GIF…")
            : L("正在导出 %@…", outFormat.badgeTitle)

        let outURL = srcURL.deletingLastPathComponent()
            .appendingPathComponent("Peekly-edit-\(Int(Date().timeIntervalSince1970 * 1000)).\(outFormat.rawValue)")
        let activePlan = plan

        exportTask = Task { [weak self] in
            let exported = await MediaClipExporter.export(
                sourceURL: srcURL,
                plan: activePlan,
                outputURL: outURL
            )
            await MainActor.run { [weak self] in
                guard let self, !self.completed else {
                    try? FileManager.default.removeItem(at: outURL)
                    return
                }
                self.exportTask = nil
                if let finalURL = exported {
                    if finalURL != srcURL { try? FileManager.default.removeItem(at: srcURL) }
                    self.deliverResult(mode: mode, url: finalURL, format: outFormat)
                } else {
                    self.isExporting = false
                    self.timelineView?.isInteractive = true
                    self.syncEditingControlsState()
                    self.updateTimeLabel()
                    ToastHUD.show(message: L("导出失败，请调整剪辑区间后重试"))
                }
            }
        }
    }

    private func deliverResult(mode: ExportTarget, url: URL, format: RecordingFormat) {
        switch mode {
        case .copy:      finishWith(.copy(url, format))
        case .quickSave: finishWith(.quickSave(url, format))
        case .saveAs(let destination): finishWith(.saveAs(url, format, destination: destination))
        }
    }

    func finishWith(_ result: Result) {
        guard !completed else { return }
        completed = true
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        gifTimer?.invalidate(); gifTimer = nil
        thumbTask?.cancel(); thumbTask = nil
        exportTask?.cancel(); exportTask = nil
        imageGenerator?.cancelAllCGImageGeneration(); imageGenerator = nil
        if let obs = timeObserver { player?.removeTimeObserver(obs); timeObserver = nil }
        timelineView?.sourceThumbnails = []
        gifImageView?.image = nil
        gifSource = nil; gifTrack = nil
        player?.pause(); player = nil; playerLayer = nil
        let cb = onComplete; onComplete = nil
        onCopySnapshotFrame = nil; onPinSnapshotFrame = nil
        window?.delegate = nil; window?.orderOut(nil); window = nil
        cb?(result)
    }

    // MARK: - 剪映式剪辑交互（分割 / 删除 / 边缘微调 / 全局撤销重做 / 裁剪闭环）

    func splitAtPlayhead() {
        guard !isExporting, !isEditingCrop else { return }
        pausePlayback()
        var newIdx: Int?
        let ok = history.commit { p in
            newIdx = p.split(atTimelineSeconds: playheadTimelineSec)
            return newIdx != nil
        }
        guard ok, let idx = newIdx else {
            ToastHUD.show(message: L("指针离片段边缘过近，无法分割"))
            return
        }
        selectedClipIndex = idx
        activePlaybackClipIndex = idx
        syncTimelineAndReadouts()
        syncEditingControlsState()
    }

    func deleteSelectedClip() {
        guard !isExporting, !isEditingCrop else { return }
        guard plan.clips.count > 1 else {
            ToastHUD.show(message: L("至少保留 1 个片段；先用「分割」切开再删除不要的部分"))
            return
        }
        pausePlayback()
        let targetIdx = min(plan.clips.count - 1, max(0, selectedClipIndex))
        let removedStartTL = plan.timelineRanges()[targetIdx].start
        var nextIdx: Int?
        let ok = history.commit { p in
            nextIdx = p.deleteClip(at: targetIdx)
            return nextIdx != nil
        }
        guard ok, let idx = nextIdx else { return }
        selectedClipIndex = idx
        activePlaybackClipIndex = idx
        playheadTimelineSec = min(plan.sourceKeptDuration, removedStartTL)
        let mapped = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        seekSmoothly(toSourceSeconds: mapped.sourceTime, clipIndex: mapped.clipIndex)
        syncTimelineAndReadouts()
        syncEditingControlsState()
    }

    func handleClipEdgeTrim(clipIndex: Int, isStart: Bool, rawSourceSec: Double) {
        guard !isExporting else { return }
        var changed = false
        history.updateWithoutHistory { p in
            changed = p.trimClipEdge(at: clipIndex, isStart: isStart, toSourceTime: rawSourceSec)
        }
        guard changed, plan.clips.indices.contains(clipIndex) else { return }
        let tlRanges = plan.timelineRanges()
        let edgeTL = isStart ? tlRanges[clipIndex].start : tlRanges[clipIndex].end
        let edgeSrc = isStart ? plan.clips[clipIndex].start : plan.clips[clipIndex].end
        playheadTimelineSec = edgeTL
        activePlaybackClipIndex = clipIndex
        syncTimelineAndReadouts()
        seekSmoothly(toSourceSeconds: edgeSrc, clipIndex: clipIndex)
    }

    func handleScrubTimeline(seconds: Double, clipIndex: Int) {
        guard !isExporting else { return }
        pausePlayback()
        playheadTimelineSec = max(0, min(plan.sourceKeptDuration, seconds))
        selectedClipIndex = min(plan.clips.count - 1, max(0, clipIndex))
        let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        activePlaybackClipIndex = pos.clipIndex
        seekSmoothly(toSourceSeconds: pos.sourceTime, clipIndex: pos.clipIndex)
        updateTimeLabel()
    }

    func performUndo() {
        guard !isExporting, !isEditingCrop, history.undo() else { return }
        applyAfterHistoryRestore()
    }

    func performRedo() {
        guard !isExporting, !isEditingCrop, history.redo() else { return }
        applyAfterHistoryRestore()
    }

    func performResetAll() {
        guard !isExporting, !isEditingCrop, history.resetAll() else { return }
        applyAfterHistoryRestore()
    }

    private func applyAfterHistoryRestore() {
        pausePlayback()
        selectedClipIndex = min(max(0, selectedClipIndex), max(0, plan.clips.count - 1))
        playheadTimelineSec = min(plan.sourceKeptDuration, max(0, playheadTimelineSec))
        let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        activePlaybackClipIndex = pos.clipIndex
        player?.isMuted = plan.muteAudio
        speedSeg?.selectedIndex = MediaEditSpeed.allCases.firstIndex(of: plan.speed) ?? 1
        gifQualitySeg?.selectedIndex = GIFExportQuality.allCases.firstIndex(of: plan.gifQuality) ?? 1
        formatSeg?.selectedIndex = (plan.outputFormat == .gif) ? 1 : 0
        layoutControlRows()
        updatePreviewViewportLayout()
        syncTimelineAndReadouts()
        syncEditingControlsState()
        seekSmoothly(toSourceSeconds: pos.sourceTime, clipIndex: pos.clipIndex)
    }

    func enterCropMode() {
        guard !isExporting, !isEditingCrop else { return }
        pausePlayback()
        isEditingCrop = true
        cropBeforeEdit = plan.normalizedCropRect
        cropDraftRect = plan.normalizedCropRect
        cropOverlay?.normalizedCropRect = cropDraftRect
        cropOverlay?.aspectPreset = .free
        cropRatioSeg?.selectedIndex = 0
        cropOverlay?.isEditingCrop = true
        layoutControlRows()
        updatePreviewViewportLayout()
        syncEditingControlsState()
        syncMediaInfo()
    }

    func exitCropMode(commit: Bool) {
        guard isEditingCrop else { return }
        let draft = MediaClipEditPlan.sanitizedCropRect(cropDraftRect)
        isEditingCrop = false
        cropOverlay?.isEditingCrop = false
        if commit {
            _ = history.commit { p in
                guard p.normalizedCropRect != draft else { return false }
                p.normalizedCropRect = draft
                return true
            }
        } else {
            cropDraftRect = cropBeforeEdit
        }
        layoutControlRows()
        updatePreviewViewportLayout()
        syncEditingControlsState()
        syncMediaInfo()
    }

    func handleCropAspectSelected(index: Int) {
        guard isEditingCrop, CropAspectPreset.allCases.indices.contains(index) else { return }
        let preset = CropAspectPreset.allCases[index]
        cropOverlay?.aspectPreset = preset
        if let fitted = preset.centeredNormalizedRect(for: mediaPixelSize) {
            cropDraftRect = fitted
            cropOverlay?.normalizedCropRect = fitted
            syncMediaInfo()
        }
    }

    func resetDraftCrop() {
        guard isEditingCrop else { return }
        cropDraftRect = nil
        cropOverlay?.aspectPreset = .free
        cropRatioSeg?.selectedIndex = 0
        cropOverlay?.normalizedCropRect = nil
        syncMediaInfo()
    }

    func handleEscapePriority() -> Bool {
        if isEditingCrop { exitCropMode(commit: false); return true }
        return false
    }

    func handleReturnKey() {
        if isEditingCrop { exitCropMode(commit: true); return }
        exportCopy()
    }

    func stepPlayhead(direction: Int, largeStep: Bool) {
        guard !isExporting else { return }
        pausePlayback()
        let delta: Double
        if sourceFormat == .gif, !largeStep, let track = gifTrack, track.frameCount > 1 {
            let curPos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
            let curIdx = track.frameIndex(at: curPos.sourceTime)
            let stepDur = track.delays.indices.contains(curIdx) ? track.delays[curIdx] : 0.1
            delta = Double(direction) * max(0.05, stepDur)
        } else {
            delta = Double(direction) * (largeStep ? 1.0 : 0.1) * plan.speed.rawValue
        }
        playheadTimelineSec = max(0, min(plan.sourceKeptDuration, playheadTimelineSec + delta))
        let pos = plan.sourcePosition(forTimelineSeconds: playheadTimelineSec)
        selectedClipIndex = pos.clipIndex
        activePlaybackClipIndex = pos.clipIndex
        timelineView?.playheadTimelineSec = playheadTimelineSec
        timelineView?.selectedClipIndex = selectedClipIndex
        seekSmoothly(toSourceSeconds: pos.sourceTime, clipIndex: pos.clipIndex)
        updateTimeLabel()
    }

    func handleSpeedSelected(index: Int) {
        guard !isExporting, MediaEditSpeed.allCases.indices.contains(index) else { return }
        let next = MediaEditSpeed.allCases[index]
        _ = history.commit { p in
            guard p.speed != next else { return false }
            p.speed = next
            return true
        }
        if isPlaying, sourceFormat == .mp4 { player?.rate = Float(plan.speed.rawValue) }
        syncTimelineAndReadouts()
        syncEditingControlsState()
    }

    func handleGIFQualitySelected(index: Int) {
        guard !isExporting, GIFExportQuality.allCases.indices.contains(index) else { return }
        let next = GIFExportQuality.allCases[index]
        _ = history.commit { p in
            guard p.gifQuality != next else { return false }
            p.gifQuality = next
            return true
        }
        syncEditingControlsState()
        syncMediaInfo()
    }

    func toggleMute() {
        guard !isExporting, sourceFormat == .mp4, hasAudioTrack else { return }
        _ = history.commit { p in p.muteAudio.toggle(); return true }
        player?.isMuted = plan.muteAudio
        syncEditingControlsState()
        syncMediaInfo()
    }

    func handleOutputFormatSelected(index: Int) {
        guard !isExporting, sourceFormat == .mp4 else { return }
        let next: RecordingFormat = (index == 1) ? .gif : .mp4
        formatSeg?.selectedIndex = (next == .gif) ? 1 : 0
        _ = history.commit { p in
            guard p.outputFormat != next else { return false }
            p.outputFormat = next
            return true
        }
        layoutControlRows()
        syncEditingControlsState()
        syncTimelineAndReadouts()
    }

    func togglePlay() {
        guard !isExporting, !isEditingCrop else { return }
        if isPlaying { pausePlayback() } else { startPlayback() }
    }
}
