import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 菜单栏「最近截图」按 `⌥ + 点击` 的居中预览窗口（关窗即由 `OnDemandWindowSlot` 彻底释放，不启动系统预览、零弹窗、零左上角偏移）
@MainActor
final class HistoryPreviewController: NSObject, NSWindowDelegate, ReleasableWindowOwner {
    var onWindowClosed: (() -> Void)?
    var isWindowVisible: Bool { window?.isVisible ?? false }

    private static let barHeight: CGFloat = 38
    private let heading = ResultWindowChrome.makeLabel(L("最近截图"), size: 13, weight: .semibold, color: ResultTheme.inkPrimary)
    private let dimensions = ResultWindowChrome.makeLabel("", size: 11, weight: .regular, color: ResultTheme.inkMuted)
    private let position = ResultWindowChrome.makeLabel("", size: 12, weight: .semibold, color: ResultTheme.inkPrimary)
    private let copyButton = GeekButton(title: L("复制"), symbol: "doc.on.doc", style: .primary)
    private var previousButton: OCRPillButton?
    private var nextButton: OCRPillButton?
    private var window: OCRFloatingWindow?
    private var liveImageView: LiveTextImageView?
    private weak var historyRing: CaptureHistoryRing?
    private var entries: [CaptureHistoryEntry] = []
    private var currentIndex: Int = 0
    private var currentImage: CGImage?
    private var currentScale: CGFloat = 2.0
    nonisolated(unsafe) private var appearanceObserver: NSObjectProtocol?

    deinit {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs) }
    }

    func present(entries: [CaptureHistoryEntry], startIndex: Int, historyRing: CaptureHistoryRing) {
        guard !entries.isEmpty else { NSSound.beep(); return }
        self.entries = entries
        self.historyRing = historyRing
        self.currentIndex = min(max(0, startIndex), entries.count - 1)
        ensureWindowCreated()
        applyTheme()
        guard showEntry(at: currentIndex, center: true), let win = window else {
            window?.close()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        win.orderFrontRegardless()
        win.makeKeyAndOrderFront(nil)
    }

    func ensureWindowCreated() {
        if window != nil { return }
        let win = OCRFloatingWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.minSize = NSSize(width: 320, height: 220 + Self.barHeight)
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.hidesOnDeactivate = false
        // 高于贴图（.floating / +1），低于系统模态弹窗（.modalPanel）与菜单栏
        win.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        win.delegate = self
        win.closeOnSpace = true
        win.onEscape = { [weak win] in win?.close() }
        win.onStep = { [weak self] delta in self?.step(by: delta) }
        win.onCommandC = { [weak self] in self?.copyCurrent() }

        let root = NSView(frame: NSRect(origin: .zero, size: win.frame.size))
        root.wantsLayer = true
        win.contentView = root
        let view = LiveTextImageView(scaling: .scaleProportionallyUpOrDown)
        root.addSubview(view)
        root.addSubview(heading)
        root.addSubview(dimensions)
        root.addSubview(position)
        position.alignment = .center
        position.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        previousButton = ResultWindowChrome.addPill(symbol: "chevron.left", height: 26, tip: L("上一张") + "  ←",
                                                   a11y: L("上一张"), in: root) { [weak self] in self?.step(by: -1) }
        nextButton = ResultWindowChrome.addPill(symbol: "chevron.right", height: 26, tip: L("下一张") + "  →",
                                               a11y: L("下一张"), in: root) { [weak self] in self?.step(by: 1) }
        previousButton?.isBorderless = true
        nextButton?.isBorderless = true
        copyButton.usesCompactSpacing = true
        copyButton.shortcutHint = "⌘C"
        copyButton.onClick = { [weak self] in self?.copyCurrent() }
        root.addSubview(copyButton)
        self.liveImageView = view
        self.window = win
        applyTheme()
        layoutPreview()

        if appearanceObserver == nil {
            appearanceObserver = NotificationCenter.default.addObserver(
                forName: .msnipAppearanceDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyTheme() }
            }
        }
    }

    private func applyTheme() {
        guard let window else { return }
        ResultWindowChrome.applyAppearance(to: window, dark: GeekTheme.isDark)
        if let root = window.contentView { ResultWindowChrome.invalidateSubtree(root) }
    }

    private func updateHeader() {
        guard entries.indices.contains(currentIndex) else { return }
        let entry = entries[currentIndex]
        dimensions.stringValue = "\(entry.pixelWidth) × \(entry.pixelHeight) px"
        position.stringValue = "\(currentIndex + 1) / \(entries.count)"
        window?.title = "\(heading.stringValue) · \(position.stringValue) · \(dimensions.stringValue)"
        layoutPreview()
    }

    func windowDidResize(_ notification: Notification) { layoutPreview() }

    private func layoutPreview() {
        guard let root = window?.contentView else { return }
        let w = root.bounds.width, h = root.bounds.height, cy = h - Self.barHeight / 2
        ResultWindowChrome.alignTrafficLights(in: window, barHeight: Self.barHeight)
        liveImageView?.frame = NSRect(x: 0, y: 0, width: w, height: max(0, h - Self.barHeight))
        let copyW = copyButton.widthFitting(atLeast: 84)
        copyButton.frame = NSRect(x: w - 12 - copyW, y: cy - 13, width: copyW, height: 26)

        // 留足系统按钮、翻页与复制空间，窄窗依次让出分辨率、标题。
        let right = copyButton.frame.minX - 6
        let countW = max(40, ceil(position.intrinsicContentSize.width) + 4)
        let x = min(round((w - countW) / 2), right - 30 - countW)
        let single = entries.count <= 1
        position.isHidden = single
        previousButton?.isHidden = single
        nextButton?.isHidden = single
        ResultWindowChrome.placeCenteredNonFlipped(position, x: x, width: countW, centerY: cy)
        previousButton?.frame = NSRect(x: x - 30, y: cy - 14, width: 30, height: 28)
        nextButton?.frame = NSRect(x: x + countW, y: cy - 14, width: 30, height: 28)

        let limit = single ? right : x - 36
        let titleW = ceil(heading.intrinsicContentSize.width)
        let sizeW = ceil(dimensions.intrinsicContentSize.width)
        ResultWindowChrome.placeCenteredNonFlipped(heading, x: 78, width: titleW, centerY: cy)
        ResultWindowChrome.placeCenteredNonFlipped(dimensions, x: heading.frame.maxX + 12, width: sizeW, centerY: cy)
        heading.isHidden = heading.frame.maxX > limit
        dimensions.isHidden = dimensions.frame.maxX > limit
    }

    private func step(by delta: Int) {
        guard entries.count > 1 else { return }
        for offset in 1..<entries.count {
            let candidate = (currentIndex + delta * offset + entries.count * offset) % entries.count
            if showEntry(at: candidate, center: false) { return }
        }
        NSSound.beep()
    }

    @discardableResult
    private func showEntry(at idx: Int, center: Bool) -> Bool {
        guard entries.indices.contains(idx),
              let cg = historyRing?.loadCGImage(for: entries[idx]),
              let win = window, let view = liveImageView else {
            if center { NSSound.beep() }
            return false
        }
        let entry = entries[idx]
        currentIndex = idx
        currentImage = cg
        currentScale = max(1.0, entry.scaleFactor)
        let logical = NSSize(width: CGFloat(cg.width) / currentScale, height: CGFloat(cg.height) / currentScale)

        let targetScreen = (center || !win.isVisible) ? MSnipUITheme.activeScreen : (win.screen ?? MSnipUITheme.activeScreen)
        let vf = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let fit = ImageTransform.fittedPinRect(baseSize: logical, visibleBounds: vf, preferredOrigin: nil, marginX: 80, marginY: 96)
        let contentSz = NSSize(width: max(320, fit.frame.width), height: max(220, fit.frame.height) + Self.barHeight)
        let frameSz = win.frameRect(forContentRect: NSRect(origin: .zero, size: contentSz)).size
        if center || !win.isVisible {
            let origin = NSPoint(x: round(vf.midX - frameSz.width * 0.5), y: round(vf.midY - frameSz.height * 0.5))
            win.setFrame(NSRect(origin: origin, size: frameSz), display: true)
        } else {
            let old = win.frame
            let x = min(max(vf.minX + 12, round(old.midX - frameSz.width * 0.5)), vf.maxX - frameSz.width - 12)
            let y = min(max(vf.minY + 12, round(old.midY - frameSz.height * 0.5)), vf.maxY - frameSz.height - 12)
            win.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: frameSz), display: true)
        }

        updateHeader()
        view.configure(cgImage: cg, logicalSize: logical, delay: .milliseconds(800))
        return true
    }

    private func copyCurrent() {
        if liveImageView?.copySelectionIfActive() == true {
            ToastHUD.show(message: L("已复制划选文字"))
            return
        }
        guard let img = currentImage else { return }
        ClipboardAndSave.copyToClipboard(cgImage: img, scaleFactor: currentScale)
        ToastHUD.show(message: L("已复制暂存截图 · %@ × %@", img.width, img.height))
    }

    func windowWillClose(_ notification: Notification) {
        if let obs = appearanceObserver { NotificationCenter.default.removeObserver(obs); appearanceObserver = nil }
        liveImageView?.clearAll()
        liveImageView = nil
        previousButton = nil
        nextButton = nil
        currentImage = nil
        entries = []
        historyRing = nil
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        onWindowClosed?()
    }
}

#if DEBUG
extension HistoryPreviewController {
    func auditHeader(with image: CGImage, to dir: URL, suffix: String) -> [String] {
        ensureWindowCreated()
        guard let win = window, let root = win.contentView, let previousButton, let nextButton else {
            return ["History preview unavailable"]
        }
        liveImageView?.setPreviewImageOnly(cgImage: image, logicalSize: NSSize(width: image.width / 2, height: image.height / 2))
        let sample = CaptureHistoryEntry(pixelWidth: image.width, pixelHeight: image.height, scaleFactor: 2, fileName: "preview")
        var failures: [String] = []
        for (width, count) in [(720, 4), (320, 200), (320, 1)] {
            entries = Array(repeating: sample, count: count)
            currentIndex = count - 1
            win.setContentSize(NSSize(width: width, height: width == 720 ? 518 : 258))
            updateHeader()
            ResultWindowChrome.applyAppearance(to: win, dark: count == 200)
            DebugSettingsSnapshot.writePNG(root, named: "\(suffix)-history-\(count)", to: dir, background: ResultTheme.canvasBg)
            failures += DebugSettingsSnapshot.checkRow([heading, dimensions, previousButton, position, nextButton, copyButton], "History \(count)")
            if previousButton.isHidden != (count == 1) || nextButton.isHidden != (count == 1) ||
                (count > 1 && previousButton.frame.minX < 70) || liveImageView?.frame.maxY != root.bounds.height - Self.barHeight {
                failures.append("History \(count): controls overlap or cover image")
            }
        }
        return failures + GeekAccessibility.audit(in: root)
    }
}
#endif
