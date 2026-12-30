import CoreGraphics

extension ScrollLandmarks {
    func inkKeys(in rows: Range<Int>, ignoring bands: UInt16) -> Set<Int> {
        var result = Set<Int>()
        for y in rows.dropLast() {
            let key = inkKey(at: y, ignoring: bands)
            if key != 0 { result.insert(key) }
        }
        return result
    }

    /// 两处不同的笔画相同就停止，不为整段回看创建临时交集。
    static func sharesInk(_ keys: Set<Int>, with other: Set<Int>) -> Bool {
        var found = false
        for key in keys where other.contains(key) {
            if found { return true }
            found = true
        }
        return false
    }
}

/// 一次跨屏后，独立核对新段。相对坐标从零开始，分隔线和显示偏移永远不参与主图定位。
struct ScrollPageBreak {
    typealias Frame = ScrollViewTracker.Frame
    let above: Bool
    let page: ScrollPageCanvas
    private var steps = 0
    private var motion = ScrollMotionEvidence()
    /// 相对紧邻内侧片段的实测坐标。没有测到时保持独立，只在显示时计算偏移。
    var joinedAt: Int?
    var visible: Bool { steps >= 2 && page.length - page.height >= page.height / 3 }
    var tip: Frame { above ? page.low.view : page.high.view }

    init?(after last: Frame, on main: ScrollPageCanvas, first: ScrollViewTracker.Pending) {
        guard main.low.view.top != main.high.view.top,
              last.top == main.low.view.top || last.top == main.high.view.top else { return nil }
        let mask = main.mask, rows = mask.top..<(main.height - mask.bottom)
        let bands = first.marks.excludedBands(outside: mask.columns(width: main.width))
        switch first.marks.displacement(from: last.marks, body: rows, ignoring: bands) {
        case .missing, .unverified: break
        case .found, .ambiguous: return nil
        }
        guard !first.marks.mayOverlap(last.marks, in: rows, ignoring: bands),
              let copy = first.digest.detachedCopy() else { return nil }
        above = last.top == main.low.view.top
        page = ScrollPageCanvas(first: Frame(top: 0, digest: copy, marks: first.marks), undoBudget: 0)
        page.selectedRows = main.selectedRows
    }

    /// 只沿断点前的方向扩展。临时遮挡、重复帧和局部动画都不能单独触发分段。
    mutating func advance(_ next: ScrollViewTracker.Pending, on main: ScrollPageCanvas) -> Bool {
        let ref = tip, mask = steps == 0 ? main.mask : page.mask
        let rows = mask.top..<(page.height - mask.bottom)
        let bands = next.marks.excludedBands(outside: mask.columns(width: page.width))
        guard case .found(let dy) = next.marks.displacement(from: ref.marks, body: rows, ignoring: bands),
              above ? dy < 0 : dy > 0, abs(dy) * 4 <= rows.count * 3,
              next.marks.coherentMotion(from: ref.marks, dy: dy, rows: rows, ignoring: bands) else { return false }
        return append(next, dy: dy, mask: mask)
    }

    /// 普通扩展和补拍已各自核准地标，写入前仍须独立排除局部动效。
    fileprivate mutating func append(_ next: ScrollViewTracker.Pending, dy: Int, mask: ScrollStaticMask) -> Bool {
        let ref = tip
        guard mask.animationLanes(ref.digest, next.digest, dy: dy) == 0,
              motion.checkedDisplacement(ref.digest, next.digest, dy: dy, mask: mask) == dy,
              ScrollInsetPanel.permitsWrite(from: ref, to: next.digest, marks: next.marks, dy: dy, mask: mask),
              let copy = next.digest.detachedCopy(),
              page.extend(to: Frame(top: ref.top + dy, digest: copy, marks: next.marks), above: above) else { return false }
        // 首步的两片留白可能恰好都在输入框上方。按随动正文和固定栏之间的边界收窄，
        // 防止这段日后变成中间段时在断点处多裁几行。
        if steps == 0, page.mask.bottom > 0 {
            let measured = ScrollStaticMask.confirmedFooterHeight(
                upper: above ? next.digest : ref.digest, lower: above ? ref.digest : next.digest, dy: abs(dy),
                stickyBottom: page.mask.bottom, stickyTop: page.mask.top)
            if measured > 0 { page.mask.bottom = min(page.mask.bottom, measured) }
        }
        steps += 1
        return true
    }

    func overlaps(_ marks: ScrollLandmarks) -> Bool {
        let mask = page.mask, rows = mask.top..<(page.height - mask.bottom)
        let bands = marks.excludedBands(outside: mask.columns(width: page.width))
        return marks.mayOverlap(tip.marks, in: rows, ignoring: bands)
            || marks.mayOverlap(page.first.marks, in: rows, ignoring: bands)
            || page.sharesInk(with: marks.inkKeys(in: rows, ignoring: 0))
    }

    struct Connection: Equatable {
        let dy: Int
        let closes: Bool
    }

    /// 同一张补拍帧只在近端定位一次。能接长近段与能同时补齐远端，须分别核对。
    func connection(from edge: Frame, via marks: ScrollLandmarks, image: ScrollFrameDigest, mask: ScrollStaticMask) -> Connection? {
        guard visible, joinedAt == nil else { return nil }
        let rows = mask.top..<(page.height - mask.bottom)
        let bands = marks.excludedBands(outside: mask.columns(width: page.width))
        guard case .found(let dy) = marks.displacement(from: edge.marks, body: rows, ignoring: bands),
              dy != 0, above == (dy < 0) else { return nil }
        let exact = abs(dy) * 4 <= rows.count * 3 && marks.coherentMotion(from: edge.marks, dy: dy, rows: rows, ignoring: bands)
            && marks.matchesColors(from: edge.marks, dy: dy, rows: rows, ignoring: bands)
        let joint = page.first.marks.joint(from: marks, above: above, rows: rows, ignoring: bands, exact: true) {
            fixedCorner(on: image, dy: $0, rows: rows)
        }
        guard case .found(let other) = joint, other.signum() == dy.signum(), abs(dy + other) >= rows.count else {
            return exact ? Connection(dy: dy, closes: false) : nil
        }
        if exact { return Connection(dy: dy, closes: true) }
        // 倒着补拍时，近端可能只露出一行字。两个互不重叠的区间合计须覆盖至少半屏，
        // 较宽的一端至少有三分之一屏。最后逐像素核对两端正文，不能放过采样列之间的冲突。
        guard abs(other) * 3 <= rows.count * 2, abs(dy + other) * 2 <= rows.count * 3,
              marks.joint(from: edge.marks, above: above, rows: rows, ignoring: bands, exact: true,
                          pairedStep: dy) == .found(dy) else { return nil }
        let columns = mask.verificationColumns(width: page.width)
        func matches(_ ref: Frame, _ offset: Int) -> Bool {
            let overlap = ScrollOverlapVerifier.overlappingRows(rows, dy: offset)
            return image.sampler.matchesPixels(of: ref.digest.sampler, dy: offset, rows: overlap, columns: columns)
        }
        return matches(edge, dy) && matches(page.first, -other) ? Connection(dy: dy, closes: true) : nil
    }

    /// 远段开头可能带着停在选框角落的阴影。要求远段两个位置的遮挡轮廓一致，
    /// 至少四分之三的像素原色不变，补拍帧在这块区域和边缘一圈都是同一底色。
    private func fixedCorner(on image: ScrollFrameDigest, dy: Int, rows: Range<Int>) -> Bool {
        guard above == (dy < 0), tip.top != 0 else { return false }
        let a = page.first.digest.sampler, b = tip.digest.sampler, clean = image.sampler
        let w = a.width, margin = min(w, a.height) / 8
        var left = w, right = -1, top = a.height, bottom = -1, same = 0, changed = 0
        for y in ScrollOverlapVerifier.overlappingRows(rows, dy: dy) {
            for x in 0..<w {
                let pixel = samplePixel(a, x, y), base = samplePixel(clean, x, y + dy)
                guard pixel != base else { continue }
                guard min(x, w - 1 - x) < margin, (above ? a.height - 1 - y : y) < margin else { return false }
                let other = samplePixel(b, x, y)
                if pixel == other { same += 1 }
                else {
                    // 透明度可小幅变化。原位露出底色或出现新的高反差笔画，都不能当作阴影。
                    let contrast = min(rgbDistance(pixel, base), rgbDistance(other, base))
                    guard rgbDistance(pixel, other) < contrast * 2 else { return false }
                    changed += 1
                }
                left = min(left, x); right = max(right, x)
                top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right > left, right - left < margin, bottom > top, same >= changed * 3 else { return false }
        let background = samplePixel(clean, left, top + dy)
        for y in max(rows.lowerBound, top + dy - 1)...min(rows.upperBound - 1, bottom + dy + 1) {
            for x in max(0, left - 1)...min(w - 1, right + 1) where samplePixel(clean, x, y) != background { return false }
        }
        return true
    }

    enum Coverage { case partial, complete, conflict }

    /// 主图重新拍到了断点。只有两边能直接复核同一段正文时才消去线和重复行。
    /// 已确认的远端一直保留到主图完整覆盖，回看前一屏不应丢掉后半段。
    mutating func coverage(by main: ScrollPageCanvas) -> Coverage {
        let edge = above ? main.low.view : main.high.view
        if joinedAt == nil {
            let mask = main.mask, rows = mask.top..<(main.height - mask.bottom)
            for frame in [page.first, tip] {
                let bands = frame.marks.excludedBands(outside: mask.columns(width: main.width))
                let joint = frame.marks.joint(from: edge.marks, above: above, rows: rows, ignoring: bands, exact: false) { [self] dy in
                    frame === page.first && fixedCorner(on: edge.digest, dy: dy, rows: rows)
                }
                if joint == .ambiguous { return .conflict }
                guard case .found(let dy) = joint,
                      mask.animationLanes(edge.digest, frame.digest, dy: dy) == 0 else { continue }
                joinedAt = edge.top + dy - frame.top
                break
            }
        }
        guard let joinedAt else { return .partial }
        let covered = above ? edge.top <= joinedAt + tip.top : edge.top >= joinedAt + tip.top
        return covered ? .complete : .partial
    }
}

/// 按确认的先后排列，供整段撤回。同一端的片段从主图向外相连，两端各用自己的相对坐标。
final class ScrollPageChain {
    private(set) var parts: [ScrollPageBreak] = []
    private var candidate: ScrollPageBreak?
    var focus: Int?
    var visible: Bool { !parts.isEmpty }
    func outer(above: Bool) -> Int? { parts.lastIndex { $0.above == above } }

    private func innerIndex(of i: Int) -> Int? {
        parts[..<i].lastIndex { $0.above == parts[i].above }
    }

    var trackedOuter: ScrollPageBreak? {
        guard let focus, focus == outer(above: parts[focus].above) else { return nil }
        return parts[focus]
    }

    /// 候选段的相邻原帧只供页端复核。它还不能参与预览、导出或主图定位。
    var observed: ScrollPageBreak? { candidate ?? trackedOuter }

    func discardCandidate() { candidate = nil; focus = nil }

    func undo() {
        discardCandidate()
        _ = parts.popLast()
    }

    /// 只有主图尚未分段的一端，或刚刚跟踪到的最外段，才可以发起新断点。
    func receive(_ next: ScrollViewTracker.Pending, on main: ScrollPageCanvas, start: ScrollViewTracker.Frame?,
                 following: Int?, limit: Int) -> ScrollStitchStepResult {
        let prior = ScrollOutputLayout(main, parts).rows.count
        if var proposed = candidate {
            candidate = nil
            let inner = outer(above: proposed.above).map { parts[$0].page } ?? main
            guard proposed.advance(next, on: inner) else { return .mismatchLostOverlap }
            guard proposed.visible else {
                candidate = proposed
                return .mismatchLostOverlap
            }
            parts.append(proposed)
            let total = ScrollOutputLayout(main, parts).rows.count
            guard total <= limit else { parts.removeLast(); return .reachedHeightLimit }
            focus = parts.indices.last
            return result(total, prior: prior, limit: limit)
        }
        // 两端都有独立片段时，同一帧不能在一侧向外加长，又和另一侧的正文重合。
        let low = outer(above: true), high = outer(above: false)
        for (index, opposite) in [(low, high), (high, low)] {
            guard let i = index else { continue }
            if let opposite, parts[opposite].overlaps(next.marks) { continue }
            var part = parts[i]
            if part.tip.marks.identicalSamples(to: next.marks) {
                focus = i
                return .scrolledBackward
            }
            if part.advance(next, on: part.page) {
                let total = ScrollOutputLayout(main, parts).rows.count
                guard total <= limit else { _ = part.page.undo(); return .reachedHeightLimit }
                parts[i] = part
                focus = i
                return result(total, prior: prior, limit: limit)
            }
        }
        if let bridge = connect(next, on: main, prior: prior, limit: limit) { return bridge }
        guard parts.isEmpty || canStart(next) else { return .mismatchLostOverlap }
        if let start, outer(above: start.top == main.low.view.top) == nil {
            candidate = ScrollPageBreak(after: start, on: main, first: next)
        } else if let i = following, i == low || i == high {
            candidate = ScrollPageBreak(after: parts[i].tip, on: parts[i].page, first: next)
        }
        return .mismatchLostOverlap
    }

    private func result(_ total: Int, prior: Int, limit: Int) -> ScrollStitchStepResult {
        total == limit ? .reachedHeightLimit : .appended(addedPx: total - prior, totalHeightPx: total)
    }

    private func canStart(_ next: ScrollViewTracker.Pending) -> Bool {
        // 每个片段除输出条带外，首帧、端点及关键帧可能各留一份图像。另限这些帧的合计大小。
        guard (parts.count + 1) * 3 * (next.digest.storageBytes + next.marks.storageBytes) <= 128 * 1024 * 1024 else { return false }
        return !parts.contains { $0.overlaps(next.marks) }
    }

    /// 从中间段的已知边缘逐步补拍。只有唯一一段能解释位移，且重叠行原色相同才写入。
    /// 另一侧也已露出时，必须同时核准远端，不能先接入可能重复的行。
    private func connect(_ next: ScrollViewTracker.Pending, on main: ScrollPageCanvas,
                                  prior: Int, limit: Int) -> ScrollStitchStepResult? {
        var match: (inner: Int, outer: Int, link: ScrollPageBreak.Connection)?
        for i in parts.indices.dropFirst() where parts[i].joinedAt == nil {
            guard let j = innerIndex(of: i) else { continue }
            guard let link = parts[i].connection(from: parts[j].tip, via: next.marks, image: next.digest,
                                                mask: parts[j].page.mask) else { continue }
            guard match == nil else { return .mismatchLostOverlap }
            guard link.closes || !parts[i...].contains(where: { $0.overlaps(next.marks) }) else { return .mismatchLostOverlap }
            match = (j, i, link)
        }
        guard let (j, i, link) = match else { return nil }
        var inner = parts[j]
        guard inner.append(next, dy: link.dy, mask: inner.page.mask) else { return .mismatchLostOverlap }
        if link.closes { _ = parts[i].coverage(by: inner.page) }
        let total = ScrollOutputLayout(main, parts).rows.count
        if (link.closes && parts[i].joinedAt == nil) || total > limit {
            _ = inner.page.undo()
            parts[i].joinedAt = nil
            return total > limit ? .reachedHeightLimit : .mismatchLostOverlap
        }
        parts[j] = inner
        focus = j
        return result(total, prior: prior, limit: limit)
    }

    enum Reconciliation { case accepted, conflict, limit }

    /// 只有紧邻的片段已被主图完整覆盖，才能把下一段的相对坐标换到主图上。
    func reconcile(with main: ScrollPageCanvas, above: Bool, limit: Int) -> Reconciliation {
        let saved = parts
        while let i = parts.firstIndex(where: { $0.above == above }) {
            let coverage = parts[i].coverage(by: main)
            if coverage == .conflict { parts = saved; return .conflict }
            guard coverage == .complete else { break }
            let removed = parts.remove(at: i)
            if let j = parts.firstIndex(where: { $0.above == above }), let origin = parts[j].joinedAt,
               let offset = removed.joinedAt { parts[j].joinedAt = origin + offset }
        }
        if !parts.isEmpty, ScrollOutputLayout(main, parts).rows.count > limit {
            parts = saved
            return .limit
        }
        return .accepted
    }
}

/// 主图始终使用页面坐标。各段间只留最外侧的固定栏。完成对齐后，内段的正文覆盖重叠行。
struct ScrollOutputLayout {
    let main: ScrollPageCanvas
    let rows: Range<Int>
    private typealias Join = (page: ScrollPageCanvas, shift: Int, separator: Range<Int>, above: Bool)
    private var joins: [Join] = []

    func tip(at index: Int) -> Int? {
        guard joins.indices.contains(index) else { return nil }
        let join = joins[index]
        return join.shift + (join.above ? join.page.low : join.page.high).view.top
    }

    init(_ main: ScrollPageCanvas, _ parts: [ScrollPageBreak]) {
        self.main = main
        guard !parts.isEmpty else { rows = main.activeRows; return }
        func bodyStart(_ c: ScrollPageCanvas) -> Int { c.range.lowerBound + c.mask.top }
        func bodyEnd(_ c: ScrollPageCanvas) -> Int { c.range.upperBound - max(c.mask.bottom, c.high.lateFooter) }
        var low = (main, 0), high = low
        for part in parts {
            let above = part.above, page = part.page, line = part.joinedAt == nil ? 2 : 0
            let (prior, shift) = above ? low : high
            let offset: Int
            let cut = shift + (above ? bodyStart(prior) : bodyEnd(prior))
            let separator = above ? (cut - line)..<cut : cut..<(cut + line)
            if let joined = part.joinedAt { offset = shift + joined }
            else { offset = above ? cut - line - bodyEnd(page) : cut + line - bodyStart(page) }
            joins.append(Join(page: page, shift: offset, separator: separator, above: above))
            if above { low = (page, offset) } else { high = (page, offset) }
        }
        rows = (low.0.activeRows.lowerBound + low.1)..<(high.0.activeRows.upperBound + high.1)
    }

    func releaseHistory() {
        main.releaseHistory()
        for join in joins { join.page.releaseHistory() }
    }

    /// 只在持锁时收集可见的不可变原图。绘制不再读取画布，也不占用采集队列。
    func renderer(rows window: Range<Int>, scale: CGFloat, axis: ScrollStitchAxis) -> () -> CGImage? {
        let w = max(1, Int((CGFloat(main.width) * scale).rounded())), h = max(1, Int((CGFloat(window.count) * scale).rounded()))
        let space = ColorSpaces.rgbOrSRGB(of: main.first.digest.image)
        var layers: [(image: CGImage?, frame: CGRect, clip: CGRect?)] = []
        func rect(_ range: Range<Int>) -> CGRect {
            CGRect(x: 0, y: CGFloat(window.upperBound - range.upperBound) * scale, width: CGFloat(w), height: CGFloat(range.count) * scale)
        }
        func collect(_ page: ScrollPageCanvas, offset: Int, visible: Range<Int>) {
            let clipped = visible.clamped(to: window)
            guard !clipped.isEmpty else { return }
            let clip = clipped == window ? nil : rect(clipped)
            page.visit(rows: (clipped.lowerBound - offset)..<(clipped.upperBound - offset)) { image, top in
                let y = top + offset
                layers.append((image, rect(y..<(y + image.height)), clip))
            }
        }
        var remaining = rows
        for join in joins.reversed() {
            let cut = join.separator.clamped(to: remaining)
            let head = remaining.lowerBound..<cut.lowerBound, tail = cut.upperBound..<remaining.upperBound
            collect(join.page, offset: join.shift, visible: join.above ? head : tail)
            if !cut.isEmpty, cut.overlaps(window) { layers.append((nil, rect(cut), nil)) }
            remaining = join.above ? tail : head
        }
        collect(main, offset: 0, visible: remaining)
        return { [layers] in
            let horizontal = axis == .horizontal
            guard !window.isEmpty, let ctx = CGContext(
                data: nil, width: horizontal ? h : w, height: horizontal ? w : h, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            if horizontal { ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(h), ty: 0)) }
            ctx.interpolationQuality = scale == 1 ? .none : .medium
            for layer in layers {
                if let clip = layer.clip { ctx.saveGState(); ctx.clip(to: clip) }
                if let image = layer.image { ctx.draw(image, in: layer.frame) }
                else { ctx.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1); ctx.fill(layer.frame) }
                if layer.clip != nil { ctx.restoreGState() }
            }
            return ctx.makeImage()
        }
    }
}
