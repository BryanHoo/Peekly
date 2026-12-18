#if DEBUG
import AppKit
import Carbon
import Foundation
import MSnipCore

/// 仅 Debug 构建：`swift run MSnip --debug-render-settings <输出目录> [--lang en | zh-Hant]`
/// 离屏构建设置窗口并把各标签页（含滚动区完整内容）渲染为 PNG，用于检查不同界面语言下的截断与重叠；
/// 同时检查窗口控制器回收（退出码 3）、实况文本对位（退出码 4）、设置表单联动（退出码 5）与旁白可读性（退出码 6）。
/// 使用示例服务离屏渲染。真实切页、失焦与关闭回调的持久化审计使用内存替身，始终不触碰用户配置。
enum DebugSettingsSnapshot {
    /// 为 true 时三个设置弹窗只构建内容、不真正弹出（供离屏渲染）
    nonisolated(unsafe) static var suppressPopoverPresentation = false

    @MainActor
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--debug-render-settings"), flag + 1 < args.count else { return false }
        let outDir = URL(fileURLWithPath: args[flag + 1], isDirectory: true)
        var suffix = "zh"
        if let langFlag = args.firstIndex(of: "--lang"), langFlag + 1 < args.count {
            let lang = args[langFlag + 1]
            let lproj = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/\(lang).lproj")
            let table = lproj.appendingPathComponent("Localizable.strings")
            guard let dict = MSnipL10n.loadTable(contentsOf: table) else {
                fputs("cannot read \(table.path)\n", stderr)
                exit(1)
            }
            MSnipL10n.setOverrideTable(dict, language: MSnipL10n.resolveLanguage(preferredLocalizations: [lang]))
            suffix = lang
        }
        if let sFlag = args.firstIndex(of: "--surface"), sFlag + 1 < args.count,
           let parsed = AppSurfaceStyle(rawValue: args[sFlag + 1]) {
            GeekTheme.currentSurfaceStyle = parsed
        }
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        TruncationAudit.isRecording = true
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        // 回收检查：渲染完放掉强引用后，这些控制器必须被销毁（否则说明有循环引用，关窗释放会失效）
        weak var settingsProbe: TranslationSettingsWindow?
        weak var guideProbe: PermissionGuideController?
        weak var collageProbe: CollageStudioController?
        weak var ocrProbe: OCRResultController?
        weak var latexProbe: LatexResultController?
        weak var previewProbe: HistoryPreviewController?
        weak var textTranslateProbe: TextTranslateWindowController?
        weak var trimMP4Probe: RecordingTrimWindowController?
        weak var trimCropProbe: RecordingTrimWindowController?
        weak var trimGIFProbe: RecordingTrimWindowController?
        var formFailures: [String] = []
        var accessibilityFailures: [String] = []
        autoreleasepool {
            let settings = TranslationSettingsWindow(); settingsProbe = settings
            settings.debugRender(to: outDir, suffix: suffix)
            accessibilityFailures = (settings.window?.contentView.map { GeekAccessibility.audit(in: $0) } ?? ["Settings window unavailable"])
                + GeekAccessibility.selfTest()
            let axReport = settings.window?.contentView.map { GeekAccessibility.report(in: $0) } ?? []
            try? (axReport.joined(separator: "\n") + "\n").write(to: outDir.appendingPathComponent("a11y-report-\(suffix).txt"), atomically: true, encoding: .utf8)
            formFailures = settings.debugCheckFormBindings() + DebugSettingsPersistenceAudit.run()
            let guide = PermissionGuideController(); guideProbe = guide
            guide.debugRender(to: outDir, suffix: suffix)
            let ocr = OCRResultController(); ocrProbe = ocr
            let ocrSample = sampleOCRImage()
            ocr.debugPrepareForAudit(withTranslation: false, sampleImage: ocrSample)
            if let root = ocr.window?.contentView {
                ocr.applyWindowTheme(dark: false)
                writePNG(root, named: "\(suffix)-ocr-light", to: outDir, background: ResultTheme.canvasBg)
                ocr.debugPrepareForAudit(withTranslation: true, sampleImage: ocrSample)
                ocr.applyWindowTheme(dark: false)
                writePNG(root, named: "\(suffix)-ocr-translate-light", to: outDir, background: ResultTheme.canvasBg)
                accessibilityFailures += GeekAccessibility.audit(in: root)
                ocr.applyWindowTheme(dark: true)
                writePNG(root, named: "\(suffix)-ocr-translate-dark", to: outDir, background: ResultTheme.canvasBg)
            }
            accessibilityFailures += auditNarrowOCR(ocr, to: outDir, suffix: suffix)
            ocr.teardownWindowState()
            let latex = LatexResultController(); latexProbe = latex
            accessibilityFailures += auditFormula(latex, sample: ocrSample, to: outDir, suffix: suffix)
            let preview = HistoryPreviewController(); previewProbe = preview
            if let ocrSample {
                accessibilityFailures += preview.auditHeader(with: ocrSample, to: outDir, suffix: suffix)
            }
            preview.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            let textTrans = TextTranslateWindowController(); textTranslateProbe = textTrans
            textTrans.debugPrepareForAudit()
            if let root = textTrans.window?.contentView {
                textTrans.applyWindowTheme(dark: false)
                writePNG(root, named: "\(suffix)-text-translate-light", to: outDir, background: ResultTheme.canvasBg)
                textTrans.applyWindowTheme(dark: true)
                writePNG(root, named: "\(suffix)-text-translate-dark", to: outDir, background: ResultTheme.canvasBg)
                textTrans.debugPrepareParallelForAudit()
                textTrans.applyWindowTheme(dark: false)
                writePNG(root, named: "\(suffix)-text-translate-parallel-light", to: outDir, background: ResultTheme.canvasBg)
                textTrans.applyWindowTheme(dark: true)
                writePNG(root, named: "\(suffix)-text-translate-parallel-dark", to: outDir, background: ResultTheme.canvasBg)
                if let panel = textTrans.window {
                    panel.setContentSize(NSSize(width: panel.minSize.width, height: root.bounds.height))
                    textTrans.relayoutContent()
                    writePNG(root, named: "\(suffix)-text-translate-narrow", to: outDir, background: ResultTheme.canvasBg)
                }
            }
            textTrans.windowWillClose(Notification(name: NSWindow.willCloseNotification))
            if let stageSample = sampleImage(width: 640, height: 360) {
                formFailures += auditMediaThumbnail(stageSample)
                let trimMP4 = RecordingTrimWindowController(); trimMP4Probe = trimMP4
                trimMP4.debugPrepareForAudit(format: .mp4, sampleImage: stageSample)
                if let root = trimMP4.window?.contentView {
                    if let panel = trimMP4.window { ResultWindowChrome.applyAppearance(to: panel, dark: true) }
                    writePNG(root, named: "\(suffix)-recording-editor-mp4-dark", to: outDir, background: NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1))
                    accessibilityFailures += GeekAccessibility.audit(in: root).map { "RecordEditorMP4: " + $0 }
                    if let panel = trimMP4.window { ResultWindowChrome.applyAppearance(to: panel, dark: false) }
                    writePNG(root, named: "\(suffix)-recording-editor-mp4-light", to: outDir, background: NSColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 1))
                    trimMP4.handleOutputFormatSelected(index: 1)
                    writePNG(root, named: "\(suffix)-recording-editor-mp4-gif-light", to: outDir, background: NSColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 1))
                }
                accessibilityFailures += auditEditing(trimMP4)
                trimMP4.cancelAndClose()

                let trimCrop = RecordingTrimWindowController(); trimCropProbe = trimCrop
                trimCrop.debugPrepareForAudit(format: .mp4, sampleImage: stageSample, enterCrop: true)
                if let root = trimCrop.window?.contentView {
                    if let panel = trimCrop.window { ResultWindowChrome.applyAppearance(to: panel, dark: true) }
                    writePNG(root, named: "\(suffix)-recording-editor-crop-dark", to: outDir, background: NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 1))
                    accessibilityFailures += GeekAccessibility.audit(in: root).map { "RecordEditorCrop: " + $0 }
                    if let panel = trimCrop.window { ResultWindowChrome.applyAppearance(to: panel, dark: false) }
                    writePNG(root, named: "\(suffix)-recording-editor-crop-light", to: outDir, background: NSColor(srgbRed: 0.96, green: 0.965, blue: 0.975, alpha: 1))
                }
                accessibilityFailures += auditEditing(trimCrop)
                trimCrop.cancelAndClose()

                let trimGIF = RecordingTrimWindowController(); trimGIFProbe = trimGIF
                trimGIF.debugPrepareForAudit(format: .gif, sampleImage: stageSample)
                if let root = trimGIF.window?.contentView {
                    if let panel = trimGIF.window { ResultWindowChrome.applyAppearance(to: panel, dark: true) }
                    writePNG(root, named: "\(suffix)-recording-editor-gif-dark", to: outDir, background: .windowBackgroundColor)
                    accessibilityFailures += GeekAccessibility.audit(in: root).map { "RecordEditorGIF: " + $0 }
                }
                accessibilityFailures += auditEditing(trimGIF)
                trimGIF.cancelAndClose()
            }
        }
        formFailures += auditLongShotDelivery()
        formFailures += auditLongShotSelection()
        formFailures += LongShotSession.auditEdgeExport()
        accessibilityFailures += ShelfPanelController.auditScrollBounds(to: outDir, suffix: suffix)
        accessibilityFailures += LongShotControlBarView.auditControls()
        formFailures += auditQuickSaveDelivery()
        formFailures += ToastHUD.auditProgressPresentation()
        formFailures += auditFocusedCopy()
        formFailures += auditOverlayInput()
        renderCustomBars(to: outDir, suffix: suffix)
        autoreleasepool {
            let studio = CollageStudioController(); collageProbe = studio
            if let sample = sampleImage(width: 640, height: 400) {
                accessibilityFailures += auditCollage(studio, sample: sample, to: outDir, suffix: suffix)
            }
            if let root = studio.window?.contentView { accessibilityFailures += GeekAccessibility.audit(in: root).map { "Collage: " + $0 } }
        }
        accessibilityFailures += renderPopovers(to: outDir, suffix: suffix)
        let liveTextAligned = LiveTextAlignmentAudit.run(to: outDir)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let leaked = [("TranslationSettingsWindow", settingsProbe != nil), ("PermissionGuideController", guideProbe != nil),
                      ("CollageStudioController", collageProbe != nil), ("OCRResultController", ocrProbe != nil),
                      ("LatexResultController", latexProbe != nil), ("HistoryPreviewController", previewProbe != nil),
                      ("TextTranslateWindowController", textTranslateProbe != nil),
                      ("RecordingTrimWindowController(MP4)", trimMP4Probe != nil),
                      ("RecordingTrimWindowController(Crop)", trimCropProbe != nil),
                      ("RecordingTrimWindowController(GIF)", trimGIFProbe != nil)].filter(\.1).map(\.0)
        let report = leaked.isEmpty ? "All window controllers were released.\n"
            : leaked.map { "NOT RELEASED: \($0) is still alive after its window was dropped (retain cycle?)" }.joined(separator: "\n") + "\n"
        try? report.write(to: outDir.appendingPathComponent("release-report-\(suffix).txt"), atomically: true, encoding: .utf8)
        print("[release-audit] " + report, terminator: "")
        if TruncationAudit.writeReport(to: outDir, suffix: suffix) > 0 { exit(2) }
        if !leaked.isEmpty { exit(3) }
        if !liveTextAligned { exit(4) }
        if !formFailures.isEmpty {
            for failure in formFailures { print("[settings-audit] FAIL: \(failure)") }
            exit(5)
        }
        print("[settings-audit] Form bindings and persistence checks passed.")
        if !accessibilityFailures.isEmpty {
            for failure in accessibilityFailures { print("[a11y-audit] FAIL: \(failure)") }
            exit(6)
        }
        return true
    }

    /// 只向离屏画布派发事件，不写系统剪贴板，也不向前台应用发送按键。
    @MainActor
    private static func auditOverlayInput() -> [String] {
        let panel = RecordingDrawPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 60),
                                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        let editor = NSTextView(frame: panel.frame)
        panel.contentView?.addSubview(editor)
        guard panel.makeFirstResponder(editor), panel.level < .popUpMenu else {
            return ["Input method candidates obscured during editing"]
        }
        panel.makeFirstResponder(nil)
        guard panel.level == .screenSaver else { return ["Annotation panel level was not restored"] }

        guard let screen = NSScreen.main, let image = sampleImage(width: 640, height: 480),
              let up = NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 10,
                                          windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)
        else { return ["Missing selection fixture"] }
        let pins = PinManager()
        let first = pins.pin(cgImage: image, scaleFactor: 1, topLeftOnScreen: nil, screen: screen)
        let second = pins.pin(cgImage: image, scaleFactor: 2, topLeftOnScreen: nil, screen: screen)
        first.closePin()
        second.closePin()
        guard pins.restoreLastPin()?.imageScale == 2, pins.restoreLastPin()?.imageScale == 1,
              pins.restoreLastPin() == nil, pins.count == 2 else { return ["Closed pin restore order"] }
        pins.closeAll()

        let overlay = OverlayView(snapshot: ScreenSnapshot(screen: screen, displayID: 0, cgImage: image),
                                  regionDetector: RegionDetector(windows: [], chrome: .empty, primaryScreenHeight: screen.frame.height),
                                  initialColorIndex: 0, initialLineWidth: 2, colorCopyFormat: .hex,
                                  showShortcutTips: false, lastHistorySelection: nil, pinHint: "")
        var copies = 0
        overlay.onFinishCopy = { _, _, _ in copies += 1 }
        overlay.selection = CGRect(x: 10, y: 10, width: 200, height: 120)
        overlay.dragOp = .creatingSelection(anchor: .zero)
        overlay.mouseUp(with: up)
        for enabled in [true, false] {
            let legacy = Data("{\"autoSnapEnabled\":\(enabled)}".utf8)
            guard var config = try? JSONDecoder().decode(AppConfig.self, from: legacy),
                  config.autoSnapWindowEnabled == enabled, config.autoSnapControlEnabled == enabled else {
                return ["Auto-snap legacy settings lost"]
            }
            config.autoSnapControlEnabled = !enabled
            guard let data = try? JSONEncoder().encode(config),
                  let saved = try? JSONDecoder().decode(AppConfig.self, from: data),
                  saved.autoSnapWindowEnabled == enabled, saved.autoSnapControlEnabled != enabled else {
                return ["Independent auto-snap settings lost"]
            }
            overlay.configureAutoSnap(windows: enabled, controls: !enabled)
            overlay.setAutoSnapEnabled(false)
            overlay.setAutoSnapEnabled(true)
            guard overlay.autoSnapWindowEnabled == enabled, overlay.autoSnapControlEnabled != enabled else {
                return ["Temporary toggle changed auto-snap targets"]
            }
        }
        let external = Int64(getpid()) + 1
        let cases = [(external, 8, 0), (0, 15, 1), (Int64(getpid()), 20, 2), (external, 300, 3)]
        for (pid, delay, expected) in cases {
            guard let key = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true) else { return ["Missing copy event"] }
            key.flags = .maskCommand
            key.timestamp = UInt64(up.timestamp * 1_000_000_000) + UInt64(delay) * 1_000_000
            key.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
            guard let event = NSEvent(cgEvent: key), overlay.performKeyEquivalent(with: event), copies == expected else {
                return ["Unexpected copy after drag at +\(delay)ms: \(copies)"]
            }
        }
        return []
    }

    /// 用队列里尚待处理的帧模拟用户点击完成，同时覆盖双击和导出期间取消。
    @MainActor
    private static func auditLongShotDelivery() -> [String] {
        guard let frame = sampleImage(width: 160, height: 120) else { return ["Missing long screenshot fixture"] }
        let copy = LongShotSession(), cancel = LongShotSession()
        var copies = 0, cancellations = 0, drained = 0, failures: [String] = []
        copy.onComplete = { result in
            if case .copied(let image, _) = result, image.width == frame.width, image.height == frame.height { copies += 1 }
            else { failures.append("Long screenshot lost its queued frame") }
        }
        cancel.onComplete = { result in
            if case .cancelled = result { cancellations += 1 }
            else { failures.append("Cancelled long screenshot was delivered") }
        }
        for session in [copy, cancel] {
            let stitcher = session.stitcher
            session.sampler.stop { _ = stitcher.ingest(frame: frame) }
            session.handleControlAction(.finishCopy)
            session.handleControlAction(.finishCopy)
            session.sampler.stop { Task { @MainActor in drained += 1 } }
        }
        if copies != 0 { failures.append("Long screenshot rendered synchronously on the UI thread") }
        cancel.cancel()
        let deadline = Date().addingTimeInterval(2)
        while (drained < 2 || copies < 1) && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        if drained != 2 || copies != 1 || cancellations != 1 { failures.append("Each long screenshot must complete exactly once") }
        return failures
    }

    /// 连续快存必须按入队顺序交付，回主线程时文件已可读，且使用每次请求自己的格式与缩放设置。
    @MainActor
    private static func auditQuickSaveDelivery() -> [String] {
        guard let image = sampleImage(width: 160, height: 120) else { return ["Missing quick save fixture"] }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MSnipQuickSave-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var delivered: [Int] = [], failures: [String] = []
        for (index, format) in [CaptureExportFormat.png, .jpeg, .png].enumerated() {
            ClipboardAndSave.quickSaveImage(cgImage: image, scaleFactor: 2, directory: .selected(dir.path),
                                            format: format, exportAt1x: index == 1, filenameTemplate: "check-{w}-{h}") { url in
                delivered.append(index)
                guard let url, url.pathExtension == format.fileExtension, url.lastPathComponent.hasPrefix("check-160-120"),
                      let bytes = try? Data(contentsOf: url), let bitmap = NSBitmapImageRep(data: bytes),
                      bitmap.pixelsWide == (index == 1 ? 80 : 160),
                      bitmap.pixelsHigh == (index == 1 ? 60 : 120) else {
                    failures.append("Quick save delivered a missing file or wrong format/scale")
                    return
                }
            }
        }
        // 模拟用户确认另存路径后马上退出，两个保存队列都应写完文件再返回。
        let chosen = dir.appendingPathComponent("chosen.png")
        ClipboardAndSave.saveImage(image, scaleFactor: 2, to: chosen, requested: .png, exportAt1x: true) { url in
            if url != chosen || (try? Data(contentsOf: url)).flatMap({ NSBitmapImageRep(data: $0) })?.pixelsWide != 80 { failures.append("Save As lost the requested scale") }
            delivered.append(3)
        }
        let session = RegionRecordingSession()
        session.saveDirHint = dir.path
        let source = dir.appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: source) }
        do { try Data([1, 2, 3]).write(to: source) } catch { return ["Missing recording fixture"] }
        var recordings = 0
        session.onComplete = { outcome in
            if case .savedFile(let url, .mp4, _) = outcome, (try? Data(contentsOf: url)) == Data([1, 2, 3]) {
                recordings += 1
            } else { failures.append("Recording save was interrupted") }
        }
        session.deliverRecording(source, format: .mp4, mode: .quickSave)
        session.cancel()
        if !delivered.isEmpty || recordings != 0 { failures.append("Synchronous save callback") }
        ClipboardAndSave.flushPendingSaves()
        if !FileManager.default.fileExists(atPath: chosen.path) || FileManager.default.fileExists(atPath: source.path) {
            failures.append("Exit did not flush pending saves")
        }
        let deadline = Date().addingTimeInterval(2)
        while (delivered.count < 4 || recordings == 0) && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        if recordings != 1 || delivered != [0, 1, 2, 3] { failures.append("Quick saves must complete exactly once, in request order") }
        if (try? FileManager.default.contentsOfDirectory(atPath: dir.path).count) != 5 { failures.append("A quick save was overwritten") }
        return failures
    }

    /// 自绘的截图工具栏、录屏控制栏、长截图控制栏、速览卡与暂存架侧栏（固定槽位最容易被长译文撑破）
    @MainActor
    private static func renderCustomBars(to dir: URL, suffix: String) {
        let bg = NSColor(white: 0.55, alpha: 1)
        for (modeSuffix, appName) in [("", NSAppearance.Name.darkAqua), ("-light", NSAppearance.Name.aqua)] {
            let app = NSAppearance(named: appName)
            let toolbar = ToolbarView()
            toolbar.appearance = app
            let toolStates: [(String, (ToolbarView) -> Void)] = [
                ("idle", { _ in }),
                ("rect", { $0.activeTool = .rect; $0.canUndo = true }),
                ("text", { $0.activeTool = .text }),
                ("mosaic", { $0.activeTool = .mosaic }),
                ("eraser", { $0.activeTool = .eraser }),
                ("pinedit", { $0.activeTool = nil; $0.isPinEditorMode = true }),
                ("recording", { $0.isPinEditorMode = false; $0.isRecordingMode = true })
            ]
            for (name, apply) in toolStates {
                apply(toolbar)
                toolbar.rebuildItems()
                writePNG(toolbar, named: "\(suffix)-bar-toolbar-\(name)\(modeSuffix)", to: dir, background: bg)
            }

            let sub = ToolbarSubbarView()
            sub.appearance = app
            for tool in [ToolKind.rect, .text, .mosaic, .eraser] {
                sub.activeTool = tool
                writePNG(sub, named: "\(suffix)-bar-subbar-\(tool)\(modeSuffix)", to: dir, background: bg)
            }

            let rec = RecordingControlBarView()
            rec.appearance = app
            writePNG(rec, named: "\(suffix)-bar-rec-idle\(modeSuffix)", to: dir, background: bg)
            rec.countdownNumber = 3
            writePNG(rec, named: "\(suffix)-bar-rec-countdown\(modeSuffix)", to: dir, background: bg)
            rec.countdownNumber = nil; rec.isRecording = true; rec.elapsedSeconds = 12
            writePNG(rec, named: "\(suffix)-bar-rec-recording\(modeSuffix)", to: dir, background: bg)
            rec.isEncoding = true
            writePNG(rec, named: "\(suffix)-bar-rec-encoding\(modeSuffix)", to: dir, background: bg)

            let recAnn = RecordingAnnotationBarView()
            recAnn.appearance = app
            recAnn.canUndo = true; recAnn.canClear = true
            writePNG(recAnn, named: "\(suffix)-bar-rec-annotate\(modeSuffix)", to: dir, background: bg)
            recAnn.activeTool = .arrow; recAnn.autoFade = true; recAnn.canRedo = true
            writePNG(recAnn, named: "\(suffix)-bar-rec-annotate-fade\(modeSuffix)", to: dir, background: bg)

            let pinHover = PinHoverBarView(frame: NSRect(origin: .zero, size: PinHoverBarView.barSize))
            pinHover.appearance = app
            writePNG(pinHover, named: "\(suffix)-bar-pin-hover\(modeSuffix)", to: dir, background: bg)

            let sidePills = OverlaySidePillsView()
            sidePills.appearance = app
            writePNG(sidePills, named: "\(suffix)-bar-side-pills\(modeSuffix)", to: dir, background: bg)

            let cornerBar = OverlayCornerSliderView()
            cornerBar.appearance = app
            cornerBar.ratio = 1.0
            writePNG(cornerBar, named: "\(suffix)-bar-corner-slider-max\(modeSuffix)", to: dir, background: bg)

            let wmPanel = OverlayWatermarkPanelView()
            wmPanel.appearance = app
            wmPanel.activeStyle = .tiled; wmPanel.includeDate = true; wmPanel.textValue = "@peekly"
            wmPanel.sizeScaleValue = CaptureWatermarkConfig.sizeScale(forLevel: 100); wmPanel.opacityValue = 1.0
            writePNG(wmPanel, named: "\(suffix)-bar-watermark-panel\(modeSuffix)", to: dir, background: bg)
            wmPanel.sizeScaleValue = CaptureWatermarkConfig.sizeScale(forLevel: 1); wmPanel.opacityValue = CaptureWatermarkConfig.minOpacity
            writePNG(wmPanel, named: "\(suffix)-bar-watermark-panel-min\(modeSuffix)", to: dir, background: bg)

            let qrBar = OverlayQRBannerView()
            qrBar.appearance = app
            qrBar.item = DetectedBarcode(payload: "https://github.com/op7418/humanizer-zh", box: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3), isQRCode: true)
            writePNG(qrBar, named: "\(suffix)-bar-qr-url\(modeSuffix)", to: dir, background: bg)
            qrBar.disambiguateHost = true
            qrBar.item = DetectedBarcode(payload: UpdateCheck.releasesPage.absoluteString, box: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.3), isQRCode: true)
            writePNG(qrBar, named: "\(suffix)-bar-qr-url-disambig\(modeSuffix)", to: dir, background: bg)
            qrBar.disambiguateHost = false
            qrBar.item = DetectedBarcode(payload: "WIFI:T:WPA;S:Studio5G;P:pass1234;;", box: CGRect(x: 0.6, y: 0.2, width: 0.3, height: 0.3), isQRCode: true)
            writePNG(qrBar, named: "\(suffix)-bar-qr-wifi\(modeSuffix)", to: dir, background: bg)

            let qrToast = ToastHUD.debugMakeCardView(
                message: L("✓ 已复制二维码链接"),
                subtitle: "github.com/op7418/humanizer-zh",
                actionTitle: "\(L("打开")) ↗",
                compact: true
            )
            qrToast.appearance = app
            writePNG(qrToast, named: "\(suffix)-bar-qr-toast\(modeSuffix)", to: dir, background: bg)

            // 首次准备识字模型的提示：单独弹出的那条，和静默识字提示换成它的样子（卡片按创建时的文字定宽）
            let prepToast = ToastHUD.debugMakeUpdatedPendingCard(
                initial: L("%@ 已等待 %@ 秒", AppController.visionPreparationTitle, 3), actionTitle: L("知道了"),
                message: L("%@ 已等待 %@ 秒", AppController.visionPreparationTitle, 128), subtitle: AppController.visionPreparationNote
            )
            prepToast.appearance = app
            writePNG(prepToast, named: "\(suffix)-toast-vision-prep\(modeSuffix)", to: dir, background: bg)
            let silentPrep = ToastHUD.debugMakeUpdatedPendingCard(
                initial: L("正在离线识字…"), actionTitle: L("改看双栏 ›"),
                message: L("%@ 已等待 %@ 秒", AppController.visionPreparationTitle, 128), subtitle: AppController.visionPreparationNote
            )
            silentPrep.appearance = app
            writePNG(silentPrep, named: "\(suffix)-toast-silent-ocr-prep\(modeSuffix)", to: dir, background: bg)

            let unreadyToast = ToastHUD.debugMakeCardView(
                message: L("默认服务「%@」%@", "Bilibili 翻译", L("缺少 API Key")),
                subtitle: L("请在翻译设置中补全配置或启用其他服务"),
                actionTitle: L("配置翻译接口 ›"),
                compact: false
            )
            unreadyToast.appearance = app
            writePNG(unreadyToast, named: "\(suffix)-toast-trans-unready\(modeSuffix)", to: dir, background: bg)

            let skippedToast = ToastHUD.debugMakeCardView(
                message: L("✓ 已译为%@", TranslationTargetLang.zhHans.displayName),
                subtitle: L("默认服务「%@」%@，本次改用「%@」", "Bilibili 翻译", L("缺少 API Key"), "OpenAI"),
                actionTitle: L("双栏流式对照 ›"),
                compact: false
            )
            skippedToast.appearance = app
            writePNG(skippedToast, named: "\(suffix)-toast-trans-skipped\(modeSuffix)", to: dir, background: bg)

            let long = LongShotControlBarView()
            long.appearance = app
            writePNG(long, named: "\(suffix)-bar-longshot\(modeSuffix)", to: dir, background: bg)

            long.axis = .horizontal
            long.isAutoScrolling = true
            writePNG(long, named: "\(suffix)-bar-longshot-horizontal\(modeSuffix)", to: dir, background: bg)

            let bubble = SelectionBubbleView(frame: NSRect(origin: .zero, size: SelectionBubbleView.preferredSize))
            bubble.appearance = app
            writePNG(bubble, named: "\(suffix)-bar-selection-bubble\(modeSuffix)", to: dir, background: bg)
        }

        let tipSingle = FloatingTooltipHUD.debugMakeBubbleView(
            text: L("开启录屏实时标注工具条（画笔 / 荧光笔 / 箭头 / 框选 / 序号 / 文字 / 聚光灯 / 激光渐隐）")
        )
        writePNG(tipSingle, named: "\(suffix)-bar-tooltip-long", to: dir, background: bg)
        let tipWrap = FloatingTooltipHUD.debugMakeBubbleView(
            text: L("正在页内原位翻译：按住画面对比原图，按 ↩ 复制翻译图（再次点击还原 · ⌥+点击打开双栏面板）")
        )
        writePNG(tipWrap, named: "\(suffix)-bar-tooltip-wrap", to: dir, background: bg)
        let sampleNotes = UpdateCheck.summarizeReleaseNotes("""
        ### ✨ 新功能
        - 新增 **鼠标划词悬浮译标**：任意外部应用拖选文字松手后光标旁浮出 24×24 圆形译标，不触碰剪贴板。
        - 重构双栏「识字与翻译」浮窗：拆分为独立原文与译文双卡，顶栏精简清爽。
        - 收窄「超过行数 / 超过字数打开双栏」设置行，与上方分段齐平。
        ### 下载说明
        - Apple 芯片：`Peekly-v1.1.1-macOS-arm64.zip`
        """) ?? ""
        let tipUpdate = FloatingTooltipHUD.debugMakeBubbleView(
            text: "\(L("发现新版本 v%@ · 点击更新", "1.1.1"))\n\n\(sampleNotes)",
            maxCardWidth: 380
        )
        writePNG(tipUpdate, named: "\(suffix)-bar-tooltip-update", to: dir, background: bg)

        let thumb = sampleImage(width: 320, height: 200)
        for (name, media, saved) in [("image", false, false), ("saved", false, true), ("media", true, true)] {
            let card = QuickAccessCardView(thumbnail: thumb, badgeText: media ? "MP4" : "PNG", isMediaFile: media, hasSavedURL: saved)
            writePNG(card, named: "\(suffix)-bar-quick-\(name)", to: dir, background: bg)
        }

        let rail = ShelfActionRailView(frame: NSRect(x: 0, y: 0, width: ShelfPanelController.railWidth - 18, height: 96))
        rail.itemCount = 12
        writePNG(rail, named: "\(suffix)-bar-shelf-rail", to: dir, background: GeekTheme.windowBg)
        rail.selectedCount = 3
        writePNG(rail, named: "\(suffix)-bar-shelf-rail-selected", to: dir, background: GeekTheme.windowBg)
    }

    /// 设置里的三个弹窗只读检查，不探测注册热键。
    @MainActor
    private static func renderPopovers(to dir: URL, suffix: String) -> [String] {
        var failures: [String] = []
        suppressPopoverPresentation = true
        defer { suppressPopoverPresentation = false }
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        func render(_ view: NSView?, _ name: String) {
            guard let view else { return }
            view.appearance = GeekTheme.windowAppearance
            for case let table as NSTableView in allSubviews(of: view) { table.reloadData(); table.layoutSubtreeIfNeeded() }
            writePNG(view, named: "\(suffix)-pop-\(name)", to: dir, background: GeekTheme.cardBg)
        }

        LanguagePickerPopover.shared.show(anchoredTo: anchor, current: .autoZhEn, dark: true, onPick: { _ in })
        render(LanguagePickerPopover.shared.debugContentView, "language")
        LanguagePickerPopover.shared.showReplaceTarget(anchoredTo: anchor, current: nil, dark: true, onPick: { _ in })
        render(LanguagePickerPopover.shared.debugContentView, "replace-language")
        LanguagePickerPopover.shared.showSource(anchoredTo: anchor, current: .auto, dark: true, onPick: { _ in })
        render(LanguagePickerPopover.shared.debugContentView, "source-language")

        failures += auditComparePopover(anchor: anchor, dir: dir, suffix: suffix)

        var selectedIDs: [String] = []
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: anchor,
            dark: true,
            items: [
                MSnipOptionItem(id: "apple", title: L("Apple 离线翻译"), subtitle: L("免费离线"), isSelected: true),
                MSnipOptionItem(id: "llm", title: "DeepSeek Chat", subtitle: "LLM", isSelected: false),
                MSnipOptionItem(id: "cloud", title: L("腾讯云翻译"), subtitle: L("云翻译"), isEnabled: false)
            ],
            onSelect: { _, item in selectedIDs.append(item.id) }
        )
        render(MSnipOptionPopover.shared.debugContentView, "option-single")
        if let root = MSnipOptionPopover.shared.debugContentView, let table = allSubviews(of: root).compactMap({ $0 as? NSTableView }).first {
            let rows = table.accessibilityChildren() as? [NSAccessibilityElement] ?? []
            if rows.map({ $0.accessibilityLabel() }) != [L("Apple 离线翻译"), "DeepSeek Chat", L("腾讯云翻译")] {
                failures.append("Popover: every AX row must have its visible title")
            }
            if rows.count != 3 || (rows[0].accessibilityValue() as? NSNumber)?.boolValue != true || rows[2].isAccessibilityEnabled() || rows[2].accessibilityPerformPress()
                || !rows[1].accessibilityPerformPress() || selectedIDs != ["llm"] {
                failures.append("Popover: AXPress must respect enabled state and choose the named row exactly once")
            }
        } else { failures.append("Popover: option table missing") }
        MSnipOptionPopover.shared.closeIfShown()

        ProviderAddAndPresetPopover.shared.showAddService(anchoredTo: anchor, onCreate: { _ in })
        render(ProviderAddAndPresetPopover.shared.debugContentView, "add-service")
        ProviderAddAndPresetPopover.shared.showLLMPresetPicker(anchoredTo: anchor, currentEndpoint: "", onPick: { _ in })
        render(ProviderAddAndPresetPopover.shared.debugContentView, "llm-presets")

        let snapshot = HotKeyConflictScanner.scan(probing: [])
        let conflicts = HotKeyConflictPopover.shared
        conflicts.show(
            anchoredTo: anchor,
            configProvider: { AppConfig() },
            snapshotProvider: { snapshot },
            isPriorityActiveProvider: { false },
            onRescan: { snapshot },
            onApplyRecommended: { _, _ in },
            onApplyBatchRecommended: { _ in },
            onToggleLiveProbe: {},
            onPopoverClosed: {}
        )
        for tab in 0..<4 {
            conflicts.debugSelectTab(tab)
            render(conflicts.debugContentView, "hotkeys\(tab)")
        }
        return failures
    }

    private static func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private static func sampleImage(width: Int, height: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.35, green: 0.55, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    private static func sampleOCRImage() -> CGImage? {
        let w = 640, h = 240
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 22, weight: .semibold), .foregroundColor: NSColor(white: 0.94, alpha: 1)]
        let subAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 18, weight: .regular), .foregroundColor: NSColor(red: 0.65, green: 0.80, blue: 0.98, alpha: 1)]
        ("Lightweight native screenshot & OCR" as NSString).draw(at: NSPoint(x: 32, y: 142), withAttributes: titleAttrs)
        ("Vision OCR · LaTeX · Side-by-side" as NSString).draw(at: NSPoint(x: 32, y: 86), withAttributes: subAttrs)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    /// 先铺底色再 cacheDisplay：文字、控件与图层背景都会进入位图
    @MainActor
    static func writePNG(_ view: NSView, named name: String, to dir: URL, background: NSColor) {
        TruncationAudit.context = name
        view.layoutSubtreeIfNeeded()
        TruncationAudit.scan(view)
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        background.setFill()
        bounds.fill()
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}

extension TranslationSettingsWindow {
    @MainActor
    func debugRender(to dir: URL, suffix: String) {
        appConfigProvider = { AppConfig() }
        draft = TranslationSettingsConfig(profiles: TranslationSettingsConfig.defaultStarterProfiles() + [
            TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .zhipuFree),
            TranslationProviderProfile.makePreset(.tencent),
            TranslationProviderProfile.makePreset(.baidu)
        ])
        ocrLatex.ocrConfig = OCRRecognitionConfig()
        ocrLatex.latexConfig = LatexRecognitionConfig()
        selectedIndex = 2
        ensureWindowBuilt()
        guard let win = window, let root = win.contentView else { return }
        // 断开窗口代理：windowWillClose 会把草稿与 OCR 配置写回磁盘，调试渲染绝不能触发
        win.delegate = nil
        let pages = SettingsTab.allCases.map { ($0, loadPage($0, in: root)) }
        refreshTopBarPopups()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        loadSelectedProfileIntoForm()
        refreshGeneralPageUI()
        refreshPermissionsRows()
        refreshShortcutsPageUI()

        func show(_ tab: SettingsTab) {
            for (t, page) in pages { page.isHidden = (t != tab) }
            activeTab = tab
            tabSegment.selectedIndex = tab.rawValue
        }
        // 「模型与服务」页：逐个服务类型渲染基础与高级表单
        let extraKinds: [TranslationProviderKind] = [.microsoft, .youdao, .caiyun, .niutrans, .deepl, .customWebhook, .openAIResponses, .anthropicCompatible, .geminiNative]
        draft.profiles += extraKinds.map { TranslationProviderProfile.makePreset($0) }
        tableView.reloadData()
        show(.translation)
        for i in draft.profiles.indices {
            for advanced in [false, true] {
                selectedIndex = i; isAdvancedExpanded = advanced
                tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                loadSelectedProfileIntoForm()
                write(root, named: "\(suffix)-3-service\(i)\(advanced ? "-adv" : "")", to: dir)
            }
        }
        isAdvancedExpanded = false; selectedIndex = 2
        tableView.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        loadSelectedProfileIntoForm()

        // 「识字与翻译」页：逐个 OCR / 公式引擎渲染动态行（第 0 张默认折叠自动规则，第 1 张展开规则并截图，校验双态无截断）
        show(.ocrAndLatex)
        for i in 0..<max(OCREngineKind.allCases.count, LatexEngineKind.allCases.count) {
            ocrLatex.ocrAutoRulesExpanded = (i == 1)
            syncOCRAutoRulesToggle(with: .defaultPolicy)
            ocrLatex.ocrConfig.engineKind = OCREngineKind.allCases[i % OCREngineKind.allCases.count]
            ocrLatex.latexConfig.engineKind = LatexEngineKind.allCases[i % LatexEngineKind.allCases.count]
            relayoutOCRLatexCards()
            for scroll in scrollViews(in: loadedPages[.ocrAndLatex]!) {
                if let doc = scroll.documentView { write(doc, named: "\(suffix)-2-engines\(i)", to: dir) }
            }
        }
        ocrLatex.ocrAutoRulesExpanded = false
        syncOCRAutoRulesToggle(with: .defaultPolicy)
        // 同步离屏渲染分组翻译与 OCR 引擎下拉菜单，供人工与截断审计检查
        DebugSettingsSnapshot.suppressPopoverPresentation = true
        if let trPill = ocrLatex.transEnginePill {
            presentTranslationEngineMenu(anchoredTo: trPill)
            if let pop = MSnipOptionPopover.shared.debugContentView { write(pop, named: "\(suffix)-pop-trans-engine", to: dir) }
            MSnipOptionPopover.shared.closeIfShown()
        }
        if let engPill = ocrLatex.ocrEnginePill {
            presentOCREngineMenu(anchoredTo: engPill)
            if let pop = MSnipOptionPopover.shared.debugContentView { write(pop, named: "\(suffix)-pop-ocr-engine", to: dir) }
            MSnipOptionPopover.shared.closeIfShown()
        }
        DebugSettingsSnapshot.suppressPopoverPresentation = false

        for (tab, page) in pages {
            show(tab)
            if tab == .ocrAndLatex {
                ocrLatex.ocrConfig.engineKind = .customHTTP
                ocrLatex.latexConfig.engineKind = .autoVisionLLM
                relayoutOCRLatexCards()
            }
            if tab == .shortcuts { shortcutSubMode = 0 }
            write(root, named: "\(suffix)-\(tab.rawValue)-window", to: dir)
            for (i, scroll) in scrollViews(in: page).enumerated() {
                guard let doc = scroll.documentView, doc.bounds.height > scroll.contentSize.height + 1 else { continue }
                write(doc, named: "\(suffix)-\(tab.rawValue)-scroll\(i)", to: dir)
            }
        }
        // 快捷键页第二子模式（截图内单键）
        show(.shortcuts)
        globalShortcutsBox.isHidden = true
        canvasShortcutsBox.isHidden = false
        shortcutModeSegment.selectedIndex = 1
        presetPill.isHidden = true; presetLabel?.isHidden = true // 与 switchShortcutSubMode 一致：预设只属于全局热键
        write(root, named: "\(suffix)-1-canvas-window", to: dir)
        for (i, scroll) in scrollViews(in: canvasShortcutsBox).enumerated() {
            guard let doc = scroll.documentView else { continue }
            write(doc, named: "\(suffix)-1-canvas-scroll\(i)", to: dir)
        }
        // 缩放自适应审计：在最小尺寸与放大尺寸下检查全部 4 个标签页（含窄窗更新微胶囊与截图内单键）无重叠与零截断
        shortcutSubMode = 0
        globalShortcutsBox.isHidden = false
        canvasShortcutsBox.isHidden = true
        shortcutModeSegment.selectedIndex = 0
        presetPill.isHidden = false; presetLabel?.isHidden = false
        for (sizeTag, targetSize) in [("min", Self.minWindowSize), ("wide", NSSize(width: 1020, height: 740))] {
            win.setContentSize(targetSize)
            layoutSettingsWindow()
            for (tab, _) in pages {
                show(tab)
                if tab == .ocrAndLatex { relayoutOCRLatexCards() }
                write(root, named: "\(suffix)-\(tab.rawValue)-window-\(sizeTag)", to: dir)
            }
            if sizeTag == "min" {
                show(.general)
                refreshAvailableUpdate("1.0.4")
                write(root, named: "\(suffix)-0-window-min-update", to: dir)
                refreshAvailableUpdate(nil)
            }
        }
        win.setContentSize(Self.defaultWindowSize)
        layoutSettingsWindow()

        // 通用页左上角版本胶囊「有新版本」高亮态（深浅双模）
        show(.general)
        refreshAvailableUpdate("1.0.4")
        write(root, named: "\(suffix)-0-window-update", to: dir)
        let savedAppearance = win.appearance
        win.appearance = NSAppearance(named: .aqua)
        write(root, named: "\(suffix)-0-window-update-light", to: dir)
        win.appearance = savedAppearance
        refreshAvailableUpdate(nil)
        // 不调用 close()：进程随即退出，避免任何收尾保存逻辑
    }

    /// 所有截图完成后，用虚构凭据、内存配置驱动真实控件，不调用任何配置写盘入口。
    func debugCheckFormBindings() -> [String] {
        guard window != nil, let preview = modeControls.extra.filenamePreviewLabel,
              let field = modeControls.extra.filenameField else { return ["Settings form unavailable"] }
        var failures: [String] = []
        let firstRow = draft.profiles.count
        for key in ["fixture-a", "fixture-b"] {
            var profile = TranslationProviderProfile.makePreset(.openAICompatible)
            profile.apiKey = key
            draft.profiles.append(profile)
        }
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
        toggleAPIKeyVisibility()
        if apiKeyPlainBox.isHidden || apiKeyPlainField.stringValue != "fixture-a" {
            failures.append("Could not reveal the selected service key")
        }
        tableView.selectRowIndexes(IndexSet(integer: firstRow + 1), byExtendingSelection: false)
        if !apiKeyPlainBox.isHidden || !apiKeyPlainField.stringValue.isEmpty || apiKeySecureBox.isHidden || apiKeySecureField.stringValue != "fixture-b" {
            failures.append("Selecting another service must mask its own key")
        }

        var config = AppConfig()
        appConfigProvider = { config }
        onAppConfigMutated = { $0(&config) }
        field.stringValue = "sample-{w}"
        for format: CaptureExportFormat in [.jpeg, .png] {
            guard let index = CaptureExportFormat.supportedFormats.firstIndex(of: format) else { return failures + ["Missing \(format) export format"] }
            modeControls.exportFmtPill?.onSelect?(index)
            let filename = "sample-1920.\(format.fileExtension)"
            if !preview.stringValue.hasSuffix(filename) || preview.toolTip?.hasSuffix(filename) != true {
                failures.append("Export format change did not refresh the filename example for \(format)")
            }
        }

        return failures
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var out: [NSScrollView] = []
        for sub in view.subviews {
            if let s = sub as? NSScrollView, !s.isHidden { out.append(s) } else { out += scrollViews(in: sub) }
        }
        return out
    }

    private func write(_ view: NSView, named name: String, to dir: URL) {
        DebugSettingsSnapshot.writePNG(view, named: name, to: dir, background: window?.backgroundColor ?? .windowBackgroundColor)
    }
}
/// 仅 Debug：截断审计。离屏渲染期间收集「放不下」的文字（自绘 drawText 截断 + 标签/系统按钮宽度不足），
/// 渲染结束写出 truncation-report.txt；有截断时进程以 2 退出，便于脚本或 CI 判定。
enum TruncationAudit {
    nonisolated(unsafe) static var isRecording = false
    nonisolated(unsafe) static var context = ""
    nonisolated(unsafe) private(set) static var hits: [String] = []
    nonisolated(unsafe) private static var seen = Set<String>()

    static func record(_ text: String, needed: CGFloat, available: CGFloat) {
        guard isRecording else { return }
        let flat = text.replacingOccurrences(of: "\n", with: " ⏎ ")
        let line = "[\(context)] “\(flat)” needs \(Int(needed.rounded(.up)))pt, has \(Int(available.rounded(.down)))pt"
        if seen.insert(line).inserted { hits.append(line) }
    }

    /// 遍历可见视图：单行只读标签与系统按钮的文字宽度超过自身宽度即记一条（截断且带完整提示的标签视为有意为之）
    @MainActor
    static func scan(_ view: NSView) {
        for sub in view.subviews where !sub.isHidden {
            if let tf = sub as? NSTextField, tf.isEditable, tf.stringValue.isEmpty,
               let ph = tf.placeholderAttributedString?.string ?? tf.placeholderString, !ph.isEmpty {
                // 输入框占位提示：按字段字体测量，留出左右内边距
                let font = (tf.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
                    ?? tf.font ?? .systemFont(ofSize: NSFont.systemFontSize)
                let need = GeekTheme.measureTextWidth(ph, font: font) + 6
                if need > tf.bounds.width + 1 { record("(placeholder) " + ph, needed: need, available: tf.bounds.width) }
            } else if let tf = sub as? NSTextField, !tf.isEditable, tf.cell?.wraps != true, !tf.stringValue.isEmpty {
                let truncatingByDesign = tf.toolTip != nil
                    && [.byTruncatingTail, .byTruncatingMiddle, .byTruncatingHead].contains(tf.lineBreakMode)
                let need = ceil(tf.intrinsicContentSize.width)
                if !truncatingByDesign, need > tf.bounds.width + 1 {
                    record(tf.stringValue, needed: need, available: tf.bounds.width)
                }
            } else if let btn = sub as? NSButton, !btn.title.isEmpty, btn.fittingSize.width > btn.bounds.width + 1 {
                record(btn.title, needed: btn.fittingSize.width, available: btn.bounds.width)
            }
            scan(sub)
        }
    }

    static func writeReport(to dir: URL, suffix: String) -> Int {
        let body = hits.isEmpty ? "No truncated text.\n" : hits.joined(separator: "\n") + "\n"
        try? body.write(to: dir.appendingPathComponent("truncation-report-\(suffix).txt"), atomically: true, encoding: .utf8)
        print("Truncation audit (\(suffix)): \(hits.count) issue(s) → \(dir.appendingPathComponent("truncation-report-\(suffix).txt").path)")
        return hits.count
    }
}
#endif
