import CoreGraphics
import Foundation

/// 核对与滚动条处理共用一份取色代码，避免在多处展开。逐行签名和地标提取的密集循环直接调用 sampleRGB。
@inline(never)
func samplePixel(_ sampler: PixelSampler, _ x: Int, _ y: Int) -> (Int, Int, Int) {
    sampler.sampleRGB(px: x, py: y)
}

/// 两个像素逐通道差的绝对值之和。不内联：长截图的核对代码里有十几处，各展开一份会多出 1KB 以上
@inline(never)
func rgbDistance(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Int {
    abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2)
}

/// 单行 16 分区抗亚像素抖动特征签名：
/// - 每行横跨有效正文区采样 64 像素聚合成 16 个 SIMD 分区，大幅提升暗色模式细字体与表格分辨力；
/// - 纵向经 `[1, 2, 1]/4` 平滑抑制 `@1x` 屏幕亚像素闪烁，配合截断 Huber 差值天然免疫局部悬浮按钮（如 `↓` 置底键）。
struct ScrollRowSig {
    var luma: Int32
    var grad: Int32
    var bands: SIMD16<Int16>   // 16 个水平分区的平滑亮度 (0..1020)
    var chroma: SIMD16<Int16>  // 16 个水平分区的平滑色度差
    var energy: SIMD16<Int16>  // 16 个水平分区内部水平边缘能量

    // 冷路径共用整行比较，带掩码的核对直接走同一套分区循环。
    @inline(never)
    func fullDiff(to other: ScrollRowSig) -> Int32 {
        maskedDiff(to: other, activeMask: 0xFFFF, activeCount: 16, huberClamp: false)
    }

    /// `wholeRowGrad` 为 false 时不比整行边缘强度：它按整行算，屏蔽不掉不随正文滚动、但有字的分区（固定侧栏）
    @inline(never) func maskedDiff(to other: ScrollRowSig, activeMask: UInt16, activeCount: Int32, huberClamp: Bool = true,
                    wholeRowGrad: Bool = true) -> Int32 {
        var sum: Int32 = 0
        for i in 0..<16 where (activeMask & (1 << i)) != 0 {
            let db = Int32(abs(bands[i] - other.bands[i]))
            let dc = Int32(abs(chroma[i] - other.chroma[i]))
            let bandErr = (db + dc) / 3
            sum += huberClamp ? min(bandErr, 48) : bandErr
        }
        let denom = max(1, activeCount)
        let dg = wholeRowGrad ? min(abs(grad - other.grad) >> 1, huberClamp ? 24 : 255) : 0
        return (sum / denom) + dg
    }

    /// 这些分区里有没有字或边（分区内亮度起伏）
    @inline(never) func hasTexture(in mask: UInt16) -> Bool {
        for i in 0..<16 where (mask & (1 << i)) != 0 && energy[i] >= 8 { return true }
        return false
    }

    func changedBands(to other: ScrollRowSig, threshold: Int32 = 10) -> UInt16 {
        var changed: UInt16 = 0
        for i in 0..<16 {
            let db = abs(Int32(bands[i] - other.bands[i]))
            let dc = abs(Int32(chroma[i] - other.chroma[i]))
            if db > threshold || dc > threshold { changed |= 1 << i }
        }
        return changed
    }
}

/// 图像、采样器与行特征在构造后只读。视口、画布和暂存队列共享同一份摘要。
final class ScrollFrameDigest {
    /// 采集缓冲只能在本次 ingest 内借用。裁剪、旋转和已缓存的位图可以跨帧共享。
    enum Storage { case borrowed, owned }
    private let ownsPixels: Bool
    let image: CGImage
    let sampler: PixelSampler
    let rows: [ScrollRowSig]
    let contextPanel: ScrollPixelRect?
    var storageBytes: Int { image.bytesPerRow * image.height + rows.count * MemoryLayout<ScrollRowSig>.stride }

    private init(image: CGImage, storage: Storage, sampler: PixelSampler, rows: [ScrollRowSig], contextPanel: ScrollPixelRect?) {
        self.image = image
        ownsPixels = storage == .owned
        self.sampler = sampler
        self.rows = rows
        self.contextPanel = contextPanel
    }

    /// 只分离借来的帧，保留已计算的行特征。
    func detachedCopy() -> ScrollFrameDigest? {
        if ownsPixels { return self }
        guard let det = ScrollStripCanvas.detachCopy(
            image, rect: CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ) else { return nil }
        return ScrollFrameDigest(image: det, storage: .owned, sampler: PixelSampler(cgImage: det), rows: rows, contextPanel: contextPanel)
    }

    func changedRows(from previous: ScrollFrameDigest, in range: Range<Int>, upTo limit: Int) -> Int {
        guard image.width == previous.image.width, rows.count == previous.rows.count else { return limit }
        var count = 0
        for y in range where rows[y].fullDiff(to: previous.rows[y]) > 6 {
            count += 1
            if count >= limit { break }
        }
        return count
    }

    /// 等宽分区的中心像素。各路核对共用一套取整和采样位置。
    @inline(never)
    static func sampleCenters(in columns: Range<Int>, count: Int) -> [Int] {
        (0..<count).map { columns.lowerBound + (2 * $0 + 1) * columns.count / (2 * count) }
    }

    /// 右缘滚动条区域宽度：行特征与像素核对都避开它，拼接时在这里去掉浮层滑块
    static func scrollerZoneWidth(forWidth w: Int) -> Int { min(max(10, w / 18), 42) }

    /// 两帧右缘滚动条区域是否有像素不同（行特征不覆盖这一条）
    static func scrollerZoneDiffers(_ a: ScrollFrameDigest, _ b: ScrollFrameDigest) -> Bool {
        let w = min(a.sampler.width, b.sampler.width), h = min(a.sampler.height, b.sampler.height)
        let x0 = w - scrollerZoneWidth(forWidth: w)
        for y in stride(from: 0, to: h, by: 2) {
            for x in stride(from: x0, to: w, by: 2) {
                let p = samplePixel(a.sampler, x, y), q = samplePixel(b.sampler, x, y)
                if rgbDistance(p, q) > 12 { return true }
            }
        }
        return false
    }

    /// 显示或隐藏整条滚动条时，沿右缘会有大段同步变色。只用它触发一次原位核对。
    func trackChanged(from prior: ScrollFrameDigest) -> Bool {
        let x = max(0, sampler.width - 4)
        var same = 0
        for i in 0..<8 {
            let y = (2 * i + 1) * sampler.height / 16
            if rgbDistance(samplePixel(sampler, x, y), samplePixel(prior.sampler, x, y)) <= 24 {
                same += 1
                if same > 1 { return false }
            }
        }
        return true
    }

    static func build(for image: CGImage, storage: Storage = .borrowed, contextPanel: ScrollPixelRect? = nil) -> ScrollFrameDigest {
        let sampler = PixelSampler(cgImage: image)
        return ScrollFrameDigest(image: image, storage: storage, sampler: sampler, rows: rowSignatures(sampler, smooth: true), contextPanel: contextPanel)
    }

    /// 定位时平滑相邻行。核对正文与固定区域的边界时，只能使用本行像素。
    static func rowSignatures(_ sampler: PixelSampler, smooth: Bool) -> [ScrollRowSig] {
        let w = sampler.width, h = sampler.height
        let x0 = min(4, w / 16)
        let x1 = max(x0 + 16, w - scrollerZoneWidth(forWidth: w))
        let sampleX = sampleCenters(in: x0..<x1, count: 64)
        var rows: [ScrollRowSig] = []
        rows.reserveCapacity(h)
        for y in 0..<h {
            var bVec = SIMD16<Int16>()
            var cVec = SIMD16<Int16>()
            var eVec = SIMD16<Int16>()
            var gradSum: Int32 = 0
            var lumaSum: Int32 = 0
            var prevL: Int32 = -1

            for b in 0..<16 {
                var bSum: Int32 = 0
                var cSum: Int32 = 0
                var bMin: Int32 = 1024
                var bMax: Int32 = 0
                let base = b << 2
                for s in 0..<4 {
                    let (r, g, bl) = sampler.sampleRGB(px: sampleX[base + s], py: y)
                    let l = Int32(r + (g << 1) + bl)
                    bSum += l
                    cSum += Int32(r - bl) + Int32(g - bl)
                    lumaSum += l
                    if l < bMin { bMin = l }
                    if l > bMax { bMax = l }
                    if prevL >= 0 { gradSum += abs(l - prevL) }
                    prevL = l
                }
                bVec[b] = Int16(clamping: bSum >> 2)
                cVec[b] = Int16(clamping: cSum >> 2)
                eVec[b] = Int16(clamping: (bMax - bMin) >> 2)
            }
            rows.append(ScrollRowSig(luma: lumaSum >> 6, grad: gradSum / 63, bands: bVec, chroma: cVec, energy: eVec))
        }
        guard smooth, var previous = rows.first else { return rows }
        // 只需多留一份上一行的原值，直接在同一个数组里完成平滑。
        for y in rows.indices {
            let current = rows[y], next = rows[min(h - 1, y + 1)]
            var result = current
            for k in 0..<16 {
                result.bands[k] = (previous.bands[k] + 2 * current.bands[k] + next.bands[k]) >> 2
                result.chroma[k] = (previous.chroma[k] + 2 * current.chroma[k] + next.chroma[k]) >> 2
                result.energy[k] = max(current.energy[k], previous.energy[k], next.energy[k])
            }
            result.luma = (previous.luma + 2 * current.luma + next.luma) >> 2
            result.grad = (previous.grad + 2 * current.grad + next.grad) >> 2
            rows[y] = result
            previous = current
        }
        return rows
    }

    /// 识别在两帧之间发生实际滚动变化的 16 水平分区掩码（自动排除左/右固定侧边栏、Minimap 与纯空白边栏）
    static func detectActiveBands(
        a: [ScrollRowSig],
        b: [ScrollRowSig],
        workTop: Int,
        workBottom: Int
    ) -> UInt16 {
        let spanH = max(1, workBottom - workTop)
        let minChanged = max(4, spanH * 4 / 100)
        var mask: UInt16 = 0
        for i in 0..<16 {
            var changedRows = 0
            for y in workTop..<workBottom {
                let db = abs(Int32(a[y].bands[i] - b[y].bands[i]))
                let dc = abs(Int32(a[y].chroma[i] - b[y].chroma[i]))
                if db > 9 || dc > 9 { changedRows += 1 }
                // 只需要知道是否达到阈值，后续行不可能再改变该分区的结论。
                if changedRows >= minChanged { mask |= 1 << i; break }
            }
        }
        return mask == 0 ? .max : mask
    }

    /// 识别顶/底连续未变化区（允许输入框内闪烁光标等单分区微抖动，同时严防纯色段落留白被误锁为 Sticky 栏）
    static func detectStaticMargins(
        a: [ScrollRowSig],
        b: [ScrollRowSig],
        height: Int
    ) -> (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int) {
        let limit = height * 30 / 100

        @inline(never) func scanEdge(fromBottom: Bool) -> (span: Int, sticky: Int) {
            var strictSpan = 0
            var strictTextured = 0
            var totalTextured = 0
            var flickerRun = 0
            // 只有一个分区变化的行可能是固定栏里闪烁的光标，也可能是滚走的一小段短文字（终端里常见）。
            // 跨过这种行之后，要再遇到两帧同一位置都有的文字或边，才算仍在固定栏里；否则退回跨过之前
            var unconfirmed = false
            for offset in 0..<limit {
                let y = fromBottom ? (height - 1 - offset) : offset
                let changed = a[y].changedBands(to: b[y]).nonzeroBitCount
                let isTex = a[y].grad >= 3
                if changed == 0 && a[y].fullDiff(to: b[y]) <= 6 {
                    flickerRun = 0
                    if isTex { totalTextured += 1 }
                    if unconfirmed {
                        let next = fromBottom ? y - 1 : y + 1
                        let fixedEdge = next >= 0 && next < height && a[y].fullDiff(to: a[next]) > 6 && b[y].fullDiff(to: b[next]) > 6
                        guard isTex || fixedEdge else { continue }
                        unconfirmed = false
                    }
                    strictSpan = offset + 1
                    strictTextured = totalTextured
                } else if changed <= 1 && flickerRun < 36 {
                    flickerRun += 1
                    if isTex { totalTextured += 1 }
                    unconfirmed = true
                } else {
                    break
                }
            }
            // 固定栏只算到最后一行有内容的地方（文字，或两帧同一位置都有的栏边、分隔线）：栏下面连着的空白正文
            // 两帧里也一模一样，算进来会把正文锁成固定区，留白多的页面上唯一一行文字落在里面就再也对不上。
            // 正文里的边会随滚动移位，不会在两帧的同一行同时出现
            var stickySpan = 0, stickyTextured = 0, textured = 0
            for offset in 0..<strictSpan {
                let y = fromBottom ? (height - 1 - offset) : offset
                let next = fromBottom ? y - 1 : y + 1
                let isTex = a[y].grad >= 3
                if isTex { textured += 1 }
                let fixedEdge = next >= 0 && next < height && a[y].fullDiff(to: a[next]) > 6 && b[y].fullDiff(to: b[next]) > 6
                if isTex || fixedEdge { stickySpan = offset + 1; stickyTextured = textured }
            }
            // 裁掉的那段空白须与静止区外的正文同色才是正文留白；颜色不同是固定栏自己的底色（栏边很淡时认不出边），保留
            if stickySpan + 1 < strictSpan {
                let mid = (stickySpan + strictSpan) / 2, ref = strictSpan + 2
                let midY = fromBottom ? height - 1 - mid : mid, refY = fromBottom ? height - 1 - ref : ref
                let blankIsContent = refY >= 0 && refY < height
                    && (a[midY].fullDiff(to: a[refY]) <= 3 || b[midY].fullDiff(to: b[refY]) <= 3)
                if !blankIsContent { stickySpan = strictSpan; stickyTextured = strictTextured }
            } else {
                stickySpan = strictSpan; stickyTextured = strictTextured
            }
            let isSticky = stickySpan >= 10 && stickyTextured >= max(3, stickySpan / 14)
            return (strictSpan, isSticky ? stickySpan : 0)
        }

        let top = scanEdge(fromBottom: false)
        let bot = scanEdge(fromBottom: true)
        return (matchTop: top.span, matchBottom: bot.span, stickyTop: top.sticky, stickyBottom: bot.sticky)
    }

    /// 行特征经过上下 `[1, 2, 1]` 平滑，固定栏紧贴正文的那一行会被旁边滚动的内容带动而判为变化，
    /// 静止区因此少算一行（深色正文贴浅色栏时最明显），漏下的栏边参与比对会让位移偏一像素。
    /// 这里用原始像素逐行确认，把真正没变的边界行补回静止区。
    @inline(never)  // 两处调用，展开两份不划算
    static func refineStaticMargins(
        _ m: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int),
        a: ScrollFrameDigest,
        b: ScrollFrameDigest,
        height: Int
    ) -> (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int) {
        let w = min(a.sampler.width, b.sampler.width)
        func rowUnchanged(_ y: Int) -> Bool {
            guard y >= 0, y < height, w > 0 else { return false }
            for x in stride(from: 0, to: w, by: 2) {
                let p = samplePixel(a.sampler, x, y), q = samplePixel(b.sampler, x, y)
                if rgbDistance(p, q) > 3 { return false }
            }
            return true
        }
        func extend(_ span: Int, fromBottom: Bool) -> Int {
            guard span > 0 else { return 0 }
            var s = span
            while s < span + 2, s < height / 2, rowUnchanged(fromBottom ? height - 1 - s : s) { s += 1 }
            return s
        }
        let top = extend(m.matchTop, fromBottom: false), bottom = extend(m.matchBottom, fromBottom: true)
        // 固定栏一直连到静止区边界时，才随静止区补回那一行
        return (top, bottom, m.stickyTop > 0 && m.stickyTop == m.matchTop ? top : m.stickyTop,
                m.stickyBottom > 0 && m.stickyBottom == m.matchBottom ? bottom : m.stickyBottom)
    }
}

// MARK: - 长截图条带存储与无损像素切片

/// 已提交的条带保留源帧的 Display P3 / ICC 色域。原图与逐行签名一起写入、一起撤回。
struct ScrollStripCanvas {
    struct Strip {
        let image: CGImage
        var ink: [Int]  // 分段封存后可单独释放。
    }

    var strips: [Strip] = []
    var bodyHeightPx: Int = 0

    // MARK: - Lossless Pixel Helpers

    static func detachCopy(_ src: CGImage, rect: CGRect) -> CGImage? {
        copyContext(src, rect: rect)?.makeImage()
    }

    private static func copyContext(_ src: CGImage, rect: CGRect) -> CGContext? {
        guard let cropped = src.cropping(to: rect), cropped.width > 0, cropped.height > 0 else { return nil }
        let w = cropped.width, h = cropped.height
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: ColorSpaces.rgbOrSRGB(of: src), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx
    }

    /// 复制正文条带，并把右缘滚动条区域里被浮层滑块盖住的行换成另一帧里干净的同一行
    static func detachStrip(_ frame: ScrollFrameDigest, y: Int, height: Int, width: Int,
                            alternate alt: ScrollFrameDigest, shift: Int, alternateBody: Range<Int>,
                            polarity: inout Int, thumbHeight: inout Int) -> CGImage? {
        guard let ctx = copyContext(frame.image, rect: CGRect(x: 0, y: y, width: width, height: height)) else { return nil }
        guard alt.image.width == frame.image.width, !alternateBody.isEmpty else { return ctx.makeImage() }
        let w = ctx.width, h = ctx.height
        let zoneW = ScrollFrameDigest.scrollerZoneWidth(forWidth: w), x0 = w - zoneW
        var checks = [ScrollerRow](repeating: (false, nil, false, false, x0, 0), count: h)
        for r in 0..<h {
            let ay = y + r + shift
            guard alternateBody.contains(ay), ay < alt.sampler.height else { continue }
            let check = scrollerRow(frame.sampler, row: y + r, other: alt.sampler, row: ay, x0: x0, width: w)
            checks[r] = check
            if let sure = check.covered { polarity += check.brighter == sure ? 1 : -1 }
        }
        polarity = max(-64, min(64, polarity))

        // 滑块压在文字上时，整段只找一次上下两端的确定行。等距时沿用上方的判断。
        // 相同的行切断传播。两端都没有确定行时才用滑块明暗或边缘差。
        var r = 0
        while r < h {
            guard checks[r].differs, checks[r].covered == nil else { r += 1; continue }
            let start = r
            repeat { r += 1 } while r < h && checks[r].differs && checks[r].covered == nil
            let upper = start > 0 ? checks[start - 1].covered : nil
            let lower = r < h ? checks[r].covered : nil
            for row in start..<r {
                let near = row - start + 1 <= r - row ? upper ?? lower : lower ?? upper
                let check = checks[row]
                checks[row].covered = near ?? (polarity == 0 ? check.sharper : check.brighter == (polarity > 0))
            }
        }

        markEdgeButtons(frame.sampler, other: alt.sampler, start: y, shift: shift, x0: x0, primary: true, checks: &checks)
        markEdgeButtons(alt.sampler, other: frame.sampler, start: y + shift, shift: -shift, x0: x0, primary: false, checks: &checks)
        // 同一段只量一次滑块高度，也只裁一次替换图。
        r = 0
        while r < h {
            guard let replace = checks[r].covered else { r += 1; continue }
            let start = r
            repeat { r += 1 } while r < h && checks[r].covered == replace && checks[r].left == checks[start].left
            let n = r - start
            thumbHeight = max(thumbHeight, min(n, frame.sampler.height / 2))
            guard replace else { continue }
            var lo = start, hi = r
            let a = frame.sampler, b = alt.sampler
            let left = checks[start].left < x0 ? checks[start].left : repairStart(a, other: b, rows: (y + lo)..<(y + hi), shift: shift, x0: x0)
            if left < x0 {
                // 首尾保留视口中的完整按钮。步长小于按钮时，另一帧同样受遮挡，替换会把它截短。
                if y == 0 || y + h == a.height { continue }
                // 按钮旁的细线可能打断滚动条判定。只补同一轮廓连续覆盖的相邻几行。
                func crosses(_ row: Int) -> Bool {
                    let v = row + y
                    guard alternateBody.contains(v + shift) else { return false }
                    let p = samplePixel(a, x0, v)
                    return rgbDistance(p, samplePixel(b, x0, v)) <= 12 && rgbDistance(p, samplePixel(b, x0, v + shift)) > 4
                }
                while lo > max(0, start - 8), crosses(lo - 1) { lo -= 1 }
                while hi < min(h, r + 8), crosses(hi) { hi += 1 }
            }
            if let piece = alt.image.cropping(to: CGRect(x: left, y: y + lo + shift, width: w - left, height: hi - lo)) {
                ctx.draw(piece, in: CGRect(x: left, y: h - hi, width: w - left, height: hi - lo))
            }
        }
        return ctx.makeImage()
    }

    /// 检测区边界的五列里至少四列有原位笔画，且沿页面位移比较不相同。两帧相同的留白不算按钮。
    static func stationaryButton(_ a: PixelSampler, other b: PixelSampler, row y: Int, shift: Int, x0: Int) -> Bool {
        guard x0 >= 3, x0 + 2 < a.width, a.width == b.width, a.height == b.height,
              y >= 0, y < a.height else { return false }
        // 两帧在同一位置都要与旁边形成轮廓。一帧里恰好经过的文字不能把另一帧的空白变成按钮。
        let x = max(0, x0 - (a.width - x0) / 2)
        guard rgbDistance(samplePixel(a, x0, y), samplePixel(a, x, y)) > 84,
              rgbDistance(samplePixel(b, x0, y), samplePixel(b, x, y)) > 84 else { return false }
        // 页面对应行在另一帧外时，只用于否决补画，不能据此替换像素。
        let paired = (0..<b.height).contains(y + shift)
        var same = 0
        for x in (x0 - 2)...(x0 + 2) {
            let p = samplePixel(a, x, y)
            if rgbDistance(p, samplePixel(b, x, y)) <= 12, !paired || rgbDistance(p, samplePixel(b, x, y + shift)) > 24 { same += 1 }
        }
        return same >= 4
    }

    /// 按钮和滑块可在同一高度，甚至明暗相反。滑块只在最右侧，跨过检测区左边界的连续原位
    /// 笔画另行核准。两帧对称检查，既要补被挡住的正文，也要防止把另一帧的按钮拷贝过来。
    private static func markEdgeButtons(_ a: PixelSampler, other b: PixelSampler, start: Int, shift: Int, x0: Int,
                                        primary: Bool, checks: inout [ScrollerRow]) {
        guard x0 >= 3, abs(shift) >= 8 else { return }
        // 接缝有时只切到按钮末梢，向条带外各多核对八行。写入仍限于这块条带。
        let lower = max(0, -shift, start - 8), upper = min(a.height, b.height - shift, start + checks.count + 8)
        guard lower < upper else { return }
        var lo = -1, end = 0, hits = 0
        func flush() {
            defer { lo = -1; hits = 0 }
            guard hits >= 6, end - lo <= min(abs(shift), a.height / 4) else { return }
            let left = repairStart(a, other: b, rows: lo..<end, shift: shift, x0: x0)
            guard left <= x0 - 2 else { return }
            let band = (lo - start - 4)..<(end - start + 4)
            for i in band.clamped(to: checks.indices) where checks[i].differs && hits > checks[i].support {
                checks[i].covered = primary
                checks[i].left = left; checks[i].support = hits
            }
        }
        for i in lower..<upper {
            if checks.indices.contains(i - start), !checks[i - start].differs { continue }
            if lo >= 0, i - end > 5 { flush() }
            if stationaryButton(a, other: b, row: i, shift: shift, x0: x0) {
                if lo < 0 { lo = i }
                end = i + 1; hits += 1
            }
        }
        flush()
    }

    /// 贴边按钮可能横跨滚动条检测区。只沿原位相同、按页面位移却不同的连续像素向内延伸，
    /// 遇到干净列即止。与正文冲突，或再查一个滚动条宽度仍看不到边界时，保留原范围。
    private static func repairStart(_ a: PixelSampler, other b: PixelSampler, rows: Range<Int>, shift: Int, x0: Int) -> Int {
        guard rows.upperBound <= b.height, rows.count <= a.height / 4 else { return x0 }
        for x in stride(from: x0, through: max(0, x0 - (a.width - x0)), by: -1) {
            var stationary = 0, conflict = 0, previous = -1
            for y in rows {
                let p = samplePixel(a, x, y)
                guard rgbDistance(p, samplePixel(b, x, y + shift)) > 4 else { continue }
                if rgbDistance(p, samplePixel(b, x, y)) <= 12 { stationary += 1 }
                else {
                    guard conflict == 0 || y == previous + 1 else { return x0 }
                    previous = y
                    conflict += 1
                }
            }
            // 阴影下的细线或圆角会透出至多两行连续变化。没有固定像素的相邻列
            // 留给正文，不能因那一列上单独一行不同就放弃已核准的整块按钮。
            if stationary == 0 && conflict <= 1 { return min(x0, x + 1) }
            if conflict > 2 || conflict * 8 > stationary { return x0 }
        }
        return x0
    }

    /// 只记判定结果。整行的边缘和色差计数在采样结束后就能释放。
    private typealias ScrollerRow = (differs: Bool, covered: Bool?, brighter: Bool, sharper: Bool, left: Int, support: Int)

    private static func scrollerRow(_ a: PixelSampler, row ay: Int, other b: PixelSampler, row by: Int,
                                    x0: Int, width: Int) -> ScrollerRow {
        var pa = samplePixel(a, max(0, x0 - 2), ay), pb = samplePixel(b, max(0, x0 - 2), by)
        var differs = false, edgesA = 0, edgesB = 0, brighter = 0
        for x in x0..<width {
            let qa = samplePixel(a, x, ay), qb = samplePixel(b, x, by)
            let d = (qa.0 - qb.0) + (qa.1 - qb.1) + (qa.2 - qb.2)
            if rgbDistance(qa, qb) > 12 { differs = true; brighter += d }
            edgesA += rgbDistance(qa, pa)
            edgesB += rgbDistance(qb, pb)
            pa = qa; pb = qb
        }
        // 一份是纯底色，另一份多出两条明显的边时能确定谁盖着滑块。
        let covered: Bool?
        if !differs { covered = nil }
        else if edgesB <= 24, edgesA > edgesB + 48 { covered = true }
        else if edgesA <= 24, edgesB > edgesA + 48 { covered = false }
        else { covered = nil }
        return (differs, covered, brighter > 0, edgesB + 24 < edgesA, x0, 0)
    }
}
