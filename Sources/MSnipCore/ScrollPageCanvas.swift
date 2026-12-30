import CoreGraphics

/// 所有条带共用首帧顶为 0 的页面坐标。中间存已经提交的窄条带，两端各保留一张关键帧与可替换的边缘。
/// 向上扩展只在数组前端插入原图条带，任何像素都不用倒置。回看的帧不占新的页面行。
final class ScrollPageCanvas {
    typealias Frame = ScrollViewTracker.Frame
    struct Edge {
        var key: Frame
        var view: Frame
        var cap: CGImage?
        // 只记已逐像素验证为同一底色的重叠范围，不为校准间距保留帧。
        var blanks: [Range<Int>] = []
        var reached = false {
            didSet { if !reached { extra = nil } }
        }
        var extra: CGImage?
        // 此端最后一对曝光核准的迟到底栏高度，只随端点保存和撤回。
        var lateFooter = 0
    }
    final class Change {
        let above: Bool
        let edge: Edge
        var correctedEdge: Edge? // 校正发生在本次扩展的另一端，撤回时须一起复原。
        let middle: ScrollStripCanvas
        let mask: ScrollStaticMask
        let polarity: Int, thumbHeight: Int

        init(_ canvas: ScrollPageCanvas, above: Bool) {
            self.above = above
            edge = above ? canvas.low : canvas.high
            middle = canvas.middle
            mask = canvas.mask
            polarity = canvas.scrollbarPolarity
            thumbHeight = canvas.thumbHeight
        }
    }
    /// 采集帧中用户真正选中的行。对齐时借用上下文，接缝优先取选区内的原始像素。
    var selectedRows: Range<Int>?
    let first: Frame
    var low: Edge, high: Edge
    private(set) var refreshRevision = 0
    var mask = ScrollStaticMask()
    var seam: Int
    private var started = false
    private var middle = ScrollStripCanvas()
    private(set) var changes: [Change] = []
    private var scrollbarPolarity = 0, thumbHeight = 0
    let undoCapacity: Int
    var width: Int { first.digest.image.width }
    var height: Int { first.digest.image.height }
    private var clippedHead = 0, clippedTail = 0
    var length: Int { range.count }
    var canUndo: Bool { !changes.isEmpty }
    var range: Range<Int> { (low.view.top + clippedHead)..<(high.view.top + height - clippedTail) }
    var activeRows: Range<Int> {
        let selectedRows = selectedRows ?? 0..<height
        let top = low.reached ? -(low.extra?.height ?? 0) : selectedRows.lowerBound
        let bottom = high.reached ? -(high.extra?.height ?? 0) : height - selectedRows.upperBound
        return (range.lowerBound + top)..<(range.upperBound - bottom)
    }

    init(first: Frame, undoBudget: Int) {
        self.first = first
        low = Edge(key: first, view: first); high = low
        seam = first.digest.image.height / 2
        let bytes = first.digest.storageBytes
        undoCapacity = max(1, min(12, undoBudget / max(1, 2 * bytes)))
    }

    /// 不可变条带可共享，撤回和回弹只需恢复端点、遮罩和条带列表。
    func checkpoint(above: Bool) -> Change {
        Change(self, above: above)
    }

    func extend(to new: Frame, above: Bool) -> Bool {
        let prior = checkpoint(above: above)
        let oldEdge = prior.edge, other = oldEdge.view
        let earlier = above ? new : other, later = above ? other : new
        let initial = ScrollFrameDigest.detectStaticMargins(a: earlier.digest.rows, b: later.digest.rows, height: height)
        let margins = ScrollFrameDigest.refineStaticMargins(initial, a: earlier.digest, b: later.digest, height: height)
        if !started {
            mask.top = margins.stickyTop; mask.bottom = margins.stickyBottom
        } else if margins.matchTop < mask.top { mask.top = margins.stickyTop }
        let bodyEnd = height - mask.bottom
        let bodyTop = mask.top
        guard bodyTop < bodyEnd else { restore(prior); return false }
        let step = abs(new.top - other.top)
        guard step > 0, step <= bodyEnd - bodyTop else { restore(prior); return false }
        let footer = margins.stickyBottom > mask.bottom
            ? ScrollStaticMask.confirmedFooterHeight(upper: earlier.digest, lower: later.digest, dy: step,
                                                     stickyBottom: margins.stickyBottom, stickyTop: margins.stickyTop) : 0
        let visible = (bodyTop..<bodyEnd).clamped(to: margins.stickyTop..<(height - footer))
        mask.panels.observe(anchor: earlier.digest, current: later.digest, dy: step, body: visible)
        let key = oldEdge.key, keySpan = abs(new.top - key.top), span = bodyEnd - bodyTop
        let threshold = max(24, min(span * 22 / 100, 160), min(thumbHeight + 8, span / 2))
        func overlays(_ a: Frame, _ b: Frame) -> [ScrollPixelRect] {
            ScrollFloatingOverlays.detect(anchor: a.digest, current: b.digest, dy: b.top - a.top,
                                          rows: bodyTop..<bodyEnd, columns: mask.columns(width: width), forSeam: true)
        }
        // 微滚时相邻帧可能只露出按钮的一角，写入前再与关键帧核对完整轮廓。
        var detected = overlays(earlier, later)
        if other.top != key.top && keySpan < height && keySpan >= threshold {
            detected += above ? overlays(new, key) : overlays(key, new)
        }
        mask.overlays = ScrollFloatingOverlays.merged(detected)
        if !started {
            seam = bodyTop + (mask.overlays.isEmpty ? span * 43 / 100 : span / 2)
            // 重叠区有大块重绘时，从连续稳定行较多的一端接图，避免反复截进同一片动画。
            if span >= 64, span - step > 4 {
                var first = bodyEnd, last = bodyTop, count = 0
                for y in (bodyTop + step + 2)..<(bodyEnd - 2) {
                    guard earlier.digest.rows[y].changedBands(to: later.digest.rows[y - step]) & 0x0ff0 != 0 else { continue }
                    first = min(first, y - step); last = y + 1; count += 1
                }
                if count >= span / 12 {
                    let head = first - bodyTop, tail = bodyEnd - last
                    if max(head, tail) >= span / 6 { seam = head >= tail ? bodyTop + 8 : bodyEnd - span / 12 }
                }
            }
        }
        // 单步跨过切缝时，先提交仍靠近接缝的上一帧，保住它拍到的正文。
        var edge = oldEdge
        let room = min(seam - bodyTop, bodyEnd - seam)
        if keySpan > room && other.top != key.top {
            guard commit(from: key, to: other, above: above) else { restore(prior); return false }
            edge.key = other
        }
        let usable = usableRows(earlier, later)
        let advance = abs(new.top - edge.key.top)
        if advance >= threshold || advance > room {
            let shared = edge.key === other && mask.overlays.isEmpty ? usable : nil
            guard commit(from: edge.key, to: new, above: above, usable: shared) else { restore(prior); return false }
            edge.key = new
        }
        edge.view = new
        edge.reached = false
        let capRows = above ? 0..<(edge.key.top + seam - new.top) : (edge.key.top + seam - new.top)..<height
        guard !capRows.isEmpty, capRows.lowerBound >= 0, capRows.upperBound <= height,
              let cap = strip(new, rows: capRows, other: other, usable: usable) else {
            restore(prior); return false
        }
        edge.lateFooter = footer
        edge.cap = cap
        if above { low = edge } else { high = edge }
        started = true
        changes.append(prior)
        if changes.count > undoCapacity { changes.removeFirst() }
        return true
    }

    /// 上、下两帧（按页面位置排序）的切缝之间是要提交的条带。重叠不足以全取下帧时，先取上帧的正文。
    private func commit(from old: Frame, to new: Frame, above: Bool, usable knownRows: Range<Int>? = nil) -> Bool {
        let a = above ? new : old, b = above ? old : new
        let start = a.top + seam, end = b.top + seam, bodyEnd = height - mask.bottom
        let excluded = mask.overlays.reduce(UInt16(0)) { $0 | ScrollStaticMask.sampledBands(width: width, in: $1.x) }
        let usable = knownRows ?? usableRows(a, b, excluding: excluded)
        let padding = bodyEnd - mask.top >= 220 ? min(48, (bodyEnd - mask.top) / 12) : 0
        let safeTop = min(seam - 8, usable.lowerBound + padding)
        // 上下文用来定位和补齐两次选区之间的空缺。页面位置靠上的帧已经在选区里拍到的正文，
        // 优先于另一帧在选区外拍到的同一行（那里可能盖着吸顶目录）。
        var preferred = b.top + safeTop
        // 为避开动效而贴在上边缘的切缝不能再被推回动画内部。
        if let rows = selectedRows, seam > mask.top + 8 {
            let visibleEnd = min(a.top + rows.upperBound, b.top + rows.lowerBound)
            if max(start, a.top + rows.lowerBound) < min(end, visibleEnd) { preferred = max(preferred, visibleEnd) }
        }
        // 两帧在预定接缝处还有不同的字迹时，优先在邻近的相同行交接。
        let last = min(end, a.top + bodyEnd)
        var join = seam > (bodyEnd + mask.top) / 2 ? last : max(start, min(last, preferred))
        if join < last {
            let stop = min(last, join + padding)
            if let clean = (join..<stop).first(where: { y in
                a.digest.rows[y - a.top].changedBands(to: b.digest.rows[y - b.top]) & ~mask.ignoredBands == 0
            }) { join = clean }
        }
        // 位移已经核准。切缝处若有固定遮挡，改取另一帧里连续的原图行。
        let overlays = mask.overlays
        let columns = mask.verificationColumns(width: width)
        func useUpper(_ y: Int) -> Bool {
            let upper = y < join, ay = y - a.top, by = y - b.top
            guard ay < bodyEnd, by >= mask.top,
                  let area = overlays.first(where: { $0.y.contains(upper ? ay : by) }) else { return upper }
            let size = area.x.count * area.y.count
            if overlays.contains(where: { $0.y.contains(upper ? by : ay) && $0.x.count * $0.y.count >= size }) { return upper }
            // 顶底栏附近换用整行时，遮挡以外的采样必须全部相符。
            guard by >= usable.lowerBound - 2 else { return upper }
            var matched = 0, total = 0
            for x in stride(from: columns.lowerBound, to: columns.upperBound, by: max(2, columns.count / 128)) where !area.x.contains(x) {
                if rgbDistance(samplePixel(a.digest.sampler, x, ay), samplePixel(b.digest.sampler, x, by)) <= 24 { matched += 1 }
                total += 1
            }
            guard total >= 8, matched * 10 >= total * 9,
                  (by >= usable.lowerBound && ay < usable.upperBound) || matched == total else { return upper }
            return !upper
        }
        var parts: [ScrollStripCanvas.Strip] = []
        var y = start
        while y < end {
            let pickA = overlays.isEmpty ? y < join : useUpper(y)
            let frame = pickA ? a : b, other = pickA ? b : a
            var limit = pickA ? join : end
            if !overlays.isEmpty {
                limit = y + 1
                while limit < end, useUpper(limit) == pickA { limit += 1 }
            }
            let rows = (y - frame.top)..<(limit - frame.top)
            guard rows.lowerBound >= 0, rows.upperBound <= height,
                  let image = strip(frame, rows: rows, other: other, usable: usable) else { return false }
            parts.append(.init(image: image, ink: rows.map { frame.marks.inkKey(at: $0) }))
            y = limit
        }
        if above { middle.strips.insert(contentsOf: parts, at: 0) } else { middle.strips += parts }
        middle.bodyHeightPx += end - start
        return true
    }

    /// 分段后回看旧段中部，使用同一份条带签名，避免为每一段再存一份整段的集合。
    func sharesInk(with keys: Set<Int>) -> Bool {
        var first = 0
        for strip in middle.strips {
            for key in strip.ink where key != 0 && keys.contains(key) {
                if first != 0 && key != first { return true }
                first = key
            }
        }
        return false
    }

    /// 地标失效或命中多处时，用已提交的条带排除重复。单个标题与旧段相似，不足以否决新段。
    /// 有唯一落点且正文能逐像素复核，才把预览框移回原位。不能在这条路径上扩展画布。
    func recall(_ digest: ScrollFrameDigest, marks: ScrollLandmarks) -> ScrollLandmarks.Location {
        guard middle.bodyHeightPx >= height else { return .missing }
        let body = mask.top..<(height - mask.bottom)
        var indices = [Int: Int]()
        for y in body.dropLast() {
            let key = marks.inkKey(at: y)
            if key != 0 { indices[key] = indices[key] == nil ? y : -1 }
        }
        let origin = low.key.top + seam
        var votes = [Int: Int](), cursor = origin, shared = Set<Int>()
        for strip in middle.strips {
            for (i, key) in strip.ink.enumerated() where key != 0 {
                guard let y = indices[key] else { continue }
                shared.insert(key)
                if y >= 0 { votes[cursor + i - y, default: 0] += 1 }
            }
            cursor += strip.image.height
        }
        // 端点由相邻原帧另行核对。内页回看至少应重现四分之一的不同笔画，同一笔画出现多次只计一次。
        guard shared.count >= 2, shared.count * 4 >= indices.count else { return .missing }
        let minimum = max(12, indices.values.lazy.filter { $0 >= 0 }.count * 3 / 4)
        var position: Int?
        for (y, count) in votes where count >= minimum {
            guard position == nil else { return .ambiguous }
            position = y
        }
        guard let top = position, top > low.view.top, top < high.view.top,
              top + body.lowerBound >= origin, top + body.upperBound <= cursor else { return .ambiguous }
        let columns = mask.verificationColumns(width: width)
        cursor = origin - top
        for strip in middle.strips {
            if cursor >= body.upperBound { break }
            let image = strip.image
            let rows = (cursor..<(cursor + image.height)).clamped(to: body)
            if !rows.isEmpty, !digest.sampler.matchesPixels(of: PixelSampler(cgImage: image), dy: -cursor, rows: rows, columns: columns) {
                return .ambiguous
            }
            cursor += image.height
        }
        return .found(top)
    }

    /// 毛玻璃顶栏在同一位置也会变色，选取接缝或修补滚动条时要避开它。
    private func usableRows(_ a: Frame, _ b: Frame, excluding: UInt16 = 0) -> Range<Int> {
        let bodyEnd = height - mask.bottom
        let bands = ScrollFrameDigest.detectActiveBands(a: a.digest.rows, b: b.digest.rows, workTop: mask.top, workBottom: bodyEnd) & ~mask.ignoredBands
        let pair = ScrollOverlapVerifier(a.digest, b.digest), body = mask.top..<bodyEnd, dy = b.top - a.top
        let head = pair.unfollowedRows(dy: dy, in: body, mask: bands & ~excluding, sidePanelText: (mask.ignoredBands | excluding) != 0)
        let start = min(max(mask.top, head), bodyEnd)
        let separator = mask.fixedSeparatorBottom(anchor: a.digest, current: b.digest, dy: dy, body: start..<bodyEnd)
        let foot = pair.unfollowedRows(dy: dy, in: body, mask: bands, sidePanelText: mask.ignoredBands != 0, fromBottom: true)
        let lo = max(separator, start)
        return lo..<max(lo, min(bodyEnd, height - foot))
    }

    private func strip(_ frame: Frame, rows: Range<Int>, other: Frame, usable: Range<Int>) -> CGImage? {
        // 右侧固定栏的文字与上一帧的同一页面行无关，不拿它修补滚动条。
        if mask.panels.coversScrollBar {
            return ScrollStripCanvas.detachCopy(frame.digest.image, rect: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count))
        }
        return ScrollStripCanvas.detachStrip(frame.digest, y: rows.lowerBound, height: rows.count, width: width, alternate: other.digest,
                                            shift: frame.top - other.top, alternateBody: usable, polarity: &scrollbarPolarity, thumbHeight: &thumbHeight)
    }

    /// 连续锁定的视口停在原位时：若只有固定顶底栏里的光标闪烁，或已知悬浮按钮淡出而正文未动，保持锁定并刷新端帽
    func stationaryRefresh(_ digest: ScrollFrameDigest, at top: Int, previous: Frame) -> Bool {
        let footer = max(mask.bottom, top == high.view.top ? high.lateFooter : low.lateFooter)
        let body = mask.top..<max(mask.top, height - footer)
        guard body.count >= 16 else { return false }
        var stationaryTex = 0
        for y in body where digest.rows[y].grad >= 3 { stationaryTex += 1 }
        guard stationaryTex >= 4 else { return false }
        if (mask.top > 0 || footer > 0),
           body.allSatisfy({ digest.rows[$0].bands == previous.digest.rows[$0].bands
               && digest.rows[$0].chroma == previous.digest.rows[$0].chroma
               && digest.rows[$0].energy == previous.digest.rows[$0].energy }) {
            if ScrollFrameDigest.scrollerZoneDiffers(digest, previous.digest), let copy = digest.detachedCopy() {
                refresh(Frame(top: top, digest: copy, marks: previous.marks))
            }
            return true
        }
        guard !mask.overlays.isEmpty,
              (top == low.view.top || top == high.view.top),
              mask.overlays.contains(where: { Self.overlayFadedOut($0, from: previous.digest, to: digest) }),
              bodyUnchangedOutsideOverlays(previous.digest, digest, footer: footer),
              let copy = digest.detachedCopy() else { return false }
        refresh(Frame(top: top, digest: copy, marks: previous.marks))
        return true
    }

    func refresh(_ frame: Frame) {
        if !started {
            // 首次移动才按正文选择接缝。此前滚动条出现或消失时刷新整帧，
            // 按临时中线裁出的端帽会在接缝变化后被拉伸，导致开头或结尾丢行。
            guard frame.top == low.view.top, ScrollFrameDigest.scrollerZoneDiffers(frame.digest, low.view.digest) else { return }
            low.key = frame; low.view = frame
            high.key = frame; high.view = frame
            refreshRevision += 1
            return
        }
        for above in [true, false] {
            var e = above ? low : high
            guard frame.top == e.view.top else { continue }
            let faded = mask.overlays.filter { Self.overlayFadedOut($0, from: e.view.digest, to: frame.digest) }
            let overlayVanished = !faded.isEmpty && bodyUnchangedOutsideOverlays(e.view.digest, frame.digest, footer: max(mask.bottom, e.lateFooter))
            guard overlayVanished || ScrollFrameDigest.scrollerZoneDiffers(frame.digest, e.view.digest) else { continue }
            if overlayVanished {
                mask.overlays.removeAll { r in faded.contains { $0 == r } }
            }
            let cut = e.key.top + seam - frame.top, rows = above ? 0..<cut : cut..<height
            guard !rows.isEmpty, rows.lowerBound >= 0, rows.upperBound <= height,
                  let image = frame.digest.image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count)) else { continue }
            e.view = frame; e.cap = image
            if above { low = e } else { high = e }
            refreshRevision += 1
        }
    }

    /// 静止视口里，已知悬浮框内有成片像素退回框外同行的页面底色（如触底后 `↓` 按钮淡出）
    private static func overlayFadedOut(_ r: ScrollPixelRect, from a: ScrollFrameDigest, to b: ScrollFrameDigest) -> Bool {
        let w = min(a.sampler.width, b.sampler.width), h = min(a.sampler.height, b.sampler.height)
        let lx = max(0, r.x.lowerBound - 2), rx = min(w - 1, r.x.upperBound + 1)
        var bgBefore = 0, bgAfter = 0, changed = 0
        for y in stride(from: max(0, r.y.lowerBound), to: min(h, r.y.upperBound), by: 2) {
            let bgL = samplePixel(b.sampler, lx, y), bgR = samplePixel(b.sampler, rx, y)
            for x in stride(from: max(0, r.x.lowerBound), to: min(w, r.x.upperBound), by: 2) {
                let pa = samplePixel(a.sampler, x, y), pb = samplePixel(b.sampler, x, y)
                if rgbDistance(pa, pb) > 36 { changed += 1 }
                if min(rgbDistance(pa, bgL), rgbDistance(pa, bgR)) <= 15 { bgBefore += 1 }
                if min(rgbDistance(pb, bgL), rgbDistance(pb, bgR)) <= 15 { bgAfter += 1 }
            }
        }
        return changed >= 24 && bgAfter >= bgBefore + 20
    }

    private func bodyUnchangedOutsideOverlays(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest, footer: Int) -> Bool {
        let bodyEnd = height - footer, textRight = width - ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        guard mask.top < bodyEnd, textRight > 0 else { return false }
        var total = 0, off = 0
        for y in stride(from: mask.top, to: bodyEnd, by: 2) {
            for x in stride(from: 0, to: textRight, by: 4) where !mask.overlays.contains(where: { $0.x.contains(x) && $0.y.contains(y) }) {
                total += 1
                if rgbDistance(samplePixel(a.sampler, x, y), samplePixel(b.sampler, x, y)) > 12 {
                    off += 1
                    if off * 200 > max(200, total) { return false }
                }
            }
        }
        return total >= 32 && off * 200 <= total
    }

    /// 反向滚过起点后有实测的累计误差。只校正唯一一处留白，且只在已验证的纯色条带内裁行或补行。
    func correctBlank(above: Bool, shift: Int) -> Bool {
        var edge = above ? low : high
        guard let change = changes.last, change.above != above, edge.blanks.count == 1,
              (above ? high : low).blanks.isEmpty else { return false }
        let delta = above ? -shift : shift
        var y = low.key.top + seam
        for i in middle.strips.indices {
            let strip = middle.strips[i], h = strip.image.height
            let blank = edge.blanks[0].clamped(to: y..<(y + h))
            let cut = blank.lowerBound - y + blank.count / 2
            y += h
            guard blank.count >= 2 * (abs(delta) + 1) else { continue }
            // 画布里的条带可能来自更早的关键帧，再确认实际要增减的几行仍全是同一底色。
            let pixels = PixelSampler(cgImage: strip.image), paper = samplePixel(pixels, 0, cut)
            for row in (cut - abs(delta))...(cut + abs(delta)) {
                for x in 0..<width where samplePixel(pixels, x, row) != paper { return false }
            }
            func slice(_ rows: Range<Int>) -> ScrollStripCanvas.Strip? {
                guard let image = strip.image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count)) else { return nil }
                return .init(image: image, ink: Array(strip.ink[rows]))
            }
            guard let head = slice(0..<(cut + delta)), let tail = slice(cut..<h) else { return false }
            middle.strips.replaceSubrange(i...i, with: [head, tail])
            middle.bodyHeightPx += delta
            change.correctedEdge = edge
            edge.blanks.removeAll()
            edge.key = Frame(top: edge.key.top + shift, digest: edge.key.digest, marks: edge.key.marks)
            edge.view = Frame(top: edge.view.top + shift, digest: edge.view.digest, marks: edge.view.marks)
            if above { low = edge } else { high = edge }
            return true
        }
        return false
    }

    private func restore(_ change: Change) {
        middle = change.middle; mask = change.mask
        scrollbarPolarity = change.polarity; thumbHeight = change.thumbHeight
        if change.above { low = change.edge } else { high = change.edge }
        if let other = change.correctedEdge {
            if change.above { high = other } else { low = other }
        }
        started = low.view.top != high.view.top
    }

    /// 最后一跳越过像素上限时只舍去越界一端的正文。固定栏移到保留的边缘，撤回仍以整次扩展为单位。
    func clipAtLimit(_ excess: Int, above: Bool) {
        if above { clippedHead = excess } else { clippedTail = excess }
    }

    /// 只有画面、没有滚轮事件时，用同一条滚动条核实最后一次越界。沿右边缘寻找有两条平行
    /// 轨道边的实色滑块。只看靠近指定页端的半屏，排除普通竖线和侧栏。
    private func thumb(_ frame: Frame, above: Bool, scale: Int) -> Range<Int>? {
        let pixels = frame.digest.sampler, x = width - 8 * scale, half = height / 2
        let flank = 6 * scale
        var first = -1, end = 0
        for row in 0..<half {
            let y = above ? row : height - 1 - row
            let a = samplePixel(pixels, x - flank, y), b = samplePixel(pixels, x + flank, y)
            let p = samplePixel(pixels, x, y)
            guard rgbDistance(a, b) <= 12, rgbDistance(p, a) > 90,
                  rgbDistance(p, samplePixel(pixels, x - scale, y)) <= 12,
                  rgbDistance(p, samplePixel(pixels, x + scale, y)) <= 12 else { continue }
            if first < 0 { first = row }
            else if row != end { return nil }
            end = row + 1
        }
        guard first > 0, end < half, end - first >= 16 * scale else { return nil }
        return first..<end
    }

    /// 上一步把滑块推到尽头，正文回落时滑块没有退。撤回记录必须仍在，且不跨过已经写入的内容。
    func reboundStart(above: Bool, at view: Frame) -> Change? {
        let peak = (above ? low : high).view, sign = above ? -1 : 1
        let back = sign * (peak.top - view.top)
        guard width >= 40, height >= 128, back > 0, back <= height / 8,
              let prior = changes.last, prior.above == above else { return nil }
        let delta = sign * (view.top - prior.edge.view.top)
        guard delta > 0 else { return nil }
        for scale in 1...2 {
            guard let edge = thumb(peak, above: above, scale: scale), edge.lowerBound <= 5 * scale,
                  thumb(view, above: above, scale: scale) == edge,
                  let previous = thumb(prior.edge.view, above: above, scale: scale),
                  abs(previous.count - edge.count) <= 1 else { continue }
            let moved = previous.lowerBound - edge.lowerBound
            guard moved >= 2, abs(moved - delta * edge.count / height) <= 2 + moved / 5 else { continue }
            // 逐行排除横贯视口的分隔线。左边只跳过两帧都贴边的连续窗框阴影，右边只让出滑块。
            let pixels = peak.digest.sampler, settled = view.digest.sampler
            for i in 0..<back {
                let y = above ? i : height - i - 1
                let base = samplePixel(pixels, width / 2, y), now = samplePixel(settled, width / 2, y)
                if rgbDistance(base, samplePixel(pixels, width / 2, y - sign)) > 48,
                   rgbDistance(base, now) > 12 { return nil }
                var border = rgbDistance(now, samplePixel(settled, 0, y)) > 6
                for x in 0..<(width - 16 * scale) {
                    if rgbDistance(base, samplePixel(pixels, x, y)) <= 6 { border = false }
                    else if !border || x >= width / 16 { return nil }
                }
            }
            return prior
        }
        return nil
    }

    /// 回弹露出的底色不能成为下次写入的起点。回到不超过落点的最近一步，再补到停稳帧。
    /// 起点另有一份共享快照，即使一阵微滚超过撤回容量也能还原。
    func settleBounce(from start: Change, to view: Frame) -> Bool {
        let above = start.above, sign = above ? -1 : 1
        let prior = changes.last { change in
            change.above == above && sign * (change.edge.view.top - start.edge.view.top) >= 0
                && sign * (view.top - change.edge.view.top) >= 0
        } ?? start
        let overshoot = checkpoint(above: above)
        restore(prior)
        let undoHistory = changes
        while let last = changes.last, last.above == above, sign * (last.edge.view.top - prior.edge.view.top) >= 0 {
            changes.removeLast()
        }
        if view.top == prior.edge.view.top {
            if above { low.view = view } else { high.view = view }
        } else if !extend(to: view, above: above) {
            restore(overshoot)
            changes = undoHistory
            return false
        }
        return true
    }

    func releaseHistory() {
        changes.removeAll()
        for i in middle.strips.indices { middle.strips[i].ink = [] }
    }

    /// 撤回最近一次扩展，返回撤回后这一端的画面。
    func undo() -> Frame? {
        guard let c = changes.popLast() else { return nil }
        clippedHead = 0; clippedTail = 0
        restore(c)
        if c.above { low.reached = false } else { high.reached = false }
        return c.edge.view
    }

    /// 按覆盖顺序给出该范围内的原图及页面坐标，页端固定栏用停稳时的原帧。
    func visit(rows: Range<Int>, draw: (CGImage, Int) -> Void) {
        func add(_ image: CGImage, at y: Int) {
            if rows.overlaps(y..<(y + image.height)) { draw(image, y) }
        }
        func fixed(_ frame: Frame, from y: Int, count: Int, at destination: Int) {
            guard count > 0, rows.overlaps(destination..<(destination + count)),
                  let image = frame.digest.image.cropping(to: CGRect(x: 0, y: y, width: width, height: count)) else { return }
            draw(image, destination)
        }
        if !started { add(low.view.digest.image, at: low.view.top) }
        else {
            let a = low.key.top + seam - low.view.top, b = high.key.top + seam - high.view.top
            if let head = low.cap { add(head, at: low.view.top) }
            else { fixed(low.view, from: 0, count: a, at: low.view.top) }
            var y = low.key.top + seam
            for strip in middle.strips {
                add(strip.image, at: y)
                y += strip.image.height
            }
            if let tail = high.cap { add(tail, at: y) }
            else { fixed(high.view, from: b, count: height - b, at: y) }
        }
        if low.reached || clippedHead > 0 {
            fixed(low.view, from: 0, count: mask.top, at: range.lowerBound)
        }
        if high.reached || clippedTail > 0 || high.lateFooter > 0 {
            let footer = max(mask.bottom, high.lateFooter)
            fixed(high.view, from: height - footer, count: footer, at: range.upperBound - footer)
        }
        if let head = low.extra { add(head, at: range.lowerBound - head.height) }
        if let tail = high.extra { add(tail, at: range.upperBound) }
    }
}
