#if DEBUG
import AppKit
import Carbon
import MSnipCore

@MainActor
extension DebugSettingsSnapshot {
    /// 模拟菜单已打开、动作到达时尚未开始采样。无需读取屏幕或写入剪贴板。
    static func auditRecordingMenu() -> [String] {
        let app = AppController(config: AppConfig())
        let session = RegionRecordingSession()
        app.capture = .recording(session)
        guard !app.capture.isIdle, app.capture.allowsTextTranslation else { return ["Recording blocked manual translation"] }
        var completions = 0
        session.onComplete = { _ in completions += 1 }
        for phase: RecordingPhase in [.adjusting, .countdown(3), .recording, .paused, .encoding, .trimming, .saving] {
            session.phase = phase
            let menu = NSMenu()
            app.addRecordingItems(to: menu, phase: phase)
            let actions = menu.items.filter(\.isEnabled).compactMap(\.action)
            let finish = actions.contains(#selector(AppController.finishActiveRecordingFromMenu))
            let discard = actions.contains(#selector(AppController.cancelActiveRecordingFromMenu))
            guard finish == [.recording, .paused, .trimming].contains(phase),
                  discard == ![.saving, .trimming].contains(phase) else { return ["Unexpected recording menu for \(phase)"] }
            if !finish { app.finishActiveRecordingFromMenu() }
            if !discard { app.cancelActiveRecordingFromMenu() }
            guard completions == 0 else { return ["Stale menu action discarded recording in \(phase)"] }
        }
        session.phase = .recording
        session.togglePause()
        guard session.controlBar.phase == .paused else { return ["Pause did not reach control bar"] }
        session.togglePause()
        guard session.controlBar.phase == .recording else { return ["Resume did not reach control bar"] }
        session.cancel()
        session.cancel()
        return completions == 1 ? [] : ["Recording cancellation must complete exactly once"]
    }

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
                let view = sampleOverlay(on: screen, image: image)
                let window = OverlayWindow(screen: screen, contentView: view)
                let layer = window.contentView?.layer
                if window.colorSpace?.cgColorSpace.map({ CFEqual($0, space) }) != true ||
                    layer?.contents as AnyObject? !== image || layer?.contentsScale != scale {
                    failures.append("Overlay changed frozen image, color space or scale (\(name), \(scale)x)")
                }
                // 只用离屏样本验证原位翻译与双栏共用底图，避免触发真实识字或云端请求。
                let rect = CGRect(x: 0, y: 0, width: 60, height: 40)
                view.doc.append(Annotation(payload: .rect(rect.insetBy(dx: 5, dy: 5)), style: AnnotationStyle()))
                let overlay = InPlaceTranslationOverlayView(frame: rect)
                view.inPlaceTranslateView = overlay
                overlay.source = .init(rect: rect, annotations: view.doc.objects, image: image, recognition: Task { [] })
                if view.currentExportableImage(for: rect, plainForOCR: true) !== image ||
                    view.inPlaceSource(for: rect.offsetBy(dx: 1, dy: 0)) != nil {
                    failures.append("In-place OCR source did not match selection")
                }
                view.doc.modifyWithHistory(at: 0) { $0.translate(dx: 1, dy: 0) }
                if view.inPlaceSource(for: rect) != nil { failures.append("In-place OCR kept a stale annotation") }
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

    /// 没有控件命中接口时，用从前到后排列的窗口信息复现自绘聊天区，测试不读取真实桌面。
    static func auditSelectionWindow() -> [String] {
        let frame = CGRect(x: -900, y: 35, width: 820, height: 620)
        let point = CGPoint(x: -415, y: 270)
        func row(_ id: UInt32, _ pid: pid_t, _ rect: CGRect, layer: Int = 0) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
             kCGWindowBounds as String: rect.dictionaryRepresentation,
             kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0]
        }
        let chat = row(10, 42, frame)
        let overlay = CGRect(x: -490, y: 180, width: 180, height: 140)
        func target(_ windows: [[String: Any]], at p: CGPoint = point, status: AXError = .notImplemented,
                    secure: Bool = false) -> CGWindowID? {
            SelectionAXReader.menuWindowID(at: p, pid: 42, frame: frame, status: status, secure: secure, windows: windows)
        }
        guard target([chat]) == 10, target([row(11, 43, .zero), chat]) == 10,
              target([chat], status: .cannotComplete) == nil, target([chat], status: .noValue) == nil,
              target([chat], status: .success) == nil, target([chat], secure: true) == nil,
              target([row(0, 42, frame)]) == nil, target([row(11, 42, frame, layer: 3)]) == nil,
              target([chat], at: .zero) == nil, target([]) == nil,
              target([row(11, 43, frame), chat]) == nil,
              target([row(11, 42, overlay, layer: 3), chat]) == nil,
              target([row(11, 42, frame.offsetBy(dx: 12, dy: 0))]) == nil,
              target([row(11, 42, frame), chat]) == nil else {
            return ["Menu copy requires one unobscured, focused window"]
        }
        return []
    }

    /// 在独立偏好域和剪贴板中走一遍主动取词、授权与撤销，不给实际应用授权。
    static func auditSelectionRule(to dir: URL, suffix: String) -> [String] {
        let suite = UUID().uuidString
        let board = NSPasteboard.withUniqueName()
        let defaults = UserDefaults(suiteName: suite)!
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        guard let rule = SelectionAppRule("com.example.reader", defaults: defaults), !rule.enabled,
              SelectionAppRule("com.apple.Passwords", defaults: defaults) == nil,
              SelectionAppRule(nil, defaults: defaults) == nil else { return ["Invalid default selection rule"] }
        board.clearContents()
        board.setString("original", forType: .string)
        func copy(menu: Bool, extraType: NSPasteboard.PasteboardType? = nil) -> Bool {
            guard let snapshot = TranslationPasteboard(board, owned: false) else { return false }
            board.clearContents()
            board.setString("selected", forType: .string)
            if let extraType { board.setData(Data([1]), forType: extraType) }
            return SelectionTextGrabber.finishCopy(snapshot, from: "com.example.reader", menuPressed: menu).restoredMenuText
        }
        guard !copy(menu: false), !copy(menu: true, extraType: .pdf), !copy(menu: true, extraType: .png),
              !copy(menu: true, extraType: .init("public.tab-separated-values-text")), copy(menu: true),
              board.string(forType: .string) == "original" else { return ["Unexpected menu copy eligibility or restore"] }

        let owner = TextTranslateWindowController()
        owner.debugPrepareParallelForAudit()
        guard let panel = owner.window, let root = panel.contentView, let button = owner.selectionRuleButton else {
            return ["Missing selection action"]
        }
        defer { owner.windowWillClose(Notification(name: NSWindow.willCloseNotification)) }
        panel.setContentSize(panel.minSize)
        var available = true
        owner.canEnableSelection = { available }
        func configure(_ restored: Bool) {
            owner.configureSelectionRule(rule, name: "Reader", restoredMenuText: restored)
            owner.relayoutContent()
        }
        func choices() -> [NSAccessibilityElement]? {
            guard button.accessibilityPerformPress(), let view = MSnipOptionPopover.shared.debugContentView,
                  let table = view.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView }).first,
                  let rows = table.accessibilityChildren() as? [NSAccessibilityElement], rows.count == 2 else { return nil }
            return rows
        }
        configure(false)
        guard button.isHidden else { return ["Offered menu copy without a verified result"] }
        configure(true)
        guard let options = choices(), !rule.enabled, let menu = MSnipOptionPopover.shared.debugContentView else {
            return ["Opening selection choices changed consent"]
        }
        // 离屏弹窗没有宿主窗口，显式沿用翻译小窗的外观，让动态文字与背景在同一模式下解析。
        menu.appearance = panel.appearance
        menu.effectiveAppearance.performAsCurrentDrawingAppearance {
            writePNG(menu, named: "\(suffix)-selection-rule", to: dir, background: MSnipUITheme.cardSolid)
        }
        guard options[1].accessibilityPerformPress(), button.isToggledOn,
              SelectionAppRule("com.example.Reader", defaults: defaults)?.enabled == true,
              SelectionAppRule("com.example.other", defaults: defaults)?.enabled == false else {
            return ["Selection consent must be specific to the source app"]
        }
        configure(false)
        let failures = checkRow([button, owner.pasteBackBtn, owner.copyBtn], "Selection footer")
        writePNG(root, named: "\(suffix)-selection-enabled", to: dir, background: ResultTheme.canvasBg)
        guard choices()?[0].accessibilityPerformPress() == true, !rule.enabled, !button.isToggledOn,
              let stale = choices() else { return ["Cannot revoke selection consent"] }
        available = false
        owner.refreshSelectionAvailability()
        _ = stale[1].accessibilityPerformPress()
        return button.isHidden && !rule.enabled ? failures : ["Disabled selection accepted a stale action"]
    }

    /// 用隔离剪贴板和模拟编辑器验证按键、选区与恢复，不向前台应用发送按键。
    static func auditFocusedCopy() -> [String] {
        var problems: [String] = [], done = false
        Task { @MainActor in
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally(); done = true }
            board.clearContents()
            board.setString("original", forType: .string)
            let denied = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { problems.append("Selected all after copy was denied") }
                return false
            }) { nil }
            guard case .failure(.missingAccessibility) = denied, board.string(forType: .string) == "original" else {
                problems.append("Denied command must preserve clipboard and abort the operation")
                return
            }
            var selected = false
            let all = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { selected = true }
                if key == kVK_ANSI_C && selected { board.clearContents(); board.setString("full", forType: .string) }
                return true
            }) { nil }
            let full = try? all.get()
            if full?.replacesWholeInput != true || full?.sourceText != "full" {
                problems.append("Missing full input fallback")
            }
            let changed = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { problems.append("Reselected modified input") }
                board.clearContents()
                board.setString("edited", forType: .string)
                return true
            }, expectedSelection: "full") { nil }
            guard case .failure(.selectionChanged) = changed else { problems.append("Modified input accepted"); return }
            let moved = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { _ in
                problems.append("Sent key after focus moved")
                return true
            }) { .controlChanged }
            guard case .failure(.controlChanged) = moved else { problems.append("Lost focus failure"); return }
            let late = await SelectionTextGrabber.copyFromFocusedInput(board: board, sendKey: { key in
                if key == kVK_ANSI_A { problems.append("Selected all on late copy") }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    board.clearContents()
                    board.setString("selected", forType: .string)
                }
                return true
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
                return true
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
