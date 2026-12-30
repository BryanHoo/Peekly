import CoreGraphics
import MSnipCore

private let guideWidth = 320, guideHeight = 260, guideStep = 53

private func guideFrame(top: Int, rules: [Int], repainted: Bool, captionShift: Int = 0) -> EffectRaster {
    var frame = EffectRaster(width: guideWidth, height: guideHeight, background: CGColor(gray: 1, alpha: 1)) { ctx in
        let ink = CGColor(gray: 0.19, alpha: 1)
        func text(x: Int, chars: Int, offset: Int) {
            for line in (offset / 16)...((offset + guideHeight - 1) / 16) {
                effectTextLine(ctx, x: x, y: line * 16 - offset, chars: chars, seed: line, color: ink)
            }
        }
        text(x: 3, chars: 8, offset: top)
        text(x: 180, chars: 2, offset: top + captionShift)
        text(x: 231, chars: 8, offset: top)
    }
    // 正文之间的点阵演示每帧换图案，保持亮度和墨点密度。两边的字仍可按页面行核对。
    for y in 0..<guideHeight {
        let row = top + y + (repainted ? 1087 : 0)
        for x in 78..<141 {
            let key = UInt32(row * 331 + (x / 8) * 179)
            let mixed = (key ^ (key >> 16)) &* 0x45d9f3b
            if (x + Int(mixed >> 17)) % 8 < 2 { frame.set(x, y, 219, 219, 219) }
        }
    }
    for row in rules {
        frame.fill(0, row - top - 2, guideWidth, 5, 255, 255, 255)
        frame.fill(0, row - top, guideWidth, 1, 98, 98, 98)
    }
    return frame
}

// 重叠区的动态演示可以保留任一帧，整行必须来自同一页面坐标。两端独占的行只有一个来源。
func firstUnwitnessedRow(_ output: EffectRaster, exposures: [(top: Int, raster: EffectRaster)]) -> Int? {
    func row(_ raster: EffectRaster, _ y: Int) -> ArraySlice<UInt8> {
        let start = raster.i(0, y)
        return raster.px[start..<(start + raster.width * 4)]
    }
    for y in 0..<output.height {
        let actual = row(output, y)
        let witnessed = exposures.contains { top, raster in
            let localY = y - top
            return (0..<raster.height).contains(localY) && actual.sameBytes(as: row(raster, localY))
        }
        if !witnessed { return y }
    }
    return nil
}

func testScrollLayoutGuides() {
    for (label, middleRule, captionShift, joins) in [
        ("不等距分隔线", 144, 0, true),   // 间距 48、86 px
        ("等距分隔线", 163, 0, false),    // 只移动中间的线，间距均为 67 px
        ("分区位移冲突", 144, 39, false)  // 横线与两侧正文移动 53 px，右中窄列移动 92 px
    ] {
        let rules = [96, middleRule, 230]
        let first = guideFrame(top: 0, rules: rules, repainted: false)
        let second = guideFrame(top: guideStep, rules: rules, repainted: true, captionShift: captionShift)
        let stitcher = BidirectionalScrollStitcher()
        let firstImage = first.image()
        check(stitcher.ingest(frame: firstImage) == .initialized(widthPx: guideWidth, heightPx: guideHeight),
              "\(label)应以完整首帧初始化")
        let result = stitcher.ingest(frame: second.image())
        let expectedHeight = guideHeight + (joins ? guideStep : 0)
        let expected: ScrollStitchStepResult = joins ? .appended(addedPx: guideStep, totalHeightPx: expectedHeight) : .mismatchLostOverlap
        check(result == expected, "\(label)的首步应为 \(expected)，实得 \(result)")
        check(stitcher.totalHeightPx == expectedHeight && stitcher.canUndoAppend == joins,
              "\(label)的画布高度和可撤销状态应与首步一致")
        let preview = stitcher.renderPreview(crossPx: 32, longPx: 36)
        let expectedTop: Int? = joins ? guideStep : nil
        check(preview != nil && preview?.viewStartPx == expectedTop, "\(label)的预览应标出已核准的位置，暂停时隐藏定位框")
        guard let image = stitcher.finishAndRender(), image.width == guideWidth, image.height == expectedHeight else {
            check(false, "\(label)应导出 \(guideWidth) × \(expectedHeight) 像素")
            continue
        }
        if joins {
            let wrongRow = firstUnwitnessedRow(EffectRaster(image), exposures: [(0, first), (guideStep, second)])
            check(wrongRow == nil, "\(label)导出与两张源图在页面第 \(wrongRow ?? -1) 行均不一致")
        } else {
            check(equalPixels(image, firstImage), "\(label)暂停后导出应逐像素等于首帧")
        }
    }
    testContinuingLayoutGuides()
}

private func testContinuingLayoutGuides() {
    let firstStep = 20, lastTop = firstStep + guideStep
    for (label, middleRule, captionShift, joins) in [
        ("中途演示重绘", 164, 0, true), ("中途等距分隔线", 183, 0, false), ("中途分区位移冲突", 164, 39, false)
    ] {
        let rules = [116, middleRule, 250]
        let first = guideFrame(top: 0, rules: rules, repainted: false)
        let middle = guideFrame(top: firstStep, rules: rules, repainted: false)
        let last = guideFrame(top: lastTop, rules: rules, repainted: true, captionShift: captionShift)
        let stitcher = BidirectionalScrollStitcher()
        _ = stitcher.ingest(frame: first.image())
        let beforeHeight = guideHeight + firstStep
        check(stitcher.ingest(frame: middle.image()) == .appended(addedPx: firstStep, totalHeightPx: beforeHeight),
              "\(label)第二帧须先锁定边缘")
        let height = beforeHeight + (joins ? guideStep : 0)
        let result = stitcher.ingest(frame: last.image())
        let expected: ScrollStitchStepResult = joins ? .appended(addedPx: guideStep, totalHeightPx: height) : .mismatchLostOverlap
        check(result == expected, "\(label)第三帧应为 \(expected)，实得 \(result)")
        let preview = stitcher.renderPreview(crossPx: 32, longPx: 36)
        check(preview != nil && preview?.viewStartPx == (joins ? lastTop : nil), "\(label)预览只标出能核准的位置")
        guard let out = stitcher.finishAndRender(), out.width == guideWidth, out.height == height else {
            check(false, "\(label)应导出 \(guideWidth) × \(height) 像素")
            continue
        }
        var exposures = [(0, first), (firstStep, middle)]
        if joins { exposures.append((lastTop, last)) }
        let wrong = firstUnwitnessedRow(EffectRaster(out), exposures: exposures)
        check(wrong == nil, "\(label)第 \(wrong ?? -1) 行没有同坐标原帧像素")
    }
}
