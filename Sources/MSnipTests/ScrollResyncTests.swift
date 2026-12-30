import CoreGraphics
import Foundation
import MSnipCore

/// 渲染包含「左侧 22% 静态目录栏」与「大片段落留白」的奇数宽高视口帧，检验抗侧边栏干扰、防留白误锁与跨屏自愈能力
private func renderSidebarScrollFrame(w: Int, h: Int, scrollY: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)

    let sidebarW = w * 22 / 100
    // 左侧固定目录栏（不随 scrollY 变化）
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: sidebarW, height: h))
    for i in 0..<8 {
        ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.55, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 8, y: 16 + i * 26, width: max(8, sidebarW - 16), height: 8))
    }

    // 右侧正文：混合纯白段落留白与唯一纹理行
    ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1))
    ctx.fill(CGRect(x: sidebarW, y: 0, width: w - sidebarW, height: h))
    for vy in 0..<h {
        let docY = scrollY + vy
        // 每 90px 留出 32px 纯白段落空白，验证不会被误判为固定顶栏/底栏
        if (docY % 90) < 32 { continue }
        let r = CGFloat((docY * 11 + 17) % 180 + 30) / 255.0
        let g = CGFloat((docY * 23 + 53) % 170 + 30) / 255.0
        let b = CGFloat((docY * 37 + 91) % 170 + 30) / 255.0
        let bx = sidebarW + 14 + ((docY / 4) * 31) % max(20, w - sidebarW - 110)
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: bx, y: vy, width: 78, height: 1))
    }
    return ctx.makeImage()!
}

/// 版本说明里的页脚重复。相邻两帧暂时有两个落点，更早的卡片也只有前半段相同。
/// 不能因为卡片相似就跨过几屏跳回旧位置，下一段不同的正文出现后应从原端点续接。
private func testRepeatedCardInHistory() {
    let h = 400, start = 1200, step = 64, end = 1424
    var page = edgePage(height: end + h)
    func repeatRows(_ source: Int, at target: Int, count: Int) {
        let pitch = page.width * 4
        let rows = Array(page.px[(source * pitch)..<((source + count) * pitch)])
        page.px.replaceSubrange((target * pitch)..<((target + count) * pitch), with: rows)
    }
    repeatRows(start, at: start + 320, count: h + step - 320)
    repeatRows(start + step, at: 126, count: 275)
    for up in [false, true] {
        let s = ScrollContextStitcher()
        func oriented(_ image: CGImage) -> CGImage {
            up ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        func feed(_ y: Int) { _ = s.ingest(frame: oriented(page.slice(y, h).image())) }
        for y in stride(from: 0, through: start, by: 80) { feed(y) }
        check(s.totalHeightPx == start + h, "进入重复页脚前应完整接到当前视口，向上 \(up)")
        for y in [start + step, start + step + 80, end] {
            feed(y)
            check(s.positionPx == nil || s.positionPx == (up ? -y : y), "相似卡片不能把位置跳回旧段，向上 \(up)，第 \(y) 行")
        }
        check(s.positionPx == (up ? -end : end), "露出新段落后应自动续接，向上 \(up)")
        feed(500)
        check(s.positionPx == (up ? -500 : 500), "原有内容确实重现时仍应定位到旧段，向上 \(up)")
        check(equalPixels(s.finishAndRender(), oriented(page.image())), "折返后的每一行正文都应保留一次，向上 \(up)")
    }
}

/// 页面中段加载一张卡片，左侧下方的内容被推开，右侧和卡片上方仍在正常滚动。
/// 独立的两列各滚各的时，没有贯穿整个正文的接缝，不能用其中一列决定另一列的位置。
private func testReflowAcrossColumns() {
    let h = 400, first = 80, step = 64, inserted = 84, cut = 342
    var page = edgePage(height: h + first + step * 4)
    for x in 0..<page.width {
        for y in 0..<page.height {
            let key = UInt32((x / 3) * 1039 + y * 2567) &* 747796405
            let c = UInt8(truncatingIfNeeded: (key >> 16) ^ key)
            page.set(x, y, c, c &* 37, c &* 9)
        }
    }
    for (split, width, reverse) in [(false, 192, false), (false, 208, false), (false, 192, true), (true, 176, false), (true, 192, false)] {
        var before = page
        if !split { before.fill(0, 128, width, cut - 128, 239, 239, 242) }
        var after = before
        for y in (split ? inserted : cut)..<page.height {
            let source = page.i(0, y - inserted), dest = page.i(0, y)
            after.px.replaceSubrange(dest..<(dest + 4 * width), with: before.px[source..<(source + 4 * width)])
        }
        if !split { after.fill(0, cut, width, inserted, 172, 167, 171) }
        let s = ScrollContextStitcher()
        for y in reverse ? [first, 0] : [0, first] { _ = s.ingest(frame: before.slice(y, h).image()) }
        _ = s.ingest(frame: after.slice(first + step, h).image())
        if split {
            check(s.positionPx == nil && s.totalHeightPx == h + first, "两列全高各自滚动时不猜位置")
        } else {
            check(s.positionPx == (reverse ? step : first + step), "局部内容推开时仍须跟着贯穿视口的正文滚动，折返 \(reverse)")
            for i in 2...4 { _ = s.ingest(frame: after.slice(first + step * i, h).image()) }
            check(equalPixels(s.finishAndRender(), after.image()), "从内容插入点以前接合，两个区域的每一行都应完整保留")
        }
    }
}

/// 首屏没有固定栏，下一屏才出现。分节标题在栏边停下时比正文走得少，两个方向的整行都要保留。
private func testHeaderAfterFirstScroll() {
    let h = 540, first = 160, next = 380, title = 118, width = effectsWidth
    let page = edgePage(height: next + h), header = edgePage(height: 1720).slice(1050, h)
    func frame(_ offset: Int, bar: Int, caption: Int) -> CGImage {
        var view = page.slice(offset, h)
        let count = bar * width * 4
        view.px.replaceSubrange(0..<count, with: header.px.prefix(count))
        view.fill(0, bar, width, title + 31 - bar, 255, 255, 255)
        for y in 0..<22 {
            let src = header.i(4, 290 + y), dst = view.i(4, caption + y)
            view.px.replaceSubrange(dst..<(dst + 260 * 4), with: header.px[src..<(src + 260 * 4)])
        }
        view.fill(192, bar + 1, width - 192, 2, UInt8(truncatingIfNeeded: offset), 90, 30)
        return view.image()
    }
    for up in [false, true] {
        func orient(_ image: CGImage) -> CGImage {
            up ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        for bar in [0, 88, 108] {
            let s = ScrollContextStitcher()
            _ = s.ingest(frame: orient(page.slice(0, h).image()))
            _ = s.ingest(frame: orient(frame(first, bar: bar, caption: title + 48)))
            check(s.positionPx == (up ? -first : first), "中途出现工具栏前后都要接上正文")
            _ = s.ingest(frame: orient(frame(next, bar: bar, caption: title)))
            if bar == 0 {
                check(s.positionPx == nil && s.totalHeightPx == first + h, "没有固定栏时不能忽略正文里的两个冲突位移")
            } else {
                check(s.positionPx == (up ? -next : next), "分节标题停靠在新栏边，正文位移应准确，向上 \(up)")
                check(equalPixels(s.finishAndRender(), orient(page.image())), "新栏和分节标题不能切入接缝或遮掉边上的字，向上 \(up)")
            }
        }
    }
}

/// 丢一帧后只剩不到一百行重叠。三列状态重复，另外两列的细笔画可区分真实行号。
/// 验证向上、向下的内容和位置，跳过一整屏时也不能借重复列回到错误坐标。
private func testRepeatedColumnsAfterDroppedFrame() {
    let height = 500, end = 2010, ink = CGColor(gray: 0.96, alpha: 1)
    let page = EffectRaster(width: 512, height: height + end, background: CGColor(gray: 0.09, alpha: 1)) { ctx in
        for (i, y) in stride(from: 0, to: height + end, by: 30).enumerated() {
            ctx.setFillColor(CGColor(gray: i.isMultiple(of: 2) ? 0.16 : 0.20, alpha: 1))
            ctx.fill(CGRect(x: 0, y: y, width: 512, height: 30))
            for k in 0..<5 {
                let seed = ((2...3).contains(k) ? i + 2 : 1) * (k + 1) * 47
                effectTextLine(ctx, x: k * 512 / 5 + 8, y: y + 6, chars: 5, seed: seed, color: ink)
            }
        }
    }
    for path in [[0, 402, 603, 1005, 1206, 1608, 1809, end], [0, 201, 603, 804, 1206, 1407, 1809, end]] {
        for steps in [path, Array(path.reversed())] {
            let s = ScrollContextStitcher()
            var positions: [Int?] = []
            for y in steps {
                _ = s.ingest(frame: page.slice(y, height).image())
                positions.append(s.positionPx)
            }
            check(positions == steps.map { $0 - steps[0] }, "快滚遇到重复列时应按真实位置移动，轨迹 \(steps)")
            check(s.finishAndRender().map(EffectRaster.init)?.px == page.px, "丢帧后仍有重叠，表格每行只保留一次，轨迹 \(steps)")
        }
    }
    let s = ScrollContextStitcher()
    _ = s.ingest(frame: page.slice(0, height).image())
    for y in [523, 870, 1571, 2000] {
        _ = s.ingest(frame: page.slice(y, height).image())
        check(s.positionPx == nil, "整屏已跳过，重复状态列不能单独定位，落点 \(y)")
    }
}

/// 页面停在一个左右分栏的演示上。左边自行滚动后才继续滚整页，右边和演示下面的正文位置不变。
private func testResumeAfterLocalMotion() {
    let w = 512, h = 560, start = 96, step = 72
    func page(_ phase: Int, split: Bool) -> EffectRaster {
        var bitmap = EffectRaster(width: w, height: h + start + 2 * step, background: CGColor(gray: 0.95, alpha: 1))
        for y in 0..<bitmap.height {
            for x in 0..<w {
                let demo = x < w / 2 && (split || y < start + 416)
                if !split && !demo && x >= w / 2 && (x > 360 || y > start + 300) { continue }
                let row = y + (demo ? phase : split ? -phase / 2 : 0)
                let n = UInt32(truncatingIfNeeded: row * 281 + x / 4) &* 0x9e3779b9
                let c = UInt8(truncatingIfNeeded: (n >> 16) ^ n)
                bitmap.set(x, y, c, c &* 67, c &* 53)
            }
        }
        return bitmap
    }
    for split in [false, true] {
        let before = page(0, split: split), changed = page(48, split: split)
        for up in [false, true] {
            let s = ScrollContextStitcher(), sign = up ? -1 : 1
            func orient(_ image: CGImage) -> CGImage {
                up ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
            }
            func feed(_ bitmap: EffectRaster, _ y: Int) {
                let image = bitmap.slice(y, h).image()
                _ = s.ingest(frame: orient(image))
            }
            feed(before, 0)
            feed(before, start)
            feed(changed, start)
            check(s.totalHeightPx == h + start, "演示自滚不能接长画布，向上 \(up)")
            feed(changed, start + step)
            if split {
                check(s.totalHeightPx == h + start, "两栏各自滚动后，即使同步移动也不能沿用单栏坐标，向上 \(up)")
                continue
            }
            check(s.positionPx == sign * (start + step), "局部演示停下后应按正文位移恢复，向上 \(up)，实际 \(String(describing: s.positionPx))")
            feed(changed, start + 2 * step)
            guard let result = s.finishAndRender(), result.height == changed.height else {
                check(false, "局部演示后不能漏掉后续正文，向上 \(up)")
                continue
            }
            let output = EffectRaster(orient(result))
            check((0..<output.height).allSatisfy { y in
                let lo = output.i(y < start + 416 ? w / 2 : 0, y), hi = output.i(0, y + 1)
                return output.px[lo..<hi].sameBytes(as: changed.px[lo..<hi])
            }, "演示外正文应逐行保留，向上 \(up)")
        }
    }
}

/// 固定在视口左侧的预览连续重绘。正文跨过预览的边缘，同一帧里会有两种位移。
private func testContinuousMotion() {
    let w = 468, h = 426, travel = 900, box = 18..<226
    let page = EffectRaster(width: w, height: h + travel, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for y in stride(from: 0, to: h + travel, by: 20) {
            effectTextLine(ctx, x: 3, y: y, chars: 55, seed: y + 99, color: CGColor(gray: 0.12, alpha: 1))
        }
    }
    for reverse in [false, true] {
        func orient(_ image: CGImage) -> CGImage {
            reverse ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        var s = ScrollContextStitcher()
        func feed(_ top: Int, phase: Int) {
            var next = page.slice(top, h)
            for y in 57..<231 {
                let start = next.i(box.lowerBound, y), offset = page.i(box.lowerBound, top + y + phase)
                next.px.replaceSubrange(start..<(start + box.count * 4), with: page.px[offset..<(offset + box.count * 4)])
            }
            _ = s.ingest(frame: orient(next.image()))
        }
        feed(0, phase: 0)
        feed(96, phase: 0)
        for phase in [6, 12, 18, 24] {
            feed(96, phase: phase)
            check(s.positionPx == (reverse ? -96 : 96), "局部动画不能让正文失步或移动预览，反向 \(reverse)，动画 \(phase)")
        }
        check(s.totalHeightPx == h + 96, "局部预览播放时长图不增长")
        for phase in [24, 30, 36, 42] { feed(192, phase: phase) }
        check(s.totalHeightPx == h + 192, "播放期间正文再滚 96 行仍应接上，反向 \(reverse)")
        feed(288, phase: 42)
        for y in [288, 384, 480, 576, 672, 768, 864, travel] { feed(y, phase: 48) }
        let output = s.finishAndRender().map { EffectRaster(orient($0)) }
        check(output?.matches(page, columns: box.upperBound..<w) == true, "连续动效外的正文逐像素完整，反向 \(reverse)")

        s = ScrollContextStitcher()
        for (top, phase) in [(0, 0), (96, 0), (288, 6), (480, 18), (672, 24), (864, 36), (travel, 48)] {
            feed(top, phase: phase)
        }
        let fast = s.finishAndRender().map { EffectRaster(orient($0)) }
        check(fast?.matches(page, columns: 0..<box.lowerBound) == true && fast?.matches(page, columns: box.upperBound..<w) == true,
              "快滚时动效两侧的正文都应逐像素完整，反向 \(reverse)")

        s = ScrollContextStitcher()
        feed(0, phase: 0)
        feed(192, phase: 6)
        check(s.totalHeightPx == h + 192, "首步快滚遇到局部重绘仍应按贯穿正文的位移起拼，反向 \(reverse)")
    }
}

/// 固定卡片内部在滚动。正文每七段重复，右侧编号各不相同。
/// 选区上下方先后露出了同一行时，不能把卡片切成一串碎片夹在正文里。
private func testPinnedFeed() {
    let w = 644, h = 480, travel = 1600, cardHeight = 178
    func article(numbered: Bool) -> EffectRaster {
        EffectRaster(width: w, height: h + travel, background: CGColor(gray: 1, alpha: 1)) { ctx in
            let ink = CGColor(gray: 0.12, alpha: 1)
            for (i, y) in stride(from: 0, to: h + travel, by: 71).enumerated() {
                effectTextLine(ctx, x: 23, y: y + 15, chars: 46, seed: i % 7 + 23, color: ink)
                effectTextLine(ctx, x: 503, y: y + 15, chars: 12, seed: (numbered ? i : i % 7) + 70, color: ink)
                for row in [36, 54] { effectTextLine(ctx, x: 23, y: y + row, chars: 65, seed: i % 7 + row, color: ink) }
            }
        }
    }
    let feed = EffectRaster(width: 260, height: 456, background: CGColor(gray: 0.12, alpha: 1)) { ctx in
        for y in stride(from: 4, to: 456, by: 23) {
            effectTextLine(ctx, x: 10, y: y, chars: 21, seed: 53 + y, color: CGColor(gray: 1, alpha: 1))
        }
    }
    let steps = [0, 53, 113, 201, 351, 411, 481, 613, 744, 836, 911, 932, 1025, 1118, 1270, 1371, 1476, 1564, travel]
    let page = article(numbered: true), repeated = article(numbered: false)
    let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: 160, width: w, height: 160),
                                 within: CGRect(x: 0, y: 0, width: w, height: h), scale: 1)
    for (x, y) in [(18, 72), (18, 152), (18, 230), (366, 72), (366, 152), (366, 230)] {
        func frame(_ source: EffectRaster, _ top: Int, phase: Int) -> CGImage {
            var f = source.slice(top, h)
            for row in 0..<cardHeight {
                let a = f.i(x, y + row), b = feed.i(0, row + phase), n = feed.width * 4
                f.px.replaceSubrange(a..<(a + n), with: feed.px[b..<(b + n)])
            }
            return f.image()
        }
        for up in [false, true] {
            let s = ScrollContextStitcher()
            var accurate = true
            for (i, step) in steps.enumerated() {
                _ = s.ingest(frame: frame(page, up ? travel - step : step, phase: i * 7))
                if s.positionPx != (up ? -step : step) { accurate = false }
            }
            let name = "动态卡片 (\(x), \(y))，向上 \(up)"
            check(accurate, "\(name) 不能失步或跳到相似段落")
            guard let image = s.finishAndRender(), image.height == page.height else {
                check(false, "\(name) 正文应拼到页面末尾"); continue
            }
            let out = EffectRaster(image)
            let changed = (0..<image.height).filter { !out.matches(page, columns: 0..<w, rows: $0..<($0 + 1)) }
            let span = (changed.last ?? -1) - (changed.first ?? 0) + 1
            check(changed.count == cardHeight && span == cardHeight &&
                  out.matches(page, columns: 0..<x) && out.matches(page, columns: (x + feed.width)..<w),
                  "\(name) 应只出现一张完整的卡片，实际遮挡 \(changed.count) 行")
        }
        for up in [false, true] {
            let narrow = ScrollContextStitcher(capture: plan)
            let start = up ? travel : 0
            for phase in [0, 13, 20] { _ = narrow.ingest(frame: frame(page, start, phase: phase)) }
            check(narrow.positionPx == 0 && narrow.totalHeightPx == 160, "自播卡片不能推动矮选区，\(x)/\(y)，向上 \(up)")
            var valid = true
            for (i, step) in steps.dropFirst().enumerated() {
                _ = narrow.ingest(frame: frame(page, up ? travel - step : step, phase: 27 + i * 7))
                if narrow.positionPx != (up ? -step : step) { valid = false }
            }
            let expected = page.slice(160, 160 + travel)
            let out = narrow.finishAndRender().map(EffectRaster.init)
            check(valid && out?.matches(expected, columns: 0..<x) == true &&
                  out?.matches(expected, columns: (x + feed.width)..<w) == true,
                  "矮选区不能跟着卡片移动，\(x)/\(y)，向上 \(up)，\(out?.height ?? 0)")
        }
        // 去掉编号后，两个落点相隔一整个周期。卡片不能替正文在 -150 和 +347 之间选方向。
        let ambiguous = ScrollContextStitcher()
        _ = ambiguous.ingest(frame: frame(repeated, 713, phase: 50))
        _ = ambiguous.ingest(frame: frame(repeated, 563, phase: 57))
        check(ambiguous.totalHeightPx == h, "动态卡片 (\(x), \(y)) 不能让完整重复的段落接长")
    }
}

/// 预览刷新时，卡片标题重复，正文继续滚动。若整栏笔画都能对齐，只有底色变化，
/// 则是两栏独立反向滚动，双方都不能决定整张图的位移。
private func testLiveThumbnails() {
    let w = 512, h = 456, width = 144
    let page = EffectRaster(width: w, height: h + 630, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for y in stride(from: 4, to: h + 630, by: 19) {
            effectTextLine(ctx, x: 8, y: y, chars: 55, seed: y, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    for x in [0, w - width] {
        for refresh in [false, true] {
            func frame(_ y: Int, _ offset: Int, _ phase: Int) -> CGImage {
                var f = page.slice(y, h)
                for row in 0..<h {
                    let p = offset + row
                    let source = refresh && p % 80 >= 24 ? p + phase * 37 : p
                    let a = f.i(x, row), b = page.i(x, source)
                    f.px[a..<(a + width * 4)] = page.px[b..<(b + width * 4)]
                    for col in 0..<width { f.px[a + 4 * col] = UInt8(phase * 65) }
                }
                return f.image()
            }
            let s = ScrollContextStitcher()
            _ = s.ingest(frame: frame(630, 210, 0))
            _ = s.ingest(frame: frame(552, 132, 0))
            check(s.positionPx == -78, "先按同向正文向上拼接")
            _ = s.ingest(frame: frame(462, 222, 1))
            if !refresh {
                check(s.totalHeightPx == h + 78, "两栏真实反向滚动时不延长，x=\(x)")
                continue
            }
            check(s.positionPx == -168, "缩略图里的重复笔画不能否决正文，x=\(x)")
            _ = s.ingest(frame: frame(462, 325, 2))
            check(s.positionPx == -168, "整列预览刷新后正文仍保持原位，x=\(x)")
            _ = s.ingest(frame: frame(384, 247, 2))
            check(s.positionPx == -246, "重绘后可沿原方向继续拼，x=\(x)")
        }
    }
}

/// 每五块图片里有两块独立刷新，其他图片同时淡入。每一帧都应根据分散的纹理继续定位。
private func testAnimatedTiles() {
    let w = 320, h = 440
    func frame(_ top: Int, phase: Int) -> CGImage {
        var raster = EffectRaster(width: w, height: h, background: CGColor(gray: 1, alpha: 1))
        for y in 0..<h {
            let row = top + y
            for x in 0..<w {
                let animating = (row / 32 + x / 64) % 5 >= 3
                var key = UInt32(row * 1723 + x / 3) ^ UInt32(animating ? phase * 114581 : 0)
                key = (key ^ (key >> 9)) &* 0x85ebca6b
                let shade = UInt8((key >> 20) % 180) + UInt8(phase * 4)
                raster.set(x, y, shade, shade, shade)
            }
        }
        return raster.image()
    }
    let s = ScrollContextStitcher()
    for top in [0, 48] { _ = s.ingest(frame: frame(top, phase: 0)) }
    for (i, top) in [116, 166, 222, 292].enumerated() {
        _ = s.ingest(frame: frame(top, phase: i + 1))
        check(s.positionPx == top && s.totalHeightPx == h + top, "图片网格局部刷新时正文仍应接到第 \(top) 行")
    }
}

func testScrollStitcherSidebarFastJumpAndRecovery() {
    testResumeAfterLocalMotion()
    testContinuousMotion()
    testPinnedFeed()
    testLiveThumbnails()
    testAnimatedTiles()
    testRepeatedColumnsAfterDroppedFrame()
    testHeaderAfterFirstScroll()
    testReflowAcrossColumns()
    testRepeatedCardInHistory()
    // 故意采用奇数宽高 (301 × 241)，验证 1:1 物理像素无损拼接
    let w = 301, h = 241
    let stitcher = BidirectionalScrollStitcher()
    check(stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 0)) == .initialized(widthPx: w, heightPx: h),
          "奇数尺寸长截图首帧初始化应精确保留原尺寸")

    // 大跨度快滚 (+160px，占视口高度 66%) 且含左侧静态侧边栏与空白段落间距
    let stepFast = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 160))
    check(stepFast == .appended(addedPx: 160, totalHeightPx: h + 160),
          "含静态侧边栏与留白的 66% 大跨度快滚应零误判拼接，实际: \(stepFast)")
    check(stitcher.renderFinalImage()?.height == h + 160,
          "纯白段落间距绝不应被误锁为 Sticky 固定栏而吃掉高度")

    // 模拟用户按 PageDown 跨整屏跳到 900px（完全无重叠 -> 首次告警）
    let jump = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 900))
    check(jump == .mismatchLostOverlap, "跨整屏跳跃首次应温和提示 mismatchLostOverlap")

    let before = stitcher.renderFinalImage()
    let missed = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 948))
    check(missed == .mismatchLostOverlap && equalPixels(before, stitcher.renderFinalImage()),
          "两张失步帧彼此有重叠时，仍应保留断点前的长图")
    let back = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 208))
    check(back == .appended(addedPx: 48, totalHeightPx: h + 208), "回到有重叠的位置应按实测位移续接，实际 \(back)")
    check(stitcher.undoLastAppend() && equalPixels(before, stitcher.renderFinalImage()), "撤回应回到恢复前最后一次确认的图像")

    checkDeepBackscrollThroughRepeatingRows("固定侧栏及段落留白", height: h) { offset in
        renderSidebarScrollFrame(w: w, h: h, scrollY: offset)
    }
}
