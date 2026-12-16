import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore

/// 顶部暂存架统一卡片条目（无缝融合最近截图历史与用户主动拖入/挂架的文件与文本）
enum ShelfCardItem: Identifiable {
    case history(CaptureHistoryEntry)
    case custom(ShelfCustomItem)

    var id: UUID {
        switch self {
        case .history(let e): return e.id
        case .custom(let c):  return c.id
        }
    }

    var createdAt: Date {
        switch self {
        case .history(let e): return e.createdAt
        case .custom(let c):  return c.createdAt
        }
    }
}

/// 顶部暂存架（MSnip Shelf）数据仓库：
/// 截图直接复用 `CaptureHistoryRing` 磁盘缓存（零重复落盘），额外仅轻量持久化用户拖入的文件路径与文本片段。
@MainActor
final class ShelfStore {
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "heic", "gif", "tiff", "bmp"]
    private static let maxCustomCount = 16
    private static let storeURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("MSnip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("shelf.json")
    }()

    private(set) var customItems: [ShelfCustomItem] = []

    init() {
        load()
    }

    /// 合并最近截图与自定义挂架项（按创建时间倒序，最新在前）
    func mergedItems(historyRing: CaptureHistoryRing) -> [ShelfCardItem] {
        pruneInvalidFiles()
        var list: [ShelfCardItem] = historyRing.entries.map { .history($0) }
        list.append(contentsOf: customItems.map { .custom($0) })
        list.compactSort { $0.createdAt > $1.createdAt }
        return Array(list.prefix(24))
    }

    @discardableResult
    func addFileURLs(_ urls: [URL]) -> Int {
        var added = 0
        for url in urls where url.isFileURL {
            let stdPath = url.standardizedFileURL.path
            guard FileManager.default.fileExists(atPath: stdPath) else { continue }
            customItems.removeAll { $0.kind == .file && $0.filePath == stdPath }
            let item = ShelfCustomItem(kind: .file, title: url.lastPathComponent, filePath: stdPath)
            customItems.insert(item, at: 0)
            added += 1
        }
        trimAndSave()
        return added
    }

    @discardableResult
    func addText(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let previewTitle = trimmed.splitLines().first.map { String($0.prefix(26)) } ?? L("文本片段")
        customItems.removeAll { $0.kind == .text && $0.textContent == trimmed }
        customItems.insert(ShelfCustomItem(kind: .text, title: previewTitle, textContent: trimmed), at: 0)
        trimAndSave()
        return true
    }

    enum ClipboardAddResult { case added(String), historyDisabled, empty }

    /// 将当前系统剪贴板内容（文件 / 图片 / 文本）一键挂上暂存架
    func addFromClipboard(historyRing: CaptureHistoryRing) -> ClipboardAddResult {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let n = addFileURLs(urls)
            return n > 0 ? .added(L("已挂架 %@ 个剪贴板文件", n)) : .empty
        }
        if let nsImg = ClipboardAndSave.readImageFromClipboard(),
           let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            guard historyRing.record(cgImage: cg, scaleFactor: scale) != nil else { return .historyDisabled }
            return .added(L("已将剪贴板图片挂上暂存架"))
        }
        if let str = pb.string(forType: .string), addText(str) {
            return .added(L("已将剪贴板文本挂上暂存架"))
        }
        return .empty
    }

    func removeCustom(id: UUID) { customItems.removeAll { $0.id == id }; save() }

    func clearCustom() { guard !customItems.isEmpty else { return }; customItems.removeAll(); save() }

    static func loadCardThumbnail(fileURL: URL, maxPixelSize: Int = 224) -> NSImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let opts: [CFString: Any] = [
            kCGImageSourceShouldCache: false, kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let src = CGImageSourceCreateWithURL(fileURL as CFURL, srcOpts as CFDictionary),
              let rawCG = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let cg = ImageTransform.detachedCopy(rawCG)
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * 0.5, height: CGFloat(cg.height) * 0.5))
    }

    private func pruneInvalidFiles() {
        let before = customItems.count
        customItems.removeAll { !$0.isValidOnDisk }
        if customItems.count != before { save() }
    }

    private func trimAndSave() {
        if customItems.count > Self.maxCustomCount { customItems = Array(customItems.prefix(Self.maxCustomCount)) }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL),
              let decoded = try? JSONDecoder().decode([ShelfCustomItem].self, from: data) else { return }
        customItems = decoded.filter(\.isValidOnDisk)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(customItems) { try? data.write(to: Self.storeURL, options: .atomic) }
    }
}

/// 晾衣架卡片装配、复制/贴图/识字/拖拽分发与屏幕定位扩展
extension ShelfPanelController {
    func recordMediaFile(_ url: URL) {
        if store.addFileURLs([url]) > 0 { notifyNewCaptureRecorded() }
    }

    func buildCardView(for item: ShelfCardItem, timeFormatter: DateFormatter) -> ShelfCardView {
        let thumb: NSImage?, title: String, sub: String, sym: String?, snippet: String?, canOCR: Bool, isFileNonImage: Bool
        switch item {
        case .history(let e):
            thumb = historyRing.shelfThumbnail(for: e)
            title = e.isCollage ? L("并排对比") : timeFormatter.string(from: e.createdAt)
            sub = "\(e.pixelWidth)×\(e.pixelHeight)"; sym = "photo"; snippet = nil; canOCR = true; isFileNonImage = false
        case .custom(let c):
            if c.kind == .file, let p = c.filePath {
                let u = URL(fileURLWithPath: p), ext = u.pathExtension.lowercased()
                let isImg = ShelfStore.imageExtensions.contains(ext)
                let isVid = ["mp4", "mov", "m4v"].contains(ext)
                if isImg {
                    thumb = ShelfStore.loadCardThumbnail(fileURL: u)
                } else if isVid {
                    thumb = MediaThumbnailLoader.cachedShelfThumbnail(for: u)
                    if thumb == nil {
                        MediaThumbnailLoader.loadThumbnail(for: u, use: .shelfCard) { [weak self] img in
                            if img != nil { self?.refreshIfVisible() }
                        }
                    }
                } else { thumb = nil }
                title = c.title; sub = ext.isEmpty ? L("文件") : ext.uppercased()
                sym = isImg ? "photo" : (isVid ? "film" : "doc.fill")
                snippet = nil; canOCR = isImg; isFileNonImage = !isImg
            } else {
                thumb = nil; title = c.title; sub = L("%@ 字", (c.textContent ?? "").count)
                sym = nil; snippet = c.textContent; canOCR = false; isFileNonImage = false
            }
        }
        let card = ShelfCardView(item: item, thumbnail: thumb, title: title, subtitle: sub, symbol: sym, textSnippet: snippet, canOCR: canOCR, isFileNonImage: isFileNonImage)
        card.onCopy = { [weak self] it in self?.handleCopy(it) }
        card.onEdit = { [weak self] it in self?.handleEdit(it) }
        card.onPin = { [weak self] it in self?.handlePin(it) }
        card.onOCR = { [weak self] it in self?.handleOCR(it) }
        card.onRemove = { [weak self] it in self?.handleRemove(it) }
        card.dragWriterProvider = { [weak self] it in self?.pasteboardWriter(for: it) }
        return card
    }

    private func handleCopy(_ item: ShelfCardItem) {
        switch item {
        case .history(let e): onCopyHistory?(e)
        case .custom(let c):
            if c.kind == .file, let p = c.filePath {
                let pb = NSPasteboard.general; pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: p) as NSURL])
                ToastHUD.show(message: L("已复制文件：%@", c.title))
            } else if let txt = c.textContent { ClipboardAndSave.copyText(txt); ToastHUD.show(message: L("已复制暂存文本 (%@ 字)", txt.count)) }
        }
    }

    private func handleEdit(_ item: ShelfCardItem) {
        switch item {
        case .history(let e): onEditHistory?(e)
        case .custom(let c):
            if c.kind == .file, let p = c.filePath, let cg = loadImage(at: p) {
                onEditImage?(cg, NSScreen.main?.backingScaleFactor ?? 2.0)
            }
        }
    }

    private func handlePin(_ item: ShelfCardItem) {
        switch item {
        case .history(let e): onPinHistory?(e)
        case .custom(let c):
            if c.kind == .text, let txt = c.textContent { onPinText?(txt) }
            else if c.kind == .file, let p = c.filePath {
                let u = URL(fileURLWithPath: p)
                if ShelfStore.imageExtensions.contains(u.pathExtension.lowercased()), let cg = loadImage(at: p) {
                    onPinImage?(cg, NSScreen.main?.backingScaleFactor ?? 2.0)
                } else {
                    ClipboardAndSave.revealInFinder(u)
                }
            }
        }
    }

    private func handleOCR(_ item: ShelfCardItem) {
        switch item {
        case .history(let e): onOCRHistory?(e)
        case .custom(let c):
            if c.kind == .file, let p = c.filePath, let cg = loadImage(at: p) {
                onOCRImage?(cg, NSScreen.main?.backingScaleFactor ?? 2.0)
            }
        }
    }

    private func handleRemove(_ item: ShelfCardItem) {
        switch item {
        case .custom(let c):
            store.removeCustom(id: c.id)
            reloadCards()
        case .history(let e):
            historyRing.remove(id: e.id)
            onHistoryMutated?()
            reloadCards()
        }
    }

    private func pasteboardWriter(for item: ShelfCardItem) -> NSPasteboardWriting? {
        switch item {
        case .history(let e): return historyRing.dragWriter(for: e)
        case .custom(let c): return c.kind == .file ? c.filePath.map { URL(fileURLWithPath: $0) as NSURL } : c.textContent as NSString?
        }
    }

    private func loadImage(at path: String) -> CGImage? {
        ImageOrientationLoader.loadOrientedCGImage(from: URL(fileURLWithPath: path))
    }

    func screenUnderCursor() -> NSScreen? {
        let pt = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { ShelfTriggerGeometry.containsInclusive($0.frame, point: pt) }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// 将当前 ⌘ 勾选的条目（或默认最近 2 张截图）送入多图拼接与合并 PDF 工作室
    func triggerCollageStudio() {
        let allItems = store.mergedItems(historyRing: historyRing)
        let byID = Dictionary(uniqueKeysWithValues: allItems.map { ($0.id, $0) })
        let chosen = selectedItemIDs.compactMap { byID[$0] }
        selectedItemIDs.removeAll()
        hide(manual: triggerMode != .alwaysShown)

        if chosen.isEmpty {
            onOpenCollageStudio?([], [])
            return
        }
        var imgs: [(String, CGImage, CGFloat)] = []
        let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss"
        for it in chosen {
            switch it {
            case .history(let e):
                if let cg = historyRing.loadCGImage(for: e) { imgs.append((L("截图 %@", tf.string(from: e.createdAt)), cg, e.scaleFactor)) }
            case .custom(let c):
                if c.kind == .file, let p = c.filePath, let cg = loadImage(at: p) {
                    imgs.append((c.title, cg, 2.0))
                } else if c.kind == .text, let txt = c.textContent, let cg = TextPinCardRenderer.render(text: txt, scale: 2.0) {
                    imgs.append((c.title, cg, 2.0))
                }
            }
        }
        onOpenCollageStudio?([], imgs)
    }
}

// MARK: - 屏幕顶部边缘热区触发监听器

/// 顶部晾衣架（暂存架）零闲置开销交互状态机：
/// - 顶边悬停改用每屏 2pt 透明穿透感应条（`ignoresMouseEvents = true` + `NSTrackingArea`），彻底取消全局 `.mouseMoved` 监听，待机零唤醒；
/// - 全局监听仅保留 `.leftMouseDragged`（拖拽文件到顶边）与拖拽期间的一次性 `.leftMouseUp` 复位，正常移动与点击零 IPC；
/// - 严格隔离全局 `Esc` 监听，绝不误关「常驻显示」或已「钉住」的暂存架。
@MainActor
final class ShelfEdgeWatcher {
    var onTriggerShow: ((CGFloat?) -> Void)?
    var onTriggerHide: (() -> Void)?
    var isSuppressed: (() -> Bool)?
    var hasItemsProvider: (() -> Bool)?
    var panelFrameProvider: (() -> NSRect?)?
    var panelScreenFrameProvider: (() -> NSRect?)?
    var isPinnedProvider: (() -> Bool)?
    var isVisibleProvider: (() -> Bool)?

    private var dragGlobalMonitor: Any?
    private var dragLocalMonitor: Any?
    private var dragUpGlobalMonitor: Any?
    private var dragUpLocalMonitor: Any?
    private var escMonitor: Any?
    private var topClickMonitor: Any?
    private var hoverShowTimer: Timer?
    private var autoHideTimer: Timer?
    nonisolated(unsafe) private var sensorPanels: [NSPanel] = []

    private var lastInsideUptime: TimeInterval = 0
    private var peekUntilUptime: TimeInterval = 0
    private var hotkeyPinned: Bool = false
    private var suppressTopHoverUntilUptime: TimeInterval = 0
    private var baselineDragChangeCount: Int = 0
    private var cachedScreenStates: [ScreenTriggerState] = []
    private var hasConfiguredMonitors = false
    nonisolated(unsafe) private var screenObserver: NSObjectProtocol?
    nonisolated(unsafe) private var workspaceObservers: [NSObjectProtocol] = []
    private var workspaceRefreshWork: DispatchWorkItem?

    struct ScreenTriggerState {
        let metrics: ShelfScreenMetrics
        let avoidNotch: Bool
        let observedIslandSpanX: ClosedRange<CGFloat>?
    }

    deinit {
        let panels = sensorPanels
        let scObs = screenObserver
        let wsObs = workspaceObservers
        if let scObs { NotificationCenter.default.removeObserver(scObs) }
        for obs in wsObs { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        if !panels.isEmpty {
            DispatchQueue.main.async { panels.forEach { $0.orderOut(nil) } }
        }
    }

    private(set) var triggerMode: TopShelfTriggerMode = .topEdgeHover
    private(set) var triggerZone: TopShelfTriggerZone = .auto
    var isPausedForMenuTracking: Bool = false {
        didSet { if oldValue != isPausedForMenuTracking { syncMonitors() } }
    }

    func configure(mode: TopShelfTriggerMode, zone: TopShelfTriggerZone) {
        let modeChanged = (triggerMode != mode)
        let zoneChanged = (triggerZone != zone)
        triggerMode = mode
        triggerZone = zone
        guard !hasConfiguredMonitors || modeChanged || (zoneChanged && mode == .topEdgeHover) else { return }
        hasConfiguredMonitors = true
        syncMonitors()
    }

    static func screenMetrics(for screen: NSScreen) -> ShelfScreenMetrics {
        var notchSpan: ClosedRange<CGFloat>? = nil
        if let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea,
           right.minX > left.maxX + 4.0 {
            notchSpan = left.maxX...right.minX
        }
        return ShelfScreenMetrics(frame: screen.frame, visibleFrame: screen.visibleFrame, hardwareNotchSpanX: notchSpan)
    }

    static func visibleExternalTopWindows(primaryScreenHeight: CGFloat) -> [ShelfExternalWindow] {
        guard primaryScreenHeight > 0 else { return [] }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var bundleByPID: [pid_t: String] = [:]
        var result: [ShelfExternalWindow] = []
        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != selfPID else { continue }
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            guard layer >= 3 else { continue }
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.01,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 110.0, cgRect.height >= 22.0 else { continue }
            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let bundleID: String
            if let cached = bundleByPID[pid] {
                bundleID = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                bundleByPID[pid] = resolved
                bundleID = resolved
            }
            let appKitRect = CGRect(
                x: cgRect.minX,
                y: primaryScreenHeight - cgRect.maxY,
                width: cgRect.width,
                height: cgRect.height
            )
            result.append(ShelfExternalWindow(
                frame: appKitRect,
                layer: layer,
                ownerName: owner,
                bundleIdentifier: bundleID.isEmpty ? nil : bundleID,
                alpha: alpha
            ))
        }
        return result
    }

    func resolvedAvoidance(for screen: NSScreen) -> (avoidNotch: Bool, observedIslandSpanX: ClosedRange<CGFloat>?) {
        if let cached = cachedScreenStates.first(where: { $0.metrics.frame == screen.frame }) {
            return (cached.avoidNotch, cached.observedIslandSpanX)
        }
        let metrics = Self.screenMetrics(for: screen)
        guard triggerZone != .center else { return (false, nil) }
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let ext = Self.visibleExternalTopWindows(primaryScreenHeight: primaryH)
        return ShelfDynamicIslandDetector.resolveAvoidance(zone: triggerZone, on: metrics, externalWindows: ext)
    }

    func startAutoHideWatch(peekDuration: TimeInterval = 0, fromHotkey: Bool = false) {
        autoHideTimer?.invalidate(); autoHideTimer = nil
        guard triggerMode != .alwaysShown, isPinnedProvider?() != true else {
            stopTransientMonitors()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        lastInsideUptime = now
        peekUntilUptime = peekDuration > 0 ? (now + peekDuration) : 0
        hotkeyPinned = fromHotkey

        installEscAndTopBarDismissMonitors()

        let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickAutoHide() }
        }
        RunLoop.main.add(t, forMode: .common)
        autoHideTimer = t
    }

    func extendPeek(duration: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        peekUntilUptime = max(peekUntilUptime, now + duration)
        lastInsideUptime = max(lastInsideUptime, now)
    }

    func stopTransientTimers() {
        autoHideTimer?.invalidate(); autoHideTimer = nil
        hoverShowTimer?.invalidate(); hoverShowTimer = nil
        hotkeyPinned = false
        peekUntilUptime = 0
        stopTransientMonitors()
    }

    private func stopTransientMonitors() {
        if let m = escMonitor { NSEvent.removeMonitor(m); escMonitor = nil }
        if let m = topClickMonitor { NSEvent.removeMonitor(m); topClickMonitor = nil }
    }

    private func tickAutoHide() {
        guard isVisibleProvider?() == true,
              triggerMode != .alwaysShown,
              isPinnedProvider?() == false,
              let frame = panelFrameProvider?() else {
            autoHideTimer?.invalidate(); autoHideTimer = nil
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let pt = NSEvent.mouseLocation
        let scrFrame = panelScreenFrameProvider?() ?? frame
        let state = screenState(forScreenFrame: scrFrame)
        if ShelfTriggerGeometry.containsInclusive(frame, point: pt) { hotkeyPinned = false }
        let inKeep = ShelfTriggerGeometry.isPointInSafeKeep(
            pt,
            panelFrame: frame,
            metrics: state.metrics,
            avoidNotch: state.avoidNotch,
            observedIslandSpanX: state.observedIslandSpanX
        )
        if inKeep || NSEvent.pressedMouseButtons != 0 {
            lastInsideUptime = now; return
        }
        if hotkeyPinned { return }
        if now >= max(peekUntilUptime, lastInsideUptime + 0.50) { onTriggerHide?() }
    }

    private func installEscAndTopBarDismissMonitors() {
        stopTransientMonitors()
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard ev.keyCode == 53 else { return }
            MainActor.assumeIsolated {
                guard let self, self.isVisibleProvider?() == true,
                      self.triggerMode != .alwaysShown, self.isPinnedProvider?() == false else { return }
                self.onTriggerHide?()
            }
        }
        topClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleGlobalTopBarClick() }
        }
    }

    private func handleGlobalTopBarClick() {
        guard isVisibleProvider?() == true,
              triggerMode == .topEdgeHover,
              isPinnedProvider?() == false else { return }
        let pt = NSEvent.mouseLocation
        if let frame = panelFrameProvider?(), ShelfTriggerGeometry.containsInclusive(frame, point: pt) { return }
        guard let scr = NSScreen.screens.first(where: { ShelfTriggerGeometry.containsInclusive($0.frame, point: pt) }),
              ShelfTriggerGeometry.hitsTopBarDismissBand(point: pt, screenFrame: scr.frame, menuBarHeight: max(30.0, scr.frame.maxY - scr.visibleFrame.maxY)) else { return }
        suppressTopHoverUntilUptime = ProcessInfo.processInfo.systemUptime + 1.2
        onTriggerHide?()
    }

    private func syncMonitors() {
        if let m = dragGlobalMonitor { NSEvent.removeMonitor(m); dragGlobalMonitor = nil }
        if let m = dragLocalMonitor { NSEvent.removeMonitor(m); dragLocalMonitor = nil }
        stopDragUpMonitors()
        teardownSensorPanels()
        workspaceRefreshWork?.cancel(); workspaceRefreshWork = nil
        if let obs = screenObserver { NotificationCenter.default.removeObserver(obs); screenObserver = nil }
        for obs in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(obs) }
        workspaceObservers.removeAll()
        hoverShowTimer?.invalidate(); hoverShowTimer = nil
        suppressTopHoverUntilUptime = 0
        guard triggerMode == .topEdgeHover, !isPausedForMenuTracking else { cachedScreenStates = []; return }

        baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
        rebuildSensorPanels()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildSensorPanels() }
        }
        if triggerZone != .center {
            let wsNC = NSWorkspace.shared.notificationCenter
            let onAppChange: @Sendable (Notification) -> Void = { [weak self] _ in
                Task { @MainActor [weak self] in self?.scheduleWorkspaceSensorRefresh() }
            }
            workspaceObservers = [
                wsNC.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: onAppChange),
                wsNC.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: onAppChange)
            ]
        }
        // 仅监听 .leftMouseDragged 响应拖文件上顶边；普通移动完全由 2pt 透明感应条按进入/离开事件触发，待机 0% CPU
        dragGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] ev in
            let mods = ev.modifierFlags
            MainActor.assumeIsolated { self?.handleDragPointer(modifiers: mods) }
        }
        dragLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] ev in
            self?.handleDragPointer(modifiers: ev.modifierFlags)
            return ev
        }
    }

    private func scheduleWorkspaceSensorRefresh() {
        workspaceRefreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.triggerMode == .topEdgeHover, !self.isPausedForMenuTracking else { return }
                self.rebuildSensorPanels()
            }
        }
        workspaceRefreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func screenState(forScreenFrame scrFrame: CGRect) -> ScreenTriggerState {
        if let found = cachedScreenStates.first(where: { $0.metrics.frame == scrFrame }) {
            return found
        }
        if let scr = NSScreen.screens.first(where: { $0.frame == scrFrame }) {
            let m = Self.screenMetrics(for: scr)
            return ScreenTriggerState(metrics: m, avoidNotch: triggerZone == .avoidNotch, observedIslandSpanX: nil)
        }
        let m = ShelfScreenMetrics(frame: scrFrame, visibleFrame: scrFrame)
        return ScreenTriggerState(metrics: m, avoidNotch: triggerZone == .avoidNotch, observedIslandSpanX: nil)
    }

    private func currentScreenStates() -> [ScreenTriggerState] {
        if !cachedScreenStates.isEmpty { return cachedScreenStates }
        return NSScreen.screens.map { scr in
            ScreenTriggerState(metrics: Self.screenMetrics(for: scr), avoidNotch: triggerZone == .avoidNotch, observedIslandSpanX: nil)
        }
    }

    private func rebuildSensorPanels(externalWindows: [ShelfExternalWindow]? = nil) {
        teardownSensorPanels()
        let screens = NSScreen.screens
        guard triggerMode == .topEdgeHover, !isPausedForMenuTracking else { cachedScreenStates = []; return }
        let primaryH = screens.first?.frame.height ?? 0
        let extWindows = externalWindows ?? ((triggerZone != .center) ? Self.visibleExternalTopWindows(primaryScreenHeight: primaryH) : [])
        var nextStates: [ScreenTriggerState] = []
        for scr in screens {
            let metrics = Self.screenMetrics(for: scr)
            let resolved = ShelfDynamicIslandDetector.resolveAvoidance(
                zone: triggerZone,
                on: metrics,
                externalWindows: extWindows
            )
            nextStates.append(ScreenTriggerState(
                metrics: metrics,
                avoidNotch: resolved.avoidNotch,
                observedIslandSpanX: resolved.observedIslandSpanX
            ))
            let rects = ShelfTriggerGeometry.sensorRects(
                for: metrics,
                avoidNotch: resolved.avoidNotch,
                observedIslandSpanX: resolved.observedIslandSpanX,
                thickness: 2.0
            )
            for rect in rects {
                let p = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                p.isFloatingPanel = true
                p.level = .screenSaver
                p.hidesOnDeactivate = false
                p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                p.isOpaque = false
                p.backgroundColor = .clear
                p.hasShadow = false
                p.ignoresMouseEvents = true
                p.sharingType = .none

                let v = ShelfEdgeSensorView(frame: NSRect(origin: .zero, size: rect.size))
                v.watcher = self
                p.contentView = v
                p.orderFrontRegardless()
                sensorPanels.append(p)
            }
        }
        cachedScreenStates = nextStates
    }

    private func teardownSensorPanels() {
        for p in sensorPanels { p.orderOut(nil) }
        sensorPanels.removeAll()
    }

    fileprivate func handleSensorEntered() {
        guard isVisibleProvider?() != true, !(isSuppressed?() ?? false),
              ProcessInfo.processInfo.systemUptime >= suppressTopHoverUntilUptime else {
            hoverShowTimer?.invalidate(); hoverShowTimer = nil
            return
        }
        // 鼠标左键按住拖拽期间由 handleDragPointer 接管，避免误以普通悬停延迟弹出
        if NSEvent.pressedMouseButtons != 0 { return }
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        if !optionHeld && (hasItemsProvider?() == false) {
            hoverShowTimer?.invalidate(); hoverShowTimer = nil
            return
        }
        scheduleHoverTrigger(delay: optionHeld ? 0.08 : 0.55, isRealDrag: false)
    }

    fileprivate func handleSensorExited() {
        hoverShowTimer?.invalidate()
        hoverShowTimer = nil
    }

    private func handleDragPointer(modifiers: NSEvent.ModifierFlags) {
        installDragUpMonitorsIfNeeded()
        if isVisibleProvider?() == true || isSuppressed?() == true {
            if hoverShowTimer != nil { hoverShowTimer?.invalidate(); hoverShowTimer = nil }
            return
        }
        let pt = NSEvent.mouseLocation
        let states = currentScreenStates()
        guard let state = states.first(where: { ShelfTriggerGeometry.containsInclusive($0.metrics.frame, point: pt) }) else { return }

        if pt.y < state.metrics.frame.maxY - 3.0 {
            if hoverShowTimer != nil { hoverShowTimer?.invalidate(); hoverShowTimer = nil }
            return
        }

        let isRealDrag = (NSPasteboard(name: .drag).changeCount != baselineDragChangeCount)
        guard isRealDrag,
              ShelfTriggerGeometry.hitsTrigger(
                  point: pt,
                  metrics: state.metrics,
                  avoidNotch: state.avoidNotch,
                  observedIslandSpanX: state.observedIslandSpanX,
                  isDragging: true
              ),
              ProcessInfo.processInfo.systemUptime >= suppressTopHoverUntilUptime else {
            hoverShowTimer?.invalidate(); hoverShowTimer = nil
            return
        }
        scheduleHoverTrigger(delay: 0.08, isRealDrag: true)
    }

    private func scheduleHoverTrigger(delay: TimeInterval, isRealDrag: Bool) {
        guard hoverShowTimer == nil else { return }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hoverShowTimer = nil
                guard let self, self.isVisibleProvider?() != true,
                      !(self.isSuppressed?() ?? false),
                      ProcessInfo.processInfo.systemUptime >= self.suppressTopHoverUntilUptime else { return }
                let nowPt = NSEvent.mouseLocation
                let states = self.currentScreenStates()
                guard let state = states.first(where: { ShelfTriggerGeometry.containsInclusive($0.metrics.frame, point: nowPt) }) else { return }

                // 自动模式下临弹出前做一次瞬时探测：若灵动岛刚弹出占住中央，立即礼让并切到双翼感应条
                var avoid = state.avoidNotch
                var obsSpan = state.observedIslandSpanX
                if self.triggerZone == .auto {
                    let primaryH = NSScreen.screens.first?.frame.height ?? state.metrics.frame.height
                    let liveExt = Self.visibleExternalTopWindows(primaryScreenHeight: primaryH)
                    let live = ShelfDynamicIslandDetector.resolveAvoidance(zone: .auto, on: state.metrics, externalWindows: liveExt)
                    let exclusionChanged: Bool = {
                        if live.avoidNotch != state.avoidNotch { return true }
                        guard live.avoidNotch else { return false }
                        let prevDead = ShelfTriggerGeometry.islandExclusionSpanX(for: state.metrics, observedIslandSpanX: state.observedIslandSpanX)
                        let nextDead = ShelfTriggerGeometry.islandExclusionSpanX(for: state.metrics, observedIslandSpanX: live.observedIslandSpanX)
                        return abs(prevDead.lowerBound - nextDead.lowerBound) >= 20.0
                            || abs(prevDead.upperBound - nextDead.upperBound) >= 20.0
                    }()
                    if exclusionChanged {
                        avoid = live.avoidNotch
                        obsSpan = live.observedIslandSpanX
                        self.rebuildSensorPanels(externalWindows: liveExt)
                    }
                }
                if ShelfTriggerGeometry.hitsTrigger(
                    point: nowPt,
                    metrics: state.metrics,
                    avoidNotch: avoid,
                    observedIslandSpanX: obsSpan,
                    isDragging: isRealDrag
                ) {
                    self.onTriggerShow?(nowPt.x)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        hoverShowTimer = t
    }

    private func installDragUpMonitorsIfNeeded() {
        guard dragUpGlobalMonitor == nil, dragUpLocalMonitor == nil else { return }
        dragUpGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishDragCycle() }
        }
        dragUpLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] ev in
            self?.finishDragCycle()
            return ev
        }
    }

    private func stopDragUpMonitors() {
        if let m = dragUpGlobalMonitor { NSEvent.removeMonitor(m); dragUpGlobalMonitor = nil }
        if let m = dragUpLocalMonitor { NSEvent.removeMonitor(m); dragUpLocalMonitor = nil }
    }

    private func finishDragCycle() {
        stopDragUpMonitors()
        baselineDragChangeCount = NSPasteboard(name: .drag).changeCount
        hoverShowTimer?.invalidate(); hoverShowTimer = nil
    }
}

/// 顶边 2pt 透明穿透悬停感应视图（仅依赖系统 `NSTrackingArea` 的进出事件，彻底替代全局 `.mouseMoved` 监听）
private final class ShelfEdgeSensorView: NSView {
    weak var watcher: ShelfEdgeWatcher?
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        area = ta
    }

    override func mouseEntered(with event: NSEvent) { watcher?.handleSensorEntered() }
    override func mouseExited(with event: NSEvent) { watcher?.handleSensorExited() }
    override func isAccessibilityElement() -> Bool { false }
}
