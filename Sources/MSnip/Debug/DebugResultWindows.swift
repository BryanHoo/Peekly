#if DEBUG
import AppKit
import Carbon
import MSnipCore

@MainActor
extension DebugSettingsSnapshot {
    static func sampleOverlay(on screen: NSScreen, image: CGImage) -> OverlayView {
        OverlayView(snapshot: ScreenSnapshot(screen: screen, displayID: 0, cgImage: image),
                    regionDetector: RegionDetector(windows: [], chrome: .empty, primaryScreenHeight: screen.frame.height),
                    initialColorIndex: 0, initialLineWidth: 2, colorCopyFormat: .hex,
                    showShortcutTips: false, lastHistorySelection: nil, pinHint: "")
    }

    /// 用等屏宽的短图模拟两种缩放比例，无需读取屏幕或分配整屏像素。
    static func auditFrozenImage() -> [String] {
        guard let screen = NSScreen.main else { return ["Missing display for overlay audit"] }
        var failures: [String] = []
        for name in [CGColorSpace.sRGB, CGColorSpace.displayP3] {
            for scale: CGFloat in [1, 2] {
                guard let space = CGColorSpace(name: name),
                      let image = sampleImage(width: Int(screen.frame.width * scale), height: 128, space: space)
                else { return ["Missing \(name) overlay sample"] }
                let window = OverlayWindow(screen: screen, contentView: sampleOverlay(on: screen, image: image))
                let layer = window.contentView?.layer
                if window.colorSpace?.cgColorSpace.map({ CFEqual($0, space) }) != true ||
                    layer?.contents as AnyObject? !== image || layer?.contentsScale != scale {
                    failures.append("Overlay changed frozen image, color space or scale (\(name), \(scale)x)")
                }
            }
        }
        return failures
    }

    /// 文字能装下并不代表能点到。逐行检查同级控件的真实边界，并在窗口坐标中命中按钮中心。
    static func checkRow(_ controls: [NSView?], _ name: String) -> [String] {
        var failures: [String] = []
        let visible = controls.compactMap { $0 }.filter { !$0.isHiddenOrHasHiddenAncestor }
        for (index, view) in visible.enumerated() {
            guard let parent = view.superview, let root = view.window?.contentView else { continue }
            if view.frame.isEmpty || !parent.bounds.contains(view.frame) {
                failures.append("\(name): \(view.frame) outside \(parent.bounds)")
            }
            for other in visible.prefix(index) where other.superview === parent && other.frame.intersects(view.frame) {
                failures.append("\(name): \(other.frame) overlaps \(view.frame)")
            }
            if view is NSTextField { continue }
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: root.superview)
            let hit = root.hitTest(point)
            if hit !== view && hit?.isDescendant(of: view) != true {
                failures.append("\(name): \(type(of: view)) at \(view.frame) unreachable")
            }
        }
        return failures
    }

    static func auditNarrowOCR(_ controller: OCRResultController, to dir: URL, suffix: String) -> [String] {
        guard let panel = controller.window, let root = panel.contentView else { return ["OCR unavailable"] }
        panel.delegate = nil
        panel.setContentSize(panel.minSize)
        controller.tableCopyButton.isHidden = false
        controller.relayoutContent()
        writePNG(root, named: "\(suffix)-ocr-narrow", to: dir, background: ResultTheme.canvasBg)
        return checkRow([controller.pinButton, controller.tableCopyButton, controller.copySourceFooterBtn, controller.copyButton], "OCR footer")
            + checkRow([controller.sourceLangPill, controller.swapLangBtn, controller.targetLangPill, controller.enginePill,
                        controller.retranslateBtn, controller.copyTransMiniBtn], "OCR languages")
    }

    static func auditFormula(_ controller: LatexResultController, sample: CGImage?, to dir: URL, suffix: String) -> [String] {
        controller.config = LatexRecognitionConfig()
        controller.ensureWindowCreated()
        guard let panel = controller.window, let root = panel.contentView else { return ["Formula unavailable"] }
        panel.delegate = nil
        defer { controller.previewView?.teardown() }
        if let sample {
            controller.imageView.image = NSImage(cgImage: sample, size: NSSize(width: sample.width / 2, height: sample.height / 2))
        }
        controller.codeTextView.string = #"\int_0^1 x^2\,dx = \frac{1}{3}"#
        controller.updateStatsLabel()
        controller.syncFormatPills()
        var failures = GeekAccessibility.audit(in: root).map { "Formula: " + $0 }
        for dark in [false, true] {
            if dark {
                panel.setContentSize(panel.minSize)
                controller.noticeLabel.stringValue = L("公式识别引擎")
                controller.noticeBanner.isHidden = false
            }
            controller.applyWindowTheme(dark: dark)
            controller.relayout()
            writePNG(root, named: "\(suffix)-formula-" + (dark ? "narrow" : "light"), to: dir, background: ResultTheme.canvasBg)
            failures += checkRow([controller.codeTitleLabel, controller.copyAsLabel, controller.codeScrollView] + controller.formatButtons, "Formula formats")
            failures += checkRow([controller.previewTitleLabel, controller.noticeBanner, controller.previewView], "Formula preview")
            failures += checkRow([controller.pinButton, controller.statsLabel, controller.copyButton], "Formula footer")
        }
        return failures
    }

    /// 用隔离剪贴板和模拟编辑器验证按键、选区与恢复，不向前台应用发送按键。
    static func auditFocusedCopy() -> [String] {
        var problems: [String] = [], done = false
        Task { @MainActor in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally(); done = true }
            board.clearContents()
            board.setString("original", forType: .string)
            var selected = false
            let all = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { selected = true }
                if key == kVK_ANSI_C && selected { board.clearContents(); board.setString("full", forType: .string) }
            }) { nil }
            let full = try? all.get()
            if full?.replacesWholeInput != true || full?.sourceText != "full" {
                problems.append("Missing full input fallback")
            }
            let changed = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { problems.append("Reselected modified input") }
                board.clearContents()
                board.setString("edited", forType: .string)
            }, expectedSelection: "full") { nil }
            guard case .failure(.selectionChanged) = changed else { problems.append("Modified input accepted"); return }
            let moved = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { _ in
                problems.append("Sent key after focus moved")
            }) { .controlChanged }
            guard case .failure(.controlChanged) = moved else { problems.append("Lost focus failure"); return }
            let late = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { problems.append("Selected all on late copy") }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    board.clearContents()
                    board.setString("selected", forType: .string)
                }
            }) { nil }
            let part = try? late.get()
            if part?.replacesWholeInput != false || part?.sourceText != "selected" {
                problems.append("Lost delayed selection")
            }
            if board.string(forType: .string) != "original" { problems.append("Focused copy lost clipboard") }
            let interrupted = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { _ in
                board.clearContents()
                board.setString("selection", forType: .string)
                board.clearContents()
                board.setString("user copy", forType: .string)
            }) { nil }
            guard case .failure(.clipboardUnavailable) = interrupted, board.string(forType: .string) == "user copy" else {
                problems.append("Grabbed or overwrote a newer user copy")
                return
            }
            // 模拟松手后已发出复制，但滚动取消了译标。应用先清空剪贴板，过一帧才写入图片。
            guard let snapshot = TranslationPasteboard(board, owned: false), SelectionTextGrabber.reserve() else {
                problems.append("Clipboard still reserved")
                return
            }
            await Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                SelectionTextGrabber.watchLateCopy(snapshot, from: "test", seconds: 0.35)
            }.value
            board.clearContents()
            try? await Task.sleep(nanoseconds: 35_000_000)
            board.setData(Data([1]), forType: .png)
            while SelectionTextGrabber.isBusy { try? await Task.sleep(nanoseconds: 15_000_000) }
            if board.string(forType: .string) != "user copy" { problems.append("Cancelled selection lost clipboard") }
        }
        let deadline = Date().addingTimeInterval(6)
        while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return done ? problems : ["Focused copy timed out"]
    }

    static func auditMediaThumbnail(_ sample: CGImage) -> [String] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        func load(_ data: Data) throws -> NSImage? {
            try data.write(to: url, options: .atomic)
            var done = false, result: NSImage?
            MediaThumbnailLoader.loadThumbnail(for: url, use: .shelfCard) { result = $0; done = true }
            let deadline = Date().addingTimeInterval(2)
            while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            guard done else { throw CocoaError(.fileReadUnknown) }
            return result
        }
        guard let png = ClipboardImagePromise.encodePNG(cgImage: sample, scaleFactor: 1) else { return ["Missing thumbnail fixture"] }
        do {
            guard try load(png) != nil, try load(Data([0])) == nil else { return ["Replaced file kept old thumbnail"] }
            guard try load(png) != nil else { return ["Repaired file blocked by thumbnail cooldown"] }
        } catch { return ["Thumbnail fixture failed: \(error)"] }
        return []
    }

    static func auditEditing(_ editor: RecordingTrimWindowController) -> [String] {
        var failures: [String] = []
        func check() {
            failures += checkRow([editor.mediaInfo, editor.gifQualitySeg, editor.formatSeg], "Trim header")
            failures += checkRow([editor.undoBtn, editor.redoBtn, editor.splitBtn, editor.deleteClipBtn, editor.cropBtn,
                                  editor.snapshotBtn, editor.speedSeg, editor.muteBtn, editor.cropRatioSeg, editor.resetCropBtn,
                                  editor.cancelCropBtn, editor.confirmCropBtn], "Trim tools")
            failures += checkRow([editor.playBtn, editor.stepBackBtn, editor.stepFwdBtn, editor.timeLabel, editor.resetAllBtn,
                                  editor.saveBtn, editor.copyBtn], "Trim footer")
            let crop = editor.isEditingCrop
            if (editor.copyBtn?.shortcutHint == "↩") == crop || editor.confirmCropBtn?.isHidden != !crop ||
                editor.gifQualitySeg?.isHidden != (crop || editor.plan.outputFormat != .gif) {
                failures.append("Trim: wrong default action or export controls")
            }
        }
        check()
        if editor.isEditingCrop {
            editor.exitCropMode(commit: false)
            check()
        } else {
            if editor.sourceFormat == .mp4 {
                editor.performUndo()
                check()
                editor.performRedo()
                check()
            }
            editor.enterCropMode()
            check()
            editor.cropDraftRect = CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
            editor.syncMediaInfo()
            let draft = editor.mediaInfo.stringValue
            let before = editor.plan, undo = editor.history.canUndo
            var requested: RecordingFormat?
            editor.sourceURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            editor.onChooseSaveURL = { requested = $0; return nil }
            editor.exportSave(chooseLocation: true)
            editor.sourceURL = nil
            if requested != before.outputFormat || editor.completed || editor.isExporting || !editor.isEditingCrop ||
                editor.plan != before || editor.history.canUndo != undo || editor.mediaInfo.stringValue != draft {
                failures.append("Trim: cancelling Save As discarded the edit session")
            }
            editor.handleReturnKey()
            if editor.isEditingCrop || !editor.plan.hasCrop || draft != editor.mediaInfo.stringValue {
                failures.append("Trim: confirming crop changed the preview dimensions")
            }
            check()
        }
        return failures
    }

    static func auditCollage(_ studio: CollageStudioController, sample: CGImage, to dir: URL, suffix: String) -> [String] {
        studio.ensureWindowBuilt()
        guard let win = studio.window, let root = win.contentView else { return ["Collage unavailable"] }
        win.delegate = nil
        var failures: [String] = []
        func snapshot(_ state: String) {
            studio.layoutUI()
            writePNG(root, named: "\(suffix)-collage-\(state)", to: dir, background: ResultTheme.canvasBg)
            failures += checkRow([studio.titleLabel, studio.countLabel, studio.addFileBtn, studio.addClipBtn, studio.addRecentBtn], "Collage imports")
            failures += checkRow([studio.stripScrollView, studio.stripHint, studio.clearBtn], "Collage filmstrip")
            failures += checkRow([studio.inspectorScroll, studio.annotateBtn, studio.pinBtn, studio.saveBtn, studio.copyBtn], "Collage exports")
            let editor = studio.inlineEditor
            failures += checkRow([editor.backBtn, editor.titleLabel, editor.cropBtn, editor.rotateBtn, editor.flipBtn, editor.revertBtn,
                                  editor.copyOutBtn, editor.pinOutBtn, editor.saveOutBtn, editor.primaryBtn], "Collage editor")
        }
        studio.syncControlsFromOptions()
        studio.applyTheme()
        studio.reloadFilmstrip()
        studio.refreshExportCaption()
        snapshot("default")
        failures += GeekAccessibility.audit(in: root).map { "Collage: " + $0 }
        studio.options.layout = .grid
        studio.options.watermark = .corner
        studio.syncControlsFromOptions()
        studio.items = (1...4).map { studio.makeSourceItem(title: "#\($0)", cgImage: sample, scaleFactor: 2) }
        studio.canvasView?.previewImage = ImageCollageStitcher.stitch(images: studio.items.map(\.cgImage), options: studio.options, maxRefSide: 640)
        if let cg = studio.canvasView?.previewImage { studio.lastRawExportSize = (cg.width, cg.height) }
        studio.reloadFilmstrip()
        studio.refreshExportCaption()
        snapshot("grid")
        studio.items += studio.items + studio.items
        studio.reloadFilmstrip()
        win.setContentSize(win.minSize)
        studio.layoutUI()
        studio.stripScrollView?.contentView.scroll(to: NSPoint(x: 66, y: 0))
        snapshot("narrow")
        studio.inlineEditor.enter(title: L("素材 #%@", 1), cgImage: sample, scaleFactor: 2, mode: .sourceItem(index: 0, hasBackup: true))
        snapshot("editor")
        studio.inlineEditor.enter(title: L("标注合成拼图"), cgImage: sample, scaleFactor: 2, mode: .stitchedCollage(hasRevert: true))
        snapshot("annotate")
        return failures
    }
}
#endif
