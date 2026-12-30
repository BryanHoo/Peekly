import CoreGraphics
import Foundation

/// 相邻原帧或实际写入端的逐行核验。原帧与采样器只在当前比较中借用。
struct ScrollOverlapVerifier {
    private let previous: ScrollFrameDigest, current: ScrollFrameDigest
    private let extending: Bool
    private var a: [ScrollRowSig] { previous.rows }
    private var b: [ScrollRowSig] { current.rows }

    init(_ previous: ScrollFrameDigest, _ current: ScrollFrameDigest, extending: Bool = true) {
        self.extending = extending
        self.previous = previous
        self.current = current
    }

    /// 两帧共同露出的正文范围。中途吸顶的工具栏只影响本次定位。
    var body: Range<Int> {
        let margin = ScrollFrameDigest.detectStaticMargins(a: a, b: b, height: a.count)
        return margin.stickyTop..<(a.count - margin.stickyBottom)
    }

    /// 当前帧的 y 与参考帧的 y + dy 都须在正文内。
    static func overlappingRows(_ rows: Range<Int>, dy: Int) -> Range<Int> {
        dy >= 0 ? rows.dropLast(dy) : rows.dropFirst(-dy)
    }

    /// 按逐行特征独立核准地标或横线提议的滚动方向。
    private struct RowSearch {
        let anchor: ScrollFrameDigest, curr: ScrollFrameDigest
        let rows: Range<Int>
        let active: UInt16
        let sidePanelText: Bool

        init?(anchor: ScrollFrameDigest, curr: ScrollFrameDigest, mask: ScrollStaticMask) {
            self.anchor = anchor
            self.curr = curr
            let h = curr.rows.count
            let margins = ScrollFrameDigest.refineStaticMargins(
                ScrollFrameDigest.detectStaticMargins(a: anchor.rows, b: curr.rows, height: h), a: anchor, b: curr, height: h
            )
            let top = min(h * 32 / 100, max(mask.top, margins.matchTop))
            let bottom = h - min(h * 32 / 100, max(mask.bottom, margins.matchBottom))
            rows = top..<bottom
            guard rows.count >= 32 else { return nil }

            let detected = ScrollFrameDigest.detectActiveBands(a: anchor.rows, b: curr.rows, workTop: top, workBottom: bottom)
            let kept = detected & ~mask.ignoredBands
            active = kept == 0 ? detected : kept
            // 固定侧栏也有字时，整行梯度会把正文留白误判为笔画，只在活动分区取证。
            var staticTextured = 0
            if active != .max {
                for y in rows where anchor.rows[y].hasTexture(in: ~active) || curr.rows[y].hasTexture(in: ~active) {
                    staticTextured += 1
                }
            }
            sidePanelText = staticTextured * 25 >= rows.count
        }

        func textured(_ r: ScrollRowSig) -> Bool { sidePanelText ? r.hasTexture(in: active) : r.grad >= 3 }

        @inline(never) func score(at dy: Int, rowStep: Int) -> Double {
            let overlap = ScrollOverlapVerifier.overlappingRows(rows, dy: dy)
            let count = Int32(active.nonzeroBitCount)
            var sum = 0.0, weight = 0.0, ink = 0
            for y in stride(from: overlap.lowerBound, to: overlap.upperBound, by: rowStep) {
                let a = anchor.rows[y + dy], b = curr.rows[y]
                let diff = a.maskedDiff(to: b, activeMask: active, activeCount: count, wholeRowGrad: !sidePanelText)
                let hasInk = textured(a) || textured(b)
                let w = hasInk ? 4.0 : 0.18
                if hasInk { ink += 1 }
                sum += Double(diff) * w
                weight += w
            }
            // 留白不能作证。隔三行粗扫时，细线能被采到的次数更少。
            guard ink >= (rowStep >= 3 ? 2 : 3) else { return .infinity }
            return (sum / weight) * (1.0 + Double(abs(dy)) / Double(rows.count * 10))
        }
    }

    /// 粗扫只取五个相距至少 8 像素的低谷。同分先取较小位移，保持原有稳定顺序。
    static func distinctRowDisplacement(anchor: ScrollFrameDigest, curr: ScrollFrameDigest, mask: ScrollStaticMask, direction: Int) -> Int? {
        guard let search = RowSearch(anchor: anchor, curr: curr, mask: mask) else { return nil }
        let height = search.rows.count, limit = height - max(20, height * 12 / 100)
        let shifts = direction > 0 ? 0...limit : -limit...0
        var scores = shifts.map { search.score(at: $0, rowStep: 3) }
        var refined: [Int] = []
        var best = Double.infinity, runner = Double.infinity, selected = 0
        for _ in 0..<5 {
            guard let i = scores.indices.min(by: { scores[$0] < scores[$1] }), scores[i].isFinite else { break }
            for j in max(0, i - 7)...min(limit, i + 7) { scores[j] = .infinity }

            // 每个低谷附近逐行细查。相差不到三像素的落点只参与一次比较。
            let center = shifts.lowerBound + i
            var local = Double.infinity, step = center
            for dy in max(shifts.lowerBound, center - 3)...min(shifts.upperBound, center + 3) {
                let score = search.score(at: dy, rowStep: 1)
                if score < local { local = score; step = dy }
            }
            guard local.isFinite, !refined.contains(where: { abs($0 - step) <= 2 }) else { continue }
            refined.append(step)
            if local < best { runner = best; best = local; selected = step }
            else { runner = min(runner, local) }
        }
        return best <= 8 && runner >= best * 1.5 + 1 ? selected : nil
    }

    /// 对齐后相符的分区里，只有两幅画面都能排除「原位没动」的笔画才能证明位移。
    func alignedBands(old: Int, row: Int, active: UInt16, tolerance: Int32, motion: Int32) -> (matching: Int, moving: Int) {
        let same = active & ~b[row].changedBands(to: a[old], threshold: tolerance)
        let moved = same & b[row].changedBands(to: a[row], threshold: motion) & a[old].changedBands(to: b[old], threshold: motion)
        return (same.nonzeroBitCount, b[row].hasTexture(in: moved) ? moved.nonzeroBitCount : 0)
    }

    /// 图片加载后原色可能完全改变。用图框外三行同色背景和内侧轮廓核对候选。
    /// 至少两处横边相距三分之一屏，只统计同一行、同一朝向且连续可见的边，避免累加零散笔画。
    /// dy 为零时只用来判断缓存帧和原视口的边界有没有变化，不能单独决定位置。
    func matchesBoundaries(_ dy: Int, rows: Range<Int>) -> Bool {
        let overlap = Self.overlappingRows(rows, dy: dy)
        guard overlap.count >= 96, abs(dy) <= rows.count / 3 else { return false }
        let a = previous.sampler, b = current.sampler, third = overlap.count / 3
        let xs = ScrollFrameDigest.sampleCenters(in: 0..<a.width, count: 32)
        // 连续六列（约五分之一屏宽）才算横边。
        func connected(_ mask: Int) -> Int {
            let adjacent = mask & (mask >> 1)
            let runs = adjacent & (adjacent >> 2) & (adjacent >> 4)
            let pairs = runs | (runs << 1)
            return pairs | (pairs << 2) | (pairs << 4)
        }
        var first = overlap.upperBound, last = overlap.lowerBound, columns = 0, repainted = 0
        for y in overlap.dropFirst(2).dropLast(2) {
            let j = y + dy
            var upper = 0, lower = 0, different = 0
            column: for (i, x) in xs.enumerated() {
                let p = samplePixel(b, x, y)
                guard p == samplePixel(a, x, j) else { different += 1; continue }
                guard dy == 0 || p != samplePixel(a, x, y) || p != samplePixel(b, x, j) else { continue }
                let d = p == samplePixel(b, x, y + 1) ? -1 : 1
                for k in 1...2 {
                    let offset = k * d
                    guard p != samplePixel(a, x, j + offset), p != samplePixel(b, x, y + offset),
                          p == samplePixel(a, x, j - offset), p == samplePixel(b, x, y - offset) else { continue column }
                }
                if d > 0 { upper |= 1 << i } else { lower |= 1 << i }
            }
            if different >= xs.count / 4 { repainted += 1 }
            let edges = connected(upper) | connected(lower)
            if edges != 0 { columns |= edges; first = min(y, first); last = y }
        }
        // 重复列表的文字也会排成横边。只在至少半数行有大块像素换过时，允许用图框补证位移。
        return (dy == 0 || repainted * 2 >= overlap.count) && last - first >= third && columns.nonzeroBitCount >= 16
    }

    /// 逐列核对重叠区原色。至少半幅全部对齐，通常须两侧都有移动笔画。
    /// 唯一贯穿正文的位移可由未遮挡的一侧作证，要求更密的笔画。
    static func matchesColumns(_ a: PixelSampler, _ b: PixelSampler, rows: Range<Int>, dy: Int,
                                 overlays: [ScrollPixelRect] = [], allowOneSide: Bool = false) -> Bool {
        let end = a.width
        let overlap = Self.overlappingRows(rows, dy: dy)
        guard overlap.count >= 64, end >= 128 else { return false }
        var lanes: UInt64 = 0, matched = 0
        let strideY = max(1, overlap.count / 96)
        column: for (i, x) in ScrollFrameDigest.sampleCenters(in: 0..<end, count: 128).enumerated() {
            if overlays.contains(where: { $0.x.contains(x) }) { continue }
            var changes = 0, prior = (-1, -1, -1)
            for y in stride(from: overlap.lowerBound, to: overlap.upperBound, by: strideY) {
                let p = samplePixel(b, x, y)
                guard p == samplePixel(a, x, y + dy) else { continue column }
                if p != prior, rgbDistance(p, samplePixel(a, x, y)) > 32 { changes += 1 }
                prior = p
            }
            matched += 1
            if changes >= 5 { lanes |= 1 << (i / 2) }
        }
        return matched >= 64 && lanes.nonzeroBitCount >= 16 && (lanes & 0x0000_ffff_ffff_0000).nonzeroBitCount >= 6
            && (allowOneSide && lanes.nonzeroBitCount >= 24 || (lanes & 255).nonzeroBitCount >= 2 && (lanes >> 56).nonzeroBitCount >= 2)
    }

    /// 比较分布在不同列的两个滚动位置。只有一个位移贯穿重叠区，且有足够多行能整行接合时，
    /// 才允许另一部分内容在滚动中加载或重排。两列各自整段滚动则保留原来的长图。
    func resolveMotion(_ votes: [ScrollLandmarks.Votes], rows: Range<Int>, ignoring bands: UInt16,
                       hasInk: (Int, UInt16) -> Bool) -> ScrollLandmarks.Location? {
        let zero = rows.count - 1
        var first = 0, last = 0, candidates = 0
        var spanning = 0, dy = 0, broad = 0
        var local = true
        for (i, v) in votes.enumerated() where v.isMotion(i - zero, in: rows.count) {
            let step = i - zero
            if first == 0 { first = step }
            last = step
            candidates += 1
            if (v.high - v.low) * 3 >= (rows.count - abs(step)) * 2 {
                spanning += 1
                if v.lanes.nonzeroBitCount >= 8 {
                    broad += 1
                    dy = step
                } else if dy == 0 { dy = step }
            } else if v.lanes.nonzeroBitCount >= 8 { local = false }
        }
        guard candidates >= 2 else { return nil }
        let opposed = first < 0 && last > 0
        // 一块动画的边缘和内部可能有多个速度。若其他位移都局限在半幅以内，
        // 允许动画逆向播放。仅靠一侧核准时，半幅以上须逐列对齐、八分之三须有移动笔画。
        local = local && spanning == 1
        if bands == 0, broad == 1, local || !opposed,
           Self.matchesColumns(previous.sampler, current.sampler, rows: rows, dy: dy, allowOneSide: local) { return .found(dy) }
        guard extending, candidates == 2 else { return nil }
        if spanning == 2, opposed {
            let x = votes[zero + first].lanes, y = votes[zero + last].lanes
            guard min((x & ~y).nonzeroBitCount, (y & ~x).nonzeroBitCount) >= 4 else { return nil }
            // 等高缩略图的边框会给出反向位移。窄列里的笔画也要能按这个方向对上才算分屏。
            let other = dy == first ? last : first, lanes = votes[zero + other].lanes
            if broad == 1, lanes.nonzeroBitCount <= 6, !hasInk(other, lanes) { return nil }
            return .ambiguous
        }
        guard spanning == 1 else { return nil }
        let overlap = Self.overlappingRows(rows, dy: dy), active = ~bands
        var count = 0, run = 0, longest = 0
        for y in overlap {
            let match = alignedBands(old: y + dy, row: y, active: active, tolerance: 12, motion: 10)
            if match.matching * 8 >= active.nonzeroBitCount * 7, match.moving >= 2 {
                count += 1; run += 1; longest = max(longest, run)
            } else { run = 0 }
        }
        return count >= overlap.count / 10 && longest >= 12 ? .found(dy) : nil
    }

    /// 从指定边缘找第一段共同可见的笔画。上帧底部和下帧顶部分别可能被工具栏挡住。
    func unfollowedRows(dy: Int, in body: Range<Int>, mask: UInt16, sidePanelText: Bool, fromBottom: Bool = false) -> Int {
        let limit = fromBottom ? b.count - body.lowerBound : body.upperBound
        guard dy > 0, limit > dy else { return 0 }
        var band = 0, agreeing = 0
        for y in 0..<min(limit - dy, b.count * 32 / 100) {
            let row = fromBottom ? b.count - y - dy - 1 : y
            let rc = b[row], ra = a[row + dy]
            let same = rc.maskedDiff(to: ra, activeMask: mask, activeCount: Int32(mask.nonzeroBitCount), wholeRowGrad: false) <= 6
            let tc = sidePanelText ? rc.hasTexture(in: mask) : rc.grad >= 3
            let ta = sidePanelText ? ra.hasTexture(in: mask) : ra.grad >= 3
            if !tc && !ta { if !same { band = y + 1 } }
            else if same {
                // 一侧是平底时对上不能说明跟着正文走：毛玻璃顶栏的平底行会碰巧对上正文里侧栏以外的空白
                if tc && ta { agreeing += 1; if agreeing >= 4 { break } }
            }
            else { agreeing = 0; band = y + 1 }
        }
        return band
    }
}
