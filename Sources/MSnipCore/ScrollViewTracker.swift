/// 页面坐标只来自已锁定的视口。失步期间的相对位移仅用于挑选连接帧。
struct ScrollViewTracker {
    /// 帧锁定后坐标、像素和地标均不再改变。画布两端及撤回记录可共用同一份。
    final class Frame {
        let top: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks
        init(top: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks) {
            self.top = top; self.digest = digest; self.marks = marks
        }
    }
    private(set) var isLocked = true
    private(set) var last: Frame?
    /// 被整帧否决或超出缓存预算时，只留地标判断正文是否重新出现。
    private var uncached: ScrollLandmarks?

    private typealias Checkpoint = (top: Int, body: Range<Int>, bands: UInt16, marks: ScrollLandmarks)
    private var history: [Checkpoint] = []
    private var body = 0..<0
    private var bands: UInt16 = 0

    mutating func trimHistory(to bounds: ClosedRange<Int>) {
        history.removeAll { !bounds.contains($0.top) }
    }

    mutating func lock(_ frame: Frame, mask: ScrollStaticMask) {
        last = frame
        uncached = nil
        isLocked = true
        body = mask.top..<(frame.digest.image.height - mask.bottom)
        bands = mask.ignoredBands
        // 隔半屏保留一组用于回看的证据。只存数值签名，历史再长也不会留下整页位图。
        let top = frame.top, marks = frame.marks
        guard !history.contains(where: { abs($0.top - top) < max(1, body.count / 2) }) else { return }
        let budget = 8 * 1024 * 1024
        guard marks.storageBytes <= budget else { return }
        history.append(Checkpoint(top: top, body: body, bands: bands, marks: marks))
        while history.reduce(0, { $0 + $1.marks.storageBytes }) > budget { history.removeFirst() }
    }

    /// 只有相邻帧和已定位后要跨过的写入端点可以用历史画面排除另一个落点。
    /// 回看和失步时停留在原判，不能用最后一次锁定的坐标代替历史帧的坐标。
    func displacement(of marks: ScrollLandmarks, from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16,
                      verifyingEdgeAt edge: Int? = nil, repaint: Bool = false,
                      pair: ScrollOverlapVerifier? = nil) -> ScrollLandmarks.Location {
        let gap = isLocked ? nil : (waiting.last?.marks ?? uncached ?? ref)
        let tracking = isLocked && (last?.marks === ref || edge != nil)
        let prior = tracking && edge == nil ? history.last { $0.top != last?.top }?.marks : nil
        return marks.displacement(from: ref, body: body, ignoring: bands, stationaryIn: gap, tracking: tracking, repaint: repaint, prior: prior, pair: pair) { dy in
            guard tracking, let last else { return false }
            let origin = edge ?? last.top, top = origin + dy
            if origin != last.top, marks.contradicts(last.marks, dy: top - last.top, body: body, ignoring: bands) { return true }
            return contradicts(marks, at: top, excluding: origin, body: body, bands: bands)
        }
    }

    /// 直接比较端点和新帧时，演示的自滚会叠加到正文位移上。用停顿中的缓存帧核对，
    /// 由后两帧的重叠提出落点，再用三帧共享的静止地标复核。
    func afterRepaint(_ marks: ScrollLandmarks, rows: Range<Int>, ignoring bands: UInt16)
        -> (top: Int, reference: ScrollFrameDigest)? {
        guard !isLocked, let last, let middle = waiting.last,
              case .found(let dy) = marks.displacement(from: middle.marks, body: rows, ignoring: bands, repaint: true),
              dy != 0, abs(dy) * 3 <= rows.count,
              marks.confirmsRepaint(from: last.marks, via: middle.marks, dy: dy, rows: rows, ignoring: bands, sameBounds: {
                  ScrollOverlapVerifier(last.digest, middle.digest).matchesBoundaries(0, rows: rows)
              }) else { return nil }
        return (last.top + dy, middle.digest)
    }

    func contradicts(_ marks: ScrollLandmarks, at top: Int, excluding origin: Int, body: Range<Int>, bands: UInt16) -> Bool {
        history.contains { key in
            key.top != origin && marks.contradicts(key.marks, dy: top - key.top,
                                                    body: body.clamped(to: key.body), ignoring: bands | key.bands)
        }
    }

    /// 回看必须像相邻帧一样能复核整段重叠。多个历史位置给出不同答案时保持失步。
    func revisit(_ marks: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16,
                 within known: ClosedRange<Int>, skipping tested: Set<Int>) -> ScrollLandmarks.Location {
        var found: Int?
        var verified = isLocked
        for key in history where !tested.contains(key.top) {
            let overlap = body.clamped(to: key.body)
            guard case .found(let dy) = displacement(of: marks, from: key.marks, body: overlap, ignoring: bands | key.bands) else { continue }
            let pos = key.top + dy
            guard known.contains(pos) else { continue }
            if let found, found != pos { return .ambiguous }
            // 失步后孤立的旧卡片可能只有说明相同。需另一处也同意，或整个重叠区的笔画足够一致。
            if !verified {
                verified = found != nil || dy == 0 || marks.coherentMotion(from: key.marks, dy: dy, rows: overlap, ignoring: bands | key.bands)
            }
            found = pos
        }
        guard verified else { return .missing }
        return found.map { .found($0) } ?? .missing
    }

    /// relativeTop 以这一串待核准帧的首帧为零点，不能直接用于画布。
    typealias Pending = (relativeTop: Int, digest: ScrollFrameDigest, marks: ScrollLandmarks)
    private var waiting: [Pending] = []
    var pendingMarks: ScrollLandmarks? { waiting.last?.marks }
    // 同一段滚动在更密的屏幕上会跨过更多物理行。用正文长度的 1/64 约束误差，最多 6 像素。
    var spacingTolerance: Int { min(6, max(3, (body.count + 32) / 64)) }

    /// 先接缓存帧，再从它接到当前帧。任一步未通过端点核验都不提交。
    func recovery(on canvas: ScrollPageCanvas, to image: ScrollFrameDigest, marks: ScrollLandmarks,
                  misses: Int) -> (via: Pending, first: Int, total: Int, blank: Range<Int>?)? {
        guard let last, let tail = waiting.last else { return nil }
        if canvas.length == canvas.height {
            guard let steps = ScrollSidePanels.firstSteps(from: last, via: tail, to: image, marks: marks) else { return nil }
            return (tail, steps.first, steps.total, nil)
        }
        // 只补紧随已确认端点的一次失步。缓存曾中断、方向反转、回看旧图都不能使用间距推断。
        guard misses <= 2, waiting.count == misses, let first = waiting.first,
              let prior = canvas.changes.last, (prior.above ? canvas.low : canvas.high).view === last,
              bands == 0, canvas.mask.overlays.isEmpty, body.count >= 48,
              case .found(let step) = marks.displacement(from: tail.marks, body: body, ignoring: bands),
              step != 0, (step < 0) == prior.above,
              first.marks.displacement(from: last.marks, body: body, ignoring: bands) == .missing else { return nil }
        let columns = 0..<canvas.width
        var rows = body
        func changed(_ y: Int) -> Bool {
            image.rows.indices.contains(y) && !first.digest.sampler.matchesPixels(
                of: last.digest.sampler, dy: 0, rows: y..<(y + 1), columns: columns)
        }
        // 行特征做过平滑。边上实际发生变化的一行也要核对，不能丢掉仅剩的一行笔画。
        if changed(body.lowerBound - 1) { rows = (body.lowerBound - 1)..<rows.upperBound }
        if changed(body.upperBound) { rows = rows.lowerBound..<(body.upperBound + 1) }
        func matches(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, _ dy: Int) -> Bool {
            b.sampler.matchesPixels(of: a.sampler, dy: dy, rows: ScrollOverlapVerifier.overlappingRows(rows, dy: dy),
                            columns: columns)
        }
        let down = step > 0
        let upper = down ? last.marks : first.marks, lower = down ? first.marks : last.marks
        let clipped = lower.inkKey(at: rows.lowerBound) != 0 || upper.inkKey(at: rows.upperBound - 2) != 0
        let jump: Int
        if clipped {
            guard misses == 1, let distance = clippedStep(upper, lower, rows: rows, matches: {
                matches(last.digest, first.digest, step.signum() * $0)
            }) else { return nil }
            jump = step.signum() * distance
        } else {
            guard rows == body, marks.coherentMotion(from: tail.marks, dy: step, rows: body, ignoring: 0),
                  let distance = blankStep(from: last, to: first.digest, on: canvas,
                                           firstMove: tail.relativeTop, lastMove: step) else { return nil }
            if misses == 2 {
                guard tail.marks.coherentMotion(from: first.marks, dy: tail.relativeTop, rows: body, ignoring: 0),
                      matches(first.digest, tail.digest, tail.relativeTop) else { return nil }
            }
            jump = step.signum() * distance
            let ink = first.marks.inkKeys(in: body, ignoring: 0)
            let old = last.marks.inkKeys(in: body, ignoring: 0)
            guard min(old.count, ink.count) >= ScrollLandmarks.span, !canvas.sharesInk(with: ink),
                  !ScrollLandmarks.sharesInk(ink, with: old) else { return nil }
        }
        guard matches(tail.digest, image, step) else { return nil }
        let start = last.top + jump
        let blank = (max(last.top, start) + body.lowerBound)..<(min(last.top, start) + body.upperBound)
        return (first, start, start + tail.relativeTop + step, clipped ? nil : blank)
    }

    /// 只剩一两行字时，从两张图相接的边缘各找一次。多处命中只接受同一落点。
    private func clippedStep(_ upper: ScrollLandmarks, _ lower: ScrollLandmarks, rows: Range<Int>,
                             matches: (Int) -> Bool) -> Int? {
        var found: Int?, checked = 0
        for head in [true, false] {
            let row = head ? rows.lowerBound : rows.upperBound - 2
            let key = (head ? lower : upper).inkKey(at: row)
            guard key != 0 else { continue }
            let target = head ? upper : lower
            for y in rows.dropLast() where target.inkKey(at: y) == key {
                let dy = head ? y - row : row - y
                guard dy > 0, dy * 3 <= body.count * 2, dy != found else { continue }
                // 放大后的笔画可能跨多行。先用完整像素排除假命中，再判断是否唯一。
                checked += 1
                guard checked <= 4 else { return nil }
                guard matches(dy) else { continue }
                if found != nil { return nil }
                found = dy
            }
        }
        return found
    }

    /// 仅估算纯色留白。起步时用后两步，收尾时用前两步，最后一步可能因到头而变短。
    private func blankStep(from last: Frame, to first: ScrollFrameDigest,
                           on canvas: ScrollPageCanvas, firstMove: Int, lastMove: Int) -> Int? {
        // 从相接的两端同时数全宽同色的行，碰到第一个异色像素就停。只允许这段空白重叠。
        let top = lastMove > 0 ? last.digest.sampler : first.sampler
        let bottom = lastMove > 0 ? first.sampler : last.digest.sampler
        let paper = samplePixel(bottom, 0, body.lowerBound)
        var minimum = body.count
        scan: for y in body {
            for x in 0..<canvas.width {
                if samplePixel(bottom, x, y) != paper ||
                    samplePixel(top, x, body.lowerBound + minimum - 1) != paper { break scan }
            }
            minimum -= 1
        }
        guard minimum > 0, minimum * 2 <= body.count else { return nil }
        let estimate: Int, sign = lastMove.signum(), step = abs(lastMove)
        if firstMove != 0 {
            let a = sign * firstMove
            guard step >= 8, a >= step, a * 2 <= step * 3 else { return nil }
            // 等差和等比减速推算的间距须相近，取中点以减小逐帧取整误差。
            let linear = 2 * a - step, geometric = (a * a + step / 2) / step
            guard geometric - linear <= spacingTolerance else { return nil }
            estimate = (linear + geometric) / 2
        } else {
            guard let previous = canvas.changes.last else { return nil }
            let a = sign * (last.top - previous.edge.view.top)
            guard a >= 8, step * 3 <= a * 2 else { return nil }
            if a <= step * 2 {
                // 缺口前后都有实测位移时，插值还要与可见笔画给出的最小间距吻合。
                estimate = Int(Double(a * step).squareRoot().rounded())
                guard abs(estimate - minimum) <= spacingTolerance else { return nil }
            } else {
                guard let older = canvas.changes.dropLast().last, older.above == previous.above else { return nil }
                let b = sign * (previous.edge.view.top - older.edge.view.top)
                guard b >= a, b * 2 <= a * 3 else { return nil }
                estimate = (a * a + b / 2) / b
                guard estimate - (2 * a - b) <= 2 * spacingTolerance else { return nil }
            }
        }
        guard abs(minimum - estimate) <= max(spacingTolerance, (estimate + 2) / 4), estimate * 2 <= body.count else { return nil }
        return max(minimum, estimate)
    }

    /// 尺寸不符或整帧核验已否决：中断待补链，回滚后也不能仅凭选区地标重新接入。
    mutating func interrupt(rejected: ScrollLandmarks? = nil) -> ScrollStitchStepResult {
        waiting.removeAll()
        uncached = rejected
        isLocked = false
        return .mismatchLostOverlap
    }

    /// 返回值可借用本次输入，只供本次同步核对。跨帧回补队列里只放独立副本。
    @discardableResult mutating func miss(_ digest: ScrollFrameDigest, marks: ScrollLandmarks) -> Pending? {
        isLocked = false
        var pos = 0
        if let tail = waiting.last {
            // 停在页顶或手势间歇会连续送来同一帧。无需给它定绝对位置，也不能把已有的连接帧丢掉。
            if marks.identicalSamples(to: tail.marks) { return tail }
            if case .found(let dy) = marks.displacement(from: tail.marks, body: body, ignoring: bands) {
                pos = tail.relativeTop + dy
                if dy == 0 { return tail }
                if waiting.count >= 2 {
                    let previous = waiting[waiting.count - 2]
                    // 缓行时略掉中间帧，前一张必须仍能直接对上。折返的最远点需要留到恢复时补写。
                    if (tail.relativeTop - previous.relativeTop).signum() == dy.signum(),
                       marks.confirms(dy: pos - previous.relativeTop, against: previous.marks, body: body, ignoring: bands) {
                        waiting.removeLast()
                    }
                }
            } else { waiting.removeAll() }
        }
        let budget = 32 * 1024 * 1024
        let bytes = digest.storageBytes + marks.storageBytes
        // 4K 单帧加上地标就可能超限。无法留到下一帧，不影响当前帧核准断点。
        if bytes > budget {
            waiting.removeAll()
            uncached = marks
            return (pos, digest, marks)
        }
        while !waiting.isEmpty && (waiting.count >= 12 || waiting.reduce(bytes, { $0 + $1.digest.storageBytes + $1.marks.storageBytes }) > budget) {
            waiting.removeFirst()
        }
        guard let copy = digest.detachedCopy() else { return nil }
        uncached = nil
        waiting.append((pos, copy, marks))
        return waiting.last
    }

    mutating func takeWaiting() -> [Pending] {
        defer { waiting = [] }
        return waiting
    }
}
