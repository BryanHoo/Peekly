import CoreGraphics
import MSnipCore

/// 从页面中段先滚到顶，再越过起点滚到底。左目录有容器上下界，右目录一直固定。
/// 页头与目录同底色，只有字迹能说明应该保留原图。页脚跨栏，最后一帧只有部分页脚跟前帧重叠。
func testScrollPanelCoverage() {
    testFullWidthRuleInContextGap()
    let width = 320, height = 220, pageHeight = 1290, left = 69, right = 244, start = 470
    let header = 113, footer = 1157, cardY = 166
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let page = EffectRaster(width: width, height: pageHeight, background: paper) { ctx in
        for (i, y) in stride(from: 4, to: pageHeight, by: 17).enumerated() {
            effectTextLine(ctx, x: 83 + i % 4, y: y, chars: 12 + i % 5, seed: 1301 + i, color: ink)
            if y + 10 < header || y >= footer {
                effectTextLine(ctx, x: 4 + i % 7, y: y, chars: 6, seed: 291 + i, color: ink)
            }
        }
        ctx.setFillColor(ink); ctx.fill(CGRect(x: 3, y: footer, width: 222, height: 2))
    }
    let menu = EffectRaster(width: width, height: height, background: paper) { ctx in
        for (i, y) in stride(from: 10, to: height - 10, by: 19).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 6 + i % 2, seed: 50 + i, color: ink)
            effectTextLine(ctx, x: right + 4, y: y + 2, chars: 6 + i % 2, seed: 301 + i, color: ink)
        }
    }
    func copy(_ src: EffectRaster, row: Int, to dst: inout EffectRaster, at y: Int, columns: Range<Int>) {
        let from = src.i(columns.lowerBound, row), to = dst.i(columns.lowerBound, y), bytes = columns.count * 4
        dst.px.replaceSubrange(to..<(to + bytes), with: src.px[from..<(from + bytes)])
    }
    func frame(_ offset: Int, card: Bool) -> EffectRaster {
        var r = page.slice(offset, height)
        let panelTop = min(max(header, offset), footer - height)
        for y in 0..<height {
            let menuY = offset + y - panelTop
            if (0..<height).contains(menuY) { copy(menu, row: menuY, to: &r, at: y, columns: 0..<left) }
            copy(menu, row: y, to: &r, at: y, columns: right..<width)
        }
        if card {
            r.fill(right, cardY, width - right, height - cardY, 214, 218, 222)
            r.fill(right + 6, cardY + 6, 52, 3, 40, 42, 44)
        }
        return r
    }
    let last = pageHeight - height
    for card in [false, true] {
        let s = BidirectionalScrollStitcher()
        let offsets = [start, 419, 363, 308, 264, 218, 170, 121, 69, 21, 0,
                       58, 119, 183, 249, 315, 378, 438, 500, 556, 601, 655, 712, 768, 821, 880, 936, 989, 1040, last]
        for offset in offsets { _ = s.ingest(frame: frame(offset, card: card).image()) }
        guard let output = s.finishAndRender(), output.height == pageHeight, output.width == width else {
            check(false, "双侧目录折返应截全页"); continue
        }
        let result = EffectRaster(output)
        check(result.matches(page, columns: 0..<left, rows: 0..<header), "回到页顶时保留与目录同底色的导航文字")
        check(result.matches(page, columns: 0..<left, rows: footer..<pageHeight), "侧栏被顶走后保留全段页脚")
        check(result.matches(page, columns: left..<right), "两侧固定栏不能改动正文列")
        if card {
            let end = frame(last, card: true)
            check(result.px.suffix((height - cardY) * width * 4).sameBytes(as: end.px[end.i(0, cardY)...]),
                  "末帧底部卡片及旁边正文应与原帧逐像素一致")
        }
    }
    testLateBannerAcrossPanels()
    testLateSecondPanel()
    testLateSecondPanel(button: true)
    testPanelDockedControl()
    testTallDockedCard()
    testBeforeStickyPhoto()
    testPanelFromFooter()
    testWideMenuHighlight(recolor: false)
    testWideMenuHighlight(recolor: true)
    testControlNearEnd()
    testLatePanelHighlight()
    testPageFollowingPanelTexture()
    testPageFollowingPanelTexture(.animated)
    testPageFollowingPanelTexture(.fixedInk)
}

/// 左侧固定、右侧滚过页头才吸顶，同时右下角可能盖着悬浮按钮。
private func testLateSecondPanel(button: Bool = false) {
    let width = 320, height = 220, pageHeight = 1290, left = 69, right = 244, header = 113
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let page = EffectRaster(width: width, height: pageHeight, background: paper) { ctx in
        for (i, y) in stride(from: 4, to: pageHeight, by: 17).enumerated() {
            effectTextLine(ctx, x: 83 + i % 4, y: y, chars: 12 + i % 5, seed: 1301 + i, color: ink)
        }
    }
    let menu = EffectRaster(width: width, height: height, background: paper) { ctx in
        for (i, y) in stride(from: 10, to: height - 10, by: 19).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 6 + i % 2, seed: 50 + i, color: ink)
            effectTextLine(ctx, x: right + 4, y: y + 2, chars: 6 + i % 2, seed: 301 + i, color: ink)
        }
    }
    func copy(_ src: EffectRaster, row: Int, to dst: inout EffectRaster, at y: Int, columns: Range<Int>) {
        let from = src.i(columns.lowerBound, row), to = dst.i(columns.lowerBound, y), bytes = columns.count * 4
        dst.px.replaceSubrange(to..<(to + bytes), with: src.px[from..<(from + bytes)])
    }
    func frame(_ offset: Int) -> EffectRaster {
        var r = page.slice(offset, height)
        let tocTop = max(header, offset)
        for y in 0..<height {
            copy(menu, row: y, to: &r, at: y, columns: 0..<left)
            if (0..<height).contains(offset + y - tocTop) { copy(menu, row: offset + y - tocTop, to: &r, at: y, columns: right..<width) }
        }
        if button { r.fill(266, 172, 30, 26, 60, 60, 64); r.fill(278, 180, 6, 10, 236, 236, 236) }
        return r
    }
    let s = BidirectionalScrollStitcher()
    for offset in stride(from: 0, through: pageHeight - height, by: 41) + [pageHeight - height] { _ = s.ingest(frame: frame(offset).image()) }
    guard let output = s.finishAndRender(), output.height == pageHeight else { check(false, "右栏后吸顶的页面应截全页"); return }
    let result = EffectRaster(output)
    check(result.matches(page, columns: left..<right), "右栏吸顶和悬浮按钮不应影响正文")
    check(result.matches(page, columns: right..<width, rows: 0..<header), "右侧页头保持完整")
}

/// 发布页的目录滚过页头才吸顶，底部的折叠按钮却从第一帧就贴着视口。
/// 等距细线和按钮不能被误认为页面位移。
private func testPanelDockedControl() {
    let w = 360, h = 320, header = 80, rail = 82
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let page = EffectRaster(width: w, height: h + 540, background: paper) { ctx in
        for (i, y) in stride(from: 6, to: h + 530, by: 17).enumerated() {
            effectTextLine(ctx, x: 107, y: y, chars: 10 + i % 9, seed: i + 80, color: ink)
        }
    }
    var menu = EffectRaster(width: rail, height: h, background: paper) { ctx in
        for (i, y) in stride(from: 12, to: 145, by: 18).enumerated() {
            effectTextLine(ctx, x: 7, y: y, chars: 6 + i % 2, seed: 91 + i, color: ink)
        }
    }
    for y in [174, 174 + header] { menu.fill(6, y, 67, 1, 96, 96, 96) }
    func frame(_ offset: Int) -> EffectRaster {
        var r = page.slice(offset, h)
        let start = max(0, header - offset)
        for y in start..<h {
            let i = menu.i(0, y - start), j = r.i(0, y)
            r.px.replaceSubrange(j..<(j + rail * 4), with: menu.px[i..<(i + rail * 4)])
        }
        r.fill(6, 276, 67, 1, 96, 96, 96)
        for x in stride(from: 8, to: 61, by: 5) { r.fill(x, 292, 1, 12, 47, 47, 47) }
        return r
    }
    let s = BidirectionalScrollStitcher()
    for offset in stride(from: 0, through: 540, by: 45) { _ = s.ingest(frame: frame(offset).image()) }
    guard let image = s.finishAndRender(), image.height == h + 540 else { check(false, "带折叠按钮的目录应截全"); return }
    let out = EffectRaster(image)
    check(out.matches(page, columns: rail..<w), "贴底折叠按钮旁的正文应逐像素一致")
    // 起步三帧底部偶然都有留白，仅目录按钮原位不动。不能一直把半个按钮当成固定的通栏页脚。
    let quiet = BidirectionalScrollStitcher()
    for y in [0, 125, 230, 325, 435, 540] {
        var f = frame(y)
        if y <= 230 {
            f.fill(rail, 298, w - rail, h - 298, 255, 255, 255)
            f.fill(rail, 292, w - rail, 6, y == 125 ? 255 : 90, 145, 155)
        }
        _ = quiet.ingest(frame: f.image())
    }
    if let img = quiet.finishAndRender(), img.height == image.height {
        let actual = EffectRaster(img)
        check(actual.matches(page, columns: rail..<w, rows: 550..<page.height), "起步留白不能截断后续正文")
    } else { check(false, "起步留白不应阻断正文增长") }
    let reverse = BidirectionalScrollStitcher()
    for y in [405, 315, 225, 135, 0, 135, 225, 315, 405, 495, 540] {
        _ = reverse.ingest(frame: frame(y).image())
    }
    guard let returned = reverse.finishAndRender(), returned.height == image.height else {
        check(false, "带折叠按钮的目录从中段向上折返应截全"); return
    }
    let back = EffectRaster(returned)
    check(back.matches(out, columns: rail..<w), "同一页面折返与从顶向下的正文应相同")
}

/// 从页底开始。最后 59 行页脚把目录连同折叠按钮往上推，回到页头后按钮贴底而目录往下移。
private func testPanelFromFooter() {
    let w = 460, h = 400, last = 1720, header = 62, footer = 59, rail = 110
    let ink = CGColor(gray: 0.11, alpha: 1), paper = CGColor(gray: 1, alpha: 1)
    let page = EffectRaster(width: w, height: last + h, background: paper) { ctx in
        for (i, y) in stride(from: 4, to: last + h - 10, by: 17).enumerated() {
            effectTextLine(ctx, x: 128, y: y, chars: 16 + i % 13, seed: 7 * i + 10, color: ink)
            if y + 10 < header || y >= last + h - footer {
                effectTextLine(ctx, x: 7, y: y, chars: 10, seed: i + 14, color: ink)
            }
        }
    }
    let menu = EffectRaster(width: rail, height: h, background: paper) { ctx in
        for (i, y) in stride(from: 68, to: 282, by: 19).enumerated() {
            effectTextLine(ctx, x: 7, y: y, chars: 7 + i % 4, seed: i + 100, color: ink)
        }
    }
    func frame(_ offset: Int) -> EffectRaster {
        var f = page.slice(offset, h)
        let push = max(0, offset + footer - last), start = max(0, header - offset) - push
        for y in max(0, start)..<(h - push) {
            let a = f.i(0, y), b = menu.i(0, y - start)
            f.px[a..<(a + rail * 4)] = menu.px[b..<(b + rail * 4)]
        }
        f.fill(4, 364 - push, 100, 1, 84, 84, 84)
        for x in stride(from: 4, to: 85, by: 4) { f.fill(x, 374 - push, 1, 9, 96, 96, 96) }
        return f
    }
    for step in [160, 43, -160, -43, 250, -250, -44, 159] {
        let s = BidirectionalScrollStitcher()
        let path = Array(stride(from: last, to: 0, by: -abs(step))) + [0]
        for offset in step > 0 ? path : path.reversed() {
            var f = frame(offset)
            // 上滚最后两步时目录更换高亮项。
            if step == 159, offset > 0, offset < h {
                let start = offset < step ? 75 : 97
                for y in start..<(start + 22) { for x in 4..<102 where f.lum(x, y) > 240 { f.set(x, y, 205, 217, 239) } }
            }
            // 页脚推走目录时顶部浅阴影消失。
            if step == -44, offset == last - 88 { f.fill(0, 4, rail, 2, 254, 254, 254) }
            if abs(step) == 250, offset == last - abs(step) {
                // 目录中段整行高亮，换行时上下两段原位笔画都比一次滚动短。
                for y in 176..<210 { for x in 4..<102 where f.lum(x, y) > 240 { f.set(x, y, 205, 217, 239) } }
            }
            _ = s.ingest(frame: f.image())
        }
        guard let output = s.finishAndRender(), output.height == page.height else {
            check(false, "滚过带页头和页脚的目录时应截全，步长 \(step)"); continue
        }
        let out = EffectRaster(output)
        check(out.matches(page, columns: 0..<rail, rows: 0..<header), "页头文字应保留，步长 \(step)")
        check(out.matches(page, columns: 0..<rail, rows: (out.height - footer)..<out.height), "页脚压住的范围须保留，步长 \(step)")
        check(out.matches(page, columns: rail..<w), "侧栏旁的全部正文应保留，步长 \(step)")
    }
    // 从中段折返时，某一端可能已经截完，目录才在另一端得到确认。起步第一帧含整行高亮。
    let down = Array(stride(from: 200, to: last, by: 173)) + [last]
    let up = Array(stride(from: last - 200, to: 0, by: -173)) + [0]
    let turns = [[127, 0] + down, [last - 110, last] + up, [306, 118, 0] + down,
                 [822, 626, 445, 255, 109, 0] + down, [822, 1005, 1205, 1410, last] + up,
                 [1116, 1275, 1481, last] + up, [611, 830, 1010, 1220, 1420, 1610, last] + up]
    for (i, offsets) in turns.enumerated() {
        let s = BidirectionalScrollStitcher()
        for (index, y) in offsets.enumerated() {
            var f = frame(y)
            if (index == 0 && (3...4).contains(i)) || (i == 5 && index == 1) || (i == 6 && index < 4) {
                let start = 80 + (index % 2) * 90
                for row in start..<(start + 51) { for x in 4..<102 where f.lum(x, row) > 240 { f.set(x, row, 205, 217, 239) } }
            }
            _ = s.ingest(frame: f.image())
        }
        guard let image = s.finishAndRender(), image.height == page.height else {
            check(false, "中途起步折返后应到达两端，路线 \(i)"); continue
        }
        let actual = EffectRaster(image)
        check(actual.matches(page, columns: rail..<w), "折返后逐像素核对所有正文，路线 \(i)")
        check(actual.matches(page, columns: 0..<rail, rows: 0..<header), "折返后页头应保留，路线 \(i)")
        check(actual.matches(page, columns: 0..<rail, rows: (page.height - footer)..<page.height), "折返后页脚应保留，路线 \(i)")
    }
}

/// 目录下有一块一直贴底的异色卡片。快滚步长超过卡片上方的可见高度，但两帧仍然有重叠。
/// 正文逐像素连续，最末一份卡片须按末帧保留。
private func testTallDockedCard() {
    let w = 480, h = 400, edge = 362, card = 243, last = 1330
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.1, alpha: 1)
    let page = EffectRaster(width: w, height: h + last, background: paper) { ctx in
        for (i, y) in stride(from: 3, to: h + last - 11, by: 18).enumerated() {
            effectTextLine(ctx, x: 15 + i % 6, y: y, chars: 21 + i % 15, seed: 181 + i, color: ink)
        }
    }
    let menu = EffectRaster(width: w - edge, height: h, background: paper) { ctx in
        for (i, y) in stride(from: 12, to: card - 10, by: 18).enumerated() {
            effectTextLine(ctx, x: 5, y: y, chars: 8 + i % 4, seed: 241 + i, color: ink)
        }
    }
    func frame(_ y: Int) -> EffectRaster {
        var r = page.slice(y, h)
        for row in 0..<card {
            let a = r.i(edge, row), b = menu.i(0, row)
            r.px[a..<(a + 4 * menu.width)] = menu.px[b..<(b + 4 * menu.width)]
        }
        r.fill(edge, card, menu.width, h - card, 207, 217, 229)
        r.fill(edge + 8, card + 16, 62, 4, 75, 83, 90)
        return r
    }
    for up in [false, true] {
        let s = BidirectionalScrollStitcher()
        for pos in [0, 74, 165, 290, 386, 666, 778, 864, 944, 1040, 1155, 1260, last] {
            _ = s.ingest(frame: frame(up ? last - pos : pos).image())
        }
        guard let image = s.finishAndRender(), image.height == page.height else {
            check(false, "底部异色卡片不应影响正文续接，向上 \(up)"); continue
        }
        let out = EffectRaster(image), end = frame(last)
        check(out.matches(page, columns: 0..<edge), "跨过贴底卡片后正文不能重复，向上 \(up)")
        let i = end.i(0, card), j = out.i(0, last + card)
        check(out.px[j...].sameBytes(as: end.px[i...]), "最末帧的卡片应保留，向上 \(up)")
    }
}

/// 深色缩略图吸顶前随页面移动，吸顶后正文仍应连续。
private func testBeforeStickyPhoto() {
    let w = 420, h = 320, end = 910, rail = 83, header = 240
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.15, alpha: 1)
    let page = EffectRaster(width: w, height: h + end, background: paper) { ctx in
        for (i, y) in stride(from: 3, to: h + end - 10, by: 17).enumerated() {
            effectTextLine(ctx, x: 100, y: y, chars: 17 + i % 13, seed: i * 5 + 620, color: ink)
        }
    }
    var menu = EffectRaster(width: rail, height: h, background: paper) { ctx in
        for (i, y) in stride(from: 11, to: 131, by: 19).enumerated() {
            effectTextLine(ctx, x: 5, y: y, chars: 5 + i % 3, seed: i + 128, color: ink)
        }
    }
    for y in 135..<227 {
        let v: UInt8 = y.isMultiple(of: 2) ? 30 : 31
        menu.fill(5, y, 70, 1, v, v, v)
    }
    func frame(_ y: Int) -> EffectRaster {
        var f = page.slice(y, h)
        let top = max(0, header - y)
        for row in top..<h {
            let src = menu.i(0, row - top), dst = f.i(0, row)
            f.px[dst..<(dst + rail * 4)] = menu.px[src..<(src + rail * 4)]
        }
        return f
    }
    let s = BidirectionalScrollStitcher()
    for y in stride(from: 0, through: end, by: 35) { _ = s.ingest(frame: frame(y).image()) }
    let image = s.finishAndRender()
    guard let image, image.height == page.height else { check(false, "缩略图场景须到达末帧"); return }
    let result = EffectRaster(image)
    check(result.matches(page, columns: rail..<w), "深色缩略图吸顶时，旁边的正文保持原像素")
}

/// 高亮条、底部按钮和细横线比文字宽得多，测试两侧分栏。
private func testWideMenuHighlight(recolor: Bool) {
    let w = 760, h = 420, rail = 148, end = recolor ? 2100 : 830
    let paper = CGColor(gray: 0.07, alpha: 1), ink = CGColor(gray: 0.92, alpha: 1)
    for right in [false, true] {
        func x(_ left: Int, _ width: Int) -> Int { right ? w - left - width : left }
        let page = EffectRaster(width: w, height: h + end, background: paper) { ctx in
            for (i, y) in stride(from: 4, to: end + h - 12, by: 19).enumerated() {
                effectTextLine(ctx, x: right ? 36 : 164, y: y, chars: 30 + i % 8, seed: 4321 + i, color: ink)
            }
        }
        let menu = EffectRaster(width: w, height: h, background: paper) { ctx in
            for i in 0..<12 {
                effectTextLine(ctx, x: right ? w - 74 : 8, y: 24 + 19 * i, chars: 5 + i % 2, seed: 1200 + i, color: ink)
            }
        }
        let line = right ? 2 : 1
        func frame(_ offset: Int) -> EffectRaster {
            var r = page.slice(offset, h)
            for y in 0..<h {
                let i = r.i(x(0, rail), y)
                r.px[i..<(i + rail * 4)] = menu.px[i..<(i + rail * 4)]
            }
            r.fill(x(rail, line), 0, line, h, 67, 73, 84)
            if recolor {
                // 已看到一次固定目录，之后几乎每帧都有整行换色。文字轮廓仍在原位。
                let start = 40 + max(0, min(7, offset / 250 - 1)) * 19
                for y in start..<(start + 19) {
                    for j in 5..<139 where r.lum(x(j, 1), y) < 30 { r.set(x(j, 1), y, 69, 76, 83) }
                }
            } else { r.fill(x(78, 61), 40 + offset / 180 * 19, 61, 16, 33, 38, 45) }
            r.fill(x(8, 131), h - 25, 131, 1, 48, 54, 61)
            r.fill(x(78, 61), h - 20, 61, 16, 33, 38, 45)
            return r
        }
        let s = BidirectionalScrollStitcher()
        let path = recolor ? Array(stride(from: 0, to: end, by: 250)) : [0, 62, 166, 332, 527, 652]
        for p in path + [end] { _ = s.ingest(frame: frame(p).image()) }
        guard let image = s.finishAndRender(), image.height == h + end else { check(false, "带整行高亮的目录应截全"); return }
        let result = EffectRaster(image)
        let body = right ? 0..<(w - rail - line) : (rail + line)..<w
        let divider = x(rail, line)
        check((0..<image.height).allSatisfy { result.px[result.i(divider, $0)] == 67 }, "两栏之间的分隔线不应被切断")
        check(result.matches(page, columns: body), "高亮变化时逐像素保留所有滚动列，右侧 \(right)")
    }
}

/// 页边只有一个固定按钮。大步滚动时，同一页面位置在另一帧只有一个方向能看到。
/// 短步收尾后仍应只有一份完整图标，不能把相邻帧里的半个按钮拼进来。
private func testControlNearEnd() {
    let w = 640, h = 360, end = 1540
    let white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.14, alpha: 1)
    let page = EffectRaster(width: w, height: h + end, background: white) { ctx in
        for (i, y) in stride(from: 6, to: end + h - 15, by: 17).enumerated() {
            effectTextLine(ctx, x: 21, y: y, chars: 37 + i % 6, seed: i + 33, color: ink)
        }
    }
    for mode in 0..<4 {
        let above = mode % 2 == 1, detailed = mode >= 2
        let iconY = above ? 32 : h - 66
        func frame(_ offset: Int) -> EffectRaster {
            var r = page.slice(above ? end - offset : offset, h)
            r.fill(578, iconY, 43, 34, 39, 93, 209)
            r.fill(596, iconY + 9, 8, 14, 253, 253, 253)
            // 带有足够多静止细线时能确认整列，只有图标时则只处理它实际盖住的部分。
            if detailed {
                for i in 0..<6 { r.fill(585, iconY + 2 + i * 5, 16 + i % 2, 2, 240, 241, 242) }
            }
            return r
        }
        let s = BidirectionalScrollStitcher()
        for d in [0, 18, 43, 61, 202, 338, 504, 648, 801, 954, 1088, 1250, 1403, 1531, end] {
            _ = s.ingest(frame: frame(d).image())
        }
        guard let image = s.finishAndRender(), image.height == page.height else {
            check(false, "大步滚动后应保留整页，向上 \(above)"); continue
        }
        let out = EffectRaster(image)
        let expected = frame(0)
        func same(_ start: Int) -> Bool {
            (0..<image.height).allSatisfy { y in
                let button = (start..<(start + 34)).contains(y)
                let ref = button ? expected : page
                let i = out.i(570, y), j = ref.i(570, button ? iconY + y - start : y)
                let n = (w - 570) * 4
                return out.px[i..<(i + n)].sameBytes(as: ref.px[j..<(j + n)])
            }
        }
        check(same(iconY) || same(end + iconY), "贴边按钮只留一份完整原图，向上 \(above)，细线 \(detailed)")
    }
}

/// 从中段快滚到顶时，每对帧的正文重叠不足以连续两步确认侧栏。折返后才确认，旧端帧也已撤出缓存。
/// 3px 高亮特意放在行特征的采样列上；相同大小、却随正文走的色块应保留。
private func testLatePanelHighlight() {
    let w = 320, h = 240, top = 30, bottom = 24, start = 810, end = 1200
    var page = EffectRaster(width: w, height: end + h, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 5, to: end + h, by: 18).enumerated() {
            effectTextLine(ctx, x: 108, y: y, chars: 5 + i * 7 % 16, seed: i / 4, color: CGColor(gray: 0.2, alpha: 1))
        }
    }
    for y in 0..<page.height {
        let v = UInt8(truncatingIfNeeded: ((y ^ (y >> 5)) * 179) >> 2)
        page.fill(97, y, 7, 1, v, v, v)
    }
    page.fill(104, 124, 3, 12, 30, 110, 230)
    let menu = EffectRaster(width: 92, height: h - top - bottom, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        ctx.setFillColor(CGColor(gray: 0.72, alpha: 1)); ctx.fill(CGRect(x: 90, y: 0, width: 2, height: h))
        for (i, y) in stride(from: 12, to: h - top - bottom - 14, by: 18).enumerated() {
            effectTextLine(ctx, x: 8, y: y, chars: 7 + i % 2, seed: 700 + i, color: CGColor(gray: 0.25, alpha: 1))
        }
    }
    func sidebar(in r: inout EffectRaster, offset: Int, from y: Int, at dest: Int) {
        let src = menu.i(0, y), dst = r.i(0, dest), n = menu.width * 4
        r.px.replaceSubrange(dst..<(dst + n), with: menu.px[src..<(src + n)])
        let lit = 20 + (offset / 150 % 8) * 18
        if (lit..<(lit + 12)).contains(y) { r.fill(5, dest, 3, 1, 30, 110, 230) }
    }
    func bars(_ r: inout EffectRaster) {
        r.fill(0, 0, w, top, 239, 242, 245)
        r.fill(0, r.height - bottom, w, bottom, 42, 44, 49)
        for x in stride(from: 14, to: 104, by: 9) {
            r.fill(x, 10, 3, 10, 51, 51, 51)
            r.fill(x, r.height - bottom + 7, 3, 10, 201, 201, 201)
        }
        r.fill(0, top - 2, w, 2, 181, 181, 181)
    }
    let st = BidirectionalScrollStitcher(undoByteBudget: 1)
    for offset in [start, 657, 521, 364, 222, 69, 0, 0, 151, 309, 440, 593, 744, 902, 1033, 1186, end] {
        var frame = page.slice(offset, h)
        for y in 0..<menu.height { sidebar(in: &frame, offset: offset, from: y, at: top + y) }
        bars(&frame)
        _ = st.ingest(frame: frame.image())
    }
    bars(&page)
    check(st.finishAndRender().map { EffectRaster($0).matches(page, columns: menu.width..<w) } == true,
          "从中段快滚折返时，目录高亮与正文色块相同也要保留完整正文")
}

private enum FooterTexture { case plain, animated, fixedInk }

/// 目录和页头、页脚都是同一深灰底色。页面上的浅网纹跟着正文走，目录里的同色网纹固定在视口。
private func testPageFollowingPanelTexture(_ footer: FooterTexture = .plain) {
    let width = 320, height = 220, pageHeight = 1160, menuWidth = 72, start = 456
    let headerEnd = 142, footerStart = 891, dynamicX = 54
    let menuColumns = 0..<menuWidth
    var page = EffectRaster(width: width, height: pageHeight, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: pageHeight, by: 17).enumerated() {
            effectTextLine(ctx, x: 93 + i % 3, y: y, chars: 9 + i % 13, seed: i + 711, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    func texture(_ r: inout EffectRaster, row: Int, phase: Int) {
        for x in 0..<menuWidth where (x % 4 + phase) % 4 == 0 { r.set(x, row, 32, 32, 35) }
    }
    page.fill(0, 0, menuWidth, pageHeight, 31, 31, 34)
    for y in 0..<pageHeight where y < headerEnd || y >= footerStart {
        if footer == .animated && y >= footerStart && y.isMultiple(of: 5) { continue }
        texture(&page, row: y, phase: y)
    }
    var menu = EffectRaster(width: menuWidth, height: height, background: CGColor(gray: 0, alpha: 1))
    menu.fill(0, 0, menuWidth, height, 31, 31, 34)
    for y in 24..<66 { texture(&menu, row: y, phase: y) }
    for (i, y) in stride(from: 8, to: height - 3, by: 17).enumerated() {
        menu.fill(6 + i % 3, y, 59 + i % 4, 3, 203, 212, 215)
    }
    // 窄目录在屏幕坐标不动，两旁却能看见页脚。每行的位置变化用来区分目录与竖直分隔线。
    func marker(_ row: Int) -> Int { 24 + row % 19 }
    if footer == .fixedInk {
        for y in 0..<height { menu.fill(marker(y), y, 3, 1, 173, 96, 219) }
    }
    let steps = [start, 405, 350, 299, 244, 191, 138, 85, 34, 0, 58, 111, 164, 218, 273, 326, 381, 435,
                 487, 542, 597, 652, 707, 762, 815, 870, 925, pageHeight - height]
    let st = BidirectionalScrollStitcher()
    for (frameNo, offset) in steps.enumerated() {
        var frame = page.slice(offset, height)
        for y in 0..<height where (headerEnd..<footerStart).contains(offset + y) {
            let from = menu.i(0, y), to = frame.i(0, y), n = 4 * menuWidth
            frame.px.replaceSubrange(to..<(to + n), with: menu.px[from..<(from + n)])
        }
        // 同页的窄块在两次曝光间变色，旁边的页脚网纹按页面坐标完全一致。
        if footer == .animated {
            for y in 0..<height where offset + y >= footerStart {
                frame.fill(dynamicX, y, menuWidth - dynamicX, 1, 31, 31, 34)
                for x in dynamicX..<menuWidth where x % 4 == frameNo % 4 { frame.set(x, y, 32, 32, 35) }
            }
        }
        if footer == .fixedInk {
            for y in 0..<height where offset + y >= footerStart {
                frame.fill(marker(y), y, 3, 1, 173, 96, 219)
            }
        }
        _ = st.ingest(frame: frame.image())
    }
    guard let image = st.finishAndRender(), image.width == width, image.height == pageHeight else {
        check(false, "深灰目录折返应涵盖完整页面"); return
    }
    let result = EffectRaster(image)
    let footerColumns = footer == .animated ? 0..<dynamicX : menuColumns
    if footer == .fixedInk {
        let overlap = 944..<1048
        check(result.matches(page, columns: 0..<22, rows: overlap) && result.matches(page, columns: 48..<menuWidth, rows: overlap),
              "固定目录窄笔画两侧有多次曝光的页脚浅纹应逐像素保留")
    } else {
        check(result.matches(page, columns: footerColumns, rows: footerStart..<pageHeight), footer == .animated
              ? "同一行有动态内容时，已随页面走的页脚网纹仍应逐像素保留" : "随页面走的页脚浅网纹应逐像素保留")
        if footer == .animated {
            let noIsolatedFill = (footerStart..<pageHeight).filter { $0.isMultiple(of: 5) }.allSatisfy { y in
                (dynamicX..<menuWidth).contains { result.px[result.i($0, y)] == 32 }
            }
            check(noIsolatedFill, "随页面走的页脚网纹之间单行间隔不应被涂上孤立 1px 侧栏补色")
        }
    }
    check(result.matches(page, columns: menuColumns, rows: 0..<headerEnd), "随页面走的页头浅网纹应逐像素保留")
    check(result.matches(page, columns: menuWidth..<width), "动态页脚和固定侧栏都不能影响正文")
}

/// 目录吸顶时才出现的白底横幅。正文从半透明阴影下经过，横幅两端与目录同底色。
private func testLateBannerAcrossPanels() {
    let w = 360, h = 260, header = 109, border = 206, shadow = border - 3
    let left = 72, right = 287, offsets = [0, 49, 95, 137, 183, 234, 290, 337, 392, 449, 503, 551, 613]
    let last = offsets.last!, white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.2, alpha: 1)
    let page = EffectRaster(width: w, height: h + last, background: white) { ctx in
        for (i, y) in stride(from: 3, to: h + last, by: 17).enumerated() {
            effectTextLine(ctx, x: 94 + i % 4, y: y, chars: 12 + i % 8, seed: 1771 + i, color: ink)
        }
    }
    let panel = EffectRaster(width: w, height: h, background: white) { ctx in
        for (i, y) in stride(from: 11, to: h - 10, by: 18).enumerated() where !(y..<(y + 11)).overlaps(shadow..<(border + 2)) {
            effectTextLine(ctx, x: 6, y: y, chars: 5 + i % 2, seed: 623 + i, color: ink)
            effectTextLine(ctx, x: right + 6, y: y, chars: 5, seed: 138 + i, color: ink)
        }
        ctx.setFillColor(ink); ctx.fill(CGRect(x: 11, y: shadow - 1, width: 13, height: 1))
    }
    func frame(_ offset: Int, banner: Bool) -> EffectRaster {
        var r = page.slice(offset, h)
        let top = max(0, header - offset)
        for y in top..<h {
            for xs in [0..<left, right..<w] {
                let src = panel.i(xs.lowerBound, y - top), dst = r.i(xs.lowerBound, y), n = xs.count * 4
                r.px.replaceSubrange(dst..<(dst + n), with: panel.px[src..<(src + n)])
            }
        }
        if banner {
            for (i, shade) in [2, 7, 18].enumerated() {
                for x in 0..<w {
                    let j = r.i(x, shadow + i)
                    for k in j..<(j + 3) { r.px[k] = UInt8(Int(r.px[k]) * (255 - shade) / 255) }
                }
            }
            r.fill(0, border, w, h - border, 255, 255, 255)
            r.fill(0, border, w, 2, 141, 152, 160)
            for x in stride(from: 5, to: w - 8, by: 31) { r.fill(x, border + 12, 6, 19, 36, 92, 161) }
        }
        return r
    }
    func checkBanner(_ img: CGImage?, at offset: Int, label: String) {
        guard let img, img.height == offset + h else { check(false, "\(label)应接到最后一帧"); return }
        let result = EffectRaster(img), source = frame(offset, banner: true)
        let cut = source.i(0, shadow), end = source.px.count
        check(result.px.suffix(end - cut).sameBytes(as: source.px[cut..<end]), "\(label)应逐像素保留横幅、阴影和两侧按钮")
        check(result.matches(page.slice(0, offset + h), columns: left..<right, rows: 0..<(offset + shadow)),
              "\(label)横幅以上的正文应保留原图")
    }
    for dismiss in [false, true] {
        let s = BidirectionalScrollStitcher()
        for offset in offsets { _ = s.ingest(frame: frame(offset, banner: offset >= header && (!dismiss || offset < offsets[offsets.count - 2])).image()) }
        if dismiss {
            // 关闭横幅后预览立即恢复最后一段正文。
            if let view = s.renderPreview(crossPx: w, longPx: last + h) {
                let r = EffectRaster(view.image)
                check(r.matches(page, columns: left..<right, rows: (last + border)..<(last + h)),
                      "横幅关闭后应保留末帧的全部正文")
            } else { check(false, "横幅关闭后应能预览") }
            check(s.undoLastAppend() && s.undoLastAppend(), "可撤回关闭横幅后的两步")
            checkBanner(s.finishAndRender(), at: offsets[offsets.count - 3], label: "撤回后")
        } else {
            checkBanner(s.finishAndRender(), at: last, label: "导出")
        }
    }

    // 横幅关闭后，最后一步跨过整项，表格的横线在两帧同一行重合，同时也按正文位移对得上。
    // 目录固定在一边，正文中的分隔线与文字仍应保留。
    let table = BidirectionalScrollStitcher(), previous = offsets[offsets.count - 2]
    let period = last - previous, start = previous + border
    for offset in offsets {
        var r = frame(offset, banner: offset >= header && offset < offsets[offsets.count - 4])
        for y in 0..<h where offset + y >= start {
            let phase = (offset + y - start) % period
            r.fill(left, y, right - left, 1, 255, 255, 255)
            if phase < 2 { r.fill(0, y, w, 1, 141, 152, 160) }
            if (12..<35).contains(phase) {
                for x in stride(from: left + 13, to: right - 8, by: 21) { r.fill(x, y, 4, 1, 45, 77, 101) }
            }
        }
        _ = table.ingest(frame: r.image())
    }
    guard let image = table.finishAndRender(), image.height == last + h else { check(false, "周期表格应接到最后一帧"); return }
    let result = EffectRaster(image)
    check(result.px[result.i(w / 2, last + border)] == 141, "跨过整项时保留正文表格的横线")
    check(result.px[result.i(left + 13, last + border + 12)] == 45, "表格分隔线后的正文不能被底栏截断")
}

/// 两次矮选区曝光之间的横线只能从上下文取得，必须完整保留它覆盖的所有列。
private func testFullWidthRuleInContextGap() {
    let width = 384, height = 260, rail = 284, selection = 102..<158, line = 183
    var page = EffectRaster(width: width, height: 880, background: CGColor(gray: 0.1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 3, to: 880, by: 17).enumerated() {
            effectTextLine(ctx, x: 9 + i % 4, y: y, chars: 14 + i % 12, seed: i + 200, color: CGColor(gray: 0.65, alpha: 1))
        }
    }
    page.fill(0, line - 4, width, 10, 18, 21, 23)
    for entersRail in [true, false] {
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        for offset in [0, 112, 171, 216, 280, 333, 397, 468, 532, 593] {
            var frame = page.slice(offset, height)
            frame.fill(rail, 0, width - rail, height, 18, 21, 23)
            for (i, y) in stride(from: 6, to: height - 4, by: 9).enumerated() {
                frame.fill(rail + 3 + i % 7, y, 83 + i % 5, 3, 113, 70, 55)
            }
            frame.fill(0, line - offset, entersRail ? width : rail, 2, 201, 211, 223)
            _ = s.ingest(frame: frame.image())
        }
        let picture = s.finishAndRender().map { EffectRaster($0) }
        guard let out = picture, out.height == selection.count + 593 else { check(false, "矮选区分隔线场景须到达末帧"); continue }
        let row = line - selection.lowerBound
        var expected = page.slice(selection.lowerBound, out.height)
        let end = entersRail ? width : rail
        expected.fill(0, row, end, 2, 201, 211, 223)
        check(out.matches(expected, columns: 0..<rail), "跨越矮选区时正文和整条横线都应完整")
        if entersRail {
            check(out.matches(expected, columns: rail..<width, rows: row..<(row + 2)), "横跨固定栏的整宽横线应保留到最后一列")
        }
    }
}
