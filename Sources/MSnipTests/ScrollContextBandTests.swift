import CoreGraphics
import Foundation
import MSnipCore

// 矮选区借上下文对齐：采集帧是窗口里比选区高的一段，选区只占其中一小条。长图须与选区看到的整页内容逐像素一致：
// 快速甩动一帧滚过的距离超过选区高度、选区里一时全是空白时都接得上；上下文里不跟着滚的面板、输入框不能拿来对齐，
// 也不能出现在长图里。只按选区拼时这几个场景都会漏接或接错

private let contextWindowHeight = 260

private struct ContextScenario {
    let name: String
    let page: EffectRaster
    let offsets: [Int]
    let selection: Range<Int>
    /// 采集帧里第几行开始是滚动的页面（上面是不动的面板）
    var contentTop = 0
    /// 页面在采集帧里显示多少行（下面是不动的输入框）
    var contentHeight = contextWindowHeight
    var aboveContent: EffectRaster?
    var belowContent: EffectRaster?
    /// 每帧再叠上的动效（第几帧、画面）
    var effect: ((Int, inout EffectRaster) -> Void)?

    func frame(_ index: Int, _ offset: Int) -> CGImage {
        var f = EffectRaster(width: effectsWidth, height: contextWindowHeight, background: CGColor(gray: 1, alpha: 1))
        let rb = effectsWidth * 4
        func paste(_ src: EffectRaster, from: Int, rows: Int, at: Int) {
            f.px.replaceSubrange((at * rb)..<((at + rows) * rb), with: src.px[(from * rb)..<((from + rows) * rb)])
        }
        paste(page, from: offset, rows: contentHeight, at: contentTop)
        if let above = aboveContent { paste(above, from: 0, rows: contentTop, at: 0) }
        if let below = belowContent { paste(below, from: 0, rows: contextWindowHeight - contentTop - contentHeight, at: contentTop + contentHeight) }
        effect?(index, &f)
        return f.image()
    }
}

private func runContext(_ s: ContextScenario) -> String? {
    let stitcher = ScrollContextStitcher()
    stitcher.setSelection(rows: s.selection)
    for (i, o) in s.offsets.enumerated() { _ = stitcher.ingest(frame: s.frame(i, o)) }
    let preview = stitcher.renderPreview(crossPx: 120, longPx: 400)
    guard let rendered = stitcher.finishAndRender() else { return "没有输出" }
    let out = EffectRaster(rendered)
    // 选区第一行在页面里的位置
    let selTop = s.selection.lowerBound - s.contentTop
    let from = s.offsets.min()! + selTop, height = s.offsets.max()! - s.offsets.min()! + s.selection.count
    guard out.height == height else { return "高度 \(out.height)，应为 \(height)（对齐用的行 \(stitcher.contextRows.map { "\($0)" } ?? "无")）" }
    guard preview?.viewLengthPx == s.selection.count else { return "预览定位框高 \(preview?.viewLengthPx ?? -1)，应为选区高 \(s.selection.count)" }
    let rb = effectsWidth * 4
    let bad = (0..<height).filter { !out.px[($0 * rb)..<(($0 + 1) * rb)].sameBytes(as: s.page.px[((from + $0) * rb)..<((from + $0 + 1) * rb)]) }
    return bad.isEmpty ? nil : "长图与整页不一致 \(bad.count) 行（首 \(bad.first!)，对齐用的行 \(stitcher.contextRows.map { "\($0)" } ?? "无")）"
}

/// 文字段落之间隔着大段空白（聊天记录、留白多的文章）
private func sparseArticle(height: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        var y = 14, i = 0
        while y < height - 90 {
            for k in 0..<(2 + i % 3) {
                effectTextLine(ctx, x: 14, y: y + k * 19, chars: 10 + (i * 7 + k * 5) % 22, seed: 700 + i * 10 + k, color: CGColor(gray: 0.2, alpha: 1))
            }
            y += (2 + i % 3) * 19 + 70 + (i * 37) % 50
            i += 1
        }
    }
}

/// 不跟着滚的面板：分屏里的另一块、带字的输入框
private func staticPanel(height: Int, seed: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 0.96, alpha: 1)) { ctx in
        for (k, y) in stride(from: 10, to: height - 12, by: 19).enumerated() {
            effectTextLine(ctx, x: 12, y: y, chars: 14 + (k * 5) % 16, seed: seed + k, color: CGColor(gray: 0.3, alpha: 1))
        }
        ctx.setFillColor(CGColor(gray: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: effectsWidth, height: 1))
        ctx.fill(CGRect(x: 0, y: height - 1, width: effectsWidth, height: 1))
    }
}

/// 等宽文本（文本编辑、终端）：行距固定，字的上下边各有一行抗锯齿的淡色像素，行与行之间只隔几行空白
private func editorText(height: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        var s: UInt32 = 77
        for (i, y) in stride(from: 4, to: height - 13, by: 13).enumerated() {
            for c in 0..<(14 + (i * 11) % 22) {
                s = s &* 1_103_515_245 &+ 12_345
                let gx = 10 + c * 8
                ctx.setFillColor(CGColor(gray: 0.15, alpha: 1))
                ctx.fill(CGRect(x: gx + Int(s >> 29), y: y + 1, width: 2, height: 8))
                ctx.fill(CGRect(x: gx, y: y + 1 + Int((s >> 20) & 7), width: 6, height: 1))
                ctx.setFillColor(CGColor(gray: 0.9, alpha: 1))
                if s & 0x100 == 0 { ctx.fill(CGRect(x: gx + Int((s >> 12) & 3), y: y, width: 2, height: 1)) }
                if s & 0x400 == 0 { ctx.fill(CGRect(x: gx + Int((s >> 14) & 3), y: y + 9, width: 2, height: 1)) }
            }
        }
    }
}

/// 列表：每项一行字，下面一条同样的虚线分隔线（设置列表、表格）
private func dottedList(height: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 0, to: height - 26, by: 26).enumerated() {
            effectTextLine(ctx, x: 14, y: y + 7, chars: 10 + (i * 7) % 22, seed: 4000 + i, color: CGColor(gray: 0.2, alpha: 1))
            ctx.setFillColor(CGColor(gray: 0.7, alpha: 1))
            for x in stride(from: 6, to: effectsWidth - 6, by: 4) { ctx.fill(CGRect(x: x, y: y + 24, width: 2, height: 1)) }
        }
    }
}

/// 固定目录伸出选区。两个方向使用相同的页面坐标，正文应得到完全相同的原始像素。
private func testPanelBesideShortSelection() {
    let w = effectsWidth, h = 260, sel = 98..<158, pw = 72
    let page = EffectRaster(width: w, height: 780, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 3, to: 765, by: 18).enumerated() {
            effectTextLine(ctx, x: 89, y: y, chars: 13 + i % 7, seed: 700 + i, color: CGColor(gray: 0.1, alpha: 1))
        }
    }
    let menu = EffectRaster(width: pw, height: h, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 8, to: h - 10, by: 19).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 6, seed: 1400 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    for offsets in [[0, 36, 73, 124, 183, 240], [240, 183, 124, 73, 36, 0]] {
        let session = ScrollContextStitcher(); session.setSelection(rows: sel)
        for offset in offsets {
            var f = page.slice(offset, h)
            for y in 0..<h { f.px.replaceSubrange(f.i(0,y)..<f.i(pw,y), with: menu.px[(pw * y * 4)..<(pw * (y + 1) * 4)]) }
            _ = session.ingest(frame: f.image())
        }
        let expected = page.slice(sel.lowerBound, 240 + sel.count)
        let usingContext = session.contextRows != nil
        let actual = session.finishAndRender().map(EffectRaster.init)
        check(usingContext && actual?.matches(expected, columns: pw..<w) == true,
              "矮选区从两端扩展时正文逐像素一致")
    }
}

/// 首帧的临时提示遮住了选区一部分文字，第一步只能用选区定位。提示消失后再用上下文，
/// 先前已经确认的步长和页面位置必须对上，随后一帧滚过整个选区也能接上。
private func testLateContextAfterFirstAppend() {
    let width = 220, height = 300, selection = 98..<195
    let page = EffectRaster(width: width, height: 630, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 1, to: 618, by: 14).enumerated() {
            effectTextLine(ctx, x: 8 + i % 10, y: y, chars: 12 + i % 5, seed: 1732 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    var initial = page.slice(0, height)
    for y in 104..<149 { for x in 0..<width { initial.set(x, y, 220, 220, 220) } }
    for undo in [false, true] {
        let session = ScrollContextStitcher()
        session.setSelection(rows: selection)
        _ = session.ingest(frame: initial.image())
        _ = session.ingest(frame: page.slice(23, height).image())
        check(session.totalHeightPx == selection.count + 23, "提示消失时选区确认了第一步")
        if undo {
            check(session.undoLastAppend(), "尚在核对上下文时能撤回选区已接的一步")
            _ = session.ingest(frame: initial.image())
            check(session.totalHeightPx == selection.count, "撤回后旧的上下文候选不会让画布重新长出")
        } else {
            for y in [45, 67, 193, 303] { _ = session.ingest(frame: page.slice(y, height).image()) }
            let expected = page.slice(selection.lowerBound + 120, 303 + selection.count - 120).image()
            let output = session.finishAndRender()
            let tail = output?.cropping(to: CGRect(x: 0, y: 120, width: width, height: expected.height))
            check(output?.height == 303 + selection.count && equalPixels(tail, expected),
                  "保留选区认出的位置并切到上下文，快甩后新增的正文逐像素正确")
        }
    }
}

/// 整个选区都滚过去了，选区两次却各拍到一行相同的按钮。大视口有足够正文独立核对首步。
private func testFirstFlingPastRepeatedRow() {
    let selection = 96..<192, jump = 112, repeatRows = 16
    var page = EffectRaster(width: effectsWidth, height: 460, background: CGColor(gray: 1, alpha: 1))
    let stride = page.width * 4
    for y in 0..<page.height {
        for x in 0..<page.width {
            let i = y * stride + x * 4, ink = UInt8(truncatingIfNeeded: (x / 3 + y * 19) ^ (y * y >> 4))
            for c in i..<(i + 3) { page.px[c] = ink }
        }
    }
    let from = (selection.upperBound - repeatRows) * stride, to = (selection.lowerBound + jump) * stride
    let repeated = Array(page.px[from..<(from + repeatRows * stride)])
    page.px.replaceSubrange(to..<(to + repeated.count), with: repeated)
    for offsets in [[0, jump], [jump, 0]] {
        let scenario = ContextScenario(name: "甩过整条选区后遇到同一行按钮", page: page, offsets: offsets, selection: selection)
        let problem = runContext(scenario)
        check(problem == nil, "相同的窄行不能覆盖上下文核验的首步 \(offsets)：\(problem ?? "")")
    }
}

/// 先轻滚一下，第二步才滚过整个选区，选区两次各拍到同一行按钮。选区自己的小重叠须经整帧核对
private func testSecondFlingPastRepeatedRow() {
    let selection = 96..<192, start = 30, jump = 112, repeatRows = 16
    var page = EffectRaster(width: effectsWidth, height: 520, background: CGColor(gray: 1, alpha: 1))
    let stride = page.width * 4
    for y in 0..<page.height {
        for x in 0..<page.width {
            let i = y * stride + x * 4, ink = UInt8(truncatingIfNeeded: (x / 3 + y * 19) ^ (y * y >> 4))
            for c in i..<(i + 3) { page.px[c] = ink }
        }
    }
    let from = (start + selection.upperBound - repeatRows) * stride, to = (start + jump + selection.lowerBound) * stride
    page.px.replaceSubrange(to..<(to + repeatRows * stride), with: Array(page.px[from..<(from + repeatRows * stride)]))
    let scenario = ContextScenario(name: "第二步甩过整条选区后遇到同一行按钮", page: page,
                                   offsets: [0, start, start + jump, start + jump + 30, start + jump + 60], selection: selection)
    let problem = runContext(scenario)
    check(problem == nil, "第二步的假重叠须经整帧核对：\(problem ?? "")")
}

/// 同一条轨迹先滚过选区，再甩过常规取景。只有随正文滚动的边缘能提供第二步的重叠。
private func testFastContextReserve() {
    let w = effectsWidth, sel = 240..<360, core = 60..<540
    let plan = ScrollContextGeometry.plan(selection: CGRect(x: 0, y: sel.lowerBound, width: w, height: sel.count),
                                          within: CGRect(x: 0, y: 0, width: w, height: 600), scale: 1)
    let firstRow = Int(plan.captureRect.minY), height = Int(plan.captureRect.height)
    let page = editorText(height: 1900)
    enum Edge { case body, fixed, otherPane, blankBottom, onlyEdgesMove }
    for edge in [Edge.body, .fixed, .otherPane, .blankBottom, .onlyEdgesMove] {
        let session = ScrollContextStitcher()
        session.setSelection(rows: plan.selectionRows)
        func frame(_ offset: Int) -> CGImage {
            var f = page.slice(firstRow + (edge == .onlyEdgesMove ? 0 : offset), height)
            switch edge {
            case .body: break
            case .blankBottom:
                // 一端有随动文字，另一端只有空白。两端都要有笔画才借用。
                f.fill(0, core.upperBound - firstRow, w, height, 255, 255, 255)
            case .fixed, .otherPane, .onlyEdgesMove:
                let edgeOffset = edge == .fixed ? 0 : 800 - offset / 2
                for y in 0..<height where !core.contains(y + firstRow) {
                    let dst = f.i(0, y), src = page.i(0, y + firstRow + edgeOffset)
                    f.px.replaceSubrange(dst..<(dst + w * 4), with: page.px[src..<(src + w * 4)])
                }
            }
            return f.image()
        }
        _ = session.ingest(frame: frame(0))
        _ = session.ingest(frame: frame(152))
        let jump = session.ingest(frame: frame(646)), end: Int
        switch edge {
        case .body:
            end = 646
            check(session.totalHeightPx == end + sel.count, "随正文移动的边缘须接上 494 行快甩")
            check(session.ingest(frame: frame(1246)) == .mismatchLostOverlap, "600 行快甩超过整幅取景时应报告跟丢")
        case .fixed, .otherPane, .blankBottom:
            end = 152
            check(jump == .mismatchLostOverlap && session.totalHeightPx == end + sel.count, "\(edge) 边缘证据不足时应报告跟丢并保住已接的正文")
            _ = session.ingest(frame: frame(100))
            check(session.renderPreview(crossPx: 90, longPx: 250)?.viewStartPx == 100, "跟丢后回到已知正文应能重新定位")
        case .onlyEdgesMove:
            end = 0
            check(jump == .unchanged, "只有选区外的面板在动时应停在首帧")
        }
        check(equalPixels(session.finishAndRender(), page.slice(sel.lowerBound, end + sel.count).image()),
              "\(edge) 边缘的快甩轨迹应逐像素输出已核准的正文")
    }

    let resized = ScrollContextStitcher()
    resized.setSelection(rows: plan.selectionRows)
    _ = resized.ingest(frame: page.slice(firstRow, height).image())
    check(resized.ingest(frame: page.slice(firstRow, height + sel.count).image()) == .mismatchLostOverlap
          && resized.totalHeightPx == sel.count, "待核验时采集尺寸改变，应保住首帧并报告跟丢")
}

/// 第一跳只在常规取景下方留下两行重叠。后续帧可以确认这些行是否与选区连续滚动。
private func testReserveBeneathToolbar() {
    let h = 540, sel = 210..<330, w = effectsWidth
    var page = editorText(height: 1800)
    page.fill(0, sel.upperBound, w, 180, 255, 255, 255)
    for divider in [false, true] {
        let session = ScrollContextStitcher()
        session.setSelection(rows: sel)
        for pos in [0, 360, 540, 677, 800, 943] {
            var frame = page.slice(pos, h)
            frame.fill(0, 0, w, 8, 64, 64, 64)
            if divider {
                // 在选区和证据之间插一条带文字的固定工具栏。
                let src = page.i(0, 580), dst = frame.i(0, 510), length = 17 * w * 4
                frame.px.replaceSubrange(dst..<(dst + length), with: page.px[src..<(src + length)])
            }
            _ = session.ingest(frame: frame.image())
        }
        if divider {
            check(session.totalHeightPx == sel.count, "固定工具栏外的文字不能单独确认第一步快甩")
            check(equalPixels(session.finishAndRender(), page.slice(sel.lowerBound, sel.count).image()), "待核准时须保住首帧")
        } else {
            check(session.contextRows.map { $0.lowerBound >= 8 && $0.upperBound > 510 } == true,
                  "矮选区应借到底端的正文，同时避开顶部固定栏")
            check(equalPixels(session.finishAndRender(), page.slice(sel.lowerBound, 943 + sel.count).image()),
                  "首步只在边缘重叠时，后续帧核准的上下文应接回整段选区")
        }
    }
}

/// 系统重设采集流时，裁剪后的选区可能仍是原来的高度。变化的原始帧也要隔开。
private func testInterruptedCaptureSize() {
    let page = editorText(height: 1000), h = 260, sel = 90..<166
    for selection in [nil, sel] as [Range<Int>?] {
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        for pos in [0, 35, 71, 113] { _ = s.ingest(frame: page.slice(pos, h).image()) }
        let kept = s.totalHeightPx
        let wrongSize = s.ingest(frame: page.slice(149, h + 20).image())
        let preview = s.renderPreview(crossPx: 80, longPx: 300)
        check(wrongSize == .mismatchLostOverlap && s.totalHeightPx == kept,
              "采集尺寸改变须暂停，沿用原选区裁剪也不能写入错误尺寸的帧")
        check(preview != nil && preview?.viewStartPx == nil, "暂停时保留长图预览并隐藏失效的视口定位框")
        _ = s.ingest(frame: page.slice(168, h).image())
        let rows = selection ?? 0..<h
        check(s.renderPreview(crossPx: 80, longPx: 300)?.viewStartPx == 168,
              "恢复原取景并再次核准正文后，定位框应出现在新位置")
        check(equalPixels(s.finishAndRender(), page.slice(rows.lowerBound, rows.count + 168).image()),
              "取景恢复后，只按确认过的位置导出完整正文")
    }
    let invalid = ScrollContextStitcher()
    invalid.setSelection(rows: 95..<155)
    check(invalid.ingest(frame: page.slice(0, 128).image()) == .mismatchLostOverlap && invalid.totalHeightPx == 0,
          "首帧没有覆盖完整选区，应等正确尺寸的帧")
    _ = invalid.ingest(frame: page.slice(0, h).image())
    check(equalPixels(invalid.finishAndRender(), page.slice(95, 60).image()), "首帧尺寸恢复后应只导出选区")
}

/// 裁窄取景后，中央演示重绘。两侧和中央仍看到多处同速的原色笔画，或其中一块面板另行滚动。
private func testCroppedColorLandmarks() {
    enum LastFrame { case page, otherPane, stillPane, onlySides, noOverlap }
    let w = 320, h = 280, selection = 90..<190
    func frame(at top: Int, last: LastFrame? = nil, previous: Int = 0) -> EffectRaster {
        var image = EffectRaster(width: w, height: h, background: CGColor(gray: 1, alpha: 1))
        for y in 0..<h { for x in 0..<w {
            let lane = min(15, ((x + 1) * 16 - 1) / (w - 17))
            var origin = top
            if let last {
                if (4..<12).contains(lane) && (last == .onlySides || lane % 4 >= 2 || (64..<175).contains(y)) { origin += 1077 }
                if last == .otherPane && x < w / 3 { origin = top - 53 }
                if last == .stillPane && x < w / 3 { origin = previous }
                if last == .noOverlap { origin = top + 9999 }
            }
            var bits = UInt32(y + origin) &* 747796405 &+ UInt32(x / 3 + 1) &* 2891336453
            bits = (bits ^ (bits >> 16)) &* 2246822519
            let v = UInt8((bits ^ (bits >> 13)) >> 24)
            image.set(x, y, v, v &* 7, v &* 11)
        } }
        return image
    }
    for (sign, effect) in [(1, LastFrame.page), (-1, .page), (1, .otherPane), (1, .stillPane), (1, .onlySides), (1, .noOverlap)] {
        let stitcher = ScrollContextStitcher(), start = 400
        stitcher.setSelection(rows: selection)
        var frames: [(top: Int, image: EffectRaster)] = []
        for step in [0, 23, 46, 69] {
            let pos = start + sign * step, image = frame(at: pos)
            frames.append((pos, image)); _ = stitcher.ingest(frame: image.image())
        }
        let pos = start + sign * 162, im = frame(at: pos, last: effect, previous: frames.last!.top)
        let result = stitcher.ingest(frame: im.image())
        if effect == .page {
            frames.append((pos, im))
            check(result == .appended(addedPx: 93, totalHeightPx: 262), "上下文有跨区原色地标时应续接 93 px（方向 \(sign)）")
        } else {
            check(result == .mismatchLostOverlap && stitcher.totalHeightPx == 169,
                  "上下文只剩局部运动、有面板冲突或没有重叠时保留原边缘：\(effect)")
        }
        let first = frames.map(\.top).min()! + selection.lowerBound
        guard let rendered = stitcher.finishAndRender() else { check(false, "上下文应有导出图"); continue }
        let out = EffectRaster(rendered), pitch = 4 * w
        let wrong = (0..<out.height).first { row in
            !frames.contains { source in
                let y = first + row - source.top
                return (0..<h).contains(y) && out.px[(row * pitch)..<((row + 1) * pitch)].sameBytes(as: source.image.px[(y * pitch)..<((y + 1) * pitch)])
            }
        }
        check(wrong == nil, "裁窄取景逐整行核对同坐标原帧：\(effect) \(wrong as Any)")
    }
}

/// 横向截时间线，选区外的轨道继续播放。一次甩出整屏后从另一端折返，须找回原图的列坐标。
private func testHorizontalGapAndReturn() {
    let h = 154, width = 176, selection = 41..<113
    var timeline = EffectRaster(width: 1540, height: h, background: CGColor(gray: 1, alpha: 1))
    for x in 0..<timeline.width {
        for y in selection {
            var mix = UInt32(x) &* 747796405 &+ UInt32(y) &* 2891336453
            mix = (mix ^ (mix >> 16)) &* 2246822519
            let v = UInt8(truncatingIfNeeded: mix >> 16)
            timeline.set(x, y, v, v &* 3, v &* 7)
        }
    }
    let image = timeline.image(), s = ScrollContextStitcher()
    s.setSelection(rows: selection)
    s.reset(axis: .horizontal)
    func move(_ pos: Int, tick: Int) -> ScrollStitchStepResult {
        let area = CGRect(x: pos, y: 0, width: width, height: h)
        var view = EffectRaster(image.cropping(to: area)!)
        let column = tick * 31 % width
        view.fill(column, 0, 3, selection.lowerBound, 10, 70, 60)
        view.fill(width - column - 1, selection.upperBound, 1, h - selection.upperBound, 30, 70, 90)
        return s.ingest(frame: view.image())
    }
    func preview() -> ScrollStitchPreview? { s.renderPreview(crossPx: selection.count, longPx: 720) }
    for (tick, pos) in [450, 500, 560].enumerated() { _ = move(pos, tick: tick) }
    for (tick, pos) in [1060, 1130].enumerated() {
        let result = move(pos, tick: tick + 3), paused = preview()
        check(result == .mismatchLostOverlap && paused?.totalLengthPx == width + 110 && paused?.viewStartPx == nil,
              "横向选区甩过一屏时应保留 286 列，隐藏失效的定位框")
    }
    for (tick, pos) in [510, 435, 375, 330, 430, 500, 605, 670].enumerated() { _ = move(pos, tick: tick + 5) }
    let expected = image.cropping(to: CGRect(x: 330, y: selection.lowerBound, width: 670 - 330 + width, height: selection.count))
    let last = preview()
    check(s.contextRows == nil && last?.axis == .horizontal && last?.viewStartPx == 340 && last?.viewLengthPx == width,
          "横向折返跨过起点后按真实列标出当前位置")
    check(equalPixels(last?.image, expected) && equalPixels(s.finishAndRender(), expected),
          "横向快甩、回滚、再向右滚后，原尺寸预览与导出都须逐像素等于同一段轨道")
}

/// 右侧小图重绘，左侧的整段正文始终跟着页面走。小选区也要接住一次跨过选区的快滚。
private func testMovingContentBesideAnimation() {
    let h = 540, travel = 840, sel = 224..<316
    let page = editorText(height: travel + h)
    let expected = page.slice(sel.lowerBound, travel + sel.count)
    for (stridePx, shadow) in [(35, false), (210, false), (-210, false), (210, true), (-210, true)] {
        let s = ScrollContextStitcher()
        s.setSelection(rows: sel)
        for delta in stride(from: 0, through: travel, by: abs(stridePx)) {
            let top = stridePx > 0 ? delta : travel - delta
            var frame = page.slice(top, h)
            let shade = UInt8(truncatingIfNeeded: delta)
            if shadow {
                // 两条变化的细线不能把同一个滚动区域切成三段。
                for y in [214, 326] { frame.fill(0, y, page.width, 2, shade, 79, 32) }
            } else {
                frame.fill(186, 210, 108, 110, shade, 99, 30)
            }
            _ = s.ingest(frame: frame.image())
        }
        let out = s.finishAndRender().map(EffectRaster.init)
        check(out?.height == expected.height, "局部重绘不能截断上下文，步长 \(stridePx)，细线 \(shadow)")
        if !shadow {
            check(out?.matches(expected, columns: 0..<186) == true, "左侧每一行只能出现一次，步长 \(stridePx)")
        }
    }
    // 整个选区都没动时，不能把旁边滚动的面板拼到它下面。
    let still = ScrollContextStitcher()
    still.setSelection(rows: sel)
    let fixed = page.slice(0, h)
    for delta in [0, 210, 420, 630, 840] {
        var frame = page.slice(delta, h)
        for y in sel {
            let row = frame.i(0, y)..<frame.i(0, y + 1)
            frame.px.replaceSubrange(row, with: fixed.px[row])
        }
        _ = still.ingest(frame: frame.image())
    }
    check(equalPixels(still.finishAndRender(), page.slice(sel.lowerBound, sel.count).image()), "选区外的位移不能让静止的正文接长")
}

func testScrollContextBand() {
    testMovingContentBesideAnimation()
    testHorizontalGapAndReturn()
    testCroppedColorLandmarks()
    testReserveBeneathToolbar()
    testInterruptedCaptureSize()
    testFastContextReserve()
    testFirstFlingPastRepeatedRow()
    testSecondFlingPastRepeatedRow()
    testLateContextAfterFirstAppend()
    testPanelBesideShortSelection()
    testContextGeometry()
    testWideContextTracks()
    testPanelPhaseProtection()
    testRetinaPanelBoundary()
    testTopSeparatorDonors()
    testSelectedExposureAtSeam()
    let article = effectArticle(), h = contextWindowHeight
    let fast = effectTrackpad(maxOffset: article.height - h, speeds: fastSpeeds, decay: 0.75)
    var list = [ContextScenario(name: "矮选区快速甩动（一帧滚过的距离超过选区高度）", page: article, offsets: fast, selection: 110..<170)]

    let sparse = sparseArticle(height: 900)
    list.append(ContextScenario(name: "矮选区里一时全是空白", page: sparse,
                                offsets: effectTrackpad(maxOffset: sparse.height - h, speeds: gentleSpeeds, decay: 0.8), selection: 110..<174))

    var split = ContextScenario(name: "上方是不动的面板（分屏）", page: article,
                                offsets: effectTrackpad(maxOffset: article.height - 150, speeds: fastSpeeds, decay: 0.75), selection: 150..<200)
    split.contentTop = 110; split.contentHeight = 150; split.aboveContent = staticPanel(height: 110, seed: 300)
    list.append(split)

    var input = ContextScenario(name: "下方是不动的输入框", page: article,
                                offsets: effectTrackpad(maxOffset: article.height - 200, speeds: fastSpeeds, decay: 0.75), selection: 90..<140)
    input.contentHeight = 200; input.belowContent = staticPanel(height: 60, seed: 500)
    list.append(input)

    // 上下文里一直在动的区域（上方分屏里在播的视频）不跟着滚，不能拿来对齐
    var video = ContextScenario(name: "上方是正在播放的视频", page: article,
                                offsets: effectTrackpad(maxOffset: article.height - 190, speeds: fastSpeeds, decay: 0.75), selection: 140..<200)
    video.contentTop = 70; video.contentHeight = 190
    video.effect = { i, f in
        var seed = UInt64(i + 1) &* 2_862_933_555_777_941_757
        for y in stride(from: 0, to: 70, by: 10) { for x in stride(from: 0, to: effectsWidth, by: 10) {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let g = UInt8(seed >> 56); f.fill(x, y, 10, 10, g, 255 - g, g / 2)
        } }
    }
    list.append(video)

    // 上下文里停着悬浮按钮：长图只留选区那几行，按钮不能接进来
    var button = ContextScenario(name: "上下文里有悬浮按钮", page: article,
                                 offsets: effectTrackpad(maxOffset: article.height - h, speeds: gentleSpeeds, decay: 0.8), selection: 140..<200)
    button.effect = { _, f in
        f.fill(268, 50, 40, 40, 30, 120, 230); f.fill(278, 62, 20, 4, 255, 255, 255); f.fill(286, 62, 4, 18, 255, 255, 255)
    }
    list.append(button)

    // 从中间开始，先往上甩到顶，再往下甩到底
    let mid = (article.height - h) / 2
    var both = [mid, mid], p = mid
    for v in [96, 78, 60, 44, 30, 18, 9, 3] { p = max(0, p - v); both.append(p) }
    both += [0, 0] + effectTrackpad(maxOffset: article.height - h, from: 0, speeds: fastSpeeds, decay: 0.75).dropFirst(2)
    list.append(ContextScenario(name: "矮选区先往上再往下", page: article, offsets: both, selection: 110..<170))

    // 选区贴着窗口底边（下面只有几行文字和窗口边框）：每步滚过的距离比选区到画面底边远，选区里全是新露出来的字，
    // 只能靠上面的上下文对齐。每步滚 7 行少 1 像素，两帧的行缝几乎落在同一位置，行缝不能当成不动的内容
    let editor = editorText(height: 1300)
    var bottom = ContextScenario(name: "选区贴着窗口底边、等宽文本每步滚过约 7 行", page: editor,
                                 offsets: [0, 0] + Array(stride(from: 90, through: 1300 - 243, by: 90)), selection: 170..<234)
    bottom.contentHeight = 243; bottom.belowContent = EffectRaster(width: effectsWidth, height: 17, background: CGColor(gray: 1, alpha: 1))
    list.append(bottom)

    // 选区在中部、每步滚过大半个画面：上下文得整段用上才有足够的重叠。两帧里只碰到几个笔画的行凑巧一样，不能把上下文截短
    list.append(ContextScenario(name: "等宽文本每步滚过大半个画面", page: editor,
                                offsets: [0, 0] + Array(stride(from: 181, through: 1300 - h, by: 181)), selection: 98..<162))

    // 每步正好滚过 7 项：两帧的分隔线落在同一位置、一模一样，但只是一条线，不能当成不动的内容把上下文截短
    let dotted = dottedList(height: 1300)
    list.append(ContextScenario(name: "列表分隔线每步正好对齐", page: dotted,
                                offsets: [0, 0] + Array(stride(from: 182, through: 1300 - h, by: 182)), selection: 98..<162))

    for s in list {
        let problem = runContext(s)
        check(problem == nil, "长截图\(s.name)：\(problem ?? "")")
    }
}

/// 覆盖 Retina 半点边界、靠近窗口上下边缘，以及选区跨窗时的采集约束。
private func testContextGeometry() {
    let bounds = CGRect(x: 100, y: 30.5, width: 600, height: 800)
    let s = CGRect(x: 120, y: 378, width: 320, height: 101.5)
    let p = ScrollContextGeometry.plan(selection: s, within: bounds, scale: 2)
    check(p.captureRect == CGRect(x: 120, y: 83.5, width: 320, height: 690.5) && p.selectionRows == 589..<792,
          "Retina 常规取景外留半个选区，奇数物理行按 SCStream 取整")
    for (y, rows) in [(30.0, 0..<120), (711.0, 681..<801)] {
        let edge = CGRect(x: 120, y: y, width: 60, height: 120)
        let p = ScrollContextGeometry.plan(selection: edge, within: CGRect(x: 100, y: 30, width: 600, height: 801), scale: 1)
        check(p.captureRect.height == 801 && p.selectionRows == rows && p.captureRect.minX == edge.minX,
              "选区贴边时另一侧一直截到窗口边，行起点 \(y)")
    }
    let near = ScrollContextGeometry.plan(selection: CGRect(x: 120, y: 120, width: 60, height: 120),
                                          within: CGRect(x: 100, y: 30, width: 600, height: 801), scale: 1)
    check(near.captureRect.height == 700, "离窗口边超过一成时照常取景")
    let tall = CGRect(x: 0, y: 0, width: 700, height: 1800)
    check(ScrollContextGeometry.plan(selection: s, within: tall, scale: 2).captureRect.height == 1000, "大窗口上下文最多 1000 点")
    for sel in [CGRect(x: 120, y: 40, width: 50, height: 400), CGRect(x: 90, y: 80, width: 50, height: 80),
                CGRect(x: 120, y: 80, width: 50, height: 12)] {
        let p = ScrollContextGeometry.plan(selection: sel, within: bounds, scale: 2)
        check(p.captureRect == sel && p.selectionRows == nil, "整块、跨窗或不足 32 像素时沿用原选区 \(sel)")
    }
    // 窗口左边 7 点在屏幕外，选区从屏幕左缘拖起；另一种是从窗口顶边往上多拖了几点
    let chrome = CGRect(x: 7, y: 30, width: 1913, height: 979)
    let wide = ScrollContextGeometry.plan(selection: CGRect(x: 0, y: 117, width: 1913, height: 301), within: chrome, scale: 1)
    check(wide.captureRect == CGRect(x: 0, y: 30, width: 1913, height: 979) && wide.selectionRows == 87..<388,
          "选区比窗口多出几点时仍取上下文")
    let above = ScrollContextGeometry.plan(selection: CGRect(x: 40, y: 26, width: 600, height: 120), within: chrome, scale: 1)
    check(above.captureRect.minY == 26 && above.selectionRows == 0..<120 && above.captureRect.height > 400,
          "选区高出窗口顶边几点时只往下取上下文")
}

/// 用终端实测的 450/225px 跳行和刻度页快甩、折返轨迹切出窗口。
/// 标准答案直接来自整页的物理像素，不依赖拼接器定位、选择的上下文或回放 golden。
private func testWideContextTracks() {
    let w = effectsWidth, h = 800, selY = 350, selH = 100
    let plan = ScrollContextGeometry.plan(selection: CGRect(x: 0, y: selY, width: w, height: selH),
                                          within: CGRect(x: 0, y: 0, width: w, height: h), scale: 1)
    let feedY = Int(plan.captureRect.minY), feedH = Int(plan.captureRect.height)
    let terminal = editorText(height: 3600)
    let article = EffectRaster(width: w, height: 3600, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 6, to: 3580, by: 19).enumerated() {
            effectTextLine(ctx, x: 96, y: y, chars: 9 + i * 3 % 13, seed: i + 37, color: CGColor(gray: 0.2, alpha: 1))
        }
    }
    let tracks = [([0, 0, 450, 675, 900, 1125, 1575, 1575, 2025, 2250], false),
                  ([0, 0, 287, 511, 686, 822, 928, 1011, 1076], true),
                  ([981, 981, 743, 553, 400, 278, 181, 103, 41, 0, 242, 435, 590, 714, 1017, 1259], true)]
    for (offsets, sidebar) in tracks {
        let page = sidebar ? article : terminal, st = ScrollContextStitcher()
        st.setSelection(rows: plan.selectionRows)
        for o in offsets {
            var frame = page.slice(o + feedY, feedH)
            if sidebar {
                // 目录文字分在选区上下，高亮留在选区内。正文和目录落在同一行，不能用整行判位移。
                for (i, y) in stride(from: 12, to: feedH - 8, by: 23).enumerated() {
                    frame.fill(4, y, 24 + i * 13 % 40, 3, 34, 68, 97)
                }
                frame.fill(2, selY - feedY + 19 + (o / 130 % 3) * 16, 4, 11, 23, 127, 211)
            }
            _ = st.ingest(frame: frame.image())
        }
        let preview = st.renderPreview(crossPx: 100, longPx: 260)
        let first = offsets.min()!, last = offsets.max()!, expectedH = last - first + selH
        guard let image = st.finishAndRender(), image.width == w, image.height == expectedH else {
            check(false, "\(sidebar ? "目录网页" : "终端")宽步长轨迹须完整输出 \(expectedH) 行"); continue
        }
        let out = EffectRaster(image), x0 = sidebar ? 72 : 0
        let bad = (0..<expectedH).first { y in
            let o = out.i(x0, y), p = page.i(x0, first + selY + y), n = (w - x0) * 4
            return !out.px[o..<(o + n)].sameBytes(as: page.px[p..<(p + n)])
        }
        check(bad == nil, "\(sidebar ? "目录网页" : "终端")正文逐像素与原页一致（首个错行 \(bad ?? -1)）")
        check(preview?.viewLengthPx == selH && preview?.viewStartPx == offsets.last! - first, "宽步长后的定位框在选区对应的位置")
    }
}

/// 底纹周期与前几步步长相同时，正文和细点线仍应完整。
private func testPanelPhaseProtection() {
    let w = effectsWidth, h = 230
    let itemRows = Array(stride(from: 8, to: h - 8, by: 19))
    let even = [0, 46, 100, 150, 208, 252, 302, 348], mixed = [0, 46, 100, 149, 202, 249, 302, 349]
    let pinnedRows = 8..<(h - 8)
    let oddSecond = [0, 46, 99, 149, 202, 249, 302, 349]
    let tracks: [(right: Bool, offsets: [Int], fixedDots: Bool)] = [
        (false, even, false), (false, mixed, false), (true, even, false), (true, oddSecond, false),
        (false, oddSecond, true), (true, oddSecond, true)
    ]
    for (right, offsets, fixedDots) in tracks {
        let line = right ? w - 1 - 65 : 65
        var page = EffectRaster(width: w, height: 1000, background: CGColor(gray: 1, alpha: 1)) { ctx in
            if right { ctx.translateBy(x: CGFloat(w), y: 0); ctx.scaleBy(x: -1, y: 1) }
            for (i, y) in stride(from: 4, to: 980, by: 17).enumerated() {
                effectTextLine(ctx, x: 118, y: y, chars: 13 + i % 8, seed: 90 + i, color: CGColor(gray: 0.15, alpha: 1))
            }
        }
        if !fixedDots {
            for y in stride(from: 0, to: page.height, by: 2) { page.set(line, y, 42, 64, 124) }
        }
        let st = ScrollContextStitcher()
        for o in offsets {
            var f = page.slice(o, h)
            if fixedDots {
                for y in stride(from: pinnedRows.lowerBound, to: pinnedRows.upperBound, by: 2) { f.set(line, y, 42, 64, 124) }
            }
            for (i, y) in itemRows.enumerated() {
                let width = 32 + i * 9 % 15
                f.fill(right ? w - 8 - width : 8, y, width, 4, 22, 43, 77)
            }
            _ = st.ingest(frame: f.image())
        }
        guard let image = st.finishAndRender(), image.height == offsets.last! + h else { check(false, "周期列轨迹高度"); continue }
        let out = EffectRaster(image)
        let columns = right ? 0..<(fixedDots ? line : line + 1) : (fixedDots ? line + 1 : line)..<w
        check(out.matches(page.slice(0, out.height), columns: columns),
              "目录和正文出现相同的点线时，仍须逐像素保留全部正文，方向 \(right)，点线固定 \(fixedDots)")
    }
}

/// 2× 完整视口，按实际轻扫的物理步长切帧。两行同色的正文像素旁边是固定目录，两者上面压着同一个标题。
private func testRetinaPanelBoundary() {
    let w = 2400, h = 1600, offsets = [0, 292, 540, 750]
    let end = h + offsets.last!, stripe = 500..<568
    let page = EffectRaster(width: w, height: end, background: CGColor(gray: 1, alpha: 1)) { ctx in
        ctx.saveGState()
        ctx.scaleBy(x: 2, y: 2)
        for (i, y) in stride(from: 8, to: end / 2, by: 23).enumerated() {
            effectTextLine(ctx, x: 304, y: y, chars: 65 + i * 3 % 27, seed: i + 8, color: CGColor(gray: 0.18, alpha: 1))
        }
        ctx.restoreGState()
        ctx.setFillColor(CGColor(gray: 0.25, alpha: 1))
        for y in stride(from: 17, to: end, by: 37) { ctx.fill(CGRect(x: 574, y: y, width: 4, height: 3)) }
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        for y in stride(from: 0, to: end, by: 2) {
            // 前一屏没有横边缘的实线在后面变成虚线，覆盖它的任一部分都会丢原像素。
            if y < h + 400 || y % 6 == 0 { ctx.fill(CGRect(x: stripe.lowerBound, y: y, width: 4, height: 2)) }
            let pattern = UInt32(truncatingIfNeeded: y / 2) &* 2_654_435_761
            for i in 1..<17 where (pattern >> (30 - i)) & 1 != 0 {
                ctx.fill(CGRect(x: stripe.lowerBound + i * 4, y: y, width: 4, height: 2))
            }
        }
    }
    let titleRows = 22..<108
    let navRows = Array(stride(from: 143, to: h - 40, by: 48))
    let st = ScrollContextStitcher()
    for offset in offsets {
        var frame = page.slice(offset, h)
        for (i, y) in navRows.enumerated() { frame.fill(14, y, 130 + (i * 19) % 58, 6, 34, 68, 97) }
        // 标题横跨目录和正文。边栏外的空列也有固定笔画，但只存在于视口顶边。
        frame.fill(10, titleRows.lowerBound, 514, titleRows.count, 230, 222, 221)
        for y in stride(from: 37, to: 106, by: 10) { frame.fill(10, y, 514, 4, 87, 59, 79) }
        _ = st.ingest(frame: frame.image())
    }
    guard let image = st.finishAndRender(), image.width == w, image.height == end else {
        check(false, "2× 完整视口的输出尺寸应为 \(w)×\(end)"); return
    }
    let out = EffectRaster(image)
    func firstDifference(in columns: Range<Int>) -> Int? {
        (titleRows.upperBound..<end).first { y in
            let pixels = out.i(columns.lowerBound, y)..<out.i(columns.upperBound, y)
            return !out.px[pixels].sameBytes(as: page.px[pixels])
        }
    }
    let firstCellEnd = stripe.lowerBound + 4
    let edge = firstDifference(in: stripe.lowerBound..<firstCellEnd)
    let cells = firstDifference(in: firstCellEnd..<stripe.upperBound)
    check(edge == nil, "标题下的正文实线及后续虚线逐像素一致，首错行 \(edge ?? -1)")
    check(cells == nil, "两物理行同色的正文格逐像素一致，首错行 \(cells ?? -1)")
    check(firstDifference(in: stripe.upperBound..<w) == nil, "2× 目录旁边的正文文字和细线应逐像素一致")
}

/// 原帧相隔三个表格行距。顶栏底线和正文表格线都在屏幕原位出现，取接缝时须分辨它们。
private func testTopSeparatorDonors() {
    let w = 640, h = 400, step = 144, height = h + 2 * step
    let stripe = 210..<240
    let page = EffectRaster(width: w, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 0, to: height, by: 13).enumerated() {
            effectTextLine(ctx, x: 5, y: y, chars: 40 + i * 11 % 25, seed: i + 703, color: CGColor(gray: 0.19, alpha: 1))
        }
        ctx.setFillColor(CGColor(gray: 0.32, alpha: 1))
        for y in stride(from: 17, to: height, by: 48) { ctx.fill(CGRect(x: 0, y: y, width: w, height: 1)) }
    }
    for fixed in [true, false] {
        let st = ScrollContextStitcher()
        for offset in [0, step, 2 * step] {
            var f = page.slice(offset, h)
            if fixed {
                f.fill(stripe.lowerBound, 0, stripe.count, 61, 222, 209, 231)
                f.fill(0, 61, w, 1, 51, 65, 83)
            } else if offset == 0 {
                // 最早那帧的正文被遮住。下一帧能看到同一段，表格线也在同一行。
                f.fill(stripe.lowerBound, 193, stripe.count, 9, 222, 209, 231)
            }
            _ = st.ingest(frame: f.image())
        }
        guard let image = st.finishAndRender(), image.width == w, image.height == height else {
            check(false, "固定横线与周期横线的轨迹应接满"); continue
        }
        let out = EffectRaster(image)
        let bad = (62..<height).first { y in
            let pixels = out.i(stripe.lowerBound, y)..<out.i(stripe.upperBound, y)
            return !out.px[pixels].sameBytes(as: page.px[pixels])
        }
        let region = fixed ? "固定顶栏下的正文" : "等高表格内仅在下一帧露出的正文"
        check(bad == nil, "\(region)应与源图逐像素一致，首错行 \(bad ?? -1)")
    }
}

/// 同一页面行在一帧的选区里清晰可见，在另一帧的上方上下文里被遮住。双向快滚都应保留选区原像素。
private func testSelectedExposureAtSeam() {
    let width = 320, height = 350, selection = 145..<205
    let track = [0, 151, 270, 362, 434, 490, 534, 568, 604, 631, 661, 690]
    let pageHeight = height + track.last!
    var page = EffectRaster(width: width, height: pageHeight, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 1, to: pageHeight, by: 13).enumerated() {
            effectTextLine(ctx, x: 53 + i % 5 * 2, y: y, chars: 17 + i % 9, seed: 730 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    for y in 0..<pageHeight { page.set(12, y, UInt8(11 + y % 29), 118, UInt8(40 + (y * 73) % 208)) }
    for offsets in [track, Array(track.reversed())] {
        let st = ScrollContextStitcher()
        st.setSelection(rows: selection)
        for offset in offsets {
            var frame = page.slice(offset, height)
            if offset == 362 { frame.fill(10, 0, 6, selection.lowerBound - 1, 1, 12, 5) }
            _ = st.ingest(frame: frame.image())
        }
        guard let img = st.finishAndRender(), img.width == width, img.height == track.last! + selection.count else {
            check(false, "上下文遮挡时仍应拼到两端"); continue
        }
        let result = EffectRaster(img)
        let matchesSelection = offsets.allSatisfy { offset in
            let a = result.i(0, offset), b = page.i(0, offset + selection.lowerBound), count = selection.count * width * 4
            return result.px[a..<(a + count)].sameBytes(as: page.px[b..<(b + count)])
        }
        check(matchesSelection, "选区内清晰可见的行应逐像素保留，轨迹首帧为 \(offsets[0])")
    }
}
