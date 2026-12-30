import CoreGraphics
import CoreText
import Foundation
import MSnipCore

// 长截图回归：先画出整页文档，再按触控板、快速甩动等滚动轨迹切成视口帧，拼接结果须与整页逐像素一致。
// 「文字」用 2px 细笔画模拟，错开 1px 就对不上，与真实文字一样考验奇数位移。

private extension EffectRaster {
    /// 以相同的逻辑尺寸复测 2× 画面。关闭插值，保留原色笔画像素。
    func doubled() -> EffectRaster {
        EffectRaster(width: width * 2, height: height * 2, background: CGColor(gray: 1, alpha: 1)) { ctx in
            ctx.interpolationQuality = .none
            ctx.scaleBy(x: 1, y: -1); ctx.translateBy(x: 0, y: CGFloat(-2 * height))
            ctx.draw(image(), in: CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
        }
    }

    func copyRows(_ rows: Range<Int>, into out: inout [UInt8], at y: Int) {
        let rowBytes = width * 4
        out.replaceSubrange((y * rowBytes)..<((y + rows.count) * rowBytes),
                            with: px[(rows.lowerBound * rowBytes)..<(rows.upperBound * rowBytes)])
    }
}

/// 视口：整页正文按偏移滚动，可带固定顶栏 / 底栏，滚动时右缘可叠一个半透明滚动条滑块
private struct ScrollTestViewport {
    let page: EffectRaster
    let height: Int
    var topBar: EffectRaster?
    var bottomBar: EffectRaster?
    /// 固定在视口左侧（或右侧）、不随正文滚动的侧栏，只盖住正文区；可带随滚动下移的「当前章节」高亮（GitHub 目录栏）
    var sidePanel: EffectRaster?
    var sidePanelOnRight = false
    var sidePanelHighlight = false
    /// 侧栏所在容器在页面里的底边：滚到侧栏底边碰到它之后，侧栏被下面全宽的页脚顶着往上走
    var sidePanelEnd: Int?
    /// 侧栏顶边在页面里的位置：上面是全宽的页头，滚过页头之前侧栏跟着正文走，之后才吸顶
    var sidePanelStart: Int?
    var width: Int { page.width }
    var topH: Int { topBar?.height ?? 0 }
    var bottomH: Int { bottomBar?.height ?? 0 }
    var contentH: Int { height - topH - bottomH }
    var maxOffset: Int { page.height - contentH }
    /// 右缘滚动条区域宽度，与拼接器一致（320px 宽时为 17px）
    static func zoneWidth(_ w: Int) -> Int { min(max(10, w / 18), 42) }

    func frame(_ offset: Int, scrollerVisible: Bool = false) -> CGImage {
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        page.copyRows(offset..<(offset + contentH), into: &buf, at: topH)
        let pushed = sidePanelEnd.map { max(0, offset - ($0 - contentH)) } ?? 0
        let below = sidePanelStart.map { max(0, $0 - offset) } ?? 0
        if pushed < contentH - below {
            drawSidePanel(into: &buf, rowWidth: width, at: topH + below, rows: pushed..<(contentH - below), offset: offset)
        }
        if let topBar { topBar.copyRows(0..<topH, into: &buf, at: 0) }
        if let bottomBar { bottomBar.copyRows(0..<bottomH, into: &buf, at: height - bottomH) }
        if scrollerVisible {
            // 浮层滑块：右缘 6px 宽，按 55% 混向中灰，位置随滚动进度下移
            let thumbH = max(24, contentH * contentH / page.height)
            let top = topH + (contentH - thumbH) * offset / max(1, maxOffset)
            for y in top..<(top + thumbH) {
                for x in (width - 9)..<(width - 3) {
                    let i = (y * width + x) * 4
                    for c in 0..<3 { buf[i + c] = UInt8((Int(buf[i + c]) * 45 + 110 * 55) / 100) }
                }
            }
        }
        return EffectRaster(width: width, height: height, px: buf).image()
    }

    /// 侧栏盖在 buf 第 y 行起的这些行上（侧栏自己的第 rows 行），高亮按滚动位置下移
    func drawSidePanel(into buf: inout [UInt8], rowWidth: Int, at y: Int, rows: Range<Int>, offset: Int) {
        guard let panel = sidePanel else { return }
        let x0 = sidePanelOnRight ? rowWidth - panel.width : 0, pw = panel.width * 4
        let lit = sidePanelHighlight ? 20 + (offset / 150 % 8) * 18 : -100
        for r in rows {
            let dst = ((y + r - rows.lowerBound) * rowWidth + x0) * 4
            buf.replaceSubrange(dst..<(dst + pw), with: panel.px[(r * pw)..<((r + 1) * pw)])
            if r >= lit && r < lit + 12 {
                for x in 2..<5 { let i = dst + x * 4; buf[i] = 30; buf[i + 1] = 110; buf[i + 2] = 230 }
            }
        }
    }

    /// 标准答案覆盖所有滚动像素和完整的顶底栏。固定侧栏在下面按实际覆盖范围排除。
    func expected(from start: Int = 0, reachedOffset: Int) -> (pixels: [UInt8], height: Int) {
        let bodyH = reachedOffset - start + contentH, h = topH + bodyH + bottomH
        var buf = [UInt8](repeating: 0, count: width * h * 4)
        page.copyRows(start..<(start + bodyH), into: &buf, at: topH)
        if let topBar { topBar.copyRows(0..<topH, into: &buf, at: 0) }
        if let bottomBar { bottomBar.copyRows(0..<bottomH, into: &buf, at: h - bottomH) }
        return (buf, h)
    }
}

/// 逐帧喂给双向页面画布拼接器，分别返回正文与右缘滚动条区域里和标准答案不一致的行数；高度不同时都为 -1。
/// 长图覆盖滚到过的最上方到最下方
private func stitchMismatchRows(_ vp: ScrollTestViewport, offsets: [Int], scroller: Bool = false,
                                pauses: Set<Int> = []) -> (body: Int, zone: Int) {
    let both = BidirectionalScrollStitcher()
    for (i, offset) in offsets.enumerated() {
        let settled = i < 2 || i >= offsets.count - 3 || pauses.contains(i)   // 开始前、中途停顿和停住后滚动条已淡出
        let frame = vp.frame(offset, scrollerVisible: scroller && !settled)
        _ = both.ingest(frame: frame)
    }
    let from = offsets.min() ?? 0
    let expected = vp.expected(from: from, reachedOffset: offsets.max() ?? 0)
    guard let out = both.finishAndRender(), out.width == vp.width, out.height == expected.height else { return (-1, -1) }
    let w = vp.width, rowBytes = w * 4, zoneBytes = (w - ScrollTestViewport.zoneWidth(w)) * 4
    let actual = EffectRaster(out).px
    var body = 0, zone = 0
    for y in 0..<out.height {
        let row = y * rowBytes, pageY = from + y - vp.topH
        let covered = (vp.topH..<(out.height - vp.bottomH)).contains(y)
            && pageY >= (vp.sidePanelStart ?? 0) && pageY < (vp.sidePanelEnd ?? vp.page.height)
        let fixed = covered ? (vp.sidePanel?.width ?? 0) * 4 : 0
        let start = row + (vp.sidePanelOnRight ? 0 : fixed)
        let end = row + rowBytes - (vp.sidePanelOnRight ? fixed : 0)
        let split = min(end, max(start, row + zoneBytes))
        if !actual[start..<split].sameBytes(as: expected.pixels[start..<split]) { body += 1 }
        if !actual[split..<end].sameBytes(as: expected.pixels[split..<end]) { zone += 1 }
    }
    return (body, zone)
}

/// 只隔着一片空白、没有任何一帧同时看到两边时，空白的确切长度无从得知。此时要求：从上往下、从下往上对齐后
/// 两头都逐像素一致，中间对不上的部分全是空白，总高度相差不超过 maxGap 行（不能重复或丢掉内容）
private func stitchAllowingBlankGap(_ vp: ScrollTestViewport, offsets: [Int], maxGap: Int) -> String? {
    let both = BidirectionalScrollStitcher()
    for offset in offsets { _ = both.ingest(frame: vp.frame(offset)) }
    let expected = vp.expected(from: offsets.min()!, reachedOffset: offsets.max()!)
    guard let out = both.finishAndRender(), out.width == vp.width else { return "没有输出" }
    if abs(out.height - expected.height) > maxGap { return "高度相差 \(out.height - expected.height) 行" }
    let rowBytes = vp.width * 4, actual = EffectRaster(out).px
    let (short, long) = out.height < expected.height ? (actual, expected.pixels) : (expected.pixels, actual)
    let diff = long.count - short.count
    var offset = 0
    while offset < short.count {
        let row = offset..<(offset + rowBytes)
        if !short[row].sameBytes(as: long[row]) { break }
        offset += rowBytes
    }
    // 只能在较长的图里删掉全白行。删完后连右缘和固定栏也必须逐像素相同。
    guard long[offset..<(offset + diff)].allSatisfy({ $0 == 255 }),
          short[offset...].sameBytes(as: long[(offset + diff)...]) else { return "第 \(offset / rowBytes) 行起有正文或栏边不符" }
    return nil
}

private func describe(_ r: (body: Int, zone: Int)) -> String {
    r.body < 0 ? "高度与标准答案不同" : "正文不一致 \(r.body) 行，右缘不一致 \(r.zone) 行"
}

private let lightBar = EffectRaster(width: 320, height: 30, background: CGColor(gray: 0.95, alpha: 1)) { ctx in
    effectTextLine(ctx, x: 14, y: 10, chars: 9, seed: 901, color: CGColor(gray: 0.15, alpha: 1))
    ctx.setFillColor(CGColor(gray: 0.78, alpha: 1)); ctx.fill(CGRect(x: 0, y: 28, width: 320, height: 2))
}
private let darkBar = EffectRaster(width: 320, height: 24, background: CGColor(srgbRed: 0.18, green: 0.18, blue: 0.19, alpha: 1)) { ctx in
    effectTextLine(ctx, x: 14, y: 7, chars: 12, seed: 902, color: CGColor(gray: 0.8, alpha: 1))
}

/// 设置列表：每 8 组完全重复，只有分组标题旁一个落在行特征采样缝隙里的小标记不同。
/// 往下滚出的新内容与很早的一屏几乎一模一样，不能被当成回看而停止拼接
private func testRepeatingSettingsList() {
    let rowH = 30, groupRows = 4, groupH = 24 + groupRows * rowH, groups = 10
    let page = EffectRaster(width: 320, height: groups * groupH + 20, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        for g in 0..<groups {
            let top = g * groupH
            effectTextLine(ctx, x: 14, y: top + 8, chars: 4, seed: 7, color: CGColor(gray: 0.45, alpha: 1))
            // 区分各组的唯一标记：x = 7…9 正好落在两个采样列 6 与 11 之间
            ctx.setFillColor(CGColor(gray: 0.3, alpha: 1)); ctx.fill(CGRect(x: 7, y: top + 8 + g % 5 * 2, width: 3, height: 2))
            for k in 0..<groupRows {
                let y = top + 24 + k * rowH
                ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 4, y: y, width: 300, height: rowH - 2))
                effectTextLine(ctx, x: 16, y: y + 9, chars: 8, seed: (g + k) % 8, color: CGColor(gray: 0.12, alpha: 1))
                let on = (g * 3 + k) % 4 != 0
                ctx.setFillColor(on ? CGColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1) : CGColor(gray: 0.8, alpha: 1))
                ctx.fill(CGRect(x: 262, y: y + 8, width: 26, height: 12))
            }
        }
    }
    let vp = ScrollTestViewport(page: page, height: 240, topBar: lightBar)
    let offsets = effectTrackpad(maxOffset: vp.maxOffset, speeds: [57, 71, 63, 81], decay: 0.78)
    let r = stitchMismatchRows(vp, offsets: offsets)
    check(r.body == 0 && r.zone == 0, "重复的设置列表应完整拼到底且逐像素一致：\(describe(r))")
}

/// 留白多的页面加固定栏：重叠区大多是空白，空白对空白的位移不能当作证据；奇数位移和快速甩动都不能重复拼接。
/// 行距小于两帧的重叠高度，重叠区里始终至少有一行字（整片空白时无从判断滚了多远）
private func sparsePage(gap: (Int) -> Int) -> EffectRaster {
    var lines: [Int] = [], y = 60
    while y < 1400 { lines.append(y); y += gap(lines.count) }
    return EffectRaster(width: 320, height: 1500, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, ly) in lines.enumerated() {
            effectTextLine(ctx, x: 20 + i * 13 % 50, y: ly, chars: 14 + i * 5 % 12, seed: 300 + i, color: CGColor(gray: 0.2, alpha: 1))
        }
    }
}

private func testSparsePageWithBars() {
    let gentle = ScrollTestViewport(page: sparsePage { 80 + $0 * 67 % 90 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let slow = stitchMismatchRows(gentle, offsets: effectTrackpad(maxOffset: gentle.maxOffset, speeds: [41, 53, 37, 47], decay: 0.8))
    check(slow.body == 0 && slow.zone == 0, "留白页轻扫应逐像素一致：\(describe(slow))")
    let flicked = ScrollTestViewport(page: sparsePage { 36 + $0 * 23 % 35 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let fast = stitchMismatchRows(flicked, offsets: effectTrackpad(maxOffset: flicked.maxOffset, speeds: [97, 111, 83], decay: 0.75))
    check(fast.body == 0 && fast.zone == 0, "留白页快速甩动应逐像素一致：\(describe(fast))")
}

/// 深色聊天正文贴着浅色顶栏：行特征经过平滑，栏边那一行容易被漏算进正文，位移就会偏 1px
private func testDarkChatUnderLightBar() {
    let top = EffectRaster(width: 320, height: 44, background: CGColor(gray: 0.95, alpha: 1)) { ctx in
        effectTextLine(ctx, x: 14, y: 17, chars: 9, seed: 901, color: CGColor(gray: 0.15, alpha: 1))
        ctx.setFillColor(CGColor(gray: 0.78, alpha: 1)); ctx.fill(CGRect(x: 0, y: 42, width: 320, height: 2))
    }
    let bottom = EffectRaster(width: 320, height: 32, background: CGColor(srgbRed: 0.18, green: 0.18, blue: 0.19, alpha: 1)) { ctx in
        effectTextLine(ctx, x: 14, y: 11, chars: 12, seed: 902, color: CGColor(gray: 0.8, alpha: 1))
    }
    let page = EffectRaster(width: 320, height: 1500, background: CGColor(srgbRed: 0.13, green: 0.13, blue: 0.13, alpha: 1)) { ctx in
        var y = 12, i = 0
        while y < 1460 {
            let mine = i % 2 == 1, chars = 3 + i * 7 % 22, w = chars * 9 + 20
            let x = mine ? 300 - w : 16
            ctx.setFillColor(mine ? CGColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1) : CGColor(gray: 0.19, alpha: 1))
            ctx.fill(CGRect(x: x, y: y, width: w, height: 30))
            effectTextLine(ctx, x: x + 10, y: y + 10, chars: chars, seed: 500 + i, color: CGColor(gray: 0.93, alpha: 1))
            y += 42 + i * 11 % 20; i += 1
        }
    }
    let vp = ScrollTestViewport(page: page, height: 360, topBar: top, bottomBar: bottom)
    let r = stitchMismatchRows(vp, offsets: effectTrackpad(maxOffset: vp.maxOffset, speeds: [37, 51, 43], decay: 0.85))
    check(r.body == 0 && r.zone == 0, "深色聊天贴浅色顶栏应逐像素一致：\(describe(r))")
}

/// 滚动时出现的浮层滚动条滑块不能被拼进长图；文字写到右边缘、压在滑块下面的行也要换成干净的那一份
private func testOverlayScrollerRemoved() {
    let page = EffectRaster(width: 320, height: 1300, background: CGColor(gray: 0.99, alpha: 1)) { ctx in
        for (i, y) in stride(from: 14, to: 1280, by: 22).enumerated() {
            let chars = i % 4 == 0 ? 36 : 10 + i * 7 % 22   // 每 4 行有一行一直写到右边缘
            effectTextLine(ctx, x: 12, y: y, chars: chars, seed: 700 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }
    let vp = ScrollTestViewport(page: page, height: 240, topBar: lightBar)
    let offsets = effectTrackpad(maxOffset: vp.maxOffset, speeds: [51, 64, 58], decay: 0.8)
    let r = stitchMismatchRows(vp, offsets: offsets, scroller: true)
    check(r.body == 0, "带滚动条时正文仍应逐像素一致：\(describe(r))")
    // 两帧的滑块恰好盖住同一行时没有干净的那一份，允许零星几行；不处理时这里会残留几百行
    check(r.zone >= 0 && r.zone <= 4, "长图里不应残留滚动条滑块：\(describe(r))")
}

/// 1x 屏上的终端输出：深色底、18px 行高，夹着整行浅色底的代码改动块、只有两个字的短行和成段空行；
/// 后半段原样重复了前面的一段输出（终端里常见），与末端「对上」的远处内容不能当成新内容
private func terminalPage() -> EffectRaster {
    let w = 480, lineH = 18
    let text = CGColor(gray: 0.85, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let removed = CGColor(srgbRed: 1, green: 0.86, blue: 0.87, alpha: 1), added = CGColor(srgbRed: 0.86, green: 0.93, blue: 1, alpha: 1)
    // 每段：种类（0 空行，1 正文，2 短行，3 删除块，4 新增块）、行数与字形种子
    var script: [(kind: Int, lines: Int, seed: Int)] = []
    for i in 0..<10 {
        script.append((1, 1 + i % 3, i))
        script.append((0, 2 + i * 7 % 5, 0))
        if i % 3 == 0 { script += [(2, 1, i), (0, 3 + i % 4, 0)] }
        if i % 2 == 1 { script += [(3, 1 + i % 3, i), (4, 2 + i % 4, i), (0, 2, 0)] }
    }
    script += script[4..<18]
    let rows = script.reduce(0) { $0 + $1.lines }
    return EffectRaster(width: w, height: rows * lineH + 40, background: CGColor(srgbRed: 0.157, green: 0.173, blue: 0.2, alpha: 1)) { ctx in
        var y = 20
        for part in script {
            for k in 0..<part.lines {
                switch part.kind {
                case 1: effectTextLine(ctx, x: 4, y: y + 4, chars: 18 + (part.seed * 7 + k * 11) % 30, seed: part.seed * 10 + k, color: text)
                case 2: effectTextLine(ctx, x: 4, y: y + 4, chars: 2, seed: part.seed, color: text)   // 落在同一个采样分区里
                case 3, 4:
                    ctx.setFillColor(part.kind == 3 ? removed : added); ctx.fill(CGRect(x: 0, y: y, width: w, height: lineH))
                    effectTextLine(ctx, x: 30, y: y + 4, chars: 10 + (part.seed * 5 + k * 3) % 35, seed: part.seed * 10 + k + part.kind, color: ink)
                default: break
                }
                y += lineH
            }
        }
    }
}

/// 从 from 惯性滑到 to（可以往上），每次轻扫的初速依次取自 speeds、逐帧衰减，扫完停一帧
private func glide(from: Int, to: Int, speeds: [Double], decay: Double) -> [Int] {
    var out: [Int] = [], pos = Double(from), i = 0
    let dir: Double = to >= from ? 1 : -1
    while (Double(to) - pos) * dir > 0.5 {
        var v = speeds[i % speeds.count]
        i += 1
        while v > 1.2, (Double(to) - pos) * dir > 0.5 {
            pos = dir > 0 ? min(Double(to), pos + v) : max(Double(to), pos - v); v *= decay
            out.append(Int(pos.rounded()))
        }
        out.append(Int(pos.rounded()))
    }
    return out
}

/// 终端长截图：短行不能被当成固定栏里闪烁的光标；从中间开始截图、中途往上滚过开始位置再滚回来，
/// 开始位置之前的内容不能被倒着接到末尾，长图须与从开始位置往下的整页逐像素一致
private func testTerminalOutput() {
    let vp = ScrollTestViewport(page: terminalPage(), height: 274)
    let down = stitchMismatchRows(vp, offsets: effectTrackpad(maxOffset: vp.maxOffset, speeds: [103, 133, 82, 118], decay: 0.9))
    check(down.body == 0 && down.zone == 0, "终端输出往下滚应逐像素一致：\(describe(down))")
    let start = 1000
    var offsets = [start, start] + glide(from: start, to: start + 300, speeds: [61, 83], decay: 0.9)
    offsets += glide(from: offsets.last!, to: start - 800, speeds: [97, 131, 88], decay: 0.9)
    offsets += glide(from: offsets.last!, to: vp.maxOffset, speeds: [87, 113, 71], decay: 0.9) + [vp.maxOffset, vp.maxOffset]
    let back = stitchMismatchRows(vp, offsets: offsets)
    check(back.body == 0 && back.zone == 0, "往上滚过开始位置再滚回来，长图应与开始位置以下的整页逐像素一致：\(describe(back))")
}

/// 双向长截图：从中间开始，往上滚过开始位置的内容接在开头，再往下滚的内容接在末尾；
/// 固定顶栏只在最上面出现一次，长图须与滚到过的整段页面逐像素一致
private func testBidirectionalCapture() {
    let bars = ScrollTestViewport(page: sparsePage { 80 + $0 * 67 % 90 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let mid = bars.maxOffset / 2
    var offsets = [mid, mid] + glide(from: mid, to: 0, speeds: [37, 43, 31], decay: 0.8) + [0, 0]
    offsets += glide(from: 0, to: bars.maxOffset, speeds: [47, 59, 43], decay: 0.8) + [bars.maxOffset, bars.maxOffset]
    let r1 = stitchMismatchRows(bars, offsets: offsets)
    check(r1.body == 0 && r1.zone == 0, "带固定栏的页面从中间往上再往下，长图应与整页逐像素一致：\(describe(r1))")

    let term = ScrollTestViewport(page: terminalPage(), height: 274)
    var t = [1000, 1000] + glide(from: 1000, to: 200, speeds: [61, 83, 71], decay: 0.9)
    t += glide(from: t.last!, to: term.maxOffset, speeds: [87, 113, 71], decay: 0.9) + [term.maxOffset, term.maxOffset]
    let r2 = stitchMismatchRows(term, offsets: t)
    check(r2.body == 0 && r2.zone == 0, "终端输出往上滚过开始位置的内容应接在开头，长图逐像素一致：\(describe(r2))")

    let chat = ScrollTestViewport(page: sparsePage { 36 + $0 * 23 % 35 }, height: 240, topBar: lightBar, bottomBar: darkBar)
    let up = [chat.maxOffset, chat.maxOffset] + glide(from: chat.maxOffset, to: 0, speeds: [57, 69, 45], decay: 0.82) + [0, 0, 0]
    let r3 = stitchMismatchRows(chat, offsets: up)
    check(r3.body == 0 && r3.zone == 0, "从页面底部只往上滚，长图应与整页逐像素一致：\(describe(r3))")

    let scrolled = ScrollTestViewport(page: EffectRaster(width: 320, height: 1300, background: CGColor(gray: 0.99, alpha: 1)) { ctx in
        for (i, y) in stride(from: 14, to: 1280, by: 22).enumerated() {
            effectTextLine(ctx, x: 12, y: y, chars: i % 4 == 0 ? 36 : 10 + i * 7 % 22, seed: 700 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }, height: 240, topBar: lightBar)
    // 最顶上几行只在滚到顶时看得见，那时滑块也在顶上；在顶上停一下滑块淡出，开头才是干净的（往下滚到底同理）
    let m = scrolled.maxOffset / 2
    var s = [m, m] + glide(from: m, to: 0, speeds: [51, 64], decay: 0.8)
    let pause = Set(s.count..<(s.count + 3))
    s += [0, 0, 0]
    s += glide(from: 0, to: scrolled.maxOffset, speeds: [58, 51, 64], decay: 0.8) + [scrolled.maxOffset, scrolled.maxOffset, scrolled.maxOffset]
    let r4 = stitchMismatchRows(scrolled, offsets: s, scroller: true, pauses: pause)
    check(r4.body == 0 && r4.zone >= 0 && r4.zone <= 4, "双向拼接时浮层滚动条也不应残留：\(describe(r4))")

    // 单向内容（只往下）用双向拼接器时结果不变
    let down = stitchMismatchRows(bars, offsets: effectTrackpad(maxOffset: bars.maxOffset, speeds: [41, 53, 37, 47], decay: 0.8))
    check(down.body == 0 && down.zone == 0, "只往下滚时双向拼接器应与单向结果一致：\(describe(down))")
}

/// 整张位图上下翻转：往上滚原页等于往下滚翻转后的页（固定顶栏、底栏对调）
private func mirrored(_ r: EffectRaster) -> EffectRaster {
    var out = r
    let rb = r.width * 4
    for y in 0..<r.height {
        out.px.replaceSubrange((y * rb)..<((y + 1) * rb), with: r.px[((r.height - 1 - y) * rb)..<((r.height - y) * rb)])
    }
    return out
}

/// 留白很多的页面上一帧滚过约四分之一屏：重叠区里只剩一两行字，不能跟丢后把同一段内容再拼一遍
private func testSparsePageFastStep() {
    let page = sparsePage { 80 + $0 * 67 % 90 }
    let bars = ScrollTestViewport(page: page, height: 240, topBar: lightBar, bottomBar: darkBar)
    let mid = bars.maxOffset / 2
    let back = glide(from: 0, to: bars.maxOffset, speeds: [47, 59, 43], decay: 0.8) + [bars.maxOffset, bars.maxOffset]
    // 同一页往下滚。改变甩动速度后，重叠区可能只剩几行字，或完全落在同一片留白里。
    // 后续帧足以确认滚动时，单程就要保住后面的正文，不能依赖用户折返。
    let flipped = ScrollTestViewport(page: mirrored(page), height: 240, topBar: mirrored(darkBar), bottomBar: mirrored(lightBar))
    let retina = ScrollTestViewport(page: flipped.page.doubled(), height: 480, topBar: flipped.topBar?.doubled(), bottomBar: flipped.bottomBar?.doubled())
    for speed in [0.95, 1.0, 1.02, 1.03, 1.05, 1.07, 1.08, 1.27, 1.72, 1.94, 1.98, 2.0] {
        let steps = glide(from: mid, to: 0, speeds: [41, 53, 37].map { $0 * speed }, decay: 0.8)
        let up = [mid, mid] + steps + [0, 0]
        if speed == 1.02 || speed == 1.03 {
            // 两种速度分别要删一行、补三行。撤回越过起点的那一步，两端和中间条带都要复原。
            let st = BidirectionalScrollStitcher(undoByteBudget: 0)
            for y in up + back.prefix(while: { $0 < mid }) { _ = st.ingest(frame: bars.frame(y)) }
            let before = st.renderFinalImage()
            let crossing = back.first { $0 > mid }!
            _ = st.ingest(frame: bars.frame(crossing))
            check(st.totalHeightPx == crossing + bars.height, "折返要按实测距离校正留白")
            check(st.undoLastAppend() && equalPixels(st.finishAndRender(), before), "撤回校正时应恢复原图")
        }
        for roundTrip in [false, true] {
            let offsets = roundTrip ? up + back : up
            // 折返时重新拍到了留白两侧的文字，空白也要回到原来的长度。
            let tolerance = roundTrip ? 0 : 3
            let a = stitchAllowingBlankGap(bars, offsets: offsets, maxGap: tolerance)
            let down = offsets.map { flipped.maxOffset - $0 }
            let b = stitchAllowingBlankGap(flipped, offsets: down, maxGap: tolerance)
            if [1.0, 1.03, 1.08, 1.94].contains(speed) {
                let result = stitchAllowingBlankGap(retina, offsets: down.map { 2 * $0 }, maxGap: 2 * tolerance)
                check(result == nil, "2× 留白页速度 \(speed)，折返 \(roundTrip)，\(result ?? "")")
            }
            check(a == nil && b == nil, "留白页应保住每行文字，速度 \(speed)，折返 \(roundTrip)，上 \(a ?? "正常")，下 \(b ?? "正常")")
        }
    }
    testSparseRecovery(flipped)
}

/// 856 到 909 的两个视口只有同色留白重叠。接下来的文字移动两次才足以确认续接。
private func testSparseRecovery(_ page: ScrollTestViewport) {
    // 先后测得 91、58 像素，两帧之间只有白底。接缝处的文字刚好贴着白底，不能平白多一行。
    let through = stitchAllowingBlankGap(page, offsets: [829, 865, 894, 950, 1005, 1096, 1169, 1227], maxGap: 0)
    check(through == nil, "笔画边上的空白要按原像素计算，\(through ?? "")")
    for axis in ScrollStitchAxis.allCases {
        func orient(_ image: CGImage) -> CGImage {
            axis == .vertical ? image : ImageTransform.rotateCounterClockwise90(image)!
        }
        for obstructed in [false, true] {
            let st = ScrollContextStitcher()
            st.reset(axis: axis)
            func send(_ y: Int) { _ = st.ingest(frame: orient(page.frame(y))) }
            for y in [740, 770, 810, 856] { send(y) }
            let before = st.totalHeightPx
            check(before == 356, "跨越留白前应锁定到最后一行文字")
            if obstructed {
                var changed = page.page
                changed.px[((909 + 63) * page.width + 3) * 4] = 0
                let other = ScrollTestViewport(page: changed, height: page.height, topBar: page.topBar, bottomBar: page.bottomBar)
                _ = st.ingest(frame: orient(other.frame(909)))
            } else {
                send(909); send(909)
            }
            send(952)
            check(st.totalHeightPx == before, "重复帧不能代替下一次实测位移")
            send(986)
            if !obstructed {
                check(st.undoLastAppend() && st.undoLastAppend() && st.totalHeightPx == before, "两步回补应能撤回到原端点")
                send(909); send(952); send(986)
            }
            let end = obstructed ? 856 : 986
            let expected = page.expected(from: 740, reachedOffset: end)
            let result = orient(EffectRaster(width: page.width, height: expected.height, px: expected.pixels).image())
            check(equalPixels(st.finishAndRender(), result),
                  "单像素冲突必须拒绝，完整留白应保住后面的文字，\(axis)，遮挡 \(obstructed)")
        }
        let reverse = ScrollContextStitcher()
        reverse.reset(axis: axis)
        for y in [740, 770, 810, 856, 909, 905, 901] { _ = reverse.ingest(frame: orient(page.frame(y))) }
        check(reverse.totalHeightPx == 356, "留白后的位移与前一步相反时不能推断间距")
    }
}

/// 文本编辑里 1× 的编号校验表：行高相同，多数文字相同，唯有编号、颜色和校验码不同。
private func testNumberedTextSheet() {
    let page = EffectRaster(width: 284, height: 159 * 17, background: CGColor(gray: 0.12, alpha: 1)) { ctx in
        let colors = ["Indigo", "Quartz", "Jade", "Cobalt", "Amber"]
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 14, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ]
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for i in 1...159 {
            let text = String(format: "Line %03d - %@ - marker %05d", i, colors[(i - 1) % colors.count], i * 3817 % 10000)
            ctx.textPosition = CGPoint(x: 2, y: (i - 1) * 17 + 13)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes)), ctx)
        }
    }
    let vp = ScrollTestViewport(page: page, height: 436)
    let down = [0, 82, 164, 246, 350, 451]
    let fullPage = down + Array(stride(from: 550, to: vp.maxOffset, by: 99)) + [vp.maxOffset]
    let result = stitchMismatchRows(vp, offsets: fullPage)
    check(result.body == 0 && result.zone == 0, "编号文档只向下滚时第 001 至 159 行必须逐像素连续：\(describe(result))")
    let up = down.map { 800 - $0 }
    let turn = stitchMismatchRows(vp, offsets: up + up.dropLast().reversed() + down.map { 800 + $0 })
    check(turn.body == 0 && turn.zone == 0, "编号文档折返越过起点时，页首与页尾都只能拼一次：\(describe(turn))")
    let fastUp = stitchMismatchRows(vp, offsets: [900, 654, 408, 654, 900, 1146])
    check(fastUp.body == 0 && fastUp.zone == 0, "从起点一帧上滚超过半屏的编号文档也要认对方向：\(describe(fastUp))")
    for step in [200, 260, 300] {
        let offsets = [0, step, -step, -2 * step, -step, step].map { 1000 + $0 }
        let jump = stitchMismatchRows(vp, offsets: offsets)
        check(jump.body == 0 && jump.zone == 0, "编号文档快速折返（步长 \(step) px）应在起点换边，回到已截视口不能多拼：\(describe(jump))")
    }
}

/// 侧栏：浅灰底、右缘一条分隔线、一列目录文字；第 0 行是空白行
private func sidePanelRaster(height: Int, divider atRight: Bool) -> EffectRaster {
    EffectRaster(width: 92, height: height, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        ctx.setFillColor(CGColor(gray: 0.72, alpha: 1)); ctx.fill(CGRect(x: atRight ? 90 : 0, y: 0, width: 2, height: height))
        for (i, y) in stride(from: 12, to: height - 14, by: 18).enumerated() {
            effectTextLine(ctx, x: atRight ? 8 : 12, y: y, chars: 7 + i % 2, seed: 700 + i, color: CGColor(gray: 0.25, alpha: 1))
        }
    }
}

/// 固定目录、高亮和按钮不能干扰正文的定位与拼接。
private func testFixedSidePanel() {
    let leftPage = EffectRaster(width: 320, height: 1500, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 16, to: 1480, by: 21).enumerated() {
            effectTextLine(ctx, x: 106, y: y, chars: 8 + i * 7 % 13, seed: 1200 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    for (name, highlight, bars) in [("固定左侧目录栏", false, false), ("目录高亮随滚动下移", true, false), ("带顶栏和底栏的左侧目录栏", true, true)] {
        var vp = ScrollTestViewport(page: leftPage, height: 260, topBar: bars ? lightBar : nil, bottomBar: bars ? darkBar : nil)
        vp.sidePanel = sidePanelRaster(height: vp.contentH, divider: true); vp.sidePanelHighlight = highlight
        let r = stitchMismatchRows(vp, offsets: effectTrackpad(maxOffset: vp.maxOffset, speeds: [43, 57, 39], decay: 0.82))
        check(r.body == 0 && r.zone == 0, "\(name)：滚动内容逐像素一致：\(describe(r))")
    }
    // 文档站右侧的「本页目录」一直贴到窗口右缘
    let rightPage = EffectRaster(width: 320, height: 1500, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 16, to: 1480, by: 21).enumerated() {
            effectTextLine(ctx, x: 14, y: y, chars: 8 + i * 7 % 13, seed: 1400 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    var vp = ScrollTestViewport(page: rightPage, height: 260)
    vp.sidePanel = sidePanelRaster(height: vp.contentH, divider: false); vp.sidePanelOnRight = true
    let r = stitchMismatchRows(vp, offsets: effectTrackpad(maxOffset: vp.maxOffset, speeds: [47, 61, 41], decay: 0.8))
    check(r.body == 0 && r.zone == 0, "固定右侧目录栏：滚动内容逐像素一致：\(describe(r))")

    // 双向长截图从页面中间开始，先滚到页顶，再向下越过起点。
    var both = ScrollTestViewport(page: leftPage, height: 260, topBar: lightBar, bottomBar: darkBar)
    both.sidePanel = sidePanelRaster(height: both.contentH, divider: true); both.sidePanelHighlight = true
    let mid = both.maxOffset / 2
    var offsets = [mid, mid] + glide(from: mid, to: 0, speeds: [41, 53, 37], decay: 0.8) + [0, 0]
    offsets += glide(from: 0, to: both.maxOffset, speeds: [47, 59, 43], decay: 0.8) + [both.maxOffset, both.maxOffset]
    let rb = stitchMismatchRows(both, offsets: offsets)
    check(rb.body == 0 && rb.zone == 0, "双向长截图中左栏高亮变化不能影响正文：\(describe(rb))")

    testSidePanelPushedByFooter()
    testSidePanelStickingBelowHeader()
}

/// 页面底部的全宽页脚顶走目录，整段页脚都应与原图一致。
private func testSidePanelPushedByFooter() {
    let containerEnd = 1100
    let page = EffectRaster(width: 320, height: 1500, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 16, to: containerEnd - 20, by: 21).enumerated() {
            effectTextLine(ctx, x: 106, y: y, chars: 8 + i * 7 % 13, seed: 1600 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
        ctx.setFillColor(CGColor(gray: 0.85, alpha: 1)); ctx.fill(CGRect(x: 0, y: containerEnd, width: 320, height: 1))
        for (i, y) in stride(from: containerEnd + 14, to: 1480, by: 19).enumerated() {
            effectTextLine(ctx, x: 10 + i * 17 % 40, y: y, chars: 14 + i * 5 % 16, seed: 1700 + i, color: CGColor(gray: 0.35, alpha: 1))
        }
    }
    var vp = ScrollTestViewport(page: page, height: 260)
    vp.sidePanel = sidePanelRaster(height: vp.contentH, divider: true); vp.sidePanelEnd = containerEnd
    let offsets = effectTrackpad(maxOffset: vp.maxOffset, speeds: [43, 57, 39], decay: 0.82)
    let r = stitchMismatchRows(vp, offsets: offsets)
    check(r.body == 0 && r.zone == 0, "页脚顶走侧栏时逐像素保留正文和整段页脚：\(describe(r))")
}

/// 页头滚出视口后目录才固定，页头和正文都应完整。
private func testSidePanelStickingBelowHeader() {
    let header = 140
    let page = EffectRaster(width: 320, height: 1500, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 12, to: header - 16, by: 23).enumerated() {
            effectTextLine(ctx, x: 10, y: y, chars: 18 + i * 5 % 12, seed: 1800 + i, color: CGColor(gray: 0.2, alpha: 1))
        }
        for (i, y) in stride(from: header + 10, to: 1480, by: 21).enumerated() {
            effectTextLine(ctx, x: 106, y: y, chars: 8 + i * 7 % 13, seed: 1900 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    for (name, speeds) in [("轻扫", [37.0, 53, 41]), ("快速甩动", [97.0, 83, 111])] {
        var vp = ScrollTestViewport(page: page, height: 260, topBar: lightBar, bottomBar: darkBar)
        vp.sidePanel = sidePanelRaster(height: vp.contentH, divider: true); vp.sidePanelStart = header
        let offsets = effectTrackpad(maxOffset: vp.maxOffset, speeds: speeds, decay: 0.82)
        let r = stitchMismatchRows(vp, offsets: offsets)
        check(r.body == 0 && r.zone == 0, "侧栏滚过页头才吸顶（\(name)）页头与正文逐像素一致：\(describe(r))")
    }
}

/// 侧栏吸顶的同时弹出横跨底部的提示条。提示条只出现在输出底部。
private func testLateFooterOverStickyPanel() {
    let w = 320, h = 260, header = 115, footerH = 42
    let page = EffectRaster(width: w, height: 880, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 3, to: 870, by: 17).enumerated() {
            effectTextLine(ctx, x: 103, y: y, chars: 9 + i % 10, seed: 904 + i, color: CGColor(gray: 0.18, alpha: 1))
        }
    }
    let footer = EffectRaster(width: w, height: footerH, background: CGColor(srgbRed: 1, green: 0.1, blue: 0.1, alpha: 1)) { ctx in
        effectTextLine(ctx, x: 22, y: 13, chars: 14, seed: 82, color: CGColor(gray: 0.1, alpha: 1))
    }
    let stitcher = ScrollContextStitcher()
    var vp = ScrollTestViewport(page: page, height: h)
    vp.sidePanel = sidePanelRaster(height: h, divider: true); vp.sidePanelStart = header
    for top in [0, 47, 96, 139, 178, 224, 280, 339, 405, 461, 520] {
        if top >= header { vp.bottomBar = footer }
        _ = stitcher.ingest(frame: vp.frame(top))
    }
    guard let rendered = stitcher.finishAndRender() else { check(false, "侧栏吸顶后弹出底栏应能导出"); return }
    let output = EffectRaster(rendered)
    func isFooter(_ y: Int) -> Bool {
        let i = (y * w + 8) * 4
        return output.px[i] > 240 && output.px[i + 1] < 40
    }
    check(output.height == 780 && isFooter(output.height - 2) && !(header..<(output.height - footerH)).contains(where: isFooter),
          "后出现的底部提示只留在图尾，不能画进侧栏中段")
}

/// 浏览器把目录换到吸顶图层时会重新栅格化，原先拍到的细分隔线要留在它真正出现的行。
private func testStickyPanelFirstExposure() {
    let w = 320, h = 260, header = 115, stripe = 13
    let page = EffectRaster(width: w, height: 920, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 3, to: 910, by: 17).enumerated() {
            effectTextLine(ctx, x: 103, y: y, chars: 9 + i % 10, seed: 904 + i, color: CGColor(gray: 0.18, alpha: 1))
        }
    }
    var vp = ScrollTestViewport(page: page, height: h, topBar: lightBar, bottomBar: darkBar)
    let original = sidePanelRaster(height: vp.contentH, divider: true)
    func withRule(at y: Int) -> EffectRaster {
        var panel = original
        for x in 1..<(panel.width - 1) {
            let i = (y * panel.width + x) * 4
            for c in i..<(i + 3) { panel.px[c] = 220 }
        }
        return panel
    }
    let pre = withRule(at: stripe), post = withRule(at: stripe + 1)
    vp.sidePanelStart = header; vp.sidePanel = pre
    let first = vp.frame(0), st = ScrollContextStitcher()
    for o in [0, 41, 89, 137, 176, 222, 280, 339, 405, 461, 520] {
        vp.sidePanel = o <= header ? pre : post
        _ = st.ingest(frame: vp.frame(o))
    }
    let boundary = CGRect(x: 0, y: vp.topH + header + stripe - 1, width: original.width, height: 4)
    let result = st.finishAndRender()
    check(result?.height == h + 520 && equalPixels(result?.cropping(to: boundary), first.cropping(to: boundary)),
          "侧栏吸顶后细线偏移一像素，首帧已拍到的原始交界保持逐像素一致")
}

/// 终端每次跳 15 行。两次滚轮事件被同一帧采到时跳 450px，比 397px 的采集区多 53px。
/// 两段各自对齐时保留已拍到的正文。后来拍到缺口时应自动去掉分隔线。
private func testDisconnectedTerminal() {
    let w = 172, h = 397, selection = 149..<249
    let page = EffectRaster(width: w, height: 2200, background: CGColor(gray: 0.12, alpha: 1)) { ctx in
        for (i, y) in stride(from: 1, to: 2190, by: 15).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 5 + i * 11 % 13, seed: i + 67, color: CGColor(gray: 0.92, alpha: 1))
        }
    }
    let vp = ScrollTestViewport(page: page, height: h)
    for recover in [false, true] {
        let st = ScrollContextStitcher()
        st.setSelection(rows: selection)
        for o in [0, 225, 450, 900, 1125, 1350, 1350] { _ = st.ingest(frame: vp.frame(o)) }
        let band = st.contextRows ?? selection
        let a = selection.lowerBound..<(450 + band.upperBound), b = (900 + band.lowerBound)..<(1350 + selection.upperBound)
        let preview = st.renderPreview(crossPx: w, longPx: 2000)?.image
        let full = page.image()
        check(matchesSplit(preview, page: full, first: a, second: b), "终端断点保留两段正文，实际 \(st.totalHeightPx) 行，对齐区 \(band)")
        if recover {
            for offset in [600, 750, 900, 1125, 1275] { _ = st.ingest(frame: vp.frame(offset)) }
            let expected = full.cropping(to: CGRect(x: 0, y: selection.lowerBound, width: w, height: 1350 + selection.count))
            check(equalPixels(st.renderPreview(crossPx: w, longPx: 2000)?.image, expected), "补齐后预览不重复取景越过选区的行")
            _ = st.ingest(frame: vp.frame(1350))
            check(equalPixels(st.finishAndRender(), expected), "补齐终端断点后应与连续原文逐像素相同")
        } else { check(equalPixels(st.finishAndRender(), preview), "终端分段导出与预览逐像素相同") }
    }
}

/// 短页面上的一次甩动就到了页底，之后只有重复帧。上下两处重叠都能证明位移，导出仍要包含这一段。
private func testSingleJumpToPageEnd() {
    let width = 180, height = 260, step = 168, selection = 108..<152
    let page = EffectRaster(width: width, height: height + step, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 1, to: height + step, by: 14).enumerated() {
            effectTextLine(ctx, x: 8, y: y, chars: 9 + i % 8, seed: 270 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }
    let vp = ScrollTestViewport(page: page, height: height)
    let finished = ScrollContextStitcher()
    finished.setSelection(rows: selection)
    _ = finished.ingest(frame: vp.frame(0))
    check(finished.finishAndRender()?.height == selection.count, "首帧即可导出矮选区")
    let late = [step, 100, 60, 0].map { finished.ingest(frame: vp.frame($0)) }
    check(late.allSatisfy { $0 == .unchanged } && finished.finishAndRender() == nil && finished.totalHeightPx == 0,
          "已经结束的选区收到迟到帧时保持结束状态，释放候选帧和画布")
    for offsets in [[0, step, step], [step, 0, 0], [0, 92, 92], [92, 0, 0]] {
        let st = ScrollContextStitcher()
        st.setSelection(rows: selection)
        for offset in offsets { _ = st.ingest(frame: vp.frame(offset)) }
        let travel = offsets.max()! - offsets.min()!
        let expected = page.image().cropping(to: CGRect(x: 0, y: selection.lowerBound, width: width, height: selection.count + travel))
        check(equalPixels(st.finishAndRender(), expected), "一次滚到页端时用已核验的上下文拼完，两端和中间的正文均逐像素一致")
    }
}

/// 缩小复现刻度网页从中间滚到页顶、停住再越过起点：左边是固定目录，顶底栏不随正文走。
private func testWebReturnAcrossOrigin() {
    let w = 320
    let page = EffectRaster(width: w, height: 1940, background: CGColor(gray: 1, alpha: 1)) { ctx in
        // 正文左缘的细刻度随页面走，目录文字固定。每帧跨过大半个正文区时仍有明确的重叠证据。
        for y in 0..<1940 {
            let marker = UInt8(truncatingIfNeeded: ((y ^ (y >> 5)) &* 179) >> 2)
            ctx.setFillColor(CGColor(gray: CGFloat(marker) / 255, alpha: 1))
            ctx.fill(CGRect(x: 97, y: y, width: 7, height: 1))
        }
        for (i, y) in stride(from: 5, to: 1930, by: 18).enumerated() {
            effectTextLine(ctx, x: 107, y: y, chars: 5 + i * 7 % 16, seed: i / 4, color: CGColor(gray: 0.2, alpha: 1))
        }
    }
    var vp = ScrollTestViewport(page: page, height: 240, topBar: lightBar, bottomBar: darkBar)
    vp.sidePanel = sidePanelRaster(height: vp.contentH, divider: true)
    vp.sidePanelHighlight = true
    let offsets = [810, 810, 657, 521, 364, 222, 69, 0, 0, 0,
                   151, 309, 440, 593, 744, 902, 1033, 1186, 1200]
    let r = stitchMismatchRows(vp, offsets: offsets)
    check(r.body == 0 && r.zone == 0, "刻度网页到顶折返越过起点时，正文逐像素连续：\(describe(r))")
}

/// 从两个方向跨过像素预算时，截到精确上限，固定栏保留，预览位置和导出的整页一致。
private func testPageCanvasLimits() {
    let w = 320, h = 240, limit = h + 73
    let page = EffectRaster(width: w, height: 1000, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for y in 0..<1000 {
            ctx.setFillColor(CGColor(gray: CGFloat(y * 37 % 251) / 255, alpha: 1))
            ctx.fill(CGRect(x: 8 + y * 29 % 61, y: y, width: 100 + y * 17 % 99, height: 1))
        }
    }
    let vp = ScrollTestViewport(page: page, height: h, topBar: lightBar, bottomBar: darkBar)
    for down in [true, false] {
        for axis in [ScrollStitchAxis.vertical, .horizontal] {
            let st = BidirectionalScrollStitcher(axis: axis, undoByteBudget: 1, maxOutputPixels: w * limit)
            func oriented(_ image: CGImage) -> CGImage {
                axis == .vertical ? image : ImageTransform.rotateCounterClockwise90(image)!
            }
            func move(_ offset: Int) -> ScrollStitchStepResult { st.ingest(frame: oriented(vp.frame(offset))) }
            _ = move(200); _ = move(down ? 250 : 150)
            let bound = down ? 300 : 100
            check(move(bound) == .reachedHeightLimit && st.totalHeightPx == limit, "最后一步只接到像素上限（\(axis)）")
            let expected = vp.expected(from: down ? 200 : 127, reachedOffset: down ? 273 : 200)
            let expectedImage = oriented(EffectRaster(width: w, height: expected.height, px: expected.pixels).image())
            let preview = st.renderPreview(crossPx: w, longPx: 600)
            check(equalPixels(preview?.image, expectedImage) && preview?.viewStartPx == (down ? 73 : 0),
                  "上限处的预览、定位框与逐行标准答案一致（\(axis)）")
            check(st.undoLastAppend() && !st.canUndoAppend && st.totalHeightPx == h + 50,
                  "撤回最后一次跨界扩展后重新开放预算（\(axis)）")
            check(move(bound) == .reachedHeightLimit && equalPixels(st.finishAndRender(), expectedImage),
                  "预算收尾后重拼并导出固定栏和连续正文（\(axis)）")
            check(st.finishAndRender() == nil && !st.canUndoAppend && move(200) == .unchanged,
                  "消费式导出释放画布并忽略迟到帧（\(axis)）")
        }
    }
}

func testScrollStitcherRealWorldPages() {
    testDisconnectedTerminal()
    testSingleJumpToPageEnd()
    testStickyPanelFirstExposure()
    testLateFooterOverStickyPanel()
    testPageCanvasLimits()
    testWebReturnAcrossOrigin()
    testFixedSidePanel()
    testNumberedTextSheet()
    testRepeatingSettingsList()
    testSparsePageWithBars()
    testDarkChatUnderLightBar()
    testOverlayScrollerRemoved()
    testTerminalOutput()
    testBidirectionalCapture()
    testSparsePageFastStep()
}
