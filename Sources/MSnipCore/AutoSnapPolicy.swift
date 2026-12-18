import CoreGraphics
import Foundation

/// 截图界面自动吸附的一条已校验缓存：屏幕坐标下的框，以及它是不是紧凑控件/图片叶子、窄面板或并列列表行
public struct SnapCacheEntry: Equatable, Sendable {
    public let rect: CGRect
    public let isLeaf: Bool
    public let isPanel: Bool
    public let isRow: Bool

    public init(rect: CGRect, isLeaf: Bool, isPanel: Bool = false, isRow: Bool = false) {
        self.rect = rect
        self.isLeaf = isLeaf
        self.isPanel = isPanel
        self.isRow = isRow
    }
}

/// 截图自动吸附要识别的目标层级。窗口指完整顶层窗口及系统栏，控件指窗口内的按钮、面板、列表项等更小区域。
public struct AutoSnapTargets: Equatable, Sendable {
    public var windows: Bool
    public var controls: Bool

    public init(windows: Bool = true, controls: Bool = true) {
        self.windows = windows
        self.controls = controls
    }

    public var isEnabled: Bool { windows || controls }

    public static let all = AutoSnapTargets(windows: true, controls: true)
}

/// 层级仍按面积排列，滚轮可以选中通栏分区。自动档在面板留白处默认选择完整面板。
public struct AutoSnapHierarchy: Sendable {
    public private(set) var rects: [CGRect]
    public private(set) var preferredIndex: Int
    public var preferredRect: CGRect? { rects.isEmpty ? nil : rects[preferredIndex] }

    public init(_ candidates: [CGRect], panel: CGRect? = nil, leaves: [CGRect] = []) {
        guard let panel else {
            rects = VisualDetector.normalizeHierarchy(candidates)
            preferredIndex = 0
            return
        }
        // 单独插入已确认的外框，不能让高重叠率的正文区吞掉只有几十点高的标题栏或输入栏。
        var stack = VisualDetector.normalizeHierarchy(candidates.filter { !AutoSnapPolicy.isSameRegion($0, panel) })
        let area = panel.width * panel.height
        let panelIndex = stack.firstIndex { $0.width * $0.height >= area } ?? stack.endIndex
        stack.insert(panel, at: panelIndex)
        rects = stack
        let interior = panel.insetBy(dx: -2, dy: -2)
        preferredIndex = stack[..<panelIndex].firstIndex { rect in
            guard interior.contains(rect) else { return false }
            let fullWidth = abs(rect.minX - panel.minX) <= 3 && abs(rect.maxX - panel.maxX) <= 3
            return !fullWidth || leaves.contains { AutoSnapPolicy.isSameRegion($0, rect) }
        } ?? panelIndex
    }

    /// 按设置只保留窗口层或控件层。正常同时保留两层时直接返回，避免改变既有排序与默认档位。
    /// 若原本选中的更具体目标被关闭，窗口档优先选顶层窗口；仅控件档优先选仍存在的具体控件。
    public func scoped(to targets: AutoSnapTargets, windowRect: CGRect?, screenRect: CGRect) -> Self {
        guard targets.isEnabled else {
            var empty = self
            empty.rects = []
            empty.preferredIndex = 0
            return empty
        }
        guard !(targets.windows && targets.controls) else { return self }

        let oldPreferred = preferredRect
        let isScreen: (CGRect) -> Bool = { AutoSnapPolicy.isSameRegion($0, screenRect) }
        let isWindow: (CGRect) -> Bool = { rect in
            windowRect.map { AutoSnapPolicy.isSameRegion(rect, $0) } ?? false
        }
        let kept = rects.filter { rect in
            (isWindow(rect) || isScreen(rect)) ? targets.windows : targets.controls
        }

        var result = self
        result.rects = kept
        guard !kept.isEmpty else {
            result.preferredIndex = 0
            return result
        }
        if let oldPreferred, let index = kept.firstIndex(where: { AutoSnapPolicy.isSameRegion($0, oldPreferred) }) {
            result.preferredIndex = index
        } else if targets.windows,
                  let index = kept.firstIndex(where: { isWindow($0) || isScreen($0) }) {
            result.preferredIndex = index
        } else {
            // 保留数组的面积顺序，默认落到最小的控件候选。
            result.preferredIndex = 0
        }
        return result
    }

    /// 改为选中 `rect`：层级里已有同一个框就直接选它，没有就按面积插进去，滚轮仍能切到其他层级
    public func preferring(_ rect: CGRect) -> Self {
        var result = self
        if let i = rects.firstIndex(where: { AutoSnapPolicy.isSameRegion($0, rect) }) {
            result.preferredIndex = i
            return result
        }
        let area = rect.width * rect.height
        let i = rects.firstIndex { $0.width * $0.height >= area } ?? rects.endIndex
        result.rects.insert(rect, at: i)
        result.preferredIndex = i
        return result
    }

    public func index(forManualTier tier: Int?) -> Int {
        tier.map { min(max(0, $0), max(0, rects.count - 1)) } ?? preferredIndex
    }

    /// 在同一控件内从中心移向圆角时，射线有时会命中相邻几列像素。沿用已确认的边框，
    /// 但光标必须仍在两个框内，且精查不能已把它们识别成两个独立层级。
    public func stabilizingBoundary(keeping current: CGRect?, at point: CGPoint) -> Self {
        guard let current, let hit = preferredRect, current != hit, current.contains(point), hit.contains(point),
              max(abs(current.minX - hit.minX), abs(current.maxX - hit.maxX),
                  abs(current.minY - hit.minY), abs(current.maxY - hit.maxY)) <= 8,
              VisualDetector.iou(current, hit) > 0.86, !rects.contains(current) else { return self }
        var result = self
        result.rects.remove(at: preferredIndex)
        result.preferredIndex = result.rects.firstIndex { $0.width * $0.height >= current.width * current.height } ?? result.rects.endIndex
        result.rects.insert(current, at: result.preferredIndex)
        return result
    }
}

/// 同一窗口里显示过、且仍包含光标的框，由外到内排列。
/// 探测结果会随探测点变化：同一个分组里挪几点，可能这次认出分组、下次只认出整个窗口。
/// 所以光标还在当前框里时，只接受它里面更小的框；更大的外层框和与它交叉的框都不采用。
/// 光标离开当前框后退回仍包含光标的上一层，同样不往外扩。跨窗口或手动切层时重置。
public struct AutoSnapStickyTrail: Sendable {
    public private(set) var rects: [CGRect] = []

    public init() {}

    public mutating func reset(to rect: CGRect? = nil) {
        rects = rect.map { [$0] } ?? []
    }

    /// 返回应显示的层级，并记下显示的框
    public mutating func resolve(_ hierarchy: AutoSnapHierarchy, at point: CGPoint) -> AutoSnapHierarchy {
        rects.removeAll { !$0.contains(point) }
        guard let target = hierarchy.preferredRect else { return hierarchy }
        guard let current = rects.last else {
            rects = [target]
            return hierarchy
        }
        if AutoSnapPolicy.isSameRegion(target, current) {
            rects[rects.count - 1] = target
            return hierarchy
        }
        if AutoSnapPolicy.isStrictlyInside(target, current) {
            rects.append(target)
            return hierarchy
        }
        return hierarchy.preferring(current)
    }
}

/// 同一窗口内切换悬停高亮时，给刚经过的目标一个很短的确认期。只保存几何和单调时钟时间。
public struct AutoSnapHoverDwell {
    private struct Candidate {
        let rect: CGRect
        let since: TimeInterval
        let startedOutsideCurrent: Bool
    }
    private var candidate: Candidate?
    public var isPending: Bool { candidate != nil }

    public init() {}
    public mutating func reset() { candidate = nil }

    public mutating func moved(to point: CGPoint, current: CGRect?) {
        guard let candidate else { return }
        if !candidate.rect.contains(point) || (candidate.startedOutsideCurrent && current?.contains(point) == true) {
            reset()
        }
    }

    /// 命中过的子框可以提前开始计时。只有落点的精查结果能提交切换。
    public mutating func noteCacheHit(_ rect: CGRect, current: CGRect, point: CGPoint, now: TimeInterval) {
        guard candidate == nil, rect != current, !AutoSnapPolicy.isStrictlyInside(current, rect),
              AutoSnapPolicy.fastCacheMayReplace(current: current, fastInnermost: rect, point: point) else { return }
        candidate = Candidate(rect: rect, since: now, startedOutsideCurrent: !current.contains(point))
    }

    /// 返回需要等待多久再复查。首次精查立即出框，连续命中同一候选沿用首次时间（移动中也能切换）。
    public mutating func remainingDelay(for target: CGRect, current: CGRect?, point: CGPoint, now: TimeInterval) -> TimeInterval {
        guard let current, target != current else { reset(); return 0 }
        let hit: Candidate
        if let candidate, AutoSnapPolicy.isSameRegion(candidate.rect, target) {
            hit = candidate
        } else {
            hit = Candidate(rect: target, since: now, startedOutsideCurrent: !current.contains(point))
            candidate = hit
        }
        let nearEdge = !target.insetBy(dx: 3, dy: 3).contains(point)
        let outward = AutoSnapPolicy.isStrictlyInside(current, target)
            || (current.contains(point) && !AutoSnapPolicy.isStrictlyInside(target, current))
        let dwell: TimeInterval = outward || nearEdge ? 0.050 : 0.024
        let remaining = max(0, hit.since + dwell - now)
        if remaining == 0 { reset() }
        return remaining
    }
}

/// 自动吸附的取舍规则（纯函数，可单测）：内存快表与后台探测结果什么时候能替换当前高亮框，以及已校验缓存如何更新。
/// 目标只有一个——高亮框始终是光标所在的那个元素，不会先跳到别处、再被拉回原来的框。
public enum AutoSnapPolicy {
    /// 点下时可以直接使用手选层级或在该点已确认的高亮；扫入后立即点击的窗口级预览须按点击位置补查。
    public static func clickTarget(preview: CGRect?, at point: CGPoint, confirmedAt: CGPoint?, manualAnchor: CGPoint?) -> CGRect? {
        guard let preview, preview.contains(point) else { return nil }
        if let anchor = manualAnchor, hypot(anchor.x - point.x, anchor.y - point.y) <= 14 { return preview }
        guard let confirmedAt, hypot(confirmedAt.x - point.x, confirmedAt.y - point.y) <= 0.5 else { return nil }
        return preview
    }

    /// 光标仍在当前目标里时，仅更具体的子框可作为来自快表的候选。
    public static func fastCacheMayReplace(current: CGRect?, fastInnermost: CGRect?, point: CGPoint) -> Bool {
        guard let current, current.contains(point) else { return true }
        guard let inner = fastInnermost else { return false }
        return isStrictlyInside(inner, current)
    }

    /// 后台探测结果能否落位。探测在后台排队，结果回来时光标可能已经移开：
    /// - 结果选中的框必须仍覆盖光标，否则就是旧位置的结果，直接作废（新位置的探测已在排队或由尾随计时器补发）；
    /// - 光标移动过、且当前目标仍覆盖光标并比结果更具体时，也不倒退回更大的框，等新位置的结果。
    public static func refinedResultMayApply(target: CGRect, queryPoint: CGPoint, livePoint: CGPoint?, current: CGRect?) -> Bool {
        guard let live = livePoint, target.contains(live) else { return false }
        let moved = hypot(live.x - queryPoint.x, live.y - queryPoint.y) > 0.5
        if moved, let current, current.contains(live) {
            return isSameRegion(current, target) || isStrictlyInside(target, current)
        }
        return true
    }

    /// 把一次后台探测确认的框并入窗口的缓存：
    /// - 包含探测点、却没被这次探测确认的旧缓存框删掉（它们在这一点上是错的，留着会让快表反复给出错误的框）；
    ///   `point` 传 nil 表示这次探测不足以下结论（如光标贴着窗口边缘），只追加不删除；
    /// - 已有的框移到末尾表示最近用过；超过容量时淘汰最早的，而不是满了就再也不收新框。
    public static func mergeVerifiedCache(_ pool: [SnapCacheEntry], confirmed: [SnapCacheEntry], at point: CGPoint?, capacity: Int = 120) -> [SnapCacheEntry] {
        var result = pool
        if let point {
            result.removeAll { entry in
                entry.rect.contains(point) && !confirmed.contains { isSameRegion($0.rect, entry.rect) }
            }
        }
        for item in confirmed {
            result.removeAll { isSameRegion($0.rect, item.rect) }
            result.append(item)
        }
        if result.count > capacity { result.removeFirst(result.count - capacity) }
        return result
    }

    /// 识别同一父容器下并列排布的真实列表项 / 卡片项 / 消息行（如聊天列表行、侧栏标签、网格卡片），
    /// 即使它们在纯色背景上没有可见边框也能准确命中，同时拒绝孤立隐形包装层、行内文本碎片与非对称左右分栏。
    /// 返回与 `rects` 等长的布尔掩码，避免额外 `Set<Int>` 泛型特化。
    public static func siblingItemMask(for rects: [CGRect], windowSize: CGSize) -> [Bool] {
        let count = rects.count
        var mask = Array(repeating: false, count: count)
        guard count >= 2 else { return mask }
        let winArea = max(1, windowSize.width * windowSize.height)
        var eligible: [Int] = []
        eligible.reserveCapacity(count)
        for i in 0..<count {
            let r = rects[i]
            guard r.width >= 48, r.height >= 32, r.width.isFinite, r.height.isFinite else { continue }
            let area = r.width * r.height
            guard area < winArea * 0.45 else { continue }
            if windowSize.width >= 180 && r.width >= windowSize.width * 0.90 && r.height <= 72 { continue }
            eligible.append(i)
        }
        guard eligible.count >= 2 else { return mask }

        for aPos in 0..<eligible.count {
            let i = eligible[aPos]
            let ri = rects[i]
            let areaI = ri.width * ri.height
            var verticalPeers = 0
            var sameHeightVerticalPeers = 0
            var horizontalPeers = 0
            for bPos in 0..<eligible.count where bPos != aPos {
                let rj = rects[eligible[bPos]]
                let inter = ri.intersection(rj)
                if !inter.isNull && inter.width > 0 && inter.height > 0 {
                    let overlap = (inter.width * inter.height) / max(1, min(areaI, rj.width * rj.height))
                    if overlap > 0.15 { continue }
                }
                let gapY = max(0, max(ri.minY - rj.maxY, rj.minY - ri.maxY))
                let gapX = max(0, max(ri.minX - rj.maxX, rj.minX - ri.maxX))
                let sameCol = ri.width >= 120 && abs(ri.minX - rj.minX) <= 12 && abs(ri.maxX - rj.maxX) <= 12
                if sameCol && ri.height <= 220 && rj.height <= 220 && gapY <= 28 {
                    verticalPeers += 1
                    let hRatio = min(ri.height, rj.height) / max(1, max(ri.height, rj.height))
                    if hRatio >= 0.72 { sameHeightVerticalPeers += 1 }
                    continue
                }
                let sameRow = ri.height >= 44 && rj.height >= 44
                    && abs(ri.minY - rj.minY) <= 10 && abs(ri.maxY - rj.maxY) <= 10
                if sameRow && ri.width <= 360 && rj.width <= 360 && ri.height <= 160 && rj.height <= 160 && gapX <= 28 {
                    let wRatio = min(ri.width, rj.width) / max(1, max(ri.width, rj.width))
                    if wRatio >= 0.70 { horizontalPeers += 1 }
                }
            }
            if verticalPeers >= 2 || sameHeightVerticalPeers >= 1 || horizontalPeers >= 1 {
                mask[i] = true
            }
        }
        return mask
    }

    /// `inner` 落在 `outer` 里（容差 1pt）且明显更小
    public static func isStrictlyInside(_ inner: CGRect, _ outer: CGRect) -> Bool {
        outer.insetBy(dx: -1, dy: -1).contains(inner) && inner.width * inner.height < outer.width * outer.height * 0.98
    }

    static func isSameRegion(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }
}
