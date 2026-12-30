import CoreGraphics
import Foundation
import MSnipCore

/// 按页面行画可重复的颜色笔画。给两个区域不同的行号就能复现局部重排，毋须外部录屏。
private struct MotionViewport {
    let width: Int
    let height = 224

    init(width: Int = 224) { self.width = width }

    func ink(x: Int, row: Int) -> UInt32 {
        var bits = UInt32(truncatingIfNeeded: row + 4096) &* 0x9e3779b9 ^ UInt32(x / 3) &* 0x85ebca6b
        bits = (bits ^ (bits >> 16)) &* 0x7feb352d
        return bits ^ (bits >> 15)
    }

    func frame(mirrored: Bool = false, _ draw: (Int, Int) -> UInt32) -> PixelSampler {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let rgb = draw(x, mirrored ? height - 1 - y : y), i = (y * width + x) * 4
                bytes[i] = UInt8(truncatingIfNeeded: rgb >> 16)
                bytes[i + 1] = UInt8(truncatingIfNeeded: rgb >> 8)
                bytes[i + 2] = UInt8(truncatingIfNeeded: rgb)
            }
        }
        let image = EffectRaster(width: width, height: height, px: bytes).image()
        return PixelSampler(cgImage: image)
    }
}

private func testFarMotionFallback() {
    let vp = MotionViewport(), rows = 0..<vp.height, columns = 0..<vp.width
    let travel = 70
    let page = vp.frame { vp.ink(x: $0, row: $1) }
    let scrolled = vp.frame { vp.ink(x: $0, row: $1 + travel) }

    // 旧遮罩只露出一小片重复条纹和部分正文。条纹支持两个落点，随页移动的正文只能支持一个。
    func striped(_ offset: Int) -> PixelSampler {
        vp.frame { x, y in vp.ink(x: x, row: x < 28 ? (y + offset) % 46 : y + offset) }
    }
    let a = striped(0), b = striped(travel)
    for sign in [1, -1] {
        var evidence = ScrollMotionEvidence()
        let dy = evidence.checkedDisplacement(from: sign > 0 ? a : b, to: sign > 0 ? b : a, dy: sign * 24,
                                              rows: rows, columns: columns, overlays: [(106..<vp.width, rows)],
                                              recheckOcclusion: { _ in [] }, fallback: { sign * travel })
        check(dy == sign * travel, "局部旧遮挡不能让周期条纹决定位置，方向 \(sign)")
    }

    // 两组画面的遮罩外逐像素相同，只有 40 px 宽的演示在动。
    let overlay = (x: 108..<200, y: 16..<204)
    func animationFrame(movingOverlay: Bool) -> PixelSampler {
        vp.frame { x, y in
            let inDemo = (48..<88).contains(x) && (28..<188).contains(y)
            let inOverlay = overlay.x.contains(x) && overlay.y.contains(y)
            return vp.ink(x: x, row: y + (inDemo || (movingOverlay && inOverlay) ? travel : 0))
        }
    }
    let demo = animationFrame(movingOverlay: false), demoAndOverlay = animationFrame(movingOverlay: true)

    // 宽横带在两帧中占据互不重叠的行，分别遮住每一端。右下角只有新帧重绘，旧帧该列全白。
    let bandRows = 85..<151
    let movedRows = (bandRows.lowerBound - travel)..<(bandRows.upperBound - travel)
    let band = vp.frame { x, y in x < 184 && bandRows.contains(y) ? vp.ink(x: x, row: y) : 0xffffff }
    let movedBand = vp.frame { x, y in
        if x < 184 && movedRows.contains(y) { return vp.ink(x: x, row: y + travel) }
        return x >= 184 && (173..<200).contains(y) ? vp.ink(x: x, row: y + 900) : 0xffffff
    }

    for sign in [1, -1] {
        let proposed = sign * 24, alternative = sign * travel
        func verify(_ before: PixelSampler, _ after: PixelSampler, overlays: [(x: Range<Int>, y: Range<Int>)] = []) -> Int? {
            let (edge, next) = sign > 0 ? (before, after) : (after, before)
            var evidence = ScrollMotionEvidence()
            return evidence.checkedDisplacement(from: edge, to: next, dy: proposed, rows: rows, columns: columns,
                                                overlays: overlays, fallback: { alternative })
        }
        func keepsOrRejects(_ dy: Int?) -> Bool { dy == nil || dy == proposed }

        check(verify(page, scrolled) == alternative, "整幅正文的笔画应把 \(proposed) 纠正为 \(alternative) px")
        check(keepsOrRejects(verify(page, demo)), "只有窄幅演示在动时，不能采用 \(alternative) px")
        // 上次的合并框盖满视口。重新查看这两帧，区分已露出的正文、仍在的遮挡和只有一块演示在动。
        let whole = (x: columns, y: rows)
        func withOldCover(_ after: PixelSampler, stillCovered: Bool) -> Int? {
            var evidence = ScrollMotionEvidence()
            let (edge, next) = sign > 0 ? (page, after) : (after, page)
            return evidence.checkedDisplacement(from: edge, to: next, dy: proposed, rows: rows, columns: columns,
                                                overlays: [whole], recheckOcclusion: { _ in stillCovered ? [whole] : [] },
                                                fallback: { alternative })
        }
        check(withOldCover(scrolled, stillCovered: false) == alternative, "旧遮挡已消失，分散的正文原色核准远移（方向 \(sign)）")
        check(withOldCover(scrolled, stillCovered: true) == nil, "同一遮挡仍在时暂停写入（方向 \(sign)）")
        check(withOldCover(demo, stillCovered: false) == nil, "旧框内只有局部演示移动，不能用它改写页坐标（方向 \(sign)）")
        let quiet = verify(page, demo, overlays: [overlay])
        let moving = verify(page, demoAndOverlay, overlays: [overlay])
        check(keepsOrRejects(quiet) && keepsOrRejects(moving),
              "遮罩外只有窄幅演示，两次都应保留 \(proposed) 或暂停。遮罩静止时为 \(String(describing: quiet))，播放时为 \(String(describing: moving))")
        check(verify(band, movedBand, overlays: [(184..<vp.width, rows)]) == alternative,
              "屏蔽右下角重绘后，完整可见的宽横带仍应纠正为 \(alternative) px")
        for covered in [bandRows, movedRows] {
            check(keepsOrRejects(verify(band, movedBand, overlays: [(columns, covered)])),
                  "横带的 \(covered) 行被遮住时，单端可见的笔画不能支持 \(alternative) px")
        }
    }
}

/// 两侧侧栏随页面走到一半就吸顶（维基百科的目录与外观栏）：正文走 18 px，侧栏只走 12 px。
/// 这一帧两种位移说不清，先停下；后来正文继续滚、侧栏仍停在 12 px，说明侧栏吸住了，按正文接上。
private func testStuckSidePanels() {
    let vp = MotionViewport(), rows = 0..<vp.height, columns = 0..<vp.width
    // 右缘 12 px 是滚动条区，不取样；两侧各占两组采样列，侧栏才算成片
    func side(_ x: Int) -> Bool { x < 53 || x >= 159 }
    for sign in [1, -1] {
        let mirror = sign < 0
        // 侧栏的字与正文用不同的行号，避免两者在某个位移上碰巧相同
        func page(body: Int, panel: Int) -> PixelSampler {
            vp.frame(mirrored: mirror) { x, y in side(x) ? vp.ink(x: x, row: y + panel + 5000) : vp.ink(x: x, row: y + body) }
        }
        let edge = page(body: 0, panel: 0)
        func reader() -> (PixelSampler, Int) -> Int? {
            var evidence = ScrollMotionEvidence()
            return { next, dy in evidence.checkedDisplacement(from: edge, to: next, dy: sign * dy, rows: rows, columns: columns) }
        }
        let read = reader()
        check(read(page(body: 18, panel: 12), 18) == nil, "侧栏与正文走了不同距离的那一帧先停下（方向 \(sign)）")
        check(read(page(body: 26, panel: 12), 26) == nil, "页面只多滚了 8 px，还不能断定侧栏吸住了（方向 \(sign)）")
        check(read(page(body: 40, panel: 12), 40) == sign * 40, "正文继续滚、侧栏仍停在原位移：侧栏已吸顶，按正文接上（方向 \(sign)）")
        let moving = reader()
        check(moving(page(body: 18, panel: 12), 18) == nil && moving(page(body: 40, panel: 30), 40) == nil,
              "另一片也跟着继续走，不是吸顶栏，仍停下（方向 \(sign)）")
    }
    // 另一片比候选走得多时（随滚动出场的动画、横幅），不按吸顶处理，仍要争议区以外的证据
    var faster = ScrollMotionEvidence()
    func fast(body: Int, panel: Int) -> PixelSampler {
        vp.frame { x, y in side(x) ? vp.ink(x: x, row: y + panel + 5000) : vp.ink(x: x, row: y + body) }
    }
    let start = fast(body: 0, panel: 0)
    check(faster.checkedDisplacement(from: start, to: fast(body: 18, panel: 26), dy: 18, rows: rows, columns: columns) == nil,
          "另一片走得更多的那一帧停下")
    check(faster.checkedDisplacement(from: start, to: fast(body: 40, panel: 26), dy: 40, rows: rows, columns: columns) == nil,
          "走得更多的那片后来不动，不能当作吸顶栏放行")
}

func testScrollMotionEvidence() {
    testStuckSidePanels()
    testRemoteRelock()
    testRemoteBackground()
    testRemoteWriteMasks()
    testFarMotionFallback()
    let vp = MotionViewport(), rows = 0..<vp.height, columns = 0..<vp.width
    for sign in [1, -1] {
        let mirror = sign < 0
        let edge = vp.frame(mirrored: mirror) { vp.ink(x: $0, row: $1) }
        let scroll = vp.frame(mirrored: mirror) { vp.ink(x: $0, row: $1 + 23) }
        var evidence = ScrollMotionEvidence()
        func read(_ next: PixelSampler, _ dy: Int) -> Int? {
            evidence.checkedDisplacement(from: edge, to: next, dy: sign * dy, rows: rows, columns: columns)
        }
        let panel = vp.frame(mirrored: mirror) { x, y in vp.ink(x: x, row: y + (x < 37 ? 18 : 23)) }
        check(read(panel, 18) == sign * 23, "局部控件走 18 px，各处正文均走 23 px，应纠正候选（方向 \(sign)）")
        check(read(scroll, 23) == sign * 23, "有分布的原候选应照常写入（方向 \(sign)）")

        let banner = vp.frame(mirrored: mirror) { x, y in
            let inBanner = (35..<181).contains(x) && y > 119
            return vp.ink(x: x, row: y + (inBanner ? 26 : 18))
        }
        check(read(banner, 18) == sign * 18, "横幅以另一速度滑入时，左右露出的正文仍能证明页面位移（方向 \(sign)）")

        // 动画贴近左侧，动画与窄边正文被分进同一格。中途出现一个小浮层，仍可跨列核对两边。
        let demo = vp.frame(mirrored: mirror) { x, y in
            let moves = (6..<106).contains(x) && y < 158
            return vp.ink(x: x, row: y + (moves ? 26 : 18))
        }
        for hidden in [104..<115, 0..<12] {
            var checkMotion = ScrollMotionEvidence()
            let dy = checkMotion.checkedDisplacement(from: edge, to: demo, dy: sign * 18, rows: rows, columns: columns,
                                                      overlays: [(hidden, 68..<96)])
            check(dy == (hidden.lowerBound == 0 ? nil : sign * 18),
                  "只允许未被浮层遮住的边缘列核准正文，遮挡 \(hidden)，方向 \(sign)")
        }
        let bannerOnly = vp.frame(mirrored: mirror) { x, y in
            let row = y + 21
            return (63..<151).contains(x) && (147..<183).contains(row) ? vp.ink(x: x, row: row + 26) : 0xffffff
        }
        check(evidence.checkedDisplacement(from: banner, to: bannerOnly, dy: sign * 21, rows: rows, columns: columns) == nil,
              "已写入的边缘里，下一次只看到之前单独滑动的横幅时须停下（方向 \(sign)）")
        let cleanAgain = vp.frame(mirrored: mirror) { x, y in vp.ink(x: x, row: y + 21 + 18) }
        check(evidence.checkedDisplacement(from: banner, to: cleanAgain, dy: sign * 21, rows: rows, columns: columns) == sign * 21,
              "原横幅旁的正文重新出现时可以继续写入（方向 \(sign)）")

        // 段落提供候选位移。另一处内容在同一帧按不同速度滚动。
        let conflict = vp.frame(mirrored: mirror) { x, y in
            if (114..<197).contains(y + 18) { return vp.ink(x: x, row: y + 18) }
            if (41..<100).contains(y + 26) { return vp.ink(x: x, row: y + 26) }
            return 0xffffff
        }
        // 中央的大图有很多清晰像素，窄列文字给出另一个位移。单靠大图的票数不能重写页面行号。
        let inset = vp.frame(mirrored: mirror) { x, y in
            if (53..<167).contains(x) && (45..<171).contains(y) { return vp.ink(x: x, row: y + 26) }
            if (11..<24).contains(x) { return vp.ink(x: x, row: y + 18) }
            return 0xffffff
        }
        var insetEvidence = ScrollMotionEvidence()
        let insetDy = insetEvidence.checkedDisplacement(from: edge, to: inset, dy: sign * 18, rows: rows, columns: columns)
        check(insetDy == nil || insetDy == sign * 18, "局部演示的位移不能因笔画密集而改写正文位置（方向 \(sign)）")
        let covered = mirror ? (vp.height - 106)..<(vp.height - 12) : 12..<106
        var masked = ScrollMotionEvidence()
        check(masked.checkedDisplacement(from: edge, to: conflict, dy: sign * 18, rows: rows, columns: columns,
                                         overlays: [(columns, covered)]) == sign * 18,
              "被已知悬浮物盖住的一片不能推翻其余正文（方向 \(sign)）")
        check(read(conflict, 18) == nil, "两处独立文字给出不同位移时应停在画布边缘（方向 \(sign)）")
        let retry = vp.frame(mirrored: mirror) { x, y in
            (132..<165).contains(y + 40) ? vp.ink(x: x, row: y + 40) : 0xffffff
        }
        check(read(retry, 40) == nil, "跳过一帧后仍只有同一段文字，不得重试写入（方向 \(sign)）")
        check(read(retry, 43) == nil, "争议区域里的邻近强峰也不能独自纠正重试（方向 \(sign)）")
        check(read(retry, vp.height - 8) == nil, "极短重叠不能绕过上一次拒绝（方向 \(sign)）")
        check(read(retry, -11) == -sign * 11, "同一首帧的另一扩展方向单独核对（方向 \(sign)）")
        let recovered = vp.frame(mirrored: mirror) { vp.ink(x: $0, row: $1 + 35) }
        check(read(recovered, 35) == sign * 35, "两处内容恢复相同位移后可以从同一边缘续接（方向 \(sign)）")
    }

    let plain = vp.frame { _, _ in 0xffffff }
    let stripe = vp.frame { x, y in vp.ink(x: x, row: y % 12) }
    let shifted = vp.frame { x, y in vp.ink(x: x, row: (y + 16) % 12) }
    var evidence = ScrollMotionEvidence()
    check(evidence.checkedDisplacement(from: plain, to: plain, dy: 11, rows: rows, columns: columns) == 11,
          "写入检查没有反证时沿用定位器已验证的候选")
    check(evidence.checkedDisplacement(from: stripe, to: shifted, dy: 28, rows: rows, columns: columns) == 28,
          "同相的周期行不给另一个周期额外投票")
    check(evidence.checkedDisplacement(from: stripe, to: shifted, dy: vp.height, rows: rows, columns: columns) == nil,
          "整屏以外没有重叠行")

    let resized = MotionViewport(width: 180).frame { _, _ in 0xffffff }
    check(evidence.checkedDisplacement(from: plain, to: resized, dy: 11, rows: rows, columns: columns) == nil,
          "两帧尺寸变化时不能复用写入坐标")

    let stitcher = BidirectionalScrollStitcher()
    var top = 0
    for step in [0, 6, 17, 23, 4, 9, 13, 6, 17, 3] {
        top += step
        let image = vp.frame { vp.ink(x: $0, row: $1 + top) }.cgImage
        let result = stitcher.ingest(frame: image)
        if step > 0 {
            check(result == .appended(addedPx: step, totalHeightPx: vp.height + top), "连续滚动每一步都要写准，到页面行 \(top)")
        }
    }
}

/// 页本身滚了 104 行，标题在入场时又挪了 16 行。新露出的正文来自此前看不到的页内行。
private func testRemoteRelock() {
    let vp = MotionViewport(width: 320)
    for up in [false, true] {
        func frame(page: Int, caption: Int, second: Bool = false) -> CGImage {
            vp.frame(mirrored: up) { x, y in
                let word = y + caption, row = y + page
                if (18..<165).contains(x), (145..<197).contains(word), word % 13 < 9 {
                    return vp.ink(x: x, row: word)
                }
                if second, (266..<310).contains(x), (148..<202).contains(row) {
                    return vp.ink(x: x + 23, row: row)
                }
                if row >= 238, (48..<265).contains(x) { return vp.ink(x: x, row: row + 4096) }
                return 0xffffff
            }.cgImage
        }
        func session(second: Bool, misses: Int) -> BidirectionalScrollStitcher {
            let s = BidirectionalScrollStitcher()
            _ = s.ingest(frame: frame(page: 0, caption: 0, second: second))
            for i in 0..<misses {
                let blank = vp.frame { _, _ in i == 0 ? 0xd9d9d9 : 0xc3c3c3 }.cgImage
                check(s.ingest(frame: blank) == .mismatchLostOverlap, "断开正文时应暂停，向上 \(up)")
            }
            return s
        }
        let s = session(second: false, misses: 2)
        let onlyCaption = s.ingest(frame: frame(page: 104, caption: 120))
        check(onlyCaption == .mismatchLostOverlap && s.totalHeightPx == vp.height,
              "失步后同一组标题的 +120 不能代替正文的 +104，向上 \(up)，得到 \(onlyCaption)")
        let repeated = s.ingest(frame: frame(page: 111, caption: 131))
        check(repeated == .mismatchLostOverlap && s.totalHeightPx == vp.height, "重试也须保留原边缘，向上 \(up)")
        let near = s.ingest(frame: frame(page: 30, caption: 30))
        check(near == .appended(addedPx: 30, totalHeightPx: vp.height + 30), "回到近处的真实正文可恢复，向上 \(up)，得到 \(near)")

        let both = session(second: true, misses: 2)
        let wide = both.ingest(frame: frame(page: 120, caption: 120, second: true))
        check(wide == .appended(addedPx: 120, totalHeightPx: vp.height + 120),
              "正文两列都滚 120 行时应直接重锁，向上 \(up)，得到 \(wide)")
        let following = both.ingest(frame: frame(page: 129, caption: 129, second: true))
        check(following == .appended(addedPx: 9, totalHeightPx: vp.height + 129), "合法重锁后下一步应连续，向上 \(up)")
        // 正文只剩四分之一屏的重叠。标题独自滑了 170 行，其他内容刚从屏幕外露出。
        let thin = session(second: false, misses: 1)
        let reflow = thin.ingest(frame: frame(page: 154, caption: 170))
        check(reflow == .mismatchLostOverlap && thin.totalHeightPx == vp.height,
              "一次失步后单段入场文字不足以续接很薄的重叠，向上 \(up)，得到 \(reflow)")
        let separated = session(second: true, misses: 1)
        let confirmed = separated.ingest(frame: frame(page: 170, caption: 170, second: true))
        check(confirmed == .appended(addedPx: 170, totalHeightPx: vp.height + 170),
              "薄重叠两列独立正文同速，仍能接上 170 行，向上 \(up)，得到 \(confirmed)")
        let oneMiss = session(second: false, misses: 1)
        check(oneMiss.ingest(frame: frame(page: 120, caption: 120)) == .appended(addedPx: 120, totalHeightPx: vp.height + 120),
              "只丢一帧时保留单列正文的合法对齐，向上 \(up)")
    }
}

/// 直接控制遮罩位置，区分真正分开的两处笔画和同一段被遮出的两个端点。
private func testRemoteWriteMasks() {
    let vp = MotionViewport(width: 320), step = 120, rows = 0..<vp.height, columns = 0..<vp.width
    for sign in [1, -1] {
        func image(_ offset: Int, _ paint: (Int, Int) -> Bool) -> PixelSampler {
            vp.frame(mirrored: sign < 0) { x, y in
                let row = y + offset
                return paint(x, row) && row % 13 < 9 ? vp.ink(x: x, row: row) : 0xffffff
            }
        }
        func probe(_ paint: (Int, Int) -> Bool, _ mask: [(x: Range<Int>, y: Range<Int>)] = []) -> Bool {
            ScrollMotionEvidence.permitsRemoteWrite(from: image(0, paint), to: image(step, paint), dy: sign * step,
                                                    rows: rows, columns: columns, overlays: mask)
        }
        let sourceY = sign > 0 ? 140..<205 : 19..<84
        let targetY = sign > 0 ? 20..<85 : 139..<204
        let wings: (Int, Int) -> Bool = { x, row in ((18..<145).contains(x) || (266..<304).contains(x)) && (145..<197).contains(row) }
        check(probe(wings), "有间隔的双列笔画提供重锁上下文，方向 \(sign)")
        for hidden in [sourceY, targetY] {
            check(!probe(wings, [(260..<310, hidden)]), "一侧笔画在任一帧被遮住都应暂停，方向 \(sign)")
        }
        let allAcross: (Int, Int) -> Bool = { (18..<304).contains($0) && (145..<197).contains($1) }
        check(!probe(allAcross, [(125..<240, rows)]), "遮罩切开的是同一段横带，方向 \(sign)")
        check(probe({ x, row in (48..<152).contains(x) && ((121..<138).contains(row) || (201..<223).contains(row)) }),
              "同列上下两段正文提供独立位置，方向 \(sign)")
    }
}

/// 同一列窄字可以随页面，也可以独自进场。远移时用字迹以外的浅色纹理区分。
private func testRemoteBackground() {
    let vp = MotionViewport(width: 320), rows = 0..<vp.height, xs = 0..<vp.width
    typealias Tint = (Int, Int) -> UInt32
    let paper: Tint = { x, row in 0xe4e6e8 + (vp.ink(x: x / 12, row: row) & 7) * 0x010101 }
    let repeated: Tint = { x, row in paper(x, row % 8) }
    for up in [false, true] {
        for step in [128, 184] {
            func image(_ caption: Int, background: Int, tint: Tint) -> PixelSampler {
                vp.frame(mirrored: up) { x, y in
                    let word = y + caption
                    if (10..<81).contains(x), (vp.height - 37..<vp.height - 3).contains(word),
                       vp.ink(x: x, row: word) & 3 < 2 { return 0x282828 }
                    return tint(x, y + background)
                }
            }
            func allows(_ tint: Tint, offset: Int? = nil, overlays: [(x: Range<Int>, y: Range<Int>)] = []) -> Bool {
                ScrollMotionEvidence.permitsRemoteWrite(from: image(0, background: 0, tint: tint),
                                                       to: image(step, background: offset ?? step, tint: tint), dy: up ? -step : step,
                                                       rows: rows, columns: xs, overlays: overlays)
            }
            check(allows(paper), "短重叠中窄字和宽幅浅色纹理都只出现在同一位移，步长 \(step)，向上 \(up)")
            check(!allows({ _, _ in 0xe4e6e8 }), "纯底色不能给单独进场的字补证")
            check(!allows(paper, offset: 0), "背景原地不动，不能跟着窄字扩展")
            check(!allows(paper, offset: step - 3), "背景与字迹差三行也应继续暂停")
            check(!allows(repeated), "周期色带有多个位移完全一致，不能补证")
            check(!allows({ x, row in repeated(x, row) + (row == vp.height - 19 ? 0x010101 : 0) }),
                  "周期背景只有一个异常像素行，不能决定位置")
            check(!allows({ x, row in x < 145 ? paper(x, row) : 0xe4e6e8 }), "字幕附近的局部渐变不能充当页面背景")
            check(!allows(paper, overlays: [(96..<vp.width, rows)]), "遮罩里的浅色纹理不为写入提供证据")
        }
    }
}
