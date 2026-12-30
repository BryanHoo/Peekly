import CoreGraphics
import Foundation

/// 滚动长截图拼接方向（纵向 / 横向）
public enum ScrollStitchAxis: String, CaseIterable, Codable, Sendable {
    case vertical
    case horizontal
}

/// 单帧送入长截图拼接器后的状态结果
public enum ScrollStitchStepResult: Equatable, Sendable {
    case initialized(widthPx: Int, heightPx: Int)
    case unchanged
    /// 原位修补了像素，只重绘预览，不计入滚动进度。
    case refreshed
    case scrolledBackward
    case appended(addedPx: Int, totalHeightPx: Int)
    case mismatchLostOverlap
    case lostWhileScrollingBack
    case reachedHeightLimit

    public var lostOverlap: Bool { self == .mismatchLostOverlap || self == .lostWhileScrollingBack }
}

/// 长截图实时预览：按固定宽度缩放的一段窗口（长图变长时不会越缩越窄），以及当前画面在长图里的位置
public struct ScrollStitchPreview: @unchecked Sendable {
    /// 窗口内容，已按输出方向摆正（横向长截图时为横图）
    public let image: CGImage
    public let axis: ScrollStitchAxis
    /// 预览像素 / 原图像素
    public let scale: CGFloat
    /// 以下沿拼接方向计量，单位为原图像素：长图总长、窗口起点与长度、当前画面起点（跟丢时为 nil）与长度
    public let totalLengthPx: Int
    public let windowStartPx: Int
    public let windowLengthPx: Int
    public let viewStartPx: Int?
    public let viewLengthPx: Int

    public init(image: CGImage, axis: ScrollStitchAxis, scale: CGFloat, totalLengthPx: Int, windowStartPx: Int,
                windowLengthPx: Int, viewStartPx: Int?, viewLengthPx: Int) {
        self.image = image; self.axis = axis; self.scale = scale
        self.totalLengthPx = totalLengthPx; self.windowStartPx = windowStartPx; self.windowLengthPx = windowLengthPx
        self.viewStartPx = viewStartPx; self.viewLengthPx = viewLengthPx
    }
}

/// 纵向的两个方向共用页面坐标，首帧顶为 0。只在已采集区间的外端写入新正文。
public final class BidirectionalScrollStitcher: @unchecked Sendable {
    public typealias StepResult = ScrollStitchStepResult
    public static let defaultMaxHeightPx = 24_000
    private typealias Frame = ScrollViewTracker.Frame
    private let lock = NSLock()
    private var tracker = ScrollViewTracker()
    private var canvas: ScrollPageCanvas?
    private var chain = ScrollPageChain()
    private var layout: ScrollOutputLayout? { canvas.map { ScrollOutputLayout($0, chain.parts) } }
    private var direction: ScrollStitchAxis
    private let maxHeight: Int, maxPixels: Int, undoBudget: Int
    private var trim = (top: 0, bottom: 0), lastStart = 0
    private final class EdgeProbe {
        let mark: ScrollContextStitcher.EdgeMark
        let page: ObjectIdentifier
        let start: Frame, boundary: ScrollPageCanvas.Change, slack: Int
        var seen: Int?

        init(_ canvas: ScrollPageCanvas, start: Frame, above: Bool, slack: Int, rebound: ScrollPageCanvas.Change?) {
            mark = ScrollContextStitcher.EdgeMark(visual: rebound != nil)
            page = ObjectIdentifier(canvas)
            self.start = start
            self.slack = slack
            boundary = rebound ?? canvas.checkpoint(above: above)
        }
    }
    private var probe: EdgeProbe?
    private var ended = false, limited = false
    private var animationBands: UInt16 = 0
    private var motionEvidence = ScrollMotionEvidence()
    private var missedFrames = 0, disputedGap = false

    public init(maxHeightPx: Int = BidirectionalScrollStitcher.defaultMaxHeightPx, axis: ScrollStitchAxis = .vertical,
                undoByteBudget: Int = 64 * 1024 * 1024, maxOutputPixels: Int = 64 * 1024 * 1024) {
        maxHeight = max(1200, maxHeightPx); maxPixels = max(1, maxOutputPixels)
        undoBudget = max(0, undoByteBudget); direction = axis
    }

    public var axis: ScrollStitchAxis { lock.withLock { direction } }
    public var totalHeightPx: Int { lock.withLock { layout?.rows.count ?? 0 } }
    public var outputSizePx: (width: Int, height: Int) {
        lock.withLock {
            guard let layout else { return (0, 0) }
            let c = layout.main, n = layout.rows.count
            return direction == .vertical ? (c.width, n) : (n, c.width)
        }
    }
    public var prependedLengthPx: Int {
        lock.withLock {
            guard let layout else { return 0 }
            return -layout.main.range.lowerBound + layout.main.activeRows.lowerBound - layout.rows.lowerBound
        }
    }
    public var canUndoAppend: Bool { lock.withLock { chain.visible || canvas?.canUndo == true } }
    var hasFixedSidePanel: Bool { lock.withLock { canvas?.mask.panels.columns != nil } }
    var firstDigest: ScrollFrameDigest? { lock.withLock { canvas?.first.digest } }

    /// 按选区或上下文重拼时，校验同一帧已经由选区认出的页面位置。
    var confirmedViewTop: Int? { lock.withLock { tracker.isLocked ? tracker.last?.top : nil } }
    func viewPosition(includingCandidate: Bool = false) -> ScrollContextStitcher.Position? {
        lock.withLock {
            if tracker.isLocked, let last = tracker.last { return (last.top, nil) }
            guard let part = includingCandidate ? chain.observed : chain.trackedOuter else { return nil }
            return (part.tip.top, ObjectIdentifier(part.page))
        }
    }
    var bodyLength: Int {
        lock.withLock {
            guard let c = canvas else { return 0 }
            return c.height - c.mask.top - max(c.mask.bottom, c.high.lateFooter)
        }
    }

    func setContextTrim(top: Int, bottom: Int) { lock.withLock { trim = (max(0, top), max(0, bottom)) } }

    /// 只确认输出最外端的视口。独立片段可以有自己的页端，但无法据此推算主图坐标。
    private func endpoint(above: Bool) -> (ScrollPageCanvas, Frame)? {
        guard !limited, let canvas else { return nil }
        if chain.outer(above: above) != nil {
            guard let part = chain.trackedOuter, part.above == above else { return nil }
            return (part.page, part.tip)
        }
        guard tracker.isLocked, let view = tracker.last else { return nil }
        return (canvas, view)
    }

    /// 只在距这一端不超过采集画面三分之一时记下推动。viewport 为裁剪前的采集画面高度。
    func edgeProbe(atEnd: Bool, viewport: Int, visual: Bool = false) -> ScrollContextStitcher.EdgeMark? {
        lock.withLock {
            guard let (c, v) = endpoint(above: !atEnd) else { return nil }
            let slack = max(c.height, viewport) / 3
            guard (0...slack).contains(atEnd ? c.high.view.top - v.top : v.top - c.low.view.top) else { return nil }
            var start = v, rebound: ScrollPageCanvas.Change?
            if visual {
                guard direction == .vertical, chain.parts.isEmpty, let prior = c.reboundStart(above: !atEnd, at: v) else { return nil }
                rebound = prior
                start = (atEnd ? c.high : c.low).view
            }
            let p = EdgeProbe(c, start: start, above: !atEnd, slack: slack, rebound: rebound)
            probe = p
            return p.mark
        }
    }

    /// 推过之后画面停住，连续两次检查都在同一处，且同一页面位置的内容没有成片变化（滚动驱动的动画会让页面
    /// 原地不动却换了画面），才认定这一端到头。只有本次推动接长后又退回才算回弹，且不能裁掉推动前已有的正文。
    func checkEdge(_ mark: ScrollContextStitcher.EdgeMark, coverage: ScrollEndCoverage?) -> ScrollContextStitcher.EdgeCheck {
        lock.withLock {
            guard let p = probe, p.mark == mark else { return .stale }
            guard let (c, v) = endpoint(above: p.boundary.above), p.page == ObjectIdentifier(c), let layout else {
                probe = nil; return .stale
            }
            let above = p.boundary.above, sign = above ? -1 : 1
            let edge = above ? c.low : c.high
            let behind = sign * (edge.view.top - v.top)
            guard behind <= p.slack else { probe = nil; return .stale }
            if behind > 0 {
                guard sign * (v.top - p.boundary.edge.view.top) >= 0 else {
                    probe = nil; return .stale
                }
            } else if sign * (v.top - p.start.top) > 0 {
                p.seen = nil; return .waiting
            }
            guard p.seen == v.top else { p.seen = v.top; return .waiting }
            probe = nil
            let body = c.mask.top..<(c.height - c.mask.bottom)
            if mark.visual, c.reboundStart(above: above, at: v) !== p.boundary { return .stale }
            let diff = Self.changedRows(p.start, v, body: body)
            guard diff.changed < max(48, diff.overlap / 8) else { return .stale }
            if edge.reached { return .reached(new: false) }
            let length = layout.rows.count - behind + (above ? trim.top : trim.bottom)
            let limit = min(maxHeight, maxPixels / c.width)
            guard length <= limit else { return .stale }
            if behind > 0 {
                guard c.settleBounce(from: p.boundary, to: v) else { return .stale }
                tracker.trimHistory(to: c.low.view.top...c.high.view.top)
                tracker.lock(v, mask: c.mask)
            }
            if above { c.low.reached = true } else { c.high.reached = true }
            if let extra = coverage?.supplement(atEnd: !above, top: v.top), extra.height <= limit - length {
                if above { c.low.extra = extra } else { c.high.extra = extra }
            }
            return .reached(new: true)
        }
    }

    /// 两帧里同一页面位置、都在正文区内的行，有多少行不同
    private static func changedRows(_ a: Frame, _ b: Frame, body: Range<Int>) -> (changed: Int, overlap: Int) {
        let from = max(a.top + body.lowerBound, b.top + body.lowerBound), to = min(a.top + body.upperBound, b.top + body.upperBound)
        guard from < to else { return (0, 0) }
        var changed = 0
        for p in from..<to where a.digest.rows[p - a.top].fullDiff(to: b.digest.rows[p - b.top]) > 6 { changed += 1 }
        return (changed, to - from)
    }

    /// 回弹已退回真实页面坐标，这里只计入两端补上的上下文。
    var reachedRows: (top: Int, bottom: Int) {
        lock.withLock {
            guard let c = canvas else { return (0, 0) }
            let low = chain.outer(above: true).map { chain.parts[$0].page.low } ?? c.low
            let high = chain.outer(above: false).map { chain.parts[$0].page.high } ?? c.high
            return (low.reached ? trim.top + (low.extra?.height ?? 0) : 0,
                    high.reached ? trim.bottom + (high.extra?.height ?? 0) : 0)
        }
    }

    /// 改用上下文从起点重拼时，沿用旧拼接器已经认出的页顶 / 页底；新拼接器在这一端接得更远时不沿用
    func inheritReached(from other: BidirectionalScrollStitcher) {
        let ends = other.lock.withLock { other.canvas.map { ($0.low, $0.high) } }
        lock.withLock {
            guard let c = canvas, let ends else { return }
            c.low.reached = ends.0.reached && ends.0.view.top == c.low.view.top
            c.high.reached = ends.1.reached && ends.1.view.top == c.high.view.top
            if let extra = ends.0.extra { applySupplement(extra, atEnd: false, on: c) }
            if let extra = ends.1.extra { applySupplement(extra, atEnd: true, on: c) }
        }
    }

    func completeFirstEdge(_ image: CGImage, atEnd: Bool) {
        lock.withLock {
            if let c = canvas, (atEnd ? c.high : c.low).view.top == 0 {
                applySupplement(image, atEnd: atEnd, on: c)
            }
        }
    }

    /// 从只含选区的首帧转为宽带后，已在定位带内的行不能再画一遍。
    private func applySupplement(_ image: CGImage, atEnd: Bool, on canvas: ScrollPageCanvas) {
        let count = image.height - (atEnd ? trim.bottom : trim.top)
        guard count > 0, atEnd ? canvas.high.reached : canvas.low.reached,
              canvas.activeRows.count + count <= min(maxHeight, maxPixels / canvas.width) else { return }
        let extra = ScrollContextStitcher.crop(image, rows: atEnd ? trim.bottom..<image.height : 0..<count)
        if atEnd { canvas.high.extra = extra } else { canvas.low.extra = extra }
    }

    private func resetTracking(undo: Bool = false) {
        tracker = ScrollViewTracker(); probe = nil
        if undo { chain.undo() } else { chain = ScrollPageChain() }
        limited = false; animationBands = 0; motionEvidence = ScrollMotionEvidence()
        missedFrames = 0; disputedGap = false
    }

    public func reset(axis: ScrollStitchAxis) {
        lock.withLock {
            resetTracking()
            direction = axis; canvas = nil; ended = false; lastStart = 0; trim = (0, 0)
        }
    }

    @discardableResult public func undoLastAppend() -> Bool {
        lock.withLock {
            guard let c = canvas, let edge = chain.visible ? tracker.last : c.undo() else { return false }
            resetTracking(undo: true)
            for frame in [c.first, c.low.view, c.high.view, edge] { tracker.lock(frame, mask: c.mask) }
            return true
        }
    }

    func interruptedCapture() -> StepResult {
        lock.withLock {
            missedFrames = min(3, missedFrames + 1)
            chain.discardCandidate()
            return tracker.interrupt()
        }
    }

    public func ingest(frame: CGImage) -> StepResult {
        ingest(frame: frame, acrossVerifiedGap: false, rotate: true)
    }

    /// veto：用更大的取景核对这一帧相对最近一次锁定的位移，返回 true 时这一帧按跟丢处理
    func ingest(frame: CGImage, storage: ScrollFrameDigest.Storage = .borrowed, acrossVerifiedGap: Bool,
                contextPanel: ScrollPixelRect? = nil, rotate: Bool = false, veto: ((Int) -> Bool)? = nil) -> StepResult {
        lock.lock(); defer { lock.unlock() }
        guard !ended else { return .unchanged }
        if limited { return .reachedHeightLimit }
        let pending = tracker.pendingMarks
        defer {
            if tracker.isLocked { missedFrames = 0; disputedGap = false }
            // 采集流可能重复送来同一帧。待补帧没变时既不多算一步，也不使相邻帧过期。
            else if pending == nil || tracker.pendingMarks !== pending { missedFrames = min(3, missedFrames + 1) }
        }
        let previousFocus = chain.focus
        let previousPart = chain.observed?.tip
        chain.focus = nil
        guard let input = rotate && direction == .horizontal ? ImageTransform.rotateClockwise90(frame) : frame,
              input.width >= 24, input.height >= 32 else {
            return tracker.last == nil ? .unchanged : tracker.interrupt()
        }
        if let last = tracker.last, input.width != last.digest.image.width || input.height != last.digest.image.height {
            return tracker.interrupt()
        }
        let digest = ScrollFrameDigest.build(for: input, storage: input === frame ? storage : .owned, contextPanel: contextPanel)
        guard let last = tracker.last, let c = canvas else {
            guard let copy = digest.detachedCopy() else { return .mismatchLostOverlap }
            let first = Frame(top: 0, digest: copy, marks: ScrollLandmarks(digest))
            let initial = ScrollPageCanvas(first: first, undoBudget: undoBudget)
            canvas = initial
            tracker.lock(first, mask: initial.mask)
            if trim.top + trim.bottom > 0, trim.top + trim.bottom < input.height {
                initial.selectedRows = trim.top..<(input.height - trim.bottom)
            }
            let n = initial.activeRows.count
            limited = n >= min(maxHeight, maxPixels / input.width)
            return direction == .vertical ? .initialized(widthPx: input.width, heightPx: n) : .initialized(widthPx: n, heightPx: input.width)
        }
        // 已知跨过选区的帧只能由外层用整帧重拼，不能用窄帧的重复行反向补写。
        if acrossVerifiedGap { return tracker.interrupt(rejected: ScrollLandmarks(digest)) }
        let wasLocked = tracker.isLocked
        let revision = c.refreshRevision
        func stationaryResult() -> StepResult { c.refreshRevision == revision ? .unchanged : .refreshed }
        // 停住时的快路只供连续锁定的视口。失步后就算看上去与最后一帧相同，也得有正文地标才能重新锁定。
        if wasLocked {
            if zip(digest.rows, last.digest.rows).allSatisfy({ $0.bands == $1.bands && $0.chroma == $1.chroma && $0.energy == $1.energy }) {
                if ScrollFrameDigest.scrollerZoneDiffers(digest, last.digest), let copy = digest.detachedCopy() {
                    c.refresh(Frame(top: last.top, digest: copy, marks: last.marks))
                }
                return stationaryResult()
            }
            if c.stationaryRefresh(digest, at: last.top, previous: last) {
                return stationaryResult()
            }
        }
        let marks = ScrollLandmarks(digest)
        // 回看以前先核实页面是否仍在原位。目录高亮和正文悬停可以同时变化，
        // 这时用相似页脚搜索历史，反而会跳到另一张卡片。
        let body = c.mask.top..<(c.height - c.mask.bottom)
        let bands = marks.excludedBands(outside: c.mask.columns(width: c.width))
        func stationary(at ref: Frame, reflow: Bool) -> Bool {
            let limit = max(2, body.count / 4)
            guard reflow || digest.changedRows(from: ref.digest, in: body, upTo: limit) < limit else { return false }
            return marks.stationaryContent(from: ref.marks, body: body, ignoring: bands, reflow: reflow)
        }
        if wasLocked {
            if stationary(at: last, reflow: digest.trackChanged(from: last.digest)) { return .unchanged }
            let first = c.length == c.height
            if let changed = marks.localChange(from: last.marks, body: body, ignoring: bands, initial: first) {
                // 首次定位前没有可信的正文范围。先记下自行播放的列，避免把演示两侧当作固定栏。
                if first { animationBands = changed }
                return .unchanged
            }
        }
        var allowSplit = veto == nil
        func recall() -> Int? {
            switch c.recall(digest, marks: marks) {
            case .found(let old): return old
            case .ambiguous: allowSplit = false
            default: break
            }
            return nil
        }
        guard let position = locate(digest, marks: marks) ?? recall().map({ Position(top: $0) }) else {
            // 断点后也可能在同一处连续收到光标或悬停变化。保留局部参照，不把它当作新一步，
            // 也不能让未满两步的候选借这次刷新获得主图坐标。
            // 多处同时变化时只接受九成原位笔画。须先排除回到主图的可能，不能借换行放宽核对。
            if !wasLocked, let reference = previousPart,
               marks.localChange(from: reference.marks, body: body, ignoring: bands) != nil
                || stationary(at: reference, reflow: false) {
                chain.focus = previousFocus
                return previousFocus != nil ? .unchanged : .mismatchLostOverlap
            }
            if !wasLocked, allowSplit, !disputedGap, !chain.visible,
               c.length == c.height || animationBands == 0,
               let steps = tracker.recovery(on: c, to: digest, marks: marks, misses: missedFrames),
               let copy = digest.detachedCopy() {
                // 两次写入都走端点复核。后一步被否决时撤回试写，保留原来的端点和暂存队列。
                let saved = (tracker, motionEvidence, animationBands, probe), length = c.activeRows.count
                if accept(steps.via.digest, marks: steps.via.marks, at: Position(top: steps.first), on: c, exact: true) != nil {
                    if let blank = steps.blank {
                        if steps.first < last.top { c.low.blanks.append(blank) } else { c.high.blanks.append(blank) }
                    }
                    if limited || accept(copy, marks: marks, at: Position(top: steps.total), on: c, exact: true) != nil {
                        _ = tracker.takeWaiting()
                        chain.discardCandidate()
                        let total = c.activeRows.count
                        return limited ? .reachedHeightLimit : .appended(addedPx: total - length, totalHeightPx: total)
                    }
                    _ = c.undo()
                }
                (tracker, motionEvidence, animationBands, probe) = saved
            }
            return recordMiss(digest, marks: marks, after: last, on: c, allowSplit: allowSplit, previousFocus: previousFocus)
        }
        let top = position.top
        if veto?(top - last.top) == true { return tracker.interrupt(rejected: marks) }
        let previousLength = c.length
        let previousOutput = chain.visible ? ScrollOutputLayout(c, chain.parts).rows.count : nil
        guard let copy = digest.detachedCopy() else { return tracker.interrupt() }
        guard let accepted = accept(copy, marks: marks, at: position, on: c) else {
            if limited { return .reachedHeightLimit }
            tracker.miss(copy, marks: marks)
            return .mismatchLostOverlap
        }
        if !wasLocked {
            // 逐帧从已定位置反查暂存帧，仅补有唯一地标且接得上边界的帧，最后视口仍指向当前帧。
            let buffered = tracker.takeWaiting()
            var ref = accepted
            for pending in buffered.reversed() {
                let pm = pending.marks
                let mask = c.mask
                guard case .found(let dy) = pm.displacement(from: ref.marks, body: mask.top..<(input.height - mask.bottom),
                                                            ignoring: pm.excludedBands(outside: mask.columns(width: input.width)), backfill: true),
                      abs(dy) < input.height, let next = accept(pending.digest, marks: pm, at: Position(top: ref.top + dy), on: c) else { break }
                ref = next
            }
            if ref !== accepted { tracker.lock(accepted, mask: c.mask) }
        }
        chain.discardCandidate()
        if limited { return .reachedHeightLimit }
        if c.length > previousLength {
            // 补拍的视口可以同时覆盖两段，新增长度只算缺口，扣除已移除的分隔线。
            let total = ScrollOutputLayout(c, chain.parts).rows.count
            let added = previousOutput.map { total - $0 } ?? (c.length - previousLength)
            return added > 0 ? .appended(addedPx: added, totalHeightPx: total) : .scrolledBackward
        }
        return !wasLocked || accepted.top != last.top ? .scrolledBackward : stationaryResult()
    }

    /// 定位失败仍然先缓存，供下一帧无缝重接。整帧已否决、局部动画或存在竞争位移时不尝试分段。
    @inline(never) private func recordMiss(_ digest: ScrollFrameDigest, marks: ScrollLandmarks, after last: Frame, on c: ScrollPageCanvas,
                            allowSplit: Bool, previousFocus: Int?) -> StepResult {
        let wasLocked = tracker.isLocked
        let pending = tracker.miss(digest, marks: marks)
        guard !disputedGap, animationBands == 0, allowSplit, let pending else {
            chain.discardCandidate()
            return .mismatchLostOverlap
        }
        if pending.marks !== marks {
            if let previousFocus, marks.identicalSamples(to: pending.marks) {
                chain.focus = previousFocus
                return .unchanged
            }
            return .mismatchLostOverlap
        }
        return chain.receive(pending, on: c, start: wasLocked ? last : nil,
                             following: previousFocus,
                             limit: min(maxHeight, maxPixels / c.width))
    }

    /// 页面坐标之外的证据仅限这一次比较，不传给缓存帧或另一个端点。
    private struct Position {
        let top: Int
        var supportRow: Int?
        var reference: ScrollFrameDigest?
    }

    /// 先从有辨识度的地标取位移，再核对像素。上一次锁定的图已经滚远时，取页面索引里的绝对位置。
    @inline(never) private func locate(_ d: ScrollFrameDigest, marks: ScrollLandmarks) -> Position? {
        guard let last = tracker.last, let c = canvas else { return nil }
        // 首次定位时画布还没记下固定栏。新露出的文字在旧帧里可能被它挡住，不能拿栏内笔画否决正文位移。
        let extending = c.low.view.top != c.high.view.top
        let pair = ScrollOverlapVerifier(last.digest, d, extending: extending)
        let body = extending ? c.mask.top..<(c.height - c.mask.bottom) : pair.body
        let mask = marks.excludedBands(outside: c.mask.columns(width: c.width)) | animationBands
        let atEdge = last.top == c.low.view.top || last.top == c.high.view.top
        if extending, atEdge, !disputedGap, animationBands == 0, !chain.visible,
           let recovered = tracker.afterRepaint(marks, rows: body, ignoring: mask) {
            return Position(top: recovered.top, reference: recovered.reference)
        }
        let continuous = !extending || tracker.isLocked && atEdge
        let local = tracker.displacement(of: marks, from: last.marks, body: body, ignoring: mask, repaint: atEdge,
                                         pair: continuous ? pair : nil)
        // 版面核对只对已写入端向外的位移有效。正常地标已锁定时只复查上次发生过争议的端点。
        let down = last.top == c.high.view.top
        func foregroundPosition() -> Position? {
            guard extending, atEdge, animationBands == 0, !disputedGap,
                  let match = ScrollForegroundLayout.displacement(
                    earlier: down ? last.digest : d, later: down ? d : last.digest, mask: c.mask,
                    from: down ? last.marks : marks, to: down ? marks : last.marks
                  ) else { return nil }
            return Position(top: last.top + (down ? match.step : -match.step), supportRow: match.supportRow)
        }
        var top: Int?
        if case .found(let dy) = local {
            let position = last.top + dy
            if tracker.isLocked {
                if dy != 0, (dy > 0) == down, motionEvidence.hasConflict(at: last.digest.sampler, down: down),
                   let layout = foregroundPosition(), layout.supportRow != nil { return layout }
                return Position(top: position)
            }
            top = position
        }
        if local == .ambiguous { return foregroundPosition() }
        // 失步后相似的旧段落不能单独决定当前位置。先核对历史，再检查是否有独立的边界作证。
        var tested: Set<Int> = [last.top]
        for edge in [c.first, c.low.view, c.high.view] where tested.insert(edge.top).inserted {
            if case .found(let dy) = tracker.displacement(of: marks, from: edge.marks, body: body, ignoring: mask) {
                let pos = edge.top + dy
                if let top, top != pos { return nil }
                top = pos
            }
        }
        let past = tracker.revisit(marks, body: body, ignoring: mask, within: c.low.view.top...c.high.view.top, skipping: tested)
        if case .ambiguous = past { return nil }
        if case .found(let pos) = past {
            if let top, top != pos { return nil }
            top = pos
        }
        // 旧帧可能只看得到卡片。要从最后一帧所在的端点向外写，端点也须核准同一位移。
        if let position = top, local != .found(position - last.top) {
            let extendsAbove = last.top == c.low.view.top && position < last.top
            let extendsBelow = last.top == c.high.view.top && position > last.top
            if extendsAbove || extendsBelow { top = nil }
        }
        // 演示区重绘会干扰文字地标。正文横线与分区文字可核准首步，或从已锁定的边缘继续向外拼。
        if let top {
            if !tracker.isLocked, let layout = foregroundPosition(), layout.top == top { return layout }
            return Position(top: top)
        }
        guard local == .unverified else { return nil }
        if continuous,
           let dy = ScrollLayoutGuides.displacement(from: last, to: d, marks: marks, mask: c.mask, extending: extending),
           !extending || (dy < 0 ? last.top == c.low.view.top : last.top == c.high.view.top) {
            return Position(top: last.top + dy)
        }
        // 快甩前可能先走了一小步。只在首屏仍重叠、目录还未确认且确实沿当前端点向外时使用。
        if atEdge, tracker.isLocked, mask == 0,
           let dy = ScrollSidePanels.initialDisplacement(from: last, first: c.first, to: d, marks: marks, rows: body),
           dy < 0 ? last.top == c.low.view.top : last.top == c.high.view.top {
            return Position(top: last.top + dy)
        }
        return foregroundPosition()
    }

    private func accept(_ d: ScrollFrameDigest, marks: ScrollLandmarks, at position: Position, on c: ScrollPageCanvas,
                        exact: Bool = false) -> Frame? {
        let top = position.top
        let lo = c.low.view, hi = c.high.view
        let frame: Frame
        if top < lo.top || top > hi.top {
            let above = top < lo.top, edge = above ? lo : hi
            let local = tracker.last?.top == edge.top, mask = c.mask
            var proposed = top - edge.top
            guard !limited, abs(proposed) < d.image.height else { return nil }
            if !local {
                // 一次折返可能在内部旧帧中定位成功。新条带还得和实际写入端有共同的正文，页脚重排时两者未必相同。
                let bands = marks.excludedBands(outside: mask.columns(width: d.image.width))
                let rows = mask.top..<(d.image.height - mask.bottom)
                guard case .found(let measured) = tracker.displacement(of: marks, from: edge.marks, body: rows, ignoring: bands,
                    verifyingEdgeAt: edge.top, pair: ScrollOverlapVerifier(edge.digest, d)) else { return nil }
                if measured != proposed {
                    // 折返跨过估算的空白时，累计位置可能差几行。以写入端逐像素一致的实测位移为准。
                    guard tracker.isLocked, !chain.visible, !(above ? c.high : c.low).blanks.isEmpty,
                          abs(measured - proposed) <= tracker.spacingTolerance,
                          measured.signum() == proposed.signum(),
                          d.sampler.matchesPixels(of: edge.digest.sampler, dy: measured,
                                          rows: ScrollOverlapVerifier.overlappingRows(rows, dy: measured),
                                          columns: 0..<c.width) else { return nil }
                    proposed = measured
                }
            }
            let animation = mask.animationLanes(edge.digest, d, dy: proposed)
            if animation != 0 {
                // 下帧从演示以外找正文笔画。演示刚好在中央时，滚动正文的地标也可能被它压过。
                if animation.nonzeroBitCount < 14 { animationBands = animation }
                return nil
            }
            // 同一坐标的动画可能已经停稳。以定位时最后确认的原帧核对笔画，折返跨过端点仍用端点原图。
            let anchor = local ? (position.reference ?? tracker.last?.digest ?? edge.digest) : edge.digest
            guard let dy = motionEvidence.checkedDisplacement(anchor, d, dy: proposed, mask: mask,
                                                            supportRow: local ? position.supportRow : nil),
                  dy == proposed || (!exact && local) else { return nil }
            guard ScrollInsetPanel.permitsWrite(from: edge, to: d, marks: marks, dy: dy, mask: mask) else { return nil }
            if !tracker.isLocked || disputedGap {
                let bottom = d.image.height - mask.bottom
                let rows = min(mask.top, bottom)..<bottom
                // 刚跳过一帧，写入端只剩很薄的重叠时，也可能整段文字在局部重排。
                let remote = missedFrames >= 2 ? abs(dy) * 3 >= rows.count : abs(dy) * 4 >= rows.count * 3
                if remote,
                   !ScrollMotionEvidence.permitsRemoteWrite(from: edge.digest.sampler, to: d.sampler, dy: dy,
                                                           rows: rows, columns: mask.columns(width: d.image.width),
                                                           overlays: mask.overlays),
                   chain.parts.first(where: { $0.above == above })?.connection(from: edge, via: marks, image: d, mask: mask)
                       != .init(dy: dy, closes: true) {
                    // 回到近处重新锁定后，同次补写的缓存帧仍要核对这段已经受过质疑的远移。
                    disputedGap = true
                    return nil
                }
            }
            frame = Frame(top: edge.top + dy, digest: d, marks: marks)
            guard c.extend(to: frame, above: above) else { return nil }
            if frame.top != top, !local, c.correctBlank(above: !above, shift: frame.top - top) {
                // 旧地标的坐标仍包含估算的误差。下方用刚核准的位置重新锁定。
                tracker = ScrollViewTracker()
                probe = nil
            }
            let limit = max(d.image.height - trim.top - trim.bottom, min(maxHeight, maxPixels / d.image.width))
            if chain.visible {
                let result = chain.reconcile(with: c, above: above, limit: limit)
                guard result == .accepted else {
                    // 两端重叠却有冲突时先保留原图，下一帧仍可重新核对。
                    _ = c.undo()
                    limited = result == .limit
                    return nil
                }
            }
            // 快照只覆盖推动的一端。另一端有写入或已超过回弹幅度时立即释放。
            if let p = probe, p.boundary.above != above || abs(frame.top - p.start.top) > p.slack { probe = nil }
            animationBands = 0
            let excess = ScrollOutputLayout(c, chain.parts).rows.count - limit
            if excess >= 0 {
                c.clipAtLimit(excess, above: above)
                limited = true
            }
        } else {
            frame = Frame(top: top, digest: d, marks: marks)
            c.refresh(frame)
        }
        tracker.lock(frame, mask: c.mask)
        return frame
    }

    public func renderFinalImage() -> CGImage? {
        let draw = lock.withLock { layout.map { $0.renderer(rows: $0.rows, scale: 1, axis: direction) } }
        return draw?()
    }

    public func finishAndRender() -> CGImage? {
        lock.lock()
        guard !ended, let layout else { lock.unlock(); return nil }
        let axis = direction
        ended = true; canvas = nil; resetTracking(); lock.unlock()
        layout.releaseHistory()
        return layout.renderer(rows: layout.rows, scale: 1, axis: axis)()
    }

    public func renderPreview(crossPx: Int, longPx: Int) -> ScrollStitchPreview? {
        guard crossPx > 8, longPx > 8 else { return nil }
        lock.lock()
        guard let layout else { lock.unlock(); return nil }
        let c = layout.main, r = layout.rows, scale = CGFloat(crossPx) / CGFloat(c.width)
        let shown = min(r.count, max(1, Int(CGFloat(longPx) / scale)))
        let n = c.height - trim.top - trim.bottom
        let top = tracker.isLocked ? tracker.last?.top : chain.focus.flatMap { layout.tip(at: $0) }
        let view = top.map { min(max(0, $0 + trim.top - r.lowerBound), r.count - n) }
        let start = min(max(0, view.map { $0 + (n - shown) / 2 } ?? lastStart), r.count - shown)
        lastStart = start
        let rows = (r.lowerBound + start)..<(r.lowerBound + start + shown)
        let axis = direction, draw = layout.renderer(rows: rows, scale: scale, axis: direction)
        lock.unlock()
        guard let image = draw() else { return nil }
        return ScrollStitchPreview(image: image, axis: axis, scale: scale, totalLengthPx: r.count, windowStartPx: start,
                                   windowLengthPx: shown, viewStartPx: view, viewLengthPx: n)
    }
}
