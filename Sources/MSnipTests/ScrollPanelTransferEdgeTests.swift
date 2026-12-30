import CoreGraphics
import MSnipCore

/// 目录途中出现或消失，固定项不能决定旁边正文的位移。
func testScrollPanelTransferEdge() {
    testFixedPanesAcrossScrollPaths()
    testRepeatedRowsBehindFixedBar()
    let w = 384, h = 240, rail = 258, actualTop = 481, paper = CGColor(gray: 1, alpha: 1)
    var page = EffectRaster(width: w, height: 1060, background: paper)
    for y in 0..<page.height {
        for x in 12..<231 {
            let ink = UInt8((y * 47 + x / 7 * 19 + y / 9 * 23) % 170 + 25)
            page.set(x, y, ink, ink, ink)
        }
    }
    var menu = EffectRaster(width: w - rail, height: h, background: paper)
    for i in 0..<8 {
        let y = 53 + 21 * i
        menu.fill(6, y, 72 - 3 * i, 3, 40, 55, 67)
        menu.fill(14 + 3 * i, y + 5, 55 - 2 * i, 2, 80, 72, 30)
    }
    func frame(_ top: Int, panelAt offset: Int?) -> CGImage {
        var pixels = page.slice(top, h)
        if let offset {
            for y in offset..<h {
                let dst = pixels.i(rail, y), src = menu.i(0, y - offset), bytes = menu.width * 4
                pixels.px.replaceSubrange(dst..<(dst + bytes), with: menu.px[src..<(src + bytes)])
            }
        } else {
            // 最下面的深色横线有上边缘，锚点对应的位置却是完全均匀的白底。
            pixels.fill(rail, h - 9, w - rail, 2, 36, 53, 79)
        }
        return pixels.image()
    }
    for initial: Int? in [nil, 43, 0] {
        let stitcher = BidirectionalScrollStitcher()
        // 中间经过无目录的一段，首帧中的细线不应把后来的目录拉到错误的页面位置。
        for top in [0, 135, 268, 400, actualTop, actualTop + 31, actualTop + 65] {
            let picture: CGImage
            if top == 0 { picture = frame(top, panelAt: initial) }
            else if top < actualTop { picture = page.slice(top, h).image() }
            else { picture = frame(top, panelAt: 0) }
            _ = stitcher.ingest(frame: picture)
        }
        guard let image = stitcher.finishAndRender(), image.width == w, image.height == actualTop + 65 + h else {
            check(false, "右栏锚点测例须收齐所有正文")
            continue
        }
        let output = EffectRaster(image)
        check(output.matches(page.slice(0, image.height), columns: 0..<rail), "右栏中途出现不能打乱正文")
        if initial == nil {
            let clean = (240..<actualTop).allSatisfy { row in
                let start = output.i(rail, row)
                return output.px[start..<(start + menu.width * 4)].allSatisfy { $0 == 255 }
            }
            check(clean, "首帧深色横线不能在后来的一段空白里引出目录副本")
        }
    }
}

/// 新露出的两行字也在旧视口另一端出现。按实际位移回查时，它们原先的位置被固定栏盖住。
private func testRepeatedRowsBehindFixedBar() {
    let w = 480, h = 300, step = 96, bar = 60
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.1, alpha: 1)
    let source = EffectRaster(width: w, height: h + step, background: paper) { ctx in
        for y in stride(from: 64, to: h + step - 12, by: 16) {
            // 两处相同的消息摘要相差 192 行，其余各行独立。
            let seed = (288..<336).contains(y) ? y - 192 : y
            effectTextLine(ctx, x: 230, y: y, chars: 21, seed: seed, color: ink)
        }
    }
    for reverse in [false, true] {
        var page = source
        if reverse {
            for y in 0..<source.height {
                let from = source.i(0, source.height - 1 - y), to = page.i(0, y)
                page.px.replaceSubrange(to..<(to + w * 4), with: source.px[from..<(from + w * 4)])
            }
        }
        func frame(_ offset: Int) -> CGImage {
            var view = page.slice(offset, h)
            view.fill(0, 0, 220, h, 232, 237, 246)
            for y in stride(from: 3, to: h, by: 28) { view.fill(22, y, y % 99 + 32, 9, 62, 66, 79) }
            let edge = reverse ? h - bar : 0
            view.fill(220, edge, w - 220, bar, 228, 229, 230)
            for y in stride(from: 4, through: bar - 4, by: 9) { view.fill(232, edge + y, 190 - y, 4, 38, 55, 78) }
            return view.image()
        }
        let s = ScrollContextStitcher()
        _ = s.ingest(frame: frame(reverse ? 0 : step))
        let stepResult = s.ingest(frame: frame(reverse ? step : 0))
        let rows = reverse ? 0..<(page.height - bar) : bar..<page.height
        let output = s.finishAndRender().map(EffectRaster.init)
        check(stepResult == .appended(addedPx: step, totalHeightPx: page.height) &&
              output?.matches(page, columns: 220..<w, rows: rows) == true,
              "固定栏遮住的旧位置不能否决同文消息的真实位移，向下 \(reverse) 得到 \(stepResult)")
    }
}

/// 窗口内只有一个分栏滚动。快慢步长、折返和反向进入同一段，正文须逐行一致。选中的固定栏可以重复，但不能被涂掉。
private func testFixedPanesAcrossScrollPaths() {
    let width = 640, height = 360, travel = 864
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.13, alpha: 1)
    let steady = [0, 90, 234, 378, 522, 666, 810, travel]
    let hand = [0, 14, 42, 61, 87, 162, 254, 332, 301, 356, 397, 508, 590, 674, 751, 793, 832, travel]
    for (left, right) in [(304, 640), (0, 310), (286, 532), (122, 490)] {
        let page = EffectRaster(width: width, height: height + travel, background: paper) { ctx in
            // 表格、消息气泡和卡片的边框都跟着正文移动。
            for y in stride(from: 18, to: height + travel, by: 195) {
                ctx.setFillColor(CGColor(red: 0.82, green: 0.89, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: left + 26, y: y, width: right - left - 70, height: 148))
            }
            for (i, y) in stride(from: 8, to: height + travel, by: 17).enumerated() {
                effectTextLine(ctx, x: left + 38 + i % 7, y: y, chars: (right - left - 106) / 9 - i % 4, seed: i + 54, color: ink)
            }
        }
        var panes = EffectRaster(width: width, height: height, background: paper) { ctx in
            for columns in [0..<left, right..<width] where !columns.isEmpty {
                for y in stride(from: 8, to: height - 12, by: 23) {
                    effectTextLine(ctx, x: columns.lowerBound + 7, y: y, chars: (columns.count - 24) / 9, seed: y, color: ink)
                }
            }
        }
        // 一条有行号的窄色带让逐列取众数合成的假行无法通过。
        for side in [0..<left, right..<width] where !side.isEmpty {
            for y in 0..<height {
                panes.set(side.lowerBound + 1, y, UInt8(y % 256), UInt8(y / 256), 87)
                panes.set(side.lowerBound + 2, y, UInt8((y + 37) % 256), UInt8(y % 231), 63)
            }
        }
        func frame(_ offset: Int) -> CGImage {
            var result = page.slice(offset, height)
            for y in 0..<height {
                for range in [0..<left, right..<width] where !range.isEmpty {
                    let span = result.i(range.lowerBound, y)..<result.i(range.upperBound, y)
                    result.px.replaceSubrange(span, with: panes.px[span])
                }
            }
            return result.image()
        }
        let paths = [steady, hand, Array(steady.reversed()), Array(hand.reversed())]
        for (selected, path) in [height, 184].flatMap({ n in paths.map { (n, $0) } }) {
            let s = ScrollContextStitcher()
            if selected < height { s.setSelection(rows: 0..<selected) }
            for y in path { _ = s.ingest(frame: frame(y)) }
            let label = "分栏 \(left)..<\(right) 选区高 \(selected) 起点 \(path[0]) 共 \(path.count) 帧"
            let length = s.totalHeightPx
            guard let image = s.finishAndRender(), image.height == selected + travel else {
                check(false, "\(label) 长度错误，实得 \(length)")
                continue
            }
            let result = EffectRaster(image)
            func matches(_ range: Range<Int>, row y: Int, source: EffectRaster) -> Bool {
                let span = result.i(range.lowerBound, y)..<result.i(range.upperBound, y)
                return result.px[span].sameBytes(as: source.px[span])
            }
            check((0..<image.height).allSatisfy { matches(left..<right, row: $0, source: page) },
                  "\(label) 正文不能有重复、错位或分隔线")
            // 全宽条带应来自实拍画面。用固定区每行的原始像素做比对，避免把高亮和细字重新填成底色。
            for side in [0..<left, right..<width] where !side.isEmpty {
                let captured = Set((0..<height).map { y in Array(panes.px[panes.i(side.lowerBound, y)..<panes.i(side.upperBound, y)]) })
                let preserved = (0..<image.height).allSatisfy { y in
                    captured.contains(Array(result.px[result.i(side.lowerBound, y)..<result.i(side.upperBound, y)]))
                }
                check(preserved, "\(label) 固定栏 \(side) 每一行应来自原帧")
            }
        }
    }
}
