import CoreGraphics
import Foundation
import MSnipCore

/// 每帧按页面坐标画正文，按视口坐标画底色和侧栏。测试只从公开预览读取定位，
/// 能区分「输出还没变长」与「已经错误地锁定了某个旧位置」。
private struct TrackerViewport {
    let width = 216, height: Int
    init(height: Int = 144) { self.height = height }

    func frame(at top: Int, _ pixel: (Int, Int, Int) -> UInt8) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let color = pixel(x, y, top + y), i = (y * width + x) * 4
                bytes[i] = color; bytes[i + 1] = color; bytes[i + 2] = color
            }
        }
        return EffectRaster(width: width, height: height, px: bytes).image()
    }

    /// 相邻两行物理像素相同。窄列中每两行的图案来自页内行号，其他列留白。
    func narrowMarks(_ x: Int, _ pageY: Int) -> Bool {
        guard (67..<95).contains(x) else { return false }
        var bits = UInt32(pageY / 2 + 1) &* 0x9e3779b9
        bits = (bits ^ (bits >> 16)) &* 0x85ebca6b
        return (bits >> ((x - 67) / 2)) & 1 == 1
    }

    func sidebar(_ x: Int, _ y: Int) -> UInt8 {
        UInt8((x &* 37 ^ y &* 13 ^ (y >> 2)) & 127)
    }
}

private func trackerTop(_ stitcher: BidirectionalScrollStitcher) -> Int? {
    stitcher.renderPreview(crossPx: 32, longPx: 36)?.viewStartPx.map { $0 - stitcher.prependedLengthPx }
}

/// 浏览器滚动条出现或隐去时，正文可用宽度改变。每张卡片都有相同的操作栏，
/// 原地换行后不能跳到旧卡片。换行时不能接长，后续只能按真实移动量接入。
private func testStationaryReflowAtEdge() {
    let w = 640, h = 400
    let white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.14, alpha: 1)
    let page = EffectRaster(width: w, height: 2400, background: white) { ctx in
        for (i, y) in stride(from: 6, to: 2380, by: 18).enumerated() {
            let k = i % 26
            effectTextLine(ctx, x: 20, y: y, chars: 56 + k % 5, seed: k < 10 ? k : i, color: ink)
        }
    }
    for down in [true, false] {
        let s = BidirectionalScrollStitcher()
        func frame(_ d: Int, reflow: Bool) -> CGImage {
            var r = page.slice(down ? d : 2000 - d, h)
            if reflow {
                r.fill(w - 15, 0, 15, h, 214, 216, 218)
                // 不同段落的换行和右对齐的控件发生变化。仍保留分散在各处的原位正文。
                for y in [51, 163, 289] {
                    r.fill(398, y, 192, 21, 255, 255, 255)
                    r.fill(421, y + 4, 98, 6, 80, 83, 86)
                }
            }
            return r.image()
        }
        for d in stride(from: 0, through: 1500, by: 100) { _ = s.ingest(frame: frame(d, reflow: false)) }
        let before = s.renderFinalImage()
        // 光标和目录高亮同时变化，两处相距很远，滚动条并未改变。
        var hover = page.slice(down ? 1500 : 500, h)
        hover.fill(100, 43, 26, 17, 138, 158, 173)
        hover.fill(431, 262, 32, 21, 136, 166, 197)
        let paused = s.ingest(frame: hover.image())
        check(paused == .unchanged && trackerTop(s) == (down ? 1500 : -1500) && equalPixels(s.renderFinalImage(), before),
              "停留时两处局部变化不应跳向其他重复段落，向下 \(down)")
        let stay = s.ingest(frame: frame(1500, reflow: true))
        check(stay == .unchanged && trackerTop(s) == (down ? 1500 : -1500) && equalPixels(s.renderFinalImage(), before),
              "滚动条显隐时分散的正文仍在原位，不应失步或改写旧图，向下 \(down)")
        _ = s.ingest(frame: frame(1570, reflow: true))
        check(s.totalHeightPx == 1970 && trackerTop(s) == (down ? 1570 : -1570),
              "原地换行后应按下一帧实测的 70 像素续接，向下 \(down)")
    }
}

/// 两张版本卡片的下载说明完全相同，因而同时出现向前和往回两种解释。
/// 整段正文能排除另一处时，首步也能接上。两段相同则无论有没有历史都不能猜。
private func testCompetingCardFooter() {
    let w = 560, h = 400
    let white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.14, alpha: 1)
    let base = EffectRaster(width: w, height: 1200, background: white) { ctx in
        for (i, y) in stride(from: 5, to: 1180, by: 18).enumerated() {
            effectTextLine(ctx, x: 20, y: y, chars: 51 + i % 6, seed: i + 120, color: ink)
        }
    }
    for start in [nil, 440, 690] as [Int?] {
        var page = base
        let period = w * 360 * 4
        if let start {
            // 440 的反向落点只有视口外沿 50 行会不同。690 在正文里也能排除反向落点。
            let i = page.i(0, start), j = page.i(0, 790)
            page.px[(i + period)..<(j + period)] = base.px[i..<j]
        } else {
            // 完整周期。连最后 40 行也按同一周期延续。
            let i = page.i(0, 440)
            page.px[(i + period)..<(i + period * 2)] = base.px[i..<(i + period)]
            page.px[(i + period * 2)...] = base.px[i..<page.i(0, 480)]
        }
        for up in [false, true] {
            func orient(_ image: CGImage) -> CGImage {
                up ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
            }
            // 中央两列分别盖上小块阴影和指针。干净列仍能证明位移时可接，
            // 仅凭覆盖物本身的变化不能把完整周期判成唯一落点。
            let obscured = BidirectionalScrollStitcher()
            _ = obscured.ingest(frame: orient(page.slice(640, h).image()))
            var changed = page.slice(800, h)
            changed.fill(185, 0, 16, 7, 80, 80, 80)
            for y in 96..<134 {
                changed.fill(314, y, 12, 1, y.isMultiple(of: 2) ? 40 : 170, 65, 81)
            }
            let moved = obscured.ingest(frame: orient(changed.image()))
            if start == 690 {
                check(moved == .appended(addedPx: 160, totalHeightPx: 560) && trackerTop(obscured) == (up ? -160 : 160),
                      "少数列的局部遮挡不能否决完整的重叠正文，向上 \(up)")
            } else {
                check(obscured.totalHeightPx == h, "重复正文上方的遮挡不能决定方向，向上 \(up)")
            }
            // 窗口上沿几行阴影同时落在所有列上。正文足以排除反向落点才可继续，完整周期仍须拒绝。
            let shadowed = BidirectionalScrollStitcher()
            _ = shadowed.ingest(frame: orient(page.slice(640, h).image()))
            var edge = page.slice(800, h)
            for r in 0..<4 { edge.fill(0, r, w, 1, UInt8(71 + r * 19), 98, 138) }
            let shadow = shadowed.ingest(frame: orient(edge.image()))
            if start == 690 {
                check(shadow == .appended(addedPx: 160, totalHeightPx: 560)
                      && equalPixels(shadowed.finishAndRender(), orient(page.slice(640, 560).image())),
                      "所有列都有边缘阴影时仍须核准唯一位移，并从上一帧补回正文，向上 \(up)")
            } else {
                check(shadowed.totalHeightPx == h, "不能用边缘阴影选择重复正文的滚动方向，向上 \(up)")
            }
            let forward = [0, 120, 240, 355, 475, 545, 620, 640]
            for offsets in [[640], forward, forward + [612]] {
                let s = BidirectionalScrollStitcher()
                for offset in offsets { _ = s.ingest(frame: orient(page.slice(offset, h).image())) }
                let before = s.renderFinalImage()
                let step = s.ingest(frame: orient(page.slice(800, h).image()))
                if start == 690 {
                    let expected = offsets.count == 1 ? page.slice(640, 560) : page
                    check(step == .appended(addedPx: 160, totalHeightPx: expected.height)
                          && equalPixels(s.finishAndRender(), orient(expected.image())),
                          "卡片正文否决回看时按实际位移续接，每行只出现一次，轨迹 \(offsets)，向上 \(up)")
                } else {
                    check(equalPixels(s.finishAndRender(), before), "两处都说得通时不接长，轨迹 \(offsets)，重复起点 \(start ?? -1)，向上 \(up)")
                }
            }
        }
    }
}

/// 连续列表出现完整的周期时，两个方向的画面都能逐行对上。
/// 周期短于视口会消掉其中一个方向的唯一地标，长于视口时较小的重叠可能只在边缘。
private func testOpposingExactOverlaps() {
    let w = 560, h = 400, white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.14, alpha: 1)
    for (period, distance) in [(260, 140), (420, 340)] {
        let page = EffectRaster(width: w, height: period, background: white) { ctx in
            for (i, y) in stride(from: 5, to: period, by: 18).enumerated() {
                effectTextLine(ctx, x: 20, y: y, chars: 51 + i % 6, seed: i + 120, color: ink)
            }
        }
        func frame(_ top: Int) -> CGImage {
            var output = EffectRaster(width: w, height: h, background: white)
            for y in 0..<h {
                let i = page.i(0, (top + y) % period), j = output.i(0, y)
                output.px[j..<(j + w * 4)] = page.px[i..<(i + w * 4)]
            }
            return output.image()
        }
        let first = frame(0), next = frame(distance)
        for reverse in [true, false] {
            let s = BidirectionalScrollStitcher()
            let before = reverse ? next : first
            _ = s.ingest(frame: before)
            let step = s.ingest(frame: reverse ? first : next)
            check(step.lostOverlap && trackerTop(s) == nil && equalPixels(s.finishAndRender(), before),
                  "两个方向都精确重合时，不能用票数选择短位移，周期 \(period)，倒放 \(reverse)")
        }
    }
}

/// 大步滚动后，真正的重叠文字几乎全部落在两帧的外沿。
/// 中央短短一列碰巧像反向滚动，不能只根据这一列放弃已核准的大段正文。
private func testWideOverlapAtViewportEdge() {
    let w = 560, h = 400, dy = 294
    let white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.14, alpha: 1)
    let source = EffectRaster(width: w, height: h + dy, background: white) { ctx in
        for (i, y) in stride(from: 5, to: 680, by: 18).enumerated() where !(330..<360).contains(y) {
            effectTextLine(ctx, x: 20, y: y, chars: 51 + i % 6, seed: i + 120, color: ink)
        }
    }
    var page = source
    for y in 120..<166 {
        let i = page.i(140, y), j = page.i(140, y + 120 + dy)
        page.px[j..<(j + 88 * 4)] = source.px[i..<(i + 88 * 4)]
    }
    for up in [false, true] {
        let s = BidirectionalScrollStitcher()
        _ = s.ingest(frame: page.slice(up ? dy : 0, h).image())
        let step = s.ingest(frame: page.slice(up ? 0 : dy, h).image())
        check(step == .appended(addedPx: dy, totalHeightPx: h + dy) && equalPixels(s.finishAndRender(), page.image()),
              "小片反向地标不应遮掉视口边缘的完整正文，向上 \(up)")
        // 起步快甩前可能已经滚动了十几像素，此时目录尚未确认，还可能受页脚推挤。
        for smallStart in [0, 6, 12] {
            let pinned = BidirectionalScrollStitcher()
            let path = smallStart == 0 ? [0, dy] : [0, smallStart, dy]
            for y in path.map({ up ? dy - $0 : $0 }) {
                var f = page.slice(y, h)
                f.fill(0, 0, 123, h, 255, 255, 255)
                for k in 0..<h {
                    let row = k + (y > dy / 2 ? 29 + y - dy : y)
                    for x in stride(from: 4, to: 100, by: 3) where (x * row + row / 5) % 11 < 5 {
                        f.fill(x, k, 2, 1, 43, 67, 100)
                    }
                }
                _ = pinned.ingest(frame: f.image())
            }
            let intact = pinned.finishAndRender().map { image in
                guard image.height == page.height else { return false }
                let out = EffectRaster(image)
                return (0..<page.height).allSatisfy { y in
                    let lo = page.i(124, y), hi = page.i(w, y)
                    return out.px[lo..<hi].sameBytes(as: page.px[lo..<hi])
                }
            }
            check(intact == true, "快甩时被页脚推挤的目录不能压过完整正文，向上 \(up)，起步 \(smallStart)")
        }
    }
}

/// 页脚推挤最边上一格目录时，中央各列的正文仍然完整。若同样的分歧发生在正文里则不能接。
private func testLocalMenuMovement() {
    let w = 560, h = 400, step = 180
    let page = EffectRaster(width: w, height: h + step, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 5, to: h + step - 12, by: 17).enumerated() where !(160..<230).contains(y) {
            effectTextLine(ctx, x: 112, y: y, chars: 39 + i % 8, seed: 341 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }
    for x in [4, 207] {
        func frame(_ y: Int) -> CGImage {
            var f = page.slice(y, h)
            f.fill(x - 10, 0, 50, h, 255, 255, 255)
            if y == step { f.fill(x + 1, 10, 18, 8, 74, 88, 121) }
            for j in [0, 18] {
                let k = step - (y == step ? 17 : 0) + j
                f.fill(x, k, 23, 10, 72, 77, 95)
                f.fill(x + 3 + j / 2, k + 1, 6, 8, 217, 217, 216)
            }
            return f.image()
        }
        let s = BidirectionalScrollStitcher()
        _ = s.ingest(frame: frame(step))
        let result = s.ingest(frame: frame(0))
        if x == 4 {
            check(result == .appended(addedPx: step, totalHeightPx: h + step), "一格目录的独立移动不应压过整段正文")
        } else {
            check(result.lostOverlap && s.totalHeightPx == h, "正文内部存在成段反证时保留原图")
        }
    }
}

/// 卡片的相同段落落在距离原位只有两行的位置。两个候选可能同向，也可能反向。
private func testNearStationaryCard() {
    let w = 560, h = 400, jump = 298
    let source = EffectRaster(width: w, height: h + jump, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 5, to: h + jump - 12, by: 17).enumerated() where !(jump..<(jump + 30)).contains(y) {
            effectTextLine(ctx, x: 112, y: y, chars: 39 + i % 8, seed: 341 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }
    for offset in [-2, 2] {
        var page = source
        let a = page.i(0, 122), n = w * 4 * 130, b = page.i(0, 122 + jump - offset)
        page.px[b..<(b + n)] = source.px[a..<(a + n)]
        for up in [true, false] {
            let s = BidirectionalScrollStitcher()
            _ = s.ingest(frame: page.slice(up ? jump : 0, h).image())
            let step = s.ingest(frame: page.slice(up ? 0 : jump, h).image())
            check(step == .appended(addedPx: jump, totalHeightPx: h + jump) && equalPixels(s.finishAndRender(), page.image()),
                  "整段原色能排除近原位的重复段落时应接入，偏移 \(offset)，向上 \(up)")
        }
    }
}

/// 失步后碰到另一张卡片。只有首段重复，其余正文和历史位置完全不同。
private func testRepeatedParagraphAfterGap() {
    let w = 560, h = 400, white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.11, alpha: 1)
    let page = EffectRaster(width: w, height: 3600, background: white) { ctx in
        for (i, y) in stride(from: 6, to: 3580, by: 17).enumerated() {
            effectTextLine(ctx, x: 9 + i % 13, y: y, chars: 47 + i % 9, seed: i * 13 + 119, color: ink)
        }
    }
    for up in [false, true] {
        func orient(_ frame: EffectRaster) -> CGImage {
            let image = frame.image()
            return up ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        let s = BidirectionalScrollStitcher()
        for y in stride(from: 0, through: 1800, by: 150) { _ = s.ingest(frame: orient(page.slice(y, h))) }
        let original = s.renderFinalImage()
        _ = s.ingest(frame: orient(page.slice(2420, h)))
        var later = page.slice(2800, h)
        let begin = page.i(0, 820), count = w * 4 * 125
        later.px[0..<count] = page.px[begin..<(begin + count)]
        _ = s.ingest(frame: orient(later))
        check(trackerTop(s) == nil && equalPixels(s.renderFinalImage(), original),
              "失步后不能凭一段重复说明跳到旧卡片，向上 \(up)")
        _ = s.ingest(frame: orient(page.slice(820, h)))
        check(trackerTop(s) == (up ? -820 : 820), "重回真正的旧卡片时应能锁定，向上 \(up)")
    }
}

/// 快滚后，两个方向都能看到相同的下载说明。只有真实方向的整段原色完全一致。
/// 没有旧视口作证时保持原判；刚经过的视口能排除另一处时才允许写入。
private func testNearlyRepeatedCard() {
    let w = 560, h = 400, a = 700, dy = 240, back = 280
    let white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.13, alpha: 1)
    var page = EffectRaster(width: w, height: a + h + dy, background: white) { ctx in
        for (i, y) in stride(from: 3, to: a + dy + h - 10, by: 17).enumerated() {
            effectTextLine(ctx, x: 18 + i % 4, y: y, chars: 49 + i % 7, seed: i + 737, color: ink)
        }
    }
    let start = page.i(0, a), dest = page.i(0, a + dy + back)
    page.px[dest...] = page.px[start..<(start + (h - back) * w * 4)]
    for y in [23, 75] { page.fill(185, a + dy + back + y, 23, 8, 56, 74, 83) }
    for up in [false, true] {
        func orient(_ image: CGImage) -> CGImage {
            up ? ImageTransform.rotateClockwise90(ImageTransform.rotateClockwise90(image)!)! : image
        }
        for known in [true, false] {
            let s = BidirectionalScrollStitcher()
            for p in known ? [0, 140, 280, 420, 560, a] : [a] {
                _ = s.ingest(frame: orient(page.slice(p, h).image()))
            }
            _ = s.ingest(frame: orient(page.slice(a + dy, h).image()))
            let result = known ? page : page.slice(a, h)
            check(equalPixels(s.finishAndRender(), orient(result.image())),
                  "仅有历史能否决另一个落点时才接入近似重复卡片，向上 \(up)，有历史 \(known)")
        }
    }
}

/// 快甩只剩窄列的多行文字。视口其余位置有相同的宽段落，不能仅靠中央的地标数量定方向。
private func testSparseFastStep(twoMargins: Bool = false) {
    let w = 560, h = 400, dy = 284
    let white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.16, alpha: 1)
    var page = EffectRaster(width: w, height: h + dy, background: white) { ctx in
        for (i, y) in stride(from: 4, to: h + dy - 9, by: 16).enumerated() {
            let narrow = (dy - 10..<h).contains(y)
            let left = twoMargins ? 10 : 93
            effectTextLine(ctx, x: narrow ? left : 20, y: y, chars: narrow ? 8 : 50, seed: i * 5 + 17, color: ink)
            if narrow && twoMargins { effectTextLine(ctx, x: w - 97, y: y, chars: 8, seed: i * 7 + 3, color: ink) }
        }
    }
    let start = page.i(0, 109), dest = page.i(0, dy + 190), n = w * 4 * 58
    page.px[dest..<(dest + n)] = page.px[start..<(start + n)]
    for up in [false, true] {
        let s = BidirectionalScrollStitcher()
        for y in up ? [dy, 0] : [0, dy] { _ = s.ingest(frame: page.slice(y, h).image()) }
        check(equalPixels(s.finishAndRender(), page.image()), "窄列重叠须用分散的整段原色复核，向上 \(up)")
    }
}

/// 两段同版式的短行给出弱的反向位移，真实重叠只有约四分之一屏，原色却逐行相同。
private func testRepeatedLinesInFastStep() {
    let h = 320, step = 237, vp = TrackerViewport(height: h)
    let page = TrackerViewport(height: h + step).frame(at: 0) { x, _, y in
        let row = y % 345
        if row < 200 {
            if x < 114 { return vp.sidebar(x, row % 15) }
            if x < 127 && (72..<90).contains(row) { return vp.sidebar(x, row) }
        }
        return vp.sidebar(x, y) ^ UInt8(truncatingIfNeeded: y * y >> 4)
    }
    for up in [false, true] {
        let s = BidirectionalScrollStitcher()
        for y in up ? [step, 0] : [0, step] { _ = s.ingest(frame: EffectRaster(page).slice(y, h).image()) }
        check(equalPixels(s.finishAndRender(), page), "反向的重复短行不能压过整段完全一致的原色，向上 \(up)")
    }
}

/// 遮挡消失时标题有小幅上浮，其他段落也在重绘。局部动画不能把正文坐标拉回两行。
private func testMovementAfterOcclusion() {
    let vp = TrackerViewport(height: 320), step = 170
    func frame(_ offset: Int, animated: Bool = false) -> CGImage {
        vp.frame(at: offset) { x, y, pageY in
            var row = pageY
            if animated && (75..<111).contains(y) { row -= 2 }
            if animated && (118..<131).contains(y) { row += 49 }
            return vp.sidebar(x, row) ^ UInt8(truncatingIfNeeded: row * row >> 5)
        }
    }
    let s = BidirectionalScrollStitcher()
    for f in [frame(0), frame(step), vp.frame(at: 0) { _, _, _ in 249 }, frame(step, animated: true)] {
        _ = s.ingest(frame: f)
    }
    let after = trackerTop(s)
    check(after == nil || after == step, "短暂遮挡后不能把局部动画的位移当成页面坐标")
    _ = s.ingest(frame: frame(2 * step))
    check(trackerTop(s) == 2 * step && s.totalHeightPx == vp.height + 2 * step, "动画结束后应能直接续接")
}

func testScrollViewTrackerEvidence() {
    testMovementAfterOcclusion()
    testRepeatedLinesInFastStep()
    testRepeatedParagraphAfterGap()
    testNearlyRepeatedCard()
    testSparseFastStep()
    testSparseFastStep(twoMargins: true)
    testWideOverlapAtViewportEdge()
    testLocalMenuMovement()
    testNearStationaryCard()
    testOpposingExactOverlaps()
    testCompetingCardFooter()
    testStationaryReflowAtEdge()
    let vp = TrackerViewport()
    let ruler = BidirectionalScrollStitcher()
    // 宽大的静止目录旁，唯一随页滚的窄列也能定准奇偶相位，透明底色随视口改变。
    let steps = [230, 170, 98, 25, 0, 77, 142, 239, 310, 398]
    for offset in steps {
        let image = vp.frame(at: offset) { x, y, pageY in
            if x < 54 { return vp.sidebar(x, y) }
            let wallpaper = UInt8(170 + (y * 3 + x / 4) % 63)
            return vp.narrowMarks(x, pageY) ? wallpaper / 5 : wallpaper
        }
        _ = ruler.ingest(frame: image)
        check(trackerTop(ruler) == offset - steps[0], "透明底色上的窄列快滚、折返后应有实测位置，页面行 \(offset)")
    }

    // 目录里大量独一无二的地标全在原地，正文全由同一行距重复。两张断点外的帧彼此有关联也不能续接。
    let periodic = BidirectionalScrollStitcher()
    func list(_ offset: Int) -> CGImage {
        vp.frame(at: offset) { x, y, pageY in
            if x < 65 { return vp.sidebar(x, y) }
            if pageY < 260, vp.narrowMarks(x, pageY) { return 25 }
            return pageY % 11 < 3 && (x / 7) % 3 == 0 ? 54 : 230
        }
    }
    for offset in [0, 64, 127] { _ = periodic.ingest(frame: list(offset)) }
    let height = periodic.totalHeightPx
    for offset in [551, 606, 621] {
        let r = periodic.ingest(frame: list(offset))
        check(r == .mismatchLostOverlap && trackerTop(periodic) == nil && periodic.totalHeightPx == height,
              "固定目录和周期列表不能掩盖跨屏断点，页面行 \(offset)")
    }
    _ = periodic.ingest(frame: list(85))
    check(trackerTop(periodic) == 85, "折返看到断点前的真实文字时应重新锁定")

    // 初始视口含很宽的固定目录。断点后另一段周期列表恰好完全同相；只有目录提供零位移地标。
    // 对照组在原列表里画上独特的正文，折返到同一张图时应能凭它重新定位。
    for hasText in [false, true] {
        let returnToList = BidirectionalScrollStitcher()
        func section(_ offset: Int, disconnected: Bool) -> CGImage {
            vp.frame(at: offset) { x, y, row in
                if x < 101 { return vp.sidebar(x, y) }
                if disconnected { return UInt8(30 + ((x / 3 + (row / 11) * 23) & 127)) }
                if hasText { return vp.sidebar(x, row) ^ UInt8((row * row >> 4) & 255) }
                return row % 11 < 4 && x % 13 < 8 ? 45 : 240
            }
        }
        _ = returnToList.ingest(frame: section(0, disconnected: false))
        let gap = returnToList.ingest(frame: section(400, disconnected: true))
        check(gap == .mismatchLostOverlap, "跨屏到另一段时应失步")
        _ = returnToList.ingest(frame: section(hasText ? 0 : 550, disconnected: false))
        check(trackerTop(returnToList) == (hasText ? 0 : nil), "失步后回到相同采样须有能与固定目录区分的正文")
    }

    // 两块正文各以不同的位移走。两边都有完整、唯一的纹理，单凭票数或上一步惯性不能择一写入。
    let split = BidirectionalScrollStitcher()
    for (left, right) in [(0, 0), (24, 24), (60, 78)] {
        let result = split.ingest(frame: vp.frame(at: left) { x, y, _ in
            let row = y + (x < vp.width / 2 ? left : right)
            return vp.sidebar(x, row) ^ UInt8((row * row >> 5) & 255)
        })
        if left == 60 {
            check(result == .mismatchLostOverlap && split.totalHeightPx == vp.height + 24 && trackerTop(split) == nil,
                  "正文里相互矛盾的两组位移应保持失步")
        }
    }

    // 正文上方一列是稀疏图标，下方大图取另一个位移。上面文字的有墨行和空行都与大图矛盾。
    let stacked = BidirectionalScrollStitcher()
    func sections(caption: Int, graphic: Int) -> CGImage {
        vp.frame(at: 0) { x, y, _ in
            let a = y + caption, b = y + graphic
            if (28..<45).contains(x), (30..<70).contains(a), a % 11 < 4 {
                return vp.sidebar(x, a)
            }
            if b >= 97 { return vp.sidebar(x, b) ^ UInt8((b * b >> 5) & 255) }
            return 248
        }
    }
    _ = stacked.ingest(frame: sections(caption: 0, graphic: 0))
    let mixed = stacked.ingest(frame: sections(caption: 9, graphic: 26))
    check(mixed == .mismatchLostOverlap && trackerTop(stacked) == nil && stacked.totalHeightPx == vp.height,
          "窄列与下方大图各按不同位移移动时，不能靠大图的票数写入")

    testVerticalEdgeEvidence()
    testRepaintedCenter()
    testFirstStepBridge()
    testOldAnchorAtMovingEdge()
    testStationaryPageWithMotion()
    testEdgeRounding()
}

/// 页面停稳后，小片演示沿原路退回。不能把演示当成一次真实折返，把下一帧的起点也带偏。
private func testStationaryPageWithMotion() {
    let vp = TrackerViewport(height: 640)
    for above in [true, false] {
        let sign = above ? -1 : 1, base = above ? 320 : 0
        let s = BidirectionalScrollStitcher()
        func frame(_ offset: Int, phase: Int) -> CGImage {
            vp.frame(at: base + sign * offset) { x, _, row in
                let local = row - base - sign * 180
                if (240..<382).contains(local), (86..<139).contains(x) {
                    let t = row - sign * phase
                    return vp.sidebar(x + 11, t) ^ UInt8(truncatingIfNeeded: t * t >> 3)
                }
                return vp.sidebar(x, row) ^ UInt8(truncatingIfNeeded: row * row >> 4)
            }
        }
        for offset in [0, 90, 180] { _ = s.ingest(frame: frame(offset, phase: 0)) }
        let height = vp.height + 180
        check(trackerTop(s) == sign * 180 && s.totalHeightPx == height, "局部动效前应已锁定正文")
        for phase in [48, 72] {
            let step = s.ingest(frame: frame(180, phase: phase))
            check(step == .unchanged && trackerTop(s) == sign * 180 && s.totalHeightPx == height,
                  "正文原地不动，独立动画不能移动预览位置 \(sign) phase=\(phase)，得到 \(step)")
        }
        _ = s.ingest(frame: frame(240, phase: 72))
        check(trackerTop(s) == sign * 240 && s.totalHeightPx == height + 60, "动画结束后下一步不能少接 \(sign)")
        _ = s.ingest(frame: frame(192, phase: 72))
        check(trackerTop(s) == sign * 192 && s.totalHeightPx == height + 60, "实际折返仍应按正文移动 \(sign)")
    }
}

/// 边缘横幅在动画过程中独立取整。只有正文跨过大半屏且中央已一致时，才允许边缘偏差一像素。
private func testEdgeRounding() {
    let vp = TrackerViewport(height: 640)
    for (anchor, error, accept) in [(550, 1, true), (550, -1, true), (550, 6, false), (450, 1, false)] {
        for mirrored in [true, false] {
            func frame(_ shift: Int) -> CGImage {
                vp.frame(at: 0) { x, viewY, _ in
                    let y = mirrored ? vp.height - 1 - viewY : viewY
                    let r = y + shift, b = r + (shift == 0 ? 0 : error)
                    if (anchor..<(anchor + 66)).contains(b) {
                        return b % 8 < 5 ? vp.sidebar(x + 11, b) : 248
                    }
                    if r < anchor - 24 { return vp.sidebar(x, r) ^ UInt8(truncatingIfNeeded: r * r >> 4) }
                    return 248
                }
            }
            let a = frame(0), b = frame(48)
            for reverse in [false, true] {
                let s = BidirectionalScrollStitcher()
                _ = s.ingest(frame: reverse ? b : a)
                let step = s.ingest(frame: reverse ? a : b)
                let dy = mirrored == reverse ? 48 : -48
                let ok = accept ? trackerTop(s) == dy && s.totalHeightPx == vp.height + 48
                                : step.lostOverlap && s.totalHeightPx == vp.height
                check(ok, "边缘横幅起点 \(anchor) 偏差 \(error)，正文 \(dy)，接入 \(accept)，得到 \(step)")
            }
        }
    }
}

/// 首步时目录和正文各自移动，第二步目录停住，首尾两帧的正文已没有重叠。
/// 只有中间帧能把两段原图连起来，方向和位移不能按手势推算。
private func testFirstStepBridge() {
    let vp = TrackerViewport(height: 360), first = 222, last = 402
    func frame(_ shift: Int, sidebar: Int) -> CGImage {
        vp.frame(at: shift) { x, y, row in
            if (118..<139).contains(x) { return 246 }
            let t = x < 118 ? row : y + sidebar
            return vp.sidebar(x, t) ^ UInt8(truncatingIfNeeded: t * t >> 5)
        }
    }
    // 最后一帧的大卡片覆盖了重叠区，无法在卡片外核准正文。两步试写都须作废。
    let trial = BidirectionalScrollStitcher(), origin = frame(0, sidebar: 200)
    var card = EffectRaster(width: vp.width, height: vp.height, background: CGColor(gray: 1, alpha: 1))
    card.fill(5, 0, 194, 205, 181, 181, 181)
    let source = EffectRaster(frame(last, sidebar: 358))
    for y in 0..<196 {
        let row = source.i(12, y)..<source.i(192, y)
        card.px[row] = source.px[row]
    }
    for f in [origin, frame(first, sidebar: 358), card.image()] { _ = trial.ingest(frame: f) }
    check(!trial.canUndoAppend && equalPixels(trial.renderFinalImage(), origin), "第二步被卡片否决后不能保留试写条带")
    _ = trial.ingest(frame: frame(80, sidebar: 200))
    check(trackerTop(trial) == 80 && trial.totalHeightPx == vp.height + 80, "试写被否决后应从原始边界续接")

    for sign in [1, -1] {
        let start = sign < 0 ? last : 0
        let a = frame(start, sidebar: 200)
        let b = frame(start + sign * first, sidebar: 200 + sign * 158)
        let c = frame(start + sign * last, sidebar: 200 + sign * 158)
        let s = BidirectionalScrollStitcher()
        _ = s.ingest(frame: a)
        _ = s.ingest(frame: b)
        check(s.totalHeightPx == vp.height, "首步两片正文冲突时先保留原画面 \(sign)")
        _ = s.ingest(frame: c)
        check(trackerTop(s) == sign * last && s.totalHeightPx == vp.height + last,
              "后帧确认目录后应逐步接回首帧 \(sign)")
        let page = TrackerViewport(height: vp.height + last).frame(at: 0) { x, _, y in
            vp.sidebar(x, y) ^ UInt8(truncatingIfNeeded: y * y >> 5)
        }
        let correct = s.renderFinalImage().map { EffectRaster($0).matches(EffectRaster(page), columns: 0..<118) }
        check(correct == true, "补接后每一行正文都应保留 \(sign)")
        check(s.undoLastAppend() && trackerTop(s) == sign * first, "补接后撤回应回到已核准的中间帧 \(sign)")
        let skipped = BidirectionalScrollStitcher()
        _ = skipped.ingest(frame: a)
        _ = skipped.ingest(frame: c)
        check(!skipped.canUndoAppend, "缺少中间帧时不能凭目录位移接出正文 \(sign)")
        // 同一对画面，若此前已有侧栏固定的证据，可排除它。两栏此前都在滚时仍须等待。
        let delta = last - first
        for fixed in [true, false] {
            let prior = BidirectionalScrollStitcher()
            _ = prior.ingest(frame: frame(start, sidebar: fixed ? 200 : 200 - sign * delta))
            _ = prior.ingest(frame: frame(start + sign * delta, sidebar: 200))
            _ = prior.ingest(frame: c)
            check(prior.totalHeightPx == vp.height + (fixed ? last : delta),
                  "第二步两栏分别移动时须核对上一步，目录曾固定 \(fixed)，方向 \(sign)")
        }
    }
}

/// 演示区每帧重绘时，外面仍有跨越整个重叠区的正文。若演示区也有独立滚动的
/// 正文，则两种位移均有证据，不能用外侧笔画替它决定位置。
private func testRepaintedCenter() {
    let vp = TrackerViewport(height: 320), step = 84
    func frame(_ top: Int, independent: Bool) -> CGImage {
        vp.frame(at: top) { x, _, row in
            let center = (48..<158).contains(x) && (114..<300).contains(row)
            let y = center && independent ? row - top / 2 : row
            let phase = center && !independent ? top : 0
            return vp.sidebar(x + phase, y) ^ UInt8(truncatingIfNeeded: y * y >> 4)
        }
    }
    for independent in [false, true] {
        let a = frame(0, independent: independent), b = frame(step, independent: independent)
        let resumed = BidirectionalScrollStitcher()
        _ = resumed.ingest(frame: frame(-step, independent: independent))
        _ = resumed.ingest(frame: a)
        let before = resumed.totalHeightPx
        _ = resumed.ingest(frame: vp.frame(at: 0) { _, _, _ in 240 })
        _ = resumed.ingest(frame: b)
        check(before == vp.height + step && resumed.totalHeightPx == before + (independent ? 0 : step),
              "短暂遮挡后仍须直接对上写入端的正文，独立滚动 \(independent)")
        for reverse in [false, true] {
            let s = BidirectionalScrollStitcher()
            _ = s.ingest(frame: reverse ? b : a)
            let result = s.ingest(frame: reverse ? a : b)
            if independent {
                check(result == .mismatchLostOverlap && !s.canUndoAppend, "中央正文独立滚动时不能按外侧位移写入，倒放 \(reverse)")
            } else {
                check(trackerTop(s) == (reverse ? -step : step), "中央重绘时仍应按周围分散的正文定位，倒放 \(reverse)")
                let image = s.finishAndRender().map { EffectRaster($0) }
                check(image?.height == vp.height + step &&
                      image.flatMap { firstUnwitnessedRow($0, exposures: [(0, EffectRaster(a)), (step, EffectRaster(b))]) } == nil,
                      "中央重绘时每行都应来自原位置，倒放 \(reverse)")
            }
        }
    }
}

/// 一条横栏和正文滚了不同的距离。把同一横栏移到正文中部，或翻到视口底端，区分证据的位置与滚动方向。
private func testVerticalEdgeEvidence() {
    let vp = TrackerViewport(height: 320), bodyShift = 96, barShift = 48
    func frame(scrolled: Bool, mirrored: Bool, bar: Range<Int>, dense: Bool, fixed: Int) -> CGImage {
        vp.frame(at: 0) { x, viewY, _ in
            let y = mirrored ? vp.height - 1 - viewY : viewY
            if y < fixed { return vp.sidebar(x + 23, y) }
            let barY = y - (scrolled ? 0 : barShift)
            if bar.contains(barY) {
                let row = barY - bar.lowerBound
                if dense { return x < 42 || x >= 166 ? vp.sidebar(x + 71, row) : 248 }
                return row % 9 < 5 ? vp.sidebar(x + 71, row) : 248
            }
            let pageY = y + (scrolled ? bodyShift : 0)
            if pageY >= bar.lowerBound + bodyShift && (dense || pageY % 13 < 8) {
                return vp.sidebar(x, pageY) ^ UInt8((pageY * pageY >> 5) & 255)
            }
            return 248
        }
    }
    // 图像的每行都有笔画，要按具体笔画核对两个位移，单看墨行和空行无法区分。
    // 标题可能贴在固定导航栏下。相同的两段笔画放在正文中仍须拒绝。
    for (bar, inBody, dense, fixed) in [(3..<36, false, false, 0), (53..<82, false, false, 50),
                                        (70..<134, true, false, 0), (70..<134, true, true, 0)] {
        for mirrored in [false, true] {
            let a = frame(scrolled: false, mirrored: mirrored, bar: bar, dense: dense, fixed: fixed)
            let b = frame(scrolled: true, mirrored: mirrored, bar: bar, dense: dense, fixed: fixed)
            for reverse in [false, true] {
                let s = BidirectionalScrollStitcher()
                _ = s.ingest(frame: reverse ? b : a)
                let step = s.ingest(frame: reverse ? a : b)
                let dy = mirrored == reverse ? bodyShift : -bodyShift
                if inBody {
                    check(step == .mismatchLostOverlap && trackerTop(s) == nil && s.totalHeightPx == vp.height,
                          "两个正文区各自移动应失步，连续笔画 \(dense)，底端 \(mirrored)，倒放 \(reverse)")
                } else {
                    check(trackerTop(s) == dy && s.totalHeightPx == vp.height + abs(dy),
                          "固定栏 \(fixed) 下的边缘窄栏不能否决中央正文的实测位移 \(dy)，底端 \(mirrored)，倒放 \(reverse)")
                }
            }
        }
    }
}

/// 旧帧只看得到卡片。到达端点时正文露出，下一步卡片与正文走了不同的距离。
private func testOldAnchorAtMovingEdge() {
    let vp = TrackerViewport(height: 320)
    for mirrored in [false, true] {
        func frame(page: Int, card: Int) -> CGImage {
            vp.frame(at: 0) { x, viewY, _ in
                let y = mirrored ? vp.height - 1 - viewY : viewY
                let cardY = y + card, pageY = y + page
                if (4..<232).contains(cardY), (5..<211).contains(x) {
                    return vp.sidebar(x, cardY) ^ UInt8(truncatingIfNeeded: cardY * cardY >> 4)
                }
                if pageY >= vp.height + 4, pageY % 17 < 10, (12..<203).contains(x) {
                    return vp.sidebar(x + 19, pageY) ^ UInt8(truncatingIfNeeded: pageY * pageY >> 5)
                }
                return 248
            }
        }
        let s = BidirectionalScrollStitcher(), sign = mirrored ? -1 : 1
        _ = s.ingest(frame: frame(page: 0, card: 0))
        _ = s.ingest(frame: frame(page: 72, card: 72))
        check(trackerTop(s) == sign * 72, "正文和卡片同步时应定位到写入端")
        // 旧帧与卡片仍可精确对齐到 152，正文的实际位置是 104。
        let disputed = s.ingest(frame: frame(page: 104, card: 152))
        check(disputed == .mismatchLostOverlap && trackerTop(s) == nil && s.totalHeightPx == vp.height + 72,
              "旧帧命中卡片时，端点里两种实测位移应阻止扩展，向上 \(mirrored)")
        _ = s.ingest(frame: frame(page: 128, card: 128))
        check(trackerTop(s) == sign * 128 && s.totalHeightPx == vp.height + 128,
              "正文与卡片重新对齐后应从原端点续接，向上 \(mirrored)")
    }
}
