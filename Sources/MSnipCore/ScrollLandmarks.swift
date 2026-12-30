import CoreGraphics

/// 视口的正文地标和重叠核验样本。都只保留数字，历史记录不会占住采集缓冲区。
final class ScrollLandmarks {
    enum Location: Equatable { case found(Int), ambiguous, unverified, missing }

    struct Sample: Equatable {
        var rgb = 0, edges = 0

        /// 水平边缘的方向不依赖每行的底色，半透明窗口里的字仍可核对。
        func matches(_ other: Self) -> Bool { rgb == other.rgb || (edges != 0 && edges == other.edges) }

        func changesShape(to next: Self) -> Bool { edges != next.edges || (edges != 0 && rgb != next.rgb) }
    }

    static let lanes = 16, span = 6
    private static let repeated = -1
    let height: Int
    private let width: Int
    let unique: [Int: Int]
    let samples: [Sample]

    init(_ digest: ScrollFrameDigest) {
        height = digest.rows.count
        width = digest.image.width
        var unique: [Int: Int] = [:]
        var samples = Array(repeating: Sample(), count: Self.lanes * height)
        let end = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        guard height > Self.span, end >= Self.lanes else {
            self.unique = unique; self.samples = samples
            return
        }
        unique.reserveCapacity(height * 4)
        for lane in 0..<Self.lanes {
            let start = lane * end / Self.lanes, stop = (lane + 1) * end / Self.lanes
            let n = min(24, stop - start)
            let xs = ScrollFrameDigest.sampleCenters(in: start..<stop, count: n)
            let base = lane * height
            for y in 0..<height {
                var rgb: Int = 5381, edges: Int = 0, previous = -1
                for x in xs {
                    let (r, g, b) = digest.sampler.sampleRGB(px: x, py: y)
                    rgb = (rgb ^ (r << 16 | g << 8 | b)) &* 0x100000001b3
                    let level = r + g * 2 + b
                    let sign = previous < 0 ? 0 : level > previous + 64 ? 1 : level < previous - 64 ? 2 : 0
                    edges = (edges << 2) | sign
                    previous = level
                }
                samples[base + y] = Sample(rgb: rgb, edges: edges)
            }
            for y in 0..<(height - Self.span) {
                let i = base + y
                // 同时取奇偶行。在 2× 位图中相邻两行可完全相同，只取偶数间距会把每个地标都判作重复。
                let a = samples[i], b = samples[i + 1], c = samples[i + 3], d = samples[i + Self.span]
                Self.insert(&unique, a.rgb, b.rgb, c.rgb, d.rgb, lane: lane, row: y)
                Self.insert(&unique, a.edges, b.edges, c.edges, d.edges, lane: lane + Self.lanes, row: y)
            }
        }
        self.unique = unique
        self.samples = samples
    }

    private static func insert(_ unique: inout [Int: Int], _ a: Int, _ b: Int, _ c: Int, _ d: Int, lane: Int, row: Int) {
        guard a != b || b != c || c != d else { return }
        let key = (Self.hash(a, b, c, d) << 5) | lane
        unique[key] = unique[key] == nil ? row : Self.repeated
    }

    private static func hash(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Int { ((a &* 131 ^ b) &* 131 ^ c) &* 131 ^ d }

    private func strip(_ lane: Int) -> Range<Int> {
        let end = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        return (lane * end / Self.lanes)..<((lane + 1) * end / Self.lanes)
    }

    /// 跨过侧栏边界的分区仍有正文，逐行核对时再排除静止的文字。
    func excludedBands(outside columns: Range<Int>) -> UInt16 {
        var mask: UInt16 = 0
        for lane in 0..<Self.lanes where !strip(lane).overlaps(columns) { mask |= 1 << lane }
        return mask
    }

    /// 大卡片内的图文可自行滚动。用两帧各自唯一的原色笔画，在侧面或相隔的卡外正文里核准写入位移。
    func confirmsOutsidePanel(from ref: ScrollLandmarks, dy: Int, body: Range<Int>, columns: Range<Int>,
                              previous: ScrollPixelRect?, current: ScrollPixelRect?, overlays: [ScrollPixelRect]) -> Bool {
        // 标题、卡片和下方说明可以同在一个内层面板。左右若看得见完整分区，
        // 至少一个这样的分区也要对上，光凭同一列里相隔很远的段落仍不能判作整页滚动。
        var flanks: UInt16 = 0
        for lane in 0..<Self.lanes {
            let x = strip(lane)
            if x.lowerBound >= columns.lowerBound, x.upperBound <= columns.upperBound,
               previous?.x.overlaps(x) != true, current?.x.overlaps(x) != true { flanks |= 1 << lane }
        }
        var first = height, last = -1, lanes: UInt16 = 0
        var rules = [UInt16](repeating: 0, count: height), text = rules
        for (key, y) in unique {
            let lane = key & 31, oldY = y + dy
            guard lane < Self.lanes, y >= body.lowerBound, oldY >= body.lowerBound,
                  max(y, oldY) + Self.span < body.upperBound, ref.unique[key] == oldY else { continue }
            let x = strip(lane)
            guard columns.lowerBound <= x.lowerBound, x.upperBound <= columns.upperBound else { continue }
            let rows = y..<(y + Self.span + 1), oldRows = oldY..<(oldY + Self.span + 1)
            func covers(_ rect: ScrollPixelRect?, _ span: Range<Int>) -> Bool {
                guard let rect else { return false }
                return rect.x.overlaps(x) && rect.y.overlaps(span)
            }
            guard !covers(previous, oldRows), !covers(current, rows),
                  !overlays.contains(where: { covers($0, rows) || covers($0, oldRows) }) else { continue }
            let i = lane * height + y, j = lane * height + oldY
            // 地标生成时跳过的行也要对齐。平底上的水平色阶不能给卡外字迹作证。
            var edges: Int = 0, same = true
            for k in 0...Self.span {
                if samples[i + k].rgb != ref.samples[j + k].rgb { same = false; break }
                edges |= samples[i + k].edges
            }
            guard same else { continue }
            if edges == 0 { rules[y] |= 1 << lane; continue }
            guard edges.nonzeroBitCount >= 2 else { continue }
            text[y] |= 1 << lane
            first = min(first, y); last = max(last, y); lanes |= 1 << lane
            let sideInk = lanes & flanks
            if sideInk.nonzeroBitCount >= 2 { return true }
            if flanks == 0 || sideInk != 0, lanes.nonzeroBitCount >= 2, last - first >= max(16, body.count / 8) { return true }
        }
        // 视口可能只剩下一节的边线和标题。边线在至少半幅正文中各自唯一，
        // 并与另一处可辨的字迹分开，两者都须按同一位移在卡外重合。
        guard lanes.nonzeroBitCount >= 2 else { return false }
        let wide = max(3, (~excludedBands(outside: columns)).nonzeroBitCount / 2)
        func separateRule(_ row: UInt16) -> Bool {
            row.nonzeroBitCount >= wide && (flanks == 0 || (row | lanes) & flanks != 0)
        }
        guard let firstRule = rules.firstIndex(where: separateRule),
              let lastRule = rules.lastIndex(where: separateRule) else { return false }
        let gap = max(2 * Self.span, body.count / 40)
        return (first...last).contains { y in
            text[y].nonzeroBitCount >= 2 && max(y - firstRule, lastRule - y) >= gap
        }
    }

    /// 地标之间的空档也可能是一张纹理图。两帧的采样列都要有连续平坦的背景行。
    @inline(never) private func hasBlankGap(_ rows: Range<Int>, from ref: ScrollLandmarks, ignoring bands: UInt16, minimum: Int) -> Bool {
        var run = 0
        for y in rows {
            var blank = true
            for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
                let i = lane * height + y, p = samples[i]
                if p.edges != 0 || p.rgb != ref.samples[i].rgb || p.rgb != samples[i - 1].rgb {
                    blank = false
                    break
                }
            }
            run = blank ? run + 1 : 0
            if run >= minimum { return true }
        }
        return false
    }

    /// 演示能让几段图文一起滚动。演示外同一批列中若有两段隔着留白的正文原地不动，
    /// 每段的颜色地标在两帧都唯一，整行也没动，就留下已确认的位置。
    @inline(never) private func stationaryParagraphs(beside moving: Votes, dy: Int, zero: Votes, from ref: ScrollLandmarks,
                                      body: Range<Int>, ignoring bands: UInt16) -> Bool {
        guard zero.distinctive, abs(dy) <= body.count / 3, (~bands).nonzeroBitCount >= 12 else { return false }
        let margin = max(10, height / 32)
        let upper = min(moving.low, moving.low + dy) - margin, lower = max(moving.high, moving.high + dy) + Self.span + margin
        let inside = (height / 8)..<(height - height / 8)
        for side in [body.lowerBound..<max(body.lowerBound, upper), min(lower, body.upperBound)..<body.upperBound] {
            guard side.count >= height / 8, side.overlaps(inside), zero.low < side.upperBound, zero.high >= side.lowerBound else { continue }
            var first = Votes(), current = Votes()
            for y in side.dropLast(Self.span) {
                var lanes: UInt16 = 0
                for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
                    let i = lane * height + y, a = samples[i].rgb, b = samples[i + 1].rgb
                    guard a == ref.samples[i].rgb, b == ref.samples[i + 1].rgb else { lanes = 0; break }
                    guard moving.lanes & (1 << lane) != 0 && a != b else { continue }
                    let key = Self.hash(a, b, samples[i + 3].rgb, samples[i + Self.span].rgb) << 5 | lane
                    if unique[key] == y, ref.unique[key] == y { lanes |= 1 << lane }
                }
                guard lanes != 0 else { continue }
                if current.count > 0, y - current.high >= margin {
                    if current.distinctive, current.lanes.nonzeroBitCount >= 2 { first = current }
                    if first.count > 0, !hasBlankGap((current.high + 1)..<y, from: ref, ignoring: bands, minimum: margin / 2) {
                        first = Votes()
                    }
                    current = Votes()
                }
                current.add(y, lane: lanes.trailingZeroBitCount, central: inside.contains(y))
                current.lanes |= lanes
                // 连成整片的正文没有段间留白。同列的大块演示在动，旁边仍有跨多列的原位笔画。
                if current.count >= height / 8, current.center >= Self.span,
                   current.lanes.nonzeroBitCount >= 4, moving.lanes.nonzeroBitCount <= 10 { return true }
                if first.count > 0, current.distinctive, current.lanes.nonzeroBitCount >= 2,
                   current.high - first.low >= height / 8, first.center + current.center >= 5 { return true }
            }
        }
        return false
    }

    /// 上下两块有各自的地标时，只比两种位移给出不同预测的行。稀疏文字看有墨 / 留白轮廓，
    /// 每行都有图案的区域核对实际笔画。两种证据都只用于否决冲突。
    @inline(never) private func conflictsVertically(_ dy: Int, votes: Votes, evidence: Coverage, with other: Int, votes rival: Votes,
                                     from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16, pair: ScrollOverlapVerifier?) -> Bool {
        guard rival.high - rival.low >= 2 * Self.span,
              rival.high < votes.low || votes.high < rival.low else { return false }
        // 吸顶标题贴在固定栏内侧。两帧任一处的整段地标都在正文边缘时，核对其余正文。
        let slower = dy.signum() == other.signum() && abs(other) < abs(dy)
        let body = slower ? pair?.body.clamped(to: body) ?? body : body
        let margin = body.count / 8, interior = (body.lowerBound + margin)..<(body.upperBound - margin)
        let current = (rival.low + Self.span / 2)..<(rival.high + Self.span / 2 + 1)
        let previous = (current.lowerBound + other)..<(current.upperBound + other)
        let strong = evidence.centerAgree >= max(12, 4 * evidence.centerContrary) &&
            evidence.lastCenterMatch - evidence.firstCenterMatch >= margin
        if !interior.overlaps(current) || !interior.overlaps(previous) {
            if strong { return false }
            if slower, votes.count >= 4 * rival.count,
               distributedColor(at: dy, votes: votes, from: ref, rows: body, ignoring: bands) { return false }
        }
        if strong {
            // 页脚只推挤最外一列的小块目录。它与正文没有共用分区，且中央多列完全一致时，
            // 不让这一小块把整段正文判为上下两块独立滚动的内容。
            if (rival.lanes == 1 || rival.lanes == 0x8000), rival.lanes & votes.lanes == 0,
               current.count <= height / 10, abs(other) < abs(dy),
               evidence.centerContrary == 0, evidence.centerLanes >= 4 { return false }
            // 边缘横幅独立取整时，相邻两行会在轮廓上轮流胜出。只容许一像素，
            // 且跨过半屏的正文在中央多列一致。中央段落之间的冲突仍照常否决。
            if abs(dy - other) == 1, votes.high - votes.low >= height / 2,
               evidence.centerLanes >= 3, evidence.centerAgree >= 8 * evidence.centerContrary {
                let core = (height / 6)..<(height - height / 6)
                if !core.overlaps(current) || !core.overlaps(previous) { return false }
            }
        }
        let top = max(rival.low, body.lowerBound - min(dy, other))
        let end = min(rival.high + Self.span + 1, body.upperBound - max(dy, other))
        guard end > top else { return false }
        var ink = 0, blank = 0, contrary = 0
        var rivalDetail = Votes(), selectedDetail = 0
        for lane in 0..<Self.lanes where rival.lanes & (1 << lane) != 0 {
            let base = lane * height
            for y in top..<end {
                let i = base + y
                if y + 1 < end, samples[i].changesShape(to: samples[i + 1]), !sameRowPair(at: i, in: ref, at: i) {
                    func follows(_ shift: Int) -> Bool {
                        let j = i + shift
                        return sameRowPair(at: i, in: ref, at: j) && !sameRowPair(at: j, in: ref, at: j)
                    }
                    let followsRival = follows(other), followsSelected = follows(dy)
                    if followsRival && !followsSelected { rivalDetail.add(y, lane: lane, central: false) }
                    if followsSelected && !followsRival { selectedDetail += 1 }
                }
                let alternate = ref.samples[i + other].edges != 0
                guard (ref.samples[i + dy].edges != 0) != alternate else { continue }
                if (samples[i].edges != 0) != alternate { contrary += 1 }
                else if alternate { ink += 1 } else { blank += 1 }
            }
        }
        // 紧凑的标题也能单独证明另一处位移。只比较两个落点实际不同、分散在多行多列的笔画。
        if rivalDetail.foreground, rivalDetail.high - rivalDetail.low >= 2 * Self.span,
           rivalDetail.count >= 4 * selectedDetail { return true }
        return min(ink, blank) >= Self.span && ink + blank >= 4 * contrary
    }

    /// 同一分区可能左半是固定目录、右半是周期正文，合起来每一行都「唯一」。
    /// 用失步帧找出曾经变化的笔画，再看单凭这些笔画能否认出返回的视口。
    private func hasReturningDetail(comparedTo gap: ScrollLandmarks, rows: Range<Int>, lanes: UInt16) -> Bool {
        guard height == gap.height, width == gap.width else { return false }
        var votes = Votes()
        for lane in 0..<Self.lanes where lanes & (1 << lane) != 0 {
            let base = lane * height
            var movingBits: Int = 0
            for y in rows { movingBits |= samples[base + y].edges ^ gap.samples[base + y].edges }
            guard movingBits != 0 else { continue }
            func key(_ frame: ScrollLandmarks, at y: Int) -> Int? {
                let i = base + y
                let a = frame.samples[i].edges & movingBits, b = frame.samples[i + 1].edges & movingBits
                let c = frame.samples[i + 3].edges & movingBits, d = frame.samples[i + Self.span].edges & movingBits
                return a != b || b != c || c != d ? Self.hash(a, b, c, d) : nil
            }
            var positions: [Int: Int] = [:]
            for y in 0..<(height - Self.span) {
                if let k = key(self, at: y) { positions[k] = positions[k] == nil ? y : Self.repeated }
            }
            for (k, y) in positions where y >= rows.lowerBound && y + Self.span < rows.upperBound && key(gap, at: y) != k {
                votes.add(y, lane: lane, central: false)
            }
            if votes.distinctive { return true }
        }
        return false
    }

    /// 卡片说明会在另一方向或几乎原地再次出现。优先比较两个方向上最强的候选，快滚的重叠区在视口边缘，
    /// 跨整个重叠高度逐行核对中央各列的原色。两处都像或无法排除另一处时不选。
    private func distinguish(_ votes: [Votes], up: Int, down: Int, far: Int, from ref: ScrollLandmarks,
                             rows: Range<Int>, ignoring bands: UInt16, historyRejects: ((Int) -> Bool)?) -> (match: Int, rejected: Int)? {
        let zero = rows.count - 1
        func strong(_ index: Int) -> Bool { index != zero && votes[index].count >= 48 }
        let first = strong(up) ? up : down
        guard strong(first) else { return nil }
        // 优先比较相反方向。快滚只剩视口外沿的重叠时，中央重复卡片也可能给出同向的短位移。
        var second = first == up ? down : up
        if !strong(second) {
            if abs(first - zero) <= Self.span { second = far }
            else if first == far && votes[first].center == 0 {
                for i in votes.indices where i != first && strong(i) && (!strong(second) || votes[i].center > votes[second].center) {
                    second = i
                }
            }
        }
        // 反向的重复短句即便票数较少也可能参与竞争，此时只让整段原色都吻合的一侧排除它。
        guard first != second, second != zero, strong(second) || (votes[second].center * 4 >= max(12, votes[first].center) &&
              matchesColors(from: ref, dy: first - zero, rows: rows, ignoring: bands)) else { return nil }
        let x = coverage(at: first - zero, from: ref, body: rows, ignoring: bands, fullColor: true)
        let y = coverage(at: second - zero, from: ref, body: rows, ignoring: bands, fullColor: true)
        // 中央可能全是留白。两端重叠时，要求每个有效分区的每行原色一致，
        // 另一个落点在两帧内部都有反证，才能用边缘的窄列文字确定方向。
        if (x.contrary == 0) != (y.contrary == 0) {
            let (match, rival, index, other) = x.contrary == 0 ? (x, y, first, second) : (y, x, second, first)
            let dy = index - zero, v = votes[index]
            if abs(dy) * 4 <= rows.count * 3, v.lanes.nonzeroBitCount >= 3, v.high - v.low >= (rows.count - abs(dy)) / 2,
               match.agree >= 64, rival.contrary >= max(64, rival.agree), min(rival.currentContrary, rival.priorContrary) >= Self.span,
               matchesColors(from: ref, dy: dy, rows: rows, ignoring: bands) { return (dy, other - zero) }
        }
        // 指针阴影或栏边会挡住少数列，另查中央分区是否能逐列对齐。
        func clear(_ c: Coverage, at index: Int, against rival: Coverage) -> Bool {
            guard c.centerAgree >= max(96, c.centerContrary * 9) else { return false }
            if c.centerLanes >= 4 { return true }
            // 窗口阴影能同时压住所有列。另一方向在两帧内侧都存在大片反证时，
            // 再核对避开上下各一个地标高度的重叠。全幅的原色比例仍须达标。
            guard rival.centerContrary >= max(96, rival.centerAgree),
                  min(rival.priorContrary, rival.currentContrary) >= 32 else { return false }
            let inside = rows.dropFirst(Self.span).dropLast(Self.span)
            let inner = coverage(at: index - zero, from: ref, body: inside, ignoring: bands, fullColor: true)
            return inner.centerLanes >= 4
        }
        var preferFirst = clear(x, at: first, against: y)
        let preferSecond = clear(y, at: second, against: x)
        if preferFirst && preferSecond {
            // 两段都很像时，只有一处原色全对，另一处在两帧内侧都有反证且与已拍的相邻视口冲突，才能消歧。
            guard (x.centerContrary == 0) != (y.centerContrary == 0) else { return nil }
            preferFirst = x.centerContrary == 0
            let other = preferFirst ? y : x
            guard min(other.priorContrary, other.currentContrary) >= Self.span,
                  historyRejects?((preferFirst ? second : first) - zero) == true else { return nil }
        } else if !preferFirst && !preferSecond { return nil }
        let (match, other, index, rival) = preferFirst ? (x, y, first, second) : (y, x, second, first)
        let dy = index - zero, overlap = rows.count - abs(dy), v = votes[index]
        let colors = match.lastCenterMatch - match.firstCenterMatch, landmarks = v.high - v.low + Self.span
        // 两种证据都要分散，至少一种跨过重叠区的一半。另一处若只在单帧的
        // 边缘有反证，可能是工具栏，须由已截过的相邻视口再否决一次。
        guard abs(dy) * 4 <= height * 3, overlap >= height / 5,
              match.agree >= match.contrary * 2,
              min(colors, landmarks) >= overlap / 4, max(colors, landmarks) >= overlap / 2,
              other.centerContrary >= Self.span else { return nil }
        let disputed = min(other.priorContrary, other.currentContrary) >= Self.span
            && other.centerContrary >= max(32, (other.centerAgree + 7) / 8)
        guard disputed || historyRejects?(rival - zero) == true else { return nil }
        return (dy, rival - zero)
    }

    /// 完全重复的段落会让唯一地标消失。用相反方向的前缀和后缀核对这种重叠，
    /// 共享的散列只负责找候选。逐行原色和分散的移动笔画都对上才否决，不用它定位。
    private func oppositeOverlap(to dy: Int, from ref: ScrollLandmarks, rows: Range<Int>,
                                 ignoring bands: UInt16) -> Int? {
        let head = dy > 0 ? ref : self, tail = dy > 0 ? self : ref
        var prefix = 0, suffix = 0, power = 1, longest = 0
        let multiplier = 0x100000001b3
        for n in 1..<rows.count {
            var first = 0, last = 0
            for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
                let i = lane * height
                first = first &* 131 ^ head.samples[i + rows.lowerBound + n - 1].rgb
                last = last &* 131 ^ tail.samples[i + rows.upperBound - n].rgb
            }
            prefix = prefix &* multiplier &+ first
            suffix = suffix &+ last &* power
            power = power &* multiplier
            if prefix == suffix { longest = n }
        }
        guard longest >= max(24, rows.count / 8) else { return nil }
        let other = dy.signum() * (longest - rows.count)
        let c = coverage(at: other, from: ref, body: rows, ignoring: bands, fullColor: true)
        guard c.coherent, c.centerContrary == 0, c.centerAgree >= 48, c.centerLanes >= 3,
              c.lastCenterMatch - c.firstCenterMatch >= longest / 3 else { return nil }
        return other
    }

    /// 空白、周期纹理和互相冲突的正文位移都不能靠惯性选一个。
    func displacement(from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16,
                      stationaryIn gap: ScrollLandmarks? = nil, tracking: Bool = false, repaint: Bool = false, backfill: Bool = false,
                      prior: ScrollLandmarks? = nil, pair: ScrollOverlapVerifier? = nil,
                      historyRejects: ((Int) -> Bool)? = nil) -> Location {
        guard height == ref.height, width == ref.width else { return .missing }
        let rows = body.clamped(to: 0..<height)
        guard rows.count > Self.span else { return .missing }
        let zeroIndex = rows.count - 1
        let votes = displacementVotes(from: ref, rows: rows, ignoring: bands)
        let motion = pair?.resolveMotion(votes, rows: rows, ignoring: bands) { dy, lanes in
            let ink = coverage(at: dy, from: ref, body: rows, ignoring: ~lanes)
            return ink.agree >= 2 * ink.contrary
        }
        if motion == .ambiguous { return .ambiguous }
        // 保持位移从小到大的顺序，筛选和冲突复核共用候选。分屏和重绘另有阈值，仍查完整票表。
        var candidates: [(index: Int, lanes: UInt16, clear: Bool)] = []
        var centralPeak = 0, overallPeak = 0, up = zeroIndex, down = zeroIndex, far = zeroIndex
        for index in votes.indices where index != zeroIndex && votes[index].distinctive {
            let v = votes[index]
            candidates.append((index, 0, false))
            centralPeak = max(centralPeak, v.center)
            overallPeak = max(overallPeak, v.count)
            guard tracking else { continue }
            if index < zeroIndex, up == zeroIndex || v.count > votes[up].count { up = index }
            if index > zeroIndex, down == zeroIndex || v.count > votes[down].count { down = index }
            if abs(index - zeroIndex) * 3 >= rows.count * 2, far == zeroIndex || v.count > votes[far].count { far = index }
        }
        // 两侧目录与中央正文可以各以自己的步长滚动。只有中部确有足够证据才用它划分两者。
        var found: (dy: Int, votes: Votes, evidence: Coverage)?
        var alternate = found
        // 同一对历史帧的静止侧列只在分屏冲突时核对一次。
        lazy var fixedSides = (prior.map { ref.coverage(at: 0, from: $0, body: rows, ignoring: bands).supportedLanes } ?? 0) & 0xf00f
        let proof = tracking ? distinguish(votes, up: up, down: down, far: far, from: ref, rows: rows,
                                           ignoring: bands, historyRejects: historyRejects) : nil
        for i in candidates.indices {
            let index = candidates[i].index
            let dy = index - zeroIndex, v = votes[index]
            if let motion, motion != .found(dy) { continue }
            // 快滚的重叠可能全在边缘。连续跟踪中跨多列的远端候选按整段票数对比整段峰值。
            let edge = tracking && index == far && v.lanes.nonzeroBitCount >= 3
            let (weight, peak) = centralPeak >= 12 && !edge ? (v.center, centralPeak) : (v.count, overallPeak)
            let extended = tracking && v.count == overallPeak && v.center > 0
                && v.lanes.nonzeroBitCount >= 8 && v.high - v.low >= (rows.count - abs(dy)) / 2
            let preferred = (weight * 4 >= peak && weight >= 3) || dy == proof?.match || extended
            guard motion != nil || preferred || v.count == overallPeak else { continue }
            let evidence = coverage(at: dy, from: ref, body: rows, ignoring: bands)
            // 两片宽度相当的正文各自能逐列核验时，全局票数较多的一片也不能代表页面。
            let lanes = evidence.supportedLanes & v.lanes
            if (lanes & 0x0ff0).nonzeroBitCount >= 2 || lanes.nonzeroBitCount >= 4 {
                // 两侧目录会一起吸顶。中央多列整段一致时，只在中央判断分屏冲突。
                let clear = evidence.centerContrary == 0 && evidence.centerLanes >= 4
                for other in candidates[..<i] where other.lanes != 0 {
                    let mask: UInt16 = clear || other.clear ? 0x0ff0 : ~fixedSides
                    let a = (lanes & ~other.lanes & mask).nonzeroBitCount, b = (other.lanes & ~lanes & mask).nonzeroBitCount
                    if min(a, b) >= 2 && min(a, b) * 2 >= max(a, b) { return .ambiguous }
                }
                candidates[i] = (index, lanes, clear)
            }
            if motion == nil && (!preferred || !evidence.verified(by: v, overlap: rows.count - abs(dy))) {
                if v.count == overallPeak { alternate = (dy, v, evidence) }
                continue
            }
            if let prior = found {
                guard let proof else { return .ambiguous }
                if prior.dy == proof.match && dy == proof.rejected { continue }
                guard dy == proof.match && prior.dy == proof.rejected else { return .ambiguous }
            }
            found = (dy, v, evidence)
        }
        // 原色补证只用于连续跟踪中没有常规落点的帧，不能推翻已核准或互相冲突的正文。
        if found == nil, repaint, let a = alternate,
           !votes.indices.contains(where: { i in
               let v = votes[i]
               return i != zeroIndex && i != zeroIndex + a.dy && v.count >= max(24, overallPeak / 16) &&
                   v.lanes.nonzeroBitCount >= 2 && v.high - v.low >= rows.count / 8
           }) {
            let proposal = a.votes
            let text = a.evidence.centerAgree >= 64 && proposal.count >= rows.count / 3
            let wide = tracking && proposal.lanes.nonzeroBitCount >= 8 && (proposal.high - proposal.low) * 2 >= rows.count
            if distributedColor(at: a.dy, votes: proposal, from: ref, rows: rows, ignoring: bands)
                || (text || wide) && proposal.lanes.nonzeroBitCount >= 4 && bands.nonzeroBitCount <= 4
                    && pair?.matchesBoundaries(a.dy, rows: rows) == true {
                found = a
            }
        }
        if let found {
            // 失步后不能仅凭一小段标题的动效更新位置，后续帧还要对着原端点核准。
            if gap != nil, abs(found.dy) <= Self.span, !found.evidence.coherent,
               (found.votes.high - found.votes.low) * 4 < rows.count - abs(found.dy) { return .ambiguous }
            // 停顿时的一段正文与独自动的图块可能各给出一个精确位置。不要把待核准的入场动画
            // 倒着补到已对齐的末帧之后。连续锁定时仍需原位文字明显占优才能保持预览。
            let still = votes[zeroIndex], moving = found.votes
            if abs(found.dy) <= rows.count / 3, still.center >= 24, (still.lanes & moving.lanes).nonzeroBitCount >= 3,
               still.high + Self.span < moving.low || moving.high + Self.span < still.low {
                if backfill { return .ambiguous }
                if tracking, abs(found.dy) <= Self.span, moving.high - moving.low < rows.count / 3, moving.lanes.nonzeroBitCount <= 6,
                   still.count >= moving.count, still.center >= moving.center, still.high - still.low >= rows.count / 3 { return .found(0) }
            }
            if stationaryParagraphs(beside: found.votes, dy: found.dy, zero: votes[zeroIndex], from: ref, body: rows, ignoring: bands) {
                return .ambiguous
            }
            for (index, _, _) in candidates where index - zeroIndex != found.dy {
                if conflictsVertically(found.dy, votes: moving, evidence: found.evidence, with: index - zeroIndex,
                                       votes: votes[index], from: ref, body: rows, ignoring: bands, pair: pair) { return .ambiguous }
            }
            // 分屏动效可能遮住中心，改用已跟随正文的各列。卡片自己的变化不能排除反向落点。
            let ignored = motion == nil ? bands | 0xf00f : ~found.evidence.supportedLanes
            if let rival = oppositeOverlap(to: found.dy, from: ref, rows: rows, ignoring: ignored),
               historyRejects?(rival) != true {
                guard motion != nil else { return .ambiguous }
                // 局部动画可能盖着唯一的编号。两帧中都露在动效之外的文字才可否决另一位置。
                var top = rows.lowerBound, end = rows.upperBound
                for (index, v) in votes.enumerated() where v.isMotion(index - zeroIndex, in: rows.count) {
                    let step = index - zeroIndex
                    if step == found.dy { continue }
                    top = max(top, v.high + max(0, step) + 2 * Self.span - abs(rival))
                    end = min(end, v.low + min(0, step) - Self.span + abs(rival))
                }
                guard end - top > abs(rival),
                      coverage(at: rival, from: ref, body: top..<end, ignoring: bands, fullColor: true).contrary >= Self.span else { return .ambiguous }
            }
            return .found(found.dy)
        }
        let zero = votes[zeroIndex]
        // 整列缩略图同时刷新，文字仍停在原位。先排除可核准的位移，再看横跨正文的静止笔画。
        if tracking, pair != nil, zero.count >= max(rows.count, overallPeak * 4), zero.high - zero.low >= rows.count / 2 {
            let fixed = coverage(at: 0, from: ref, body: rows, ignoring: bands)
            if fixed.supportedLanes.nonzeroBitCount >= 10, fixed.centerLanes >= 4 { return .found(0) }
        }
        // 失步后要重获同一位置，必须连正文一起相同。
        if zero.distinctive, identicalSamples(to: ref) {
            if let gap {
                return hasReturningDetail(comparedTo: gap, rows: rows, lanes: zero.lanes) ? .found(0) : .missing
            }
            if zero.center >= 12 && zero.high - zero.low >= rows.count / 4 { return .found(0) }
        }
        return overallPeak == 0 ? .missing : .unverified
    }

    func confirms(dy: Int, against ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16) -> Bool {
        displacement(from: ref, body: body, ignoring: bands) == .found(dy)
    }

    func identicalSamples(to other: ScrollLandmarks) -> Bool { width == other.width && height == other.height && samples == other.samples }

    /// 只在连续锁定时忽略局部动效。大于悬停高亮的变化，除了旁边有原位正文，
    /// 还须在变化区域的同一批列里，分别找到上下两端不动的独有笔画。
    func localChange(from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16, initial: Bool = false) -> UInt16? {
        // 起步时尚未识别固定栏，边缘的按钮不能替正文作证。此后直接用已知的正文范围。
        let inset = initial ? height / 10 : 0
        var lo = height, hi = -1, changed: UInt16 = 0
        for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
            let base = lane * height
            for y in body where samples[base + y] != ref.samples[base + y] {
                changed |= 1 << lane
                lo = min(lo, y); hi = max(hi, y)
                if hi - lo >= body.count / 2 { return nil }
            }
        }
        let width = Self.lanes - changed.trailingZeroBitCount - changed.leadingZeroBitCount
        guard width <= 10 else { return nil }
        let hover = width <= 2 && hi - lo < body.count / 8
        var above: UInt16 = 0, below: UInt16 = 0
        var outside = Votes()
        for (key, y) in unique where y >= body.lowerBound && y + Self.span < body.upperBound {
            let lane = key & 15, bit: UInt16 = 1 << lane
            guard bands & bit == 0, ref.unique[key] == y else { continue }
            if changed & bit == 0 { outside.add(y, lane: lane, central: false) }
            else if y + Self.span < lo && y >= inset { above |= bit }
            else if y > hi && y + Self.span < height - inset { below |= bit }
            if outside.lanes.nonzeroBitCount >= 3, outside.high - outside.low >= body.count / 2,
               hover || (above & below).nonzeroBitCount >= 3 { return hover ? 0 : changed }
        }
        return nil
    }

    /// 光标、高亮等可以同时变化。连续锁定时，须有九成唯一正文地标还在原位。
    /// 滚动条显隐会令段末文字换行，此时容许更多变化。不能据此重新定位。
    func stationaryContent(from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16, reflow: Bool) -> Bool {
        let mid = body.lowerBound + body.count / 2
        var upper: UInt16 = 0, lower: UInt16 = 0, same = 0, total = 0
        for (key, y) in unique where key & 16 == 0 && y >= body.lowerBound && y + Self.span < body.upperBound {
            let bit: UInt16 = 1 << (key & 15)
            guard bands & bit == 0 else { continue }
            total += 1
            guard ref.unique[key] == y else { continue }
            same += 1
            if y < mid { upper |= bit } else { lower |= bit }
        }
        let common = upper & lower
        // 单侧静止目录可能占近半屏。左右两边都必须有分开的正文作证。
        return same >= 64 && same * 10 >= total * (reflow ? 6 : 9) && (common & 0x00ff).nonzeroBitCount >= 3
            && (common & 0xff00).nonzeroBitCount >= 3
    }

    /// 相邻两行的笔画签名。0 表示没有足够的笔画。签名只用来排除重复和挑选待查位置。
    func inkKey(at y: Int, ignoring bands: UInt16 = 0) -> Int {
        guard y + 1 < height else { return 0 }
        var key: Int = 0, ink = 0
        for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
            let i = lane * height + y, a = samples[i], b = samples[i + 1]
            if a.edges != 0 || b.edges != 0 { ink += 1 }
            key = Self.hash(key, a.rgb, b.rgb, lane)
        }
        return ink >= 2 ? key : 0
    }

    /// 不足以定位的几行文字也可能是重叠。断点两侧若共有这样的笔画，不能把它们当成两段输出。
    func mayOverlap(_ other: ScrollLandmarks, in rows: Range<Int>, ignoring bands: UInt16) -> Bool {
        // 大块演示切换时，整行签名都会变化。正文内仍有跨过半屏、各自唯一的原位笔画，
        // 说明至少这片内容不能再画一次。已确认的侧栏以及两端边缘不参与。
        var fixed = Votes()
        for (key, y) in unique where y >= rows.lowerBound && y + Self.span < rows.upperBound {
            let lane = key & 15
            guard (2..<14).contains(lane), bands & (1 << lane) == 0, other.unique[key] == y else { continue }
            fixed.add(y, lane: lane, central: false)
            if fixed.count >= 32, fixed.high - fixed.low >= rows.count / 2 { return true }
        }
        let a = inkKeys(in: rows, ignoring: bands), b = other.inkKeys(in: rows, ignoring: bands)
        return min(a.count, b.count) < 12 || Self.sharesInk(a, with: b)
    }

    /// 只连接两个已核准的片段。刚补到远端时，重叠区可能完全落在两帧的外缘，
    /// 常规定位需要的中央证据并不存在。要求唯一的多列原色地标和重叠区全部采样一致。
    func joint(from ref: ScrollLandmarks, above: Bool, rows: Range<Int>, ignoring bands: UInt16, exact: Bool,
               pairedStep: Int? = nil, fixedCorner: ((Int) -> Bool)? = nil) -> Location {
        let location = pairedStep.map(Location.found) ?? displacement(from: ref, body: rows, ignoring: bands)
        if case .found(let dy) = location, dy == 0 || coherentMotion(from: ref, dy: dy, rows: rows, ignoring: bands) {
            return !exact || matchesColors(from: ref, dy: dy, rows: rows, ignoring: bands) || fixedCorner?(dy) == true ? location : .ambiguous
        }
        guard location != .ambiguous else { return .missing }
        // 单侧最多核对四分之一屏。补拍帧另一端也能独立核准时，可核对到三分之一屏。
        let depth = rows.count / (pairedStep == nil ? 4 : 3)
        let edge = above ? rows.suffix(depth) : rows.prefix(depth)
        var candidates = [Votes](repeating: Votes(), count: depth + 1)
        for (key, y) in unique where key & 16 == 0 && edge.contains(y) {
            let lane = key & 15
            guard bands & (1 << lane) == 0, let prior = ref.unique[key], prior >= rows.lowerBound,
                  max(y, prior) + Self.span < rows.upperBound,
                  (above ? y - prior : prior - y) >= rows.count - depth,
                  samples[lane * height + y].edges != 0 else { continue }
            candidates[rows.count - abs(prior - y)].add(y, lane: lane, central: false)
        }
        var match: Int?
        for (overlap, votes) in candidates.enumerated() where votes.count >= 12 && votes.high - votes.low >= Self.span
            && votes.lanes.nonzeroBitCount >= 3 {
            let dy = above ? overlap - rows.count : rows.count - overlap
            guard matchesColors(from: ref, dy: dy, rows: rows, ignoring: bands) || fixedCorner?(dy) == true else {
                // 已有强重叠证据却对不上原色。此时按无重叠处理也会把这几行再画一次。
                let c = coverage(at: dy, from: ref, body: rows, ignoring: bands)
                if c.agree >= max(32, c.contrary * 2) { return .ambiguous }
                continue
            }
            if case .found(let other) = location, other != dy { return .ambiguous }
            guard match == nil else { return .ambiguous }
            match = dy
        }
        return match.map(Location.found) ?? .missing
    }

    func matchesColors(from ref: ScrollLandmarks, dy: Int, rows: Range<Int>, ignoring bands: UInt16) -> Bool {
        let overlap = ScrollOverlapVerifier.overlappingRows(rows, dy: dy)
        for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
            let base = lane * height
            for y in overlap {
                if samples[base + y].rgb != ref.samples[base + y + dy].rgb { return false }
            }
        }
        return true
    }

    var storageBytes: Int { samples.count * MemoryLayout<Sample>.stride + unique.capacity * 24 }
}
