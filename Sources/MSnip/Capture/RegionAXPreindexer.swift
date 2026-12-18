import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import MSnipCore

/// 辅助功能层级候选（携带控件语义角色与兄弟排列标记，供视觉边界校验精准区分真实交互控件、列表项与隐形布局容器）
struct AXCandidate: Sendable {
    let rect: CGRect
    let isLeafControl: Bool
    let isMediaLeaf: Bool
    let isPanelContainer: Bool
    let isSiblingItem: Bool

    init(
        rect: CGRect,
        isLeafControl: Bool,
        isMediaLeaf: Bool,
        isPanelContainer: Bool,
        isSiblingItem: Bool = false
    ) {
        self.rect = rect
        self.isLeafControl = isLeafControl
        self.isMediaLeaf = isMediaLeaf
        self.isPanelContainer = isPanelContainer
        self.isSiblingItem = isSiblingItem
    }
}

/// MSnip 自身可见窗口与内部卡片/控件的零 IPC 预快照（Quartz 全局坐标）
struct SelfWindowsSnapshot: Sendable {
    let windowBoundsByID: [CGWindowID: CGRect]
    let subviewCandidatesByWindowID: [CGWindowID: [AXCandidate]]
    static let empty = SelfWindowsSnapshot(windowBoundsByID: [:], subviewCandidatesByWindowID: [:])
}

/// 系统程序坞（Dock）与顶部菜单栏的预索引几何快照（Quartz 全局坐标）
struct SystemChromeSnapshot {
    let dockBarRect: CGRect?
    let dockItemRects: [CGRect]
    let menuBarRects: [CGRect]
    let menuBarItemRects: [CGRect]

    static let empty = SystemChromeSnapshot(dockBarRect: nil, dockItemRects: [], menuBarRects: [], menuBarItemRects: [])

    /// 在 0.005ms 内匹配程序坞（Dock 胶囊 / 单个 App 图标）或顶部菜单栏（菜单项 / 状态栏图标）
    func matchLocalStack(at globalPoint: CGPoint, screenQuartzOrigin origin: CGPoint, screenBoundsLocal: CGRect) -> [CGRect]? {
        let toLocal: (CGRect) -> CGRect = { r in
            CGRect(x: r.minX - origin.x, y: r.minY - origin.y, width: r.width, height: r.height).intersection(screenBoundsLocal)
        }
        let hitDockItem = dockItemRects.first(where: { $0.contains(globalPoint) })
        let hitDockBar = dockBarRect.flatMap { $0.contains(globalPoint) ? $0 : nil }
        if hitDockItem != nil || hitDockBar != nil {
            var cands: [CGRect] = [screenBoundsLocal]
            if let bar = dockBarRect { let lr = toLocal(bar); if !lr.isNull { cands.append(lr) } }
            if let item = hitDockItem { let lr = toLocal(item); if !lr.isNull { cands.append(lr) } }
            return VisualDetector.normalizeHierarchy(cands)
        }
        let hitMenuBar = menuBarRects.first(where: { $0.contains(globalPoint) })
        let hitMenuItem = menuBarItemRects.first(where: { $0.contains(globalPoint) })
        if hitMenuBar != nil || hitMenuItem != nil {
            var cands: [CGRect] = [screenBoundsLocal]
            if let bar = hitMenuBar { let lr = toLocal(bar); if !lr.isNull { cands.append(lr) } }
            if let item = hitMenuItem { let lr = toLocal(item); if !lr.isNull { cands.append(lr) } }
            return VisualDetector.normalizeHierarchy(cands)
        }
        return nil
    }
}

/// 辅助功能（AX）预索引与精准控件树查询引擎：
/// 1. 抓屏并行阶段预取 Dock、顶部状态栏，并在后台对前台/悬停窗口做有预算 BFS 空间建表，后续高速移动 0ms 纯内存命中；
/// 2. 父链探测覆盖 32 层深度（适配飞书 / Chrome / VS Code 等深层 Electron DOM），并用同父兄弟排布精准识别无边框列表项。
enum RegionAXPreindexer {
    private static let ignoredAXRoles: Set<String> = """
    AXStaticText AXInlineText AXLink AXHeading AXParagraph AXScrollBar AXValueIndicator AXSplitter \
    AXMenuItemMarkChar AXMenuBar AXListMarker AXTextMarkerRange AXRuler AXRulerMarker AXGrowArea \
    AXBusyIndicator AXProgressIndicator AXWindow AXApplication
    """.wordSet

    private static let fineLeafRoles: Set<String> = """
    AXButton AXDockItem AXMenuBarItem AXCheckBox AXRadioButton AXPopUpButton AXTextField AXSearchField \
    AXTextArea AXTab AXTabButton AXMenuItem AXCell AXDisclosureTriangle AXColorWell AXSlider \
    AXMenuButton AXSegmentedControl AXIncrementor AXComboBox
    """.wordSet

    private static let panelRoles: Set<String> = "AXWebArea AXDrawer AXSheet AXPopover".wordSet
    private static let terminalLeafRoles: Set<String> = """
    AXStaticText AXInlineText AXImage AXScrollBar AXValueIndicator AXSplitter AXCheckBox \
    AXRadioButton AXTextField AXSearchField AXTextArea AXSlider AXMenuItemMarkChar AXColorWell
    """.wordSet

    private static let batchedAttrs: CFArray = [
        kAXRoleAttribute as CFString,
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString,
        kAXParentAttribute as CFString
    ] as CFArray

    private static let bfsAttrs: CFArray = [
        kAXRoleAttribute as CFString,
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString,
        kAXChildrenAttribute as CFString
    ] as CFArray

    private static let boundsAttrs: CFArray = [
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString
    ] as CFArray

    /// 在冻结抓屏并行阶段预扫描程序坞与顶部状态栏（全量缓存 + 严格 45ms 总预算 + 逐元素 15ms 超时，绝不因外部菜单阻塞）
    static func captureSystemChrome(
        menuBarRects: [CGRect],
        frontmostPID: pid_t?,
        skipMenuBarScan: Bool, includeControls: Bool
    ) -> SystemChromeSnapshot {
        guard AXIsProcessTrusted() else {
            return SystemChromeSnapshot(dockBarRect: nil, dockItemRects: [], menuBarRects: menuBarRects, menuBarItemRects: [])
        }
        let deadline = CFAbsoluteTimeGetCurrent() + 0.045
        let (dockBar, dockItems) = scanDock(deadline: deadline, includeControls: includeControls)
        let menuItems = skipMenuBarScan || !includeControls ? [] : scanMenuBarItems(frontmostPID: frontmostPID, deadline: deadline)
        return SystemChromeSnapshot(
            dockBarRect: dockBar,
            dockItemRects: dockItems,
            menuBarRects: menuBarRects,
            menuBarItemRects: menuItems
        )
    }

    /// 对目标窗口执行有预算的轻量 BFS 预索引（通常 15–45ms 铺满整窗控件、按钮、Tab、图片与兄弟列表项，支持随时取消）
    static func preindexWindow(
        appElem: AXUIElement,
        windowBounds: CGRect,
        budget: TimeInterval = 0.065,
        maxNodes: Int = 640,
        shouldCancel: () -> Bool
    ) -> [AXCandidate] {
        guard AXIsProcessTrusted(), !shouldCancel() else { return [] }
        let deadline = CFAbsoluteTimeGetCurrent() + budget
        guard let rootWin = findMatchingAXWindow(in: appElem, matching: windowBounds) else { return [] }

        // 使用并行基础数组替代自定义结构体/元组数组，消除额外 Swift 泛型缓冲特化体积
        var nodeRects: [CGRect] = []
        var nodeRoles: [String] = []
        var nodeParents: [Int] = []
        var qEls: [AXUIElement] = [rootWin]
        var qDepth: [Int] = [0]
        var qParent: [Int] = [-1]
        var head = 0
        var visited = 0

        while head < qEls.count, visited < maxNodes, !shouldCancel(), CFAbsoluteTimeGetCurrent() < deadline {
            let el = qEls[head]
            let depth = qDepth[head]
            let parentIdx = qParent[head]
            head += 1
            visited += 1

            setFastTimeout(el, 0.015)
            var valuesRef: CFArray?
            let err = AXUIElementCopyMultipleAttributeValues(el, bfsAttrs, AXCopyMultipleAttributeOptions(rawValue: 0), &valuesRef)
            guard err == .success, let arr = valuesRef, CFArrayGetCount(arr) == 4,
                  let o0 = cfObject(arr, at: 0), let o1 = cfObject(arr, at: 1), let o2 = cfObject(arr, at: 2) else { continue }

            let role = (o0 as? String) ?? ""
            guard let rawRect = unpackBounds(posObj: o1, sizeObj: o2) else { continue }
            let clamped = rawRect.intersection(windowBounds)
            guard !clamped.isNull, clamped.width >= 12, clamped.height >= 12 else { continue }

            let myIndex = nodeRects.count
            nodeRects.append(clamped)
            nodeRoles.append(role)
            nodeParents.append(parentIdx)

            let stopDescend = terminalLeafRoles.contains(role)
                || (role == "AXButton" && clamped.width <= 64 && clamped.height <= 48)
            if !stopDescend, depth < 32, let rawKids = cfObject(arr, at: 3), let kidsArr = asCFArray(rawKids) {
                let cap = min(CFArrayGetCount(kidsArr), 48)
                for i in 0..<cap {
                    if let kid = cfAXElement(kidsArr, at: i) {
                        qEls.append(kid)
                        qDepth.append(depth + 1)
                        qParent.append(myIndex)
                    }
                }
            }
        }

        // BFS 按出队顺序遍历，同一父节点的直接子节点在数组中天然连续排列，直接线性扫连续区间
        let total = nodeRects.count
        var siblingFlags = Array(repeating: false, count: total)
        var runStart = 0
        while runStart < total {
            let parent = nodeParents[runStart]
            var runEnd = runStart + 1
            while runEnd < total && nodeParents[runEnd] == parent { runEnd += 1 }
            if parent >= 0 && (runEnd - runStart) >= 2 {
                var childIndices: [Int] = []
                var rects: [CGRect] = []
                for idx in runStart..<runEnd {
                    let role = nodeRoles[idx]
                    if ignoredAXRoles.contains(role) || fineLeafRoles.contains(role) || role == "AXImage" { continue }
                    childIndices.append(idx)
                    rects.append(nodeRects[idx])
                }
                if rects.count >= 2 {
                    let mask = AutoSnapPolicy.siblingItemMask(for: rects, windowSize: windowBounds.size)
                    for k in 0..<mask.count where mask[k] {
                        siblingFlags[childIndices[k]] = true
                    }
                }
            }
            runStart = runEnd
        }

        var candidates: [AXCandidate] = []
        candidates.reserveCapacity(total)
        for idx in 0..<total {
            let role = nodeRoles[idx]
            guard !ignoredAXRoles.contains(role) else { continue }
            let rect = nodeRects[idx]
            let isLeaf = fineLeafRoles.contains(role)
            let isMedia = (role == "AXImage")
            if isAcceptableGeometry(rect, isLeaf: isLeaf, isMedia: isMedia) {
                candidates.append(AXCandidate(
                    rect: rect,
                    isLeafControl: isLeaf,
                    isMediaLeaf: isMedia,
                    isPanelContainer: panelRoles.contains(role),
                    isSiblingItem: siblingFlags[idx]
                ))
            }
        }
        return candidates
    }

    /// 按单点位置查询目标应用窗口内的带语义 AX 控件层级链（返回全局坐标候选数组，深度覆盖 32 层以适配深层 Electron/Web DOM）
    static func queryHierarchy(
        appElem: AXUIElement,
        at globalPoint: CGPoint,
        clampTo windowBounds: CGRect,
        timedOut: inout Bool
    ) -> [AXCandidate] {
        let t0 = CFAbsoluteTimeGetCurrent()
        var hitRef: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(appElem, Float(globalPoint.x), Float(globalPoint.y), &hitRef)
        if status == .cannotComplete, (CFAbsoluteTimeGetCurrent() - t0) >= 0.050 {
            timedOut = true
            return []
        }
        guard status == .success, var current = hitRef else { return [] }

        var candidates: [AXCandidate] = []
        let deadline = t0 + 0.065
        for _ in 0..<32 {
            // 已经成功命中真实节点后的父链遍历超时仅提前收敛，不误判为整进程卡死封禁（避免 Chrome/Electron 误触发 timeoutStrikes）
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            setFastTimeout(current, 0.015)
            var valuesRef: CFArray?
            let err = AXUIElementCopyMultipleAttributeValues(current, batchedAttrs, AXCopyMultipleAttributeOptions(rawValue: 0), &valuesRef)
            guard err == .success, let arr = valuesRef, CFArrayGetCount(arr) == 4,
                  let o0 = cfObject(arr, at: 0), let o1 = cfObject(arr, at: 1), let o2 = cfObject(arr, at: 2) else { break }

            let role = (o0 as? String) ?? ""
            if role == "AXWindow" || role == "AXApplication" { break }
            if !ignoredAXRoles.contains(role), let rawRect = unpackBounds(posObj: o1, sizeObj: o2) {
                let clamped = rawRect.intersection(windowBounds)
                let isLeaf = fineLeafRoles.contains(role)
                let isMedia = (role == "AXImage")
                if !clamped.isNull, clamped.contains(globalPoint), isAcceptableGeometry(clamped, isLeaf: isLeaf, isMedia: isMedia) {
                    candidates.append(AXCandidate(rect: clamped, isLeafControl: isLeaf, isMediaLeaf: isMedia, isPanelContainer: panelRoles.contains(role)))
                }
            }

            guard let parentObj = cfObject(arr, at: 3), CFGetTypeID(parentObj) == AXUIElementGetTypeID() else { break }
            current = unsafeBitCast(parentObj, to: AXUIElement.self)
        }
        return candidates
    }

    private static func isAcceptableGeometry(_ clamped: CGRect, isLeaf: Bool, isMedia: Bool) -> Bool {
        let minW: CGFloat = (isLeaf || isMedia) ? 16 : 32
        let minH: CGFloat = (isLeaf || isMedia) ? 16 : 24
        guard clamped.width >= minW, clamped.height >= minH else { return false }
        let maxAspectH: CGFloat = (isLeaf || isMedia) ? 24 : 20
        let maxAspectV: CGFloat = (isLeaf || isMedia) ? 14 : 12
        return clamped.width <= clamped.height * maxAspectH && clamped.height <= clamped.width * maxAspectV
    }

    private static func findMatchingAXWindow(in appElem: AXUIElement, matching targetBounds: CGRect) -> AXUIElement? {
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let winsArr = winsRef.flatMap(asCFArray) {
            var bestEl: AXUIElement?
            var bestErr: CGFloat = 49
            let cap = min(CFArrayGetCount(winsArr), 12)
            for i in 0..<cap {
                guard let w = cfAXElement(winsArr, at: i), let r = readBounds(of: w) else { continue }
                let err = abs(r.minX - targetBounds.minX) + abs(r.minY - targetBounds.minY)
                    + abs(r.width - targetBounds.width) + abs(r.height - targetBounds.height)
                if err < bestErr {
                    bestErr = err
                    bestEl = w
                }
            }
            if let hit = bestEl { return hit }
        }
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let raw = focusedRef, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let win = unsafeBitCast(raw, to: AXUIElement.self)
            if let r = readBounds(of: win), r.intersects(targetBounds) { return win }
        }
        return nil
    }

    // MARK: - Dock & Menu Bar Pre-Scan

    private static func scanDock(deadline: CFAbsoluteTime, includeControls: Bool) -> (CGRect?, [CGRect]) {
        guard CFAbsoluteTimeGetCurrent() < deadline,
              let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return (nil, [])
        }
        let appEl = AXUIElementCreateApplication(dockApp.processIdentifier)
        setFastTimeout(appEl, 0.020)

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let childrenArr = childrenRef.flatMap(asCFArray) else {
            return (nil, [])
        }

        for i in 0..<CFArrayGetCount(childrenArr) {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            guard let child = cfAXElement(childrenArr, at: i) else { continue }
            setFastTimeout(child, 0.015)
            var roleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
                  (roleRef as? String) == "AXList" else { continue }
            let barRect = readBounds(of: child)
            // 只识别窗口时保留 Dock 整体边界，跳过逐个图标的跨进程查询。
            guard includeControls else { return (barRect, []) }
            var itemRefs: CFTypeRef?
            var itemRects: [CGRect] = []
            if CFAbsoluteTimeGetCurrent() < deadline,
               AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &itemRefs) == .success,
               let itemsArr = itemRefs.flatMap(asCFArray) {
                let count = CFArrayGetCount(itemsArr)
                itemRects.reserveCapacity(count)
                for j in 0..<count {
                    if CFAbsoluteTimeGetCurrent() >= deadline { break }
                    if let item = cfAXElement(itemsArr, at: j), let r = readBounds(of: item), r.width >= 16, r.height >= 16 {
                        itemRects.append(r)
                    }
                }
            }
            let resolvedBar: CGRect? = {
                if let b = barRect, b.width >= 60, b.height >= 24, b.width < 4000, b.height < 260 { return b }
                guard let first = itemRects.first else { return nil }
                let union = itemRects.dropFirst().reduce(first) { $0.union($1) }
                return union.insetBy(dx: -8, dy: -6)
            }()
            return (resolvedBar, itemRects)
        }
        return (nil, [])
    }

    private static func scanMenuBarItems(frontmostPID: pid_t?, deadline: CFAbsoluteTime) -> [CGRect] {
        var rects: [CGRect] = []
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if CFAbsoluteTimeGetCurrent() < deadline, let pid = frontmostPID, pid > 0, pid != selfPID {
            let appEl = AXUIElementCreateApplication(pid)
            setFastTimeout(appEl, 0.015)
            appendMenuBarChildren(from: appEl, attr: kAXMenuBarAttribute, deadline: deadline, into: &rects)
        }
        let statusBundles = ["com.apple.controlcenter", "com.apple.systemuiserver"]
        for bid in statusBundles {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bid) {
                if CFAbsoluteTimeGetCurrent() >= deadline { break }
                let el = AXUIElementCreateApplication(app.processIdentifier)
                setFastTimeout(el, 0.015)
                appendMenuBarChildren(from: el, attr: "AXExtrasMenuBar", deadline: deadline, into: &rects)
                appendMenuBarChildren(from: el, attr: kAXMenuBarAttribute, deadline: deadline, into: &rects)
            }
        }
        return rects
    }

    private static func appendMenuBarChildren(
        from appEl: AXUIElement,
        attr: String,
        deadline: CFAbsoluteTime,
        into out: inout [CGRect]
    ) {
        guard CFAbsoluteTimeGetCurrent() < deadline else { return }
        var barRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, attr as CFString, &barRef) == .success,
              let rawBar = barRef, CFGetTypeID(rawBar) == AXUIElementGetTypeID() else { return }
        let barEl = unsafeBitCast(rawBar, to: AXUIElement.self)
        setFastTimeout(barEl, 0.015)
        var kidsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(barEl, kAXChildrenAttribute as CFString, &kidsRef) == .success,
              let kidsArr = kidsRef.flatMap(asCFArray) else { return }
        for i in 0..<CFArrayGetCount(kidsArr) {
            if CFAbsoluteTimeGetCurrent() >= deadline { break }
            if let kid = cfAXElement(kidsArr, at: i), let r = readBounds(of: kid), r.width >= 14, r.height >= 14, r.height <= 48 {
                out.append(r)
            }
        }
    }

    private static func asCFArray(_ ref: CFTypeRef) -> CFArray? {
        CFGetTypeID(ref) == CFArrayGetTypeID() ? unsafeBitCast(ref, to: CFArray.self) : nil
    }

    private static func cfObject(_ array: CFArray, at index: CFIndex) -> AnyObject? {
        guard let ptr = CFArrayGetValueAtIndex(array, index) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
    }

    private static func cfAXElement(_ array: CFArray, at index: CFIndex) -> AXUIElement? {
        guard let obj = cfObject(array, at: index), CFGetTypeID(obj) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(obj, to: AXUIElement.self)
    }

    private static func setFastTimeout(_ el: AXUIElement, _ seconds: Float = 0.015) {
        AXUIElementSetMessagingTimeout(el, seconds)
    }

    private static func readBounds(of el: AXUIElement) -> CGRect? {
        setFastTimeout(el, 0.015)
        var valuesRef: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(el, boundsAttrs, AXCopyMultipleAttributeOptions(rawValue: 0), &valuesRef) == .success,
              let arr = valuesRef, CFArrayGetCount(arr) == 2,
              let o0 = cfObject(arr, at: 0), let o1 = cfObject(arr, at: 1) else { return nil }
        return unpackBounds(posObj: o0, sizeObj: o1)
    }

    private static func unpackBounds(posObj: AnyObject, sizeObj: AnyObject) -> CGRect? {
        guard CFGetTypeID(posObj) == AXValueGetTypeID(), CFGetTypeID(sizeObj) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero, sz = CGSize.zero
        guard AXValueGetValue(posObj as! AXValue, .cgPoint, &pt), AXValueGetValue(sizeObj as! AXValue, .cgSize, &sz) else { return nil }
        return CGRect(origin: pt, size: sz)
    }

    /// 在 `@MainActor` 抓屏瞬间直接提取 MSnip 自身可见窗口（如设置窗、拼图窗、OCR 窗、贴图窗）及内部有界控件（0.02ms 纯内存，免自进程 AX 死锁）
    @MainActor
    static func captureSelfWindows(primaryScreenHeight: CGFloat, includeControls: Bool) -> SelfWindowsSnapshot {
        var winMap: [CGWindowID: CGRect] = [:]
        var candsByWin: [CGWindowID: [AXCandidate]] = [:]
        func toQuartz(_ sr: NSRect) -> CGRect {
            CGRect(x: sr.minX, y: primaryScreenHeight - sr.maxY, width: sr.width, height: sr.height)
        }
        for win in NSApp.windows where win.isVisible && win.alphaValue > 0.05 {
            guard win.windowNumber > 0, let winID = CGWindowID(exactly: win.windowNumber) else { continue }
            if win is OverlayWindow || win.level.rawValue >= NSWindow.Level.statusBar.rawValue { continue }
            let screenWinFrame = (win as? PinWindow)?.imageScreenFrame ?? win.frame
            guard screenWinFrame.width >= 24, screenWinFrame.height >= 24 else { continue }
            let qWin = toQuartz(screenWinFrame)
            winMap[winID] = qWin
            guard includeControls, !(win is PinWindow), let root = win.contentView else { continue }
            var cands: [AXCandidate] = []
            collectVisualSubviewRects(in: root, window: win, windowQuartz: qWin, toQuartz: toQuartz, into: &cands)
            if !cands.isEmpty { candsByWin[winID] = cands }
        }
        return SelfWindowsSnapshot(windowBoundsByID: winMap, subviewCandidatesByWindowID: candsByWin)
    }

    @MainActor
    private static func collectVisualSubviewRects(
        in view: NSView, window: NSWindow, windowQuartz: CGRect,
        toQuartz: (NSRect) -> CGRect, into out: inout [AXCandidate]
    ) {
        guard !view.isHidden, view.alphaValue > 0.05, out.count < 200 else { return }
        let isPureLayoutWrapper = (view is NSScrollView) || (view is NSClipView) || (view is NSTextField)
            || (view is GeekFlippedView) || (view === window.contentView)
        if !isPureLayoutWrapper && view.bounds.width >= 18 && view.bounds.height >= 16 {
            let inWin = view.convert(view.bounds, to: nil).intersection(window.contentView?.bounds ?? .zero)
            if !inWin.isNull && inWin.width >= 18 && inWin.height >= 16 {
                let q = toQuartz(window.convertToScreen(inWin)).intersection(windowQuartz)
                let areaRatio = (q.width * q.height) / max(1, windowQuartz.width * windowQuartz.height)
                if !q.isNull && areaRatio < 0.94 {
                    let isLeaf = (view is NSControl)
                    out.append(AXCandidate(rect: q, isLeafControl: isLeaf, isMediaLeaf: view is NSImageView, isPanelContainer: false))
                }
            }
        }
        for sub in view.subviews {
            collectVisualSubviewRects(in: sub, window: window, windowQuartz: windowQuartz, toQuartz: toQuartz, into: &out)
        }
    }
}
