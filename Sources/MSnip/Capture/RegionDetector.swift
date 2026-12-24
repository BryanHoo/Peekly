import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MSnipCore

/// 抓屏瞬间的桌面窗口快照项（Quartz 全局坐标系：主屏幕左上角为 (0,0)，向下为 +Y）
struct WindowSnapshotItem {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let globalBounds: CGRect
    let layer: Int
}

/// 高速精准三层区域探测器（120Hz 预索引直出 + 深层 AX + 视觉闭合架构）：
/// 1. 抓屏并行阶段在后台对前台窗口（及悬停进入的其他窗口）做有预算的 AX 树 BFS 预索引并一次性视觉校验入池，高速扫屏 0ms 内存命中；
/// 2. 单点精查支持 32 层深树（适配飞书 / Chrome / Electron）并与预索引候选联合，不丢侧栏按钮与无边框兄弟列表项；
/// 3. 自适应圆角四边闭合 `VisualDetector` 与长边面板探测兜底，纯像素场景与非 AX 卡片同样精准。
final class RegionDetector: @unchecked Sendable {
    private let windows: [WindowSnapshotItem]
    private let chrome: SystemChromeSnapshot
    private let primaryScreenHeight: CGFloat
    private let selfPID: pid_t
    private let axTrusted: Bool
    let hasOpenPopupMenu: Bool
    let sourceAppKey: String?

    private let detectQueue = DispatchQueue(label: "top.xy.msnip.region.detect", qos: .userInteractive)
    private let preindexQueue = DispatchQueue(label: "top.xy.msnip.region.preindex", qos: .userInitiated)
    private let stateLock = NSLock()
    private var appElementCache: [pid_t: AXUIElement] = [:]
    private var timeoutStrikes: [pid_t: Int] = [:]
    /// 按独立窗口 ID 隔离的已校验区域缓存（只存已通过角色/兄弟排布/视觉闭合校验的真实矩形）
    private var spatialRectsByWindow: [CGWindowID: [SnapCacheEntry]] = [:]
    private var rawPreindexedByWindow: [CGWindowID: [AXCandidate]] = [:]
    private var rawPreindexStartedWindows: [CGWindowID] = []
    private var verifiedPreindexStartedWindows: [CGWindowID] = []
    private var verifiedPreindexedWindows: [CGWindowID] = []
    private var selfSubviewCandidatesByWindow: [CGWindowID: [AXCandidate]] = [:]
    private var isCancelled = false

    private struct PendingQuery {
        let localPoint: CGPoint
        let snapshot: ScreenSnapshot
        let targets: AutoSnapTargets
        let completion: @MainActor (AutoSnapHierarchy, CGRect?) -> Void
    }
    private var isWorkerBusy = false
    private var pendingQuery: PendingQuery?
    private var pendingClick: PendingQuery?

    init(
        windows: [WindowSnapshotItem],
        chrome: SystemChromeSnapshot,
        primaryScreenHeight: CGFloat,
        hasOpenPopupMenu: Bool = false,
        initialSelfCandidatesByWindow: [CGWindowID: [AXCandidate]] = [:],
        sourceAppKey: String? = nil
    ) {
        self.windows = windows; self.chrome = chrome
        self.primaryScreenHeight = primaryScreenHeight
        self.selfPID = ProcessInfo.processInfo.processIdentifier
        self.axTrusted = AXIsProcessTrusted()
        self.hasOpenPopupMenu = hasOpenPopupMenu
        self.sourceAppKey = sourceAppKey
        self.selfSubviewCandidatesByWindow = initialSelfCandidatesByWindow
    }

    private static let ignoredShellBundles: Set<String> = "com.apple.dock com.apple.WindowManager com.apple.wallpaper.agent com.apple.notificationcenterui".wordSet

    static func captureBeforeOverlay(
        primaryScreenHeight: CGFloat? = nil,
        frontmostPID: pid_t? = nil,
        sourceAppKey: String? = nil,
        selfWindows: SelfWindowsSnapshot = .empty,
        preindexControls: Bool = true
    ) -> RegionDetector {
        let primaryH = primaryScreenHeight ?? (NSScreen.screens.first?.frame.height ?? 0)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = frontmostPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var pidBundleCache: [pid_t: String] = [:]
        let ignoredShellBundles = Self.ignoredShellBundles

        var items: [WindowSnapshotItem] = []
        var menuBarRects: [CGRect] = []
        var hasOpenPopupMenu = false
        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let rawWinID = entry[kCGWindowNumber as String] as? UInt32 else { continue }
            let winID = CGWindowID(rawWinID)
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.05, layer >= 0, layer < 500,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let rawRect = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            let rect: CGRect
            if pid == selfPID {
                guard let exactSelfRect = selfWindows.windowBoundsByID[winID] else { continue }
                rect = exactSelfRect
            } else {
                rect = rawRect
            }
            guard rect.width >= 20, rect.height >= 20 else { continue }

            let ownerName = entry[kCGWindowOwnerName as String] as? String ?? ""
            if OverlayMenuFocusGuard.isPopupMenuWindow(layer: layer, rect: rect, ownerName: ownerName) { hasOpenPopupMenu = true }
            if ownerName == "Window Server" {
                if rect.height <= 48 && layer == 24 { menuBarRects.append(rect) }
                continue
            }
            let bundleID = pidBundleCache[pid] ?? {
                let r = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                pidBundleCache[pid] = r; return r
            }()
            if ignoredShellBundles.contains(bundleID) && rect.width > 400 && rect.height > 400 { continue }
            items.append(WindowSnapshotItem(windowID: winID, ownerPID: pid, ownerName: ownerName, globalBounds: rect, layer: layer))
        }
        let chrome = RegionAXPreindexer.captureSystemChrome(menuBarRects: menuBarRects, frontmostPID: frontPID, skipMenuBarScan: hasOpenPopupMenu, includeControls: preindexControls)
        let detector = RegionDetector(
            windows: items,
            chrome: chrome,
            primaryScreenHeight: primaryH,
            hasOpenPopupMenu: hasOpenPopupMenu,
            initialSelfCandidatesByWindow: selfWindows.subviewCandidatesByWindowID,
            sourceAppKey: sourceAppKey
        )
        // 不阻塞抓屏弹出：立刻在后台按前台优先顺序预索引顶层 3 个主要窗口（如飞书 + 后方终端），跨窗移动同样 0ms 命中
        if preindexControls && !hasOpenPopupMenu {
            var seeded: [WindowSnapshotItem] = []
            if let frontPID, frontPID != selfPID,
               let frontWin = items.first(where: { $0.ownerPID == frontPID && $0.layer == 0 && $0.globalBounds.width >= 160 && $0.globalBounds.height >= 120 }) {
                seeded.append(frontWin)
            }
            for win in items where win.ownerPID != selfPID && win.layer == 0 && win.globalBounds.width >= 160 && win.globalBounds.height >= 120 {
                if seeded.contains(where: { $0.windowID == win.windowID }) { continue }
                seeded.append(win)
                if seeded.count >= 3 { break }
            }
            for win in seeded { detector.scheduleRawPreindex(for: win) }
        }
        return detector
    }

    static func checkAccessibilityPermission(prompt: Bool) -> Bool {
        prompt ? AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary) : AXIsProcessTrusted()
    }

    func cancelBackgroundWork() {
        stateLock.lock()
        isCancelled = true
        pendingQuery = nil
        pendingClick = nil
        stateLock.unlock()
    }

    /// 屏幕像素采样器就绪后，将已启动后台预索引的可见窗口一次性校验入池，跨窗口扫屏立即享受 0ms 内存命中
    func prepareVisibleWindows(in snapshot: ScreenSnapshot, onReady: @escaping @MainActor () -> Void) {
        guard axTrusted else { return }
        let sf = snapshot.screen.frame
        let screenGlobal = CGRect(x: sf.minX, y: primaryScreenHeight - sf.maxY, width: sf.width, height: sf.height)
        var scheduled = 0
        for win in windows where win.ownerPID != selfPID && win.layer == 0
            && win.globalBounds.intersects(screenGlobal)
            && win.globalBounds.width >= 160 && win.globalBounds.height >= 120 {
            enqueueVerification(for: win, in: snapshot, onReady: onReady)
            scheduled += 1
            if scheduled >= 3 { break }
        }
    }

    /// 鼠标进入某窗口（或首帧展示）时在后台完成该窗口的 AX 预索引与像素校验，完成后通知覆盖层刷新
    func prepareWindowIndex(at localPoint: CGPoint, in snapshot: ScreenSnapshot, onReady: @escaping @MainActor () -> Void) {
        guard axTrusted, let map = resolveScreenMapping(at: localPoint, in: snapshot),
              let topWin = windows.first(where: { $0.globalBounds.contains(map.global) }),
              topWin.ownerPID != selfPID else { return }
        enqueueVerification(for: topWin, in: snapshot, onReady: onReady)
    }

    private func enqueueVerification(for topWin: WindowSnapshotItem, in snapshot: ScreenSnapshot, onReady: @escaping @MainActor () -> Void) {
        let winID = topWin.windowID
        stateLock.lock()
        if isCancelled || verifiedPreindexedWindows.contains(winID) || verifiedPreindexStartedWindows.contains(winID) {
            stateLock.unlock(); return
        }
        verifiedPreindexStartedWindows.append(winID)
        if rawPreindexedByWindow[winID] == nil && !rawPreindexStartedWindows.contains(winID) {
            rawPreindexStartedWindows.append(winID)
        }
        stateLock.unlock()

        preindexQueue.async { [weak self] in
            guard let self, !self.checkCancelled() else { return }
            let raw = self.ensureRawPreindexed(for: topWin)
            guard !self.checkCancelled() else { return }
            self.verifyAndCommitPreindex(for: topWin, raw: raw, in: snapshot)
            guard !self.checkCancelled() else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { onReady() } }
        }
    }

    private func scheduleRawPreindex(for win: WindowSnapshotItem) {
        guard axTrusted, win.ownerPID != selfPID else { return }
        let winID = win.windowID
        stateLock.lock()
        if isCancelled || rawPreindexStartedWindows.contains(winID) {
            stateLock.unlock(); return
        }
        rawPreindexStartedWindows.append(winID)
        stateLock.unlock()
        preindexQueue.async { [weak self] in
            guard let self, !self.checkCancelled() else { return }
            _ = self.ensureRawPreindexed(for: win)
        }
    }

    private func ensureRawPreindexed(for win: WindowSnapshotItem) -> [AXCandidate] {
        stateLock.lock()
        if let existing = rawPreindexedByWindow[win.windowID] {
            stateLock.unlock(); return existing
        }
        if (timeoutStrikes[win.ownerPID] ?? 0) >= 3 {
            stateLock.unlock(); return []
        }
        let appElem = appElementUnlocked(for: win.ownerPID)
        stateLock.unlock()

        let raw = RegionAXPreindexer.preindexWindow(
            appElem: appElem,
            windowBounds: win.globalBounds,
            shouldCancel: { [weak self] in self?.checkCancelled() ?? true }
        )
        stateLock.lock()
        if rawPreindexedByWindow[win.windowID] == nil {
            rawPreindexedByWindow[win.windowID] = raw
        }
        let stored = rawPreindexedByWindow[win.windowID] ?? raw
        stateLock.unlock()
        return stored
    }

    private func verifyAndCommitPreindex(for topWin: WindowSnapshotItem, raw: [AXCandidate], in snapshot: ScreenSnapshot) {
        let sf = snapshot.screen.frame
        let sb = CGRect(origin: .zero, size: sf.size)
        let origin = CGPoint(x: sf.minX, y: primaryScreenHeight - sf.maxY)
        let winLocal = toLocalRect(topWin.globalBounds, screenQuartzOrigin: origin).intersection(sb)
        guard !winLocal.isNull, winLocal.width >= 24, winLocal.height >= 24 else { return }
        let sampler = snapshot.sampler
        let scale = snapshot.scaleFactor
        let winArea = winLocal.width * winLocal.height

        var entries: [SnapCacheEntry] = []
        entries.reserveCapacity(min(raw.count, 256))
        for cand in raw {
            if checkCancelled() { return }
            guard let res = Self.validateCandidate(cand, origin: origin, winLocal: winLocal, winArea: winArea,
                                                   point: nil, nearRim: false, sampler: sampler, scale: scale) else { continue }
            entries.append(res.entry)
        }

        stateLock.lock()
        let pool = spatialRectsByWindow[topWin.windowID] ?? []
        if !entries.isEmpty {
            spatialRectsByWindow[topWin.windowID] = AutoSnapPolicy.mergeVerifiedCache(pool, confirmed: entries, at: nil, capacity: 360)
        }
        if !verifiedPreindexedWindows.contains(topWin.windowID) {
            verifiedPreindexedWindows.append(topWin.windowID)
        }
        stateLock.unlock()
    }

    private func checkCancelled() -> Bool {
        stateLock.lock()
        let c = isCancelled
        stateLock.unlock()
        return c
    }

    private func resolveScreenMapping(at localPoint: CGPoint, in snapshot: ScreenSnapshot) -> (bounds: CGRect, origin: CGPoint, global: CGPoint)? {
        let sf = snapshot.screen.frame, sb = CGRect(origin: .zero, size: sf.size)
        guard sb.contains(localPoint) else { return nil }
        let origin = CGPoint(x: sf.minX, y: primaryScreenHeight - sf.maxY)
        return (sb, origin, CGPoint(x: origin.x + localPoint.x, y: origin.y + localPoint.y))
    }

    func topWindow(at localPoint: CGPoint, in snapshot: ScreenSnapshot) -> (windowID: CGWindowID, ownerName: String, localRect: CGRect)? {
        guard let map = resolveScreenMapping(at: localPoint, in: snapshot),
              let hit = windows.first(where: { $0.globalBounds.contains(map.global) }) else { return nil }
        let lr = toLocalRect(hit.globalBounds, screenQuartzOrigin: map.origin).intersection(map.bounds)
        guard !lr.isNull, lr.width >= 24, lr.height >= 24 else { return nil }
        return (hit.windowID, hit.ownerName, lr)
    }

    func fastMemoryHierarchy(
        at localPoint: CGPoint,
        in snapshot: ScreenSnapshot,
        windowOnly: Bool = false,
        panelsOnly: Bool = false,
        targets: AutoSnapTargets = .all
    )
        -> (hierarchy: AutoSnapHierarchy, isComplete: Bool, hasFineHit: Bool, hasLeafHit: Bool, isIndexed: Bool, winRect: CGRect?) {
        let sbFallback = CGRect(origin: .zero, size: snapshot.screen.frame.size)
        guard targets.isEnabled else {
            return (AutoSnapHierarchy([]), true, false, false, true, nil)
        }
        guard let map = resolveScreenMapping(at: localPoint, in: snapshot) else {
            return (AutoSnapHierarchy([sbFallback]).scoped(to: targets, windowRect: nil, screenRect: sbFallback),
                    true, false, false, true, nil)
        }
        if let chromeStack = chrome.matchLocalStack(at: map.global, screenQuartzOrigin: map.origin, screenBoundsLocal: map.bounds) {
            let winRect = chromeStack.count >= 2 ? chromeStack[chromeStack.count - 2] : nil
            let hierarchy = AutoSnapHierarchy(chromeStack).scoped(to: targets, windowRect: winRect, screenRect: map.bounds)
            return (hierarchy, true, true, true, true, winRect)
        }
        guard let topWin = windows.first(where: { $0.globalBounds.contains(map.global) }) else {
            let hierarchy = AutoSnapHierarchy([map.bounds]).scoped(to: targets, windowRect: nil, screenRect: map.bounds)
            return (hierarchy, targets.windows && !targets.controls, false, false, false, nil)
        }
        let winLocal = toLocalRect(topWin.globalBounds, screenQuartzOrigin: map.origin).intersection(map.bounds)
        guard !winLocal.isNull, winLocal.width >= 24, winLocal.height >= 24 else {
            let hierarchy = AutoSnapHierarchy([map.bounds]).scoped(to: targets, windowRect: nil, screenRect: map.bounds)
            return (hierarchy, targets.windows && !targets.controls, false, false, false, nil)
        }

        var cands: [CGRect] = [winLocal, map.bounds]
        if windowOnly || !targets.controls {
            let hierarchy = AutoSnapHierarchy(cands).scoped(to: targets, windowRect: winLocal, screenRect: map.bounds)
            return (hierarchy, !targets.controls, false, false, !targets.controls, winLocal)
        }
        let nearRim = Self.isNearWindowRim(localPoint, in: winLocal)
        var preferredLeaves: [CGRect] = []
        var atomicLeaves: [CGRect] = []
        var panel: CGRect? = VisualDetector.isPanelShape(winLocal) ? winLocal : nil
        stateLock.lock()
        let pool = spatialRectsByWindow[topWin.windowID] ?? []
        let isIndexed = (topWin.ownerPID == selfPID) || verifiedPreindexedWindows.contains(topWin.windowID)
        stateLock.unlock()

        for item in pool where item.rect.contains(map.global) && (!panelsOnly || item.isPanel) {
            let lr = toLocalRect(item.rect, screenQuartzOrigin: map.origin).intersection(winLocal)
            guard !lr.isNull, lr.contains(localPoint), lr.width >= 16, lr.height >= 16,
                  item.isLeaf || !Self.isWindowChromeStrip(lr, in: winLocal),
                  !nearRim || (item.isLeaf && lr.width <= 120 && lr.height <= 48) else { continue }
            cands.append(lr)
            if item.isLeaf {
                preferredLeaves.append(lr)
                atomicLeaves.append(lr)
            } else if item.isRow {
                preferredLeaves.append(lr)
            }
            if item.isPanel, panel.map({ $0.contains(lr) }) ?? true { panel = lr }
        }
        let hierarchy = AutoSnapHierarchy(cands, panel: panel, leaves: preferredLeaves)
            .scoped(to: targets, windowRect: winLocal, screenRect: map.bounds)
        let preferred = hierarchy.preferredRect
        let hasLeafHit = preferred.map { pref in atomicLeaves.contains { Self.isSameRegion($0, pref) } } ?? false
        return (hierarchy, false, cands.count > 2, hasLeafHit, isIndexed, winLocal)
    }

    func requestLatestHierarchy(
        at localPoint: CGPoint,
        in snapshot: ScreenSnapshot,
        forClick: Bool = false,
        targets: AutoSnapTargets = .all,
        completion: @escaping @MainActor (AutoSnapHierarchy, CGRect?) -> Void
    ) {
        stateLock.lock()
        if isCancelled { stateLock.unlock(); return }
        let query = PendingQuery(localPoint: localPoint, snapshot: snapshot, targets: targets, completion: completion)
        if forClick { pendingClick = query } else { pendingQuery = query }
        if isWorkerBusy { stateLock.unlock(); return }
        isWorkerBusy = true
        stateLock.unlock()
        detectQueue.async { [weak self] in self?.drainPendingQueries() }
    }

    private func drainPendingQueries() {
        while true {
            stateLock.lock()
            if isCancelled {
                isWorkerBusy = false
                pendingQuery = nil
                pendingClick = nil
                stateLock.unlock()
                return
            }
            // 用户已点下的位置先于悬停查询；随后移动鼠标不能合并掉这次点击。
            guard let req = pendingClick ?? pendingQuery else { isWorkerBusy = false; stateLock.unlock(); return }
            if pendingClick != nil { pendingClick = nil } else { pendingQuery = nil }
            stateLock.unlock()
            let res = computeFullHierarchy(at: req.localPoint, in: req.snapshot, targets: req.targets)
            DispatchQueue.main.async { MainActor.assumeIsolated { req.completion(res.hierarchy, res.winRect) } }
        }
    }

    private func computeFullHierarchy(
        at localPoint: CGPoint,
        in snapshot: ScreenSnapshot,
        targets: AutoSnapTargets
    ) -> (hierarchy: AutoSnapHierarchy, winRect: CGRect?) {
        let sbFallback = CGRect(origin: .zero, size: snapshot.screen.frame.size)
        guard targets.isEnabled else { return (AutoSnapHierarchy([]), nil) }
        guard let map = resolveScreenMapping(at: localPoint, in: snapshot) else { return (AutoSnapHierarchy([sbFallback]), nil) }
        if let chromeStack = chrome.matchLocalStack(at: map.global, screenQuartzOrigin: map.origin, screenBoundsLocal: map.bounds) {
            let winRect = chromeStack.count >= 2 ? chromeStack[chromeStack.count - 2] : nil
            let hierarchy = AutoSnapHierarchy(chromeStack).scoped(to: targets, windowRect: winRect, screenRect: map.bounds)
            return (hierarchy, winRect)
        }

        var cands: [CGRect] = [map.bounds]
        var winLocalOut: CGRect?
        var panel: CGRect?
        var leaves: [CGRect] = []
        let sampler = snapshot.sampler

        if let topWin = windows.first(where: { $0.globalBounds.contains(map.global) }) {
            let winLocal = toLocalRect(topWin.globalBounds, screenQuartzOrigin: map.origin).intersection(map.bounds)
            if !winLocal.isNull && winLocal.width >= 24 && winLocal.height >= 24 {
                winLocalOut = winLocal
                if !targets.controls {
                    let hierarchy = AutoSnapHierarchy([winLocal, map.bounds])
                        .scoped(to: targets, windowRect: winLocal, screenRect: map.bounds)
                    return (hierarchy, winLocal)
                }
                cands.append(winLocal)
                let winArea = winLocal.width * winLocal.height
                let nearRim = Self.isNearWindowRim(localPoint, in: winLocal)
                var smallestInner: CGRect?
                var hasCompactLeafHit = false
                var verifiedCacheEntries: [SnapCacheEntry] = []

                let sourceCandidates: [AXCandidate]
                if topWin.ownerPID == selfPID {
                    sourceCandidates = (selfSubviewCandidatesByWindow[topWin.windowID] ?? []).filter { $0.rect.contains(map.global) }
                } else if axTrusted {
                    let live = queryAXRaw(pid: topWin.ownerPID, at: map.global, clampTo: topWin.globalBounds)
                    stateLock.lock()
                    let preindexed = (rawPreindexedByWindow[topWin.windowID] ?? []).filter { $0.rect.contains(map.global) }
                    stateLock.unlock()
                    sourceCandidates = Self.mergeAXCandidates(live: live, preindexed: preindexed)
                } else {
                    sourceCandidates = []
                }

                // 外框独立于光标下的小控件与后续局部扫描，命中按钮或内部卡片时也把完整抽屉/弹窗外框保留在层级与缓存中。
                var detectedPanels: [CGRect] = []
                if !nearRim {
                    let panes = sourceCandidates.filter(\.isPanelContainer).map {
                        toLocalRect($0.rect, screenQuartzOrigin: map.origin).intersection(winLocal)
                    }
                    detectedPanels = VisualDetector.enclosingPanels(at: localPoint, within: winLocal, sampler: sampler,
                                                                    scale: snapshot.scaleFactor, semanticFrames: panes)
                    panel = detectedPanels.first
                    cands.append(contentsOf: detectedPanels)
                }
                if panel == nil, VisualDetector.isPanelShape(winLocal) { panel = winLocal }

                for cand in sourceCandidates {
                    guard let res = Self.validateCandidate(cand, origin: map.origin, winLocal: winLocal, winArea: winArea,
                                                           point: localPoint, nearRim: nearRim, sampler: sampler, scale: snapshot.scaleFactor) else { continue }
                    if res.isLeaf {
                        hasCompactLeafHit = true
                        leaves.append(res.localRect)
                    } else if cand.isSiblingItem {
                        leaves.append(res.localRect)
                    }
                    cands.append(res.localRect)
                    verifiedCacheEntries.append(res.entry)
                    let area = res.localRect.width * res.localRect.height
                    if smallestInner == nil || area < (smallestInner!.width * smallestInner!.height) { smallestInner = res.localRect }
                }

                let outer = panel ?? winLocal
                let needVisual = smallestInner.map { $0.width * $0.height > outer.width * outer.height * 0.15 } ?? true
                if !nearRim && !hasCompactLeafHit && needVisual {
                    let scope = smallestInner.flatMap { outer.contains($0) ? $0 : nil } ?? outer
                    let vRects = VisualDetector.detectVisualRects(at: localPoint, within: scope, sampler: sampler, scale: snapshot.scaleFactor)
                        .filter { !Self.isWindowChromeStrip($0, in: winLocal) }
                    cands.append(contentsOf: vRects)
                    for vr in vRects {
                        let vg = CGRect(x: vr.minX + map.origin.x, y: vr.minY + map.origin.y, width: vr.width, height: vr.height)
                        verifiedCacheEntries.append(SnapCacheEntry(rect: vg, isLeaf: false))
                    }
                }

                for dp in detectedPanels where dp != winLocal {
                    let global = dp.offsetBy(dx: map.origin.x, dy: map.origin.y)
                    verifiedCacheEntries.append(SnapCacheEntry(rect: global, isLeaf: false, isPanel: true))
                }
                // 这次探测是光标所在点的权威结果：包含该点却没被确认的旧缓存框一并清掉（贴窗口边缘时过滤更严，不据此删除）
                storeVerifiedCache(verifiedCacheEntries, for: topWin.windowID, at: nearRim ? nil : map.global)
            }
        } else {
            if !targets.controls {
                let hierarchy = AutoSnapHierarchy([map.bounds])
                    .scoped(to: targets, windowRect: nil, screenRect: map.bounds)
                return (hierarchy, nil)
            }
            let desktopPanels = VisualDetector.enclosingPanels(at: localPoint, within: map.bounds, sampler: sampler, scale: snapshot.scaleFactor)
            panel = desktopPanels.first
            cands.append(contentsOf: desktopPanels)
            cands.append(contentsOf: VisualDetector.detectVisualRects(at: localPoint, within: panel ?? map.bounds, sampler: sampler, scale: snapshot.scaleFactor))
        }

        let hierarchy = AutoSnapHierarchy(cands, panel: panel, leaves: leaves)
            .scoped(to: targets, windowRect: winLocalOut, screenRect: map.bounds)
        return (hierarchy, winLocalOut)
    }

    /// 合并单点 AX 与 BFS 预索引候选：同框合并保留更强语义（如预索引发现的侧栏按钮与兄弟列表行标记）
    private static func mergeAXCandidates(live: [AXCandidate], preindexed: [AXCandidate]) -> [AXCandidate] {
        guard !preindexed.isEmpty else { return live }
        guard !live.isEmpty else { return preindexed }
        var merged = live
        for p in preindexed {
            if let idx = merged.firstIndex(where: { isSameRegion($0.rect, p.rect) }) {
                let cur = merged[idx]
                merged[idx] = AXCandidate(
                    rect: cur.rect,
                    isLeafControl: cur.isLeafControl || p.isLeafControl,
                    isMediaLeaf: cur.isMediaLeaf || p.isMediaLeaf,
                    isPanelContainer: cur.isPanelContainer || p.isPanelContainer,
                    isSiblingItem: cur.isSiblingItem || p.isSiblingItem
                )
            } else {
                merged.append(p)
            }
        }
        return merged
    }

    private static func validateCandidate(
        _ cand: AXCandidate,
        origin: CGPoint,
        winLocal: CGRect,
        winArea: CGFloat,
        point: CGPoint?,
        nearRim: Bool,
        sampler: PixelSampler,
        scale: CGFloat
    ) -> (localRect: CGRect, isLeaf: Bool, entry: SnapCacheEntry)? {
        let lr = CGRect(x: cand.rect.origin.x - origin.x, y: cand.rect.origin.y - origin.y,
                        width: cand.rect.width, height: cand.rect.height).intersection(winLocal)
        guard !lr.isNull, lr.width >= 16, lr.height >= 16 else { return nil }
        if let point, !lr.contains(point) { return nil }
        if !cand.isLeafControl && isWindowChromeStrip(lr, in: winLocal) { return nil }
        if nearRim && !(cand.isLeafControl && lr.width <= 120 && lr.height <= 48) { return nil }
        let areaRatio = (lr.width * lr.height) / max(1, winArea)
        guard areaRatio < 0.96 else { return nil }
        let isLeaf = isTrustedLeaf(cand, localRect: lr, areaRatio: areaRatio)
        if !isLeaf && !cand.isSiblingItem {
            guard lr.width >= 32, lr.height >= 24,
                  VisualDetector.hasVisualBoundary(lr, within: winLocal, sampler: sampler, scale: scale) else { return nil }
        }
        let isPanel = (cand.isPanelContainer && (point != nil || (lr.width >= 96 && lr.height >= 160 && lr.width <= winLocal.width * 0.85)))
            || VisualDetector.isPanelShape(lr)
        let globalRect = CGRect(x: lr.minX + origin.x, y: lr.minY + origin.y, width: lr.width, height: lr.height)
        return (lr, isLeaf, SnapCacheEntry(rect: globalRect, isLeaf: isLeaf, isPanel: isPanel, isRow: cand.isSiblingItem))
    }

    private static func isTrustedLeaf(_ cand: AXCandidate, localRect lr: CGRect, areaRatio: CGFloat) -> Bool {
        let isCompactControl = cand.isLeafControl
            && ((lr.width <= 280 && lr.height <= 72)
                || (lr.width <= 680 && lr.height <= 56)
                || (lr.width <= 760 && lr.height <= 120 && areaRatio < 0.35))
        let isCompactMedia = cand.isMediaLeaf && lr.width >= 18 && lr.height >= 18 && areaRatio < 0.45
        return isCompactControl || isCompactMedia
    }

    private static func isSameRegion(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    private static func isNearWindowRim(_ pt: CGPoint, in win: CGRect) -> Bool {
        pt.x - win.minX <= 10 || win.maxX - pt.x <= 10 || pt.y - win.minY <= 10 || win.maxY - pt.y <= 10
    }

    /// 过滤横跨整窗顶/底的空标题栏或底状态条（在标题栏空白处悬停时直接吸附整个窗口，内部独立按钮不受影响）
    private static func isWindowChromeStrip(_ r: CGRect, in win: CGRect) -> Bool {
        guard win.width >= 180, win.height >= 140 else { return false }
        let fullW = r.width >= win.width * 0.90
        let touchesBarEdge = (r.minY - win.minY <= 4.0) || (win.maxY - r.maxY <= 4.0)
        return fullW && touchesBarEdge && r.height <= 72.0
    }

    private func appElementUnlocked(for pid: pid_t) -> AXUIElement {
        if let cached = appElementCache[pid] { return cached }
        let el = AXUIElementCreateApplication(pid)
        // Electron/Chromium 首次唤醒 AX 树约 25ms，60ms 超时避免冷启动误触发 timeoutStrikes
        AXUIElementSetMessagingTimeout(el, 0.060)
        appElementCache[pid] = el
        return el
    }

    private func queryAXRaw(pid: pid_t, at globalPoint: CGPoint, clampTo windowBounds: CGRect) -> [AXCandidate] {
        stateLock.lock()
        if (timeoutStrikes[pid] ?? 0) >= 3 { stateLock.unlock(); return [] }
        let appElem = appElementUnlocked(for: pid)
        stateLock.unlock()

        var timedOut = false
        let cands = RegionAXPreindexer.queryHierarchy(appElem: appElem, at: globalPoint, clampTo: windowBounds, timedOut: &timedOut)
        stateLock.lock()
        if timedOut {
            timeoutStrikes[pid] = (timeoutStrikes[pid] ?? 0) + 1
        } else {
            timeoutStrikes[pid] = 0
        }
        stateLock.unlock()
        return cands
    }

    private func storeVerifiedCache(_ entries: [SnapCacheEntry], for windowID: CGWindowID, at globalPoint: CGPoint?) {
        stateLock.lock()
        let pool = spatialRectsByWindow[windowID] ?? []
        guard !(entries.isEmpty && pool.isEmpty) else { stateLock.unlock(); return }
        spatialRectsByWindow[windowID] = AutoSnapPolicy.mergeVerifiedCache(pool, confirmed: entries, at: globalPoint, capacity: 360)
        stateLock.unlock()
    }

    private func toLocalRect(_ globalRect: CGRect, screenQuartzOrigin: CGPoint) -> CGRect {
        CGRect(x: globalRect.origin.x - screenQuartzOrigin.x, y: globalRect.origin.y - screenQuartzOrigin.y, width: globalRect.width, height: globalRect.height)
    }
}
