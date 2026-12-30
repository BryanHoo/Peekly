import CoreGraphics
import Foundation
import MSnipCore

// 矮选区滚到页顶或页底：用户继续往外滚、画面不动时，这一端补上框外随正文移动的上下文，只框一条也能截全整页。
// 框外原地不动的工具栏、输入框不补；没到头、或到头后又接上新内容的一端仍按选区裁剪。
// 触控板回弹会把页面拉出页端再弹回，弹回后照样认定到头，回弹时多接的底色不进长图。

private let edgeWindow = 260

func edgePage(height: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: height - 14, by: 18).enumerated() {
            effectTextLine(ctx, x: 10 + (i * 13) % 40, y: y, chars: 14 + (i * 7) % 15, seed: 5200 + i, color: CGColor(gray: 0.12, alpha: 1))
        }
    }
}

func edgeBar(height: Int, seed: Int) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        effectTextLine(ctx, x: 12, y: height / 2 - 5, chars: 18, seed: seed, color: CGColor(gray: 0.35, alpha: 1))
        ctx.setFillColor(CGColor(gray: 0.75, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: effectsWidth, height: 1))
    }
}

/// 窗口：上面 top 行是不动的工具栏，下面 bottom 行是不动的输入框，中间显示页面第 offset 行起的内容。
/// strip 列为窗口左侧之外的桌面（选区从屏幕边缘拖起，比窗口宽几点）；animated 时窗口第 100–219 行换成一块原地变化的动画
func edgeFrame(_ page: EffectRaster, offset: Int, top: EffectRaster, bottom: EffectRaster?,
                       strip: Int = 0, animated phase: Int? = nil) -> CGImage {
    var f = EffectRaster(width: effectsWidth, height: edgeWindow, background: CGColor(gray: 1, alpha: 1))
    let rb = effectsWidth * 4, below = bottom?.height ?? 0, rows = edgeWindow - top.height - below
    f.px.replaceSubrange(0..<(top.height * rb), with: top.px[0..<(top.height * rb)])
    // 触控板回弹时页面会被拉出页顶、页底，露出的部分是底色
    for r in 0..<rows where (0..<page.height).contains(offset + r) {
        let y = top.height + r
        f.px.replaceSubrange((y * rb)..<((y + 1) * rb), with: page.px[((offset + r) * rb)..<((offset + r + 1) * rb)])
    }
    if let bottom { f.px.replaceSubrange(((edgeWindow - below) * rb)..<(edgeWindow * rb), with: bottom.px[0..<(below * rb)]) }
    for y in 0..<edgeWindow {
        for x in 0..<effectsWidth {
            var gray: UInt8?
            if x < strip { gray = 40 }
            if let phase, (100..<220).contains(y), x >= 20, x < 300 { gray = (x / 12 + y / 10 + phase) % 2 == 0 ? 30 : 220 }
            if let gray { f.px.replaceSubrange((y * rb + x * 4)..<(y * rb + x * 4 + 3), with: [gray, gray, gray]) }
        }
    }
    return f.image()
}

/// 逐行比对输出与页面（从页面第 from 行起），跳过左侧 skip 列
private func edgeRows(_ image: CGImage?, equal page: EffectRaster, from: Int, skip: Int = 0) -> String? {
    guard let image else { return "没有输出" }
    let out = EffectRaster(image), rb = effectsWidth * 4
    guard from >= 0, from + out.height <= page.height else { return "高度 \(out.height) 超出页面" }
    let bad = (0..<out.height).filter {
        !out.px[($0 * rb + skip * 4)..<(($0 + 1) * rb)].sameBytes(as: page.px[((from + $0) * rb + skip * 4)..<((from + $0 + 1) * rb)])
    }
    return bad.isEmpty ? nil : "\(bad.count) 行与页面不一致（首 \(bad.first!)）"
}

/// 选区贴着窗口下沿，取景是整个窗口：顶部的页头随页面滚走、换成吸顶栏。第一步滚过整个选区，选区两次各拍到
/// 同一行按钮。页头那几行不跟着走，选区所在的一段仍须独立核准首步，不能让选区认下假重叠
private func testFirstFlingBelowChangingHeader() {
    let selection = 440..<520, jump = 200, repeatRows = 16, window = 560, header = 60
    var page = EffectRaster(width: effectsWidth, height: 1200, background: CGColor(gray: 1, alpha: 1))
    let rb = page.width * 4
    for y in 0..<page.height {
        for x in 0..<page.width {
            let i = y * rb + x * 4, ink = UInt8(truncatingIfNeeded: (x / 3 + y * 19) ^ (y * y >> 4))
            for c in i..<(i + 3) { page.px[c] = ink }
        }
    }
    let from = (selection.upperBound - repeatRows) * rb, to = (selection.lowerBound + jump) * rb
    page.px.replaceSubrange(to..<(to + repeatRows * rb), with: Array(page.px[from..<(from + repeatRows * rb)]))
    func frame(_ offset: Int) -> CGImage {
        var f = EffectRaster(width: effectsWidth, height: window, background: CGColor(gray: 1, alpha: 1))
        f.px.replaceSubrange(0..<(window * rb), with: page.px[(offset * rb)..<((offset + window) * rb)])
        for y in 0..<header {
            for x in 0..<effectsWidth {
                let ink = UInt8(truncatingIfNeeded: offset == 0 ? x / 5 + y * 7 : (x * 3) ^ (y * 11))
                for c in (y * rb + x * 4)..<(y * rb + x * 4 + 3) { f.px[c] = ink }
            }
        }
        return f.image()
    }
    for offsets in [[0, jump], [jump, 0]] {
        let s = ScrollContextStitcher(); s.setSelection(rows: selection)
        for o in offsets { _ = s.ingest(frame: frame(o)) }
        let out = s.finishAndRender()
        check(out?.height == jump + selection.count && edgeRows(out, equal: page, from: selection.lowerBound) == nil,
              "页头换成吸顶栏时首步仍由正文核准 \(offsets)：高 \(out?.height ?? -1)，\(edgeRows(out, equal: page, from: selection.lowerBound) ?? "逐行一致")")
    }
}

/// 选区上端压在不动的工具栏下，每步滚过半个选区以上，选区自己找到的位移要经整帧核准。工具栏那几行在整帧里不参与对齐，
/// 不能当成对不上，否则每一步都被否决
private func testLongStepsUnderToolbar(page: EffectRaster) {
    let toolbar = edgeBar(height: 50, seed: 63), selection = 10..<150, offsets = Array(stride(from: 0, through: 432, by: 72))
    let s = ScrollContextStitcher(); s.setSelection(rows: selection)
    for o in offsets { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    let out = s.finishAndRender(), bar = toolbar.height - selection.lowerBound
    let body = out.flatMap { $0.cropping(to: CGRect(x: 0, y: bar, width: $0.width, height: $0.height - bar)) }
    check(out?.height == selection.count + offsets.last! && edgeRows(body, equal: page, from: 0) == nil,
          "选区压着工具栏时长步照样接上：高 \(out?.height ?? -1)，\(edgeRows(body, equal: page, from: 0) ?? "逐行一致")")
}

/// 选区切在固定目录的字中间，不应牵连同一行中正在滚动的正文。
private func testSelectedPanelCrossesText() {
    let w = effectsWidth, h = 260, pw = 72
    // 目录文字带横向字形笔画（effectTextLine，行高约 9 行：y = 8..16, 27..35, ..., 141..149, 160..168）；
    // 选区 98..<164 正好把 y = 160..168 这一行目录文字拦腰截断
    let sel = 98..<164
    let page = EffectRaster(width: w, height: 780, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: 765, by: 18).enumerated() {
            effectTextLine(ctx, x: 89, y: y, chars: 13 + i % 7, seed: 1900 + i, color: CGColor(gray: 0.12, alpha: 1))
        }
    }
    let menu = EffectRaster(width: pw, height: h, background: CGColor(gray: 0.95, alpha: 1)) { ctx in
        for (i, y) in stride(from: 8, to: h - 10, by: 19).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 6, seed: 1400 + i, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    let s = ScrollContextStitcher(); s.setSelection(rows: sel)
    for offset in [0, 42, 86, 134, 188, 240] {
        var f = page.slice(offset, h)
        for y in 0..<h { f.px.replaceSubrange(f.i(0, y)..<f.i(pw, y), with: menu.px[(pw * y * 4)..<(pw * (y + 1) * 4)]) }
        _ = s.ingest(frame: f.image())
    }
    guard let img = s.finishAndRender(), img.height == 240 + sel.count else {
        check(false, "框选切到侧栏文字时应完整输出")
        return
    }
    check(edgeRows(img, equal: page, from: sel.lowerBound, skip: pw) == nil,
          "选区下沿切中目录条目时保留每一行正文")
}

/// 上下文因中途撤回或前 6 帧动效未能扩开时，后续窄选区跨半幅快甩遇到重复按钮仍须由整帧否决假重叠
private func testSettledNarrowStepStillVetoesFalseOverlap() {
    let selection = 96..<192, start = 28, jump = 116, fakeStep = 64, repeatRows = 32
    var page = EffectRaster(width: effectsWidth, height: 640, background: CGColor(gray: 1, alpha: 1))
    let rb = page.width * 4
    for y in 0..<page.height {
        for x in 0..<page.width {
            let i = y * rb + x * 4, ink = UInt8(truncatingIfNeeded: (x / 3 + y * 19) ^ (y * y >> 4))
            for c in i..<(i + 3) { page.px[c] = ink }
        }
    }
    // 真实滚到 start + jump 时，选区开头 32 行与上一帧选区末尾 32 行相同，诱发窄选区假位移 fakeStep = 64 (> 96/2)
    let from = (start + selection.upperBound - repeatRows) * rb
    let to = (start + jump + selection.lowerBound) * rb
    page.px.replaceSubrange(to..<(to + repeatRows * rb), with: Array(page.px[from..<(from + repeatRows * rb)]))

    // 路径 A：首步后按 ⌘Z 撤回（触发 settle 且 band == nil），再滚到 start 后快甩到 start + jump
    let afterUndo = ScrollContextStitcher(); afterUndo.setSelection(rows: selection)
    _ = afterUndo.ingest(frame: page.slice(0, edgeWindow).image())
    _ = afterUndo.ingest(frame: page.slice(start, edgeWindow).image())
    check(afterUndo.undoLastAppend() && afterUndo.contextRows == nil, "撤回首步后进入窄选区定型模式")
    _ = afterUndo.ingest(frame: page.slice(start, edgeWindow).image())
    let vetoedA = afterUndo.ingest(frame: page.slice(start + jump, edgeWindow).image())
    check(vetoedA == .mismatchLostOverlap && afterUndo.totalHeightPx == selection.count + start && fakeStep * 2 > selection.count,
          "撤回后窄选区遇到跨半幅假重叠仍须经整帧否决：实得 \(vetoedA)，高 \(afterUndo.totalHeightPx)")

    // 路径 B：前 6 帧框外有临时遮罩导致上下文未扩开就 settle，遮罩消失后第 8 帧快甩遇到重复行
    let afterSix = ScrollContextStitcher(); afterSix.setSelection(rows: selection)
    for (idx, pos) in [0, 4, 8, 12, 16, 20, start].enumerated() {
        var f = page.slice(pos, edgeWindow)
        if idx < 6 {
            for y in [0..<selection.lowerBound, selection.upperBound..<edgeWindow].joined() {
                for x in 0..<effectsWidth {
                    let v = UInt8((idx * 53 + x * 7 + y * 13) & 255)
                    f.set(x, y, v, 255 &- v, v / 2)
                }
            }
        }
        _ = afterSix.ingest(frame: f.image())
    }
    let expectedH = afterSix.totalHeightPx
    let vetoedB = afterSix.ingest(frame: page.slice(start + jump, edgeWindow).image())
    check(afterSix.contextRows == nil && vetoedB == .mismatchLostOverlap && afterSix.totalHeightPx == expectedH,
          "前 6 帧未定下上下文后，第 8 帧的窄选区假重叠仍须被整帧否决：实得 \(vetoedB)")

    // 按暂停提示回滚到原位。整帧已经否决的 64 行不能借失步补写重新混进导出图。
    for s in [afterUndo, afterSix] {
        let back = s.ingest(frame: page.slice(start, edgeWindow).image())
        let out = s.finishAndRender()
        check(back == .scrolledBackward && out?.height == selection.count + start && edgeRows(out, equal: page, from: selection.lowerBound) == nil,
              "回到锁定位置不能补写已否决的帧：\(back)，高 \(out?.height ?? -1)")
    }

    // 以 start 为首帧，撤回后不再送一次原位画面，下一帧直接快甩。连送两次也不能绕过核验。
    let direct = ScrollContextStitcher(); direct.setSelection(rows: selection)
    for pos in [start, start + 20] { _ = direct.ingest(frame: page.slice(pos, edgeWindow).image()) }
    check(direct.undoLastAppend() && direct.contextRows == nil, "窄选区撤回到首帧")
    for _ in 0..<2 {
        let step = direct.ingest(frame: page.slice(start + jump, edgeWindow).image())
        check(step == .mismatchLostOverlap && direct.totalHeightPx == selection.count, "撤回后立即快甩不能放行重复行：\(step)")
    }
    check(direct.ingest(frame: page.slice(start, edgeWindow).image()) == .scrolledBackward,
          "回到原位后应立即解除暂停，即使没有可补写的帧")
    _ = direct.ingest(frame: page.slice(start + 20, edgeWindow).image())
    // 第一次撤回已清掉全部整帧候选，再次撤回时没有整帧可借，仍须先等较小的位移。
    check(direct.undoLastAppend() && direct.ingest(frame: page.slice(start + jump, edgeWindow).image()) == .mismatchLostOverlap
          && direct.totalHeightPx == selection.count, "没有整帧参照时也不能仅凭重复行拼接大步")
    _ = direct.ingest(frame: page.slice(start + 20, edgeWindow).image())
    let resumed = direct.finishAndRender()
    check(resumed?.height == selection.count + 20 && edgeRows(resumed, equal: page, from: start + selection.lowerBound) == nil,
          "撤回后快甩被拒，回到有重叠的位置仍可接上")
}

/// 在已截范围内回看，继续拨轮却没有滚动（例如光标正好在另一栏上），不是回弹。
private func testNoTrimInsideCapturedPage() {
    let page = effectArticle(height: 1200)
    for atEnd in [true, false] {
        let s = ScrollContextStitcher()
        for o in [0, 65, 130, 195, 165] { _ = s.ingest(frame: page.slice(atEnd ? o : 195 - o, edgeWindow).image()) }
        check(s.totalHeightPx == 455, "回看应保留两端已截内容")
        let result = s.confirmEdge(atEnd: atEnd)
        let out = s.finishAndRender()
        check(result == .stale && out?.height == 455 && edgeRows(out, equal: page, from: 0) == nil,
              "停在已截范围内不能当成回弹，末端=\(atEnd)，\(result)，高 \(out?.height ?? -1)")
    }
}

/// 整窗回弹后，不仅要截去露出的底色，还要把停稳帧的固定栏放回输出边缘。
private func testFixedBarsAfterBounce() {
    let page = effectArticle(height: 700), top = edgeBar(height: 30, seed: 41), bottom = edgeBar(height: 40, seed: 42)
    let end = page.height - (edgeWindow - top.height - bottom.height)
    let steps = Array(stride(from: 0, to: end, by: 40)) + [end]
    for atEnd in [true, false] {
        let s = ScrollContextStitcher()
        for o in steps { _ = s.ingest(frame: edgeFrame(page, offset: atEnd ? o : end - o, top: top, bottom: bottom)) }
        var header = top, footer = bottom
        for pull in [24, 40, 16] {
            guard let mark = s.edgeMark(atEnd: atEnd) else { check(false, "整窗回弹前应能记下推动"); break }
            _ = s.ingest(frame: edgeFrame(page, offset: atEnd ? end + pull : -pull, top: header, bottom: footer))
            if atEnd { footer.fill(18, 12, 36, 5, UInt8(pull), 120, 220) }
            else { header.fill(18, 12, 36, 5, UInt8(pull), 120, 220) }
            _ = s.ingest(frame: edgeFrame(page, offset: atEnd ? end : 0, top: header, bottom: footer))
            let first = s.checkEdge(mark), second = s.checkEdge(mark)
            let preview = s.renderPreview(crossPx: effectsWidth, longPx: 1000)
            check(first == .waiting && second == .reached(new: true)
                  && preview.map { EffectRaster($0.image).px } == header.px + page.px + footer.px,
                  "反复回弹应按本次停稳画面截齐，末端=\(atEnd)，拉出 \(pull)，\(first) / \(second)，高 \(s.totalHeightPx)")
        }
        let expected = header.px + page.px + footer.px
        let output = s.finishAndRender()
        check(output.map { EffectRaster($0).px } == expected,
              "回弹后预览和导出应保留停稳时的完整固定栏与正文，末端=\(atEnd)，高 \(output?.height ?? -1)")
    }
}

/// 触控板曾拉出的底色不属于页面。随后加载的内容即使比那一截短，也必须按真实的边缘续接。
private func testGrowthAfterBounce() {
    let page = effectArticle(height: 700), extra = effectArticle().slice(34, 24)
    let end = page.height - edgeWindow, rb = page.width * 4
    for atEnd in [true, false] {
        let s = ScrollContextStitcher(), sign = atEnd ? 1 : -1, edge = atEnd ? end : 0
        for y in stride(from: end - edge, through: edge, by: sign * 40) {
            _ = s.ingest(frame: page.slice(y, edgeWindow).image())
        }
        guard let mark = s.edgeMark(atEnd: atEnd) else { check(false, "回弹前应能记下推动"); continue }
        var padded = EffectRaster(width: page.width, height: page.height + 40, background: CGColor(gray: 1, alpha: 1))
        let start = atEnd ? 0 : 40 * rb
        padded.px.replaceSubrange(start..<(start + page.px.count), with: page.px)
        // 连续小步可以超过撤回容量，不能靠逐次撤回消除回弹。
        for pull in stride(from: 2, through: 40, by: 2) {
            _ = s.ingest(frame: padded.slice(start / rb + edge + sign * pull, edgeWindow).image())
        }
        _ = s.ingest(frame: page.slice(edge, edgeWindow).image())
        check(s.checkEdge(mark) == .waiting && s.checkEdge(mark) == .reached(new: true)
              && s.totalHeightPx == page.height, "多步回弹后应恢复真实页边，末端=\(atEnd)")
        let expected = atEnd ? page.px + extra.px : extra.px + page.px
        var frame = page.slice(edge, edgeWindow)
        frame.px = Array(atEnd ? expected.suffix(edgeWindow * rb) : expected.prefix(edgeWindow * rb))
        let step = s.ingest(frame: frame.image())
        let preview = s.renderPreview(crossPx: page.width, longPx: 1000)
        check(step == .appended(addedPx: extra.height, totalHeightPx: page.height + extra.height)
              && preview.map { EffectRaster($0.image).px } == expected, "回弹后新正文应立即接上，末端=\(atEnd)，\(step)")
        check(s.undoLastAppend() && s.totalHeightPx == page.height, "撤回新正文不能恢复回弹底色")
        _ = s.ingest(frame: frame.image())
        _ = s.confirmEdge(atEnd: atEnd)
        check(s.finishAndRender().map { EffectRaster($0).px } == expected, "回弹后新增正文导出应逐像素一致，末端=\(atEnd)")
    }
}

private func testFirstEdgeAfterIdle() {
    let page = effectArticle(height: 700), first = page.slice(0, edgeWindow).image(), selection = 96..<192
    for idle in [first, effectArticle().slice(400, edgeWindow).image()] {
        let s = ScrollContextStitcher(); s.setSelection(rows: selection)
        _ = s.ingest(frame: first)
        _ = s.ingest(frame: idle, userScrolling: false)
        guard let mark = s.edgeMark(atEnd: false) else { check(false, "首次向上推应能记下页顶"); continue }
        _ = s.ingest(frame: first)
        check(s.checkEdge(mark) == .waiting && s.checkEdge(mark) == .reached(new: true), "闲置候选未被采用时，原页顶标记仍然有效")
        for y in stride(from: 40, through: page.height - edgeWindow, by: 40) { _ = s.ingest(frame: page.slice(y, edgeWindow).image()) }
        _ = s.confirmEdge(atEnd: true)
        let band = s.contextRows ?? selection, out = s.finishAndRender()
        check(band.lowerBound < selection.lowerBound && out?.height == page.height - edgeWindow + band.count
              && edgeRows(out, equal: page, from: band.lowerBound) == nil, "闲置后首次触顶，矮选区仍应补上顶部正文，实际高 \(out?.height ?? -1)")
    }

    let s = ScrollContextStitcher(); s.setSelection(rows: selection)
    _ = s.ingest(frame: first)
    _ = s.confirmEdge(atEnd: false)
    _ = s.ingest(frame: first, userScrolling: false)
    for y in [40, 80, 120] {
        let step = s.ingest(frame: page.slice(y, edgeWindow).image())
        if case .appended(_, let total) = step {
            check(total == s.totalHeightPx, "重拼后上报的总长须包含已确认的页顶")
        }
    }
    check(s.edgeRows.top > 0, "确认页顶后闲置，画面没变时直接滚动仍保留页顶")

    s.reset(axis: .vertical)
    _ = s.ingest(frame: first)
    _ = s.ingest(frame: page.slice(0, edgeWindow + 8).image(), userScrolling: false)
    let resized = s.ingest(frame: page.slice(40, edgeWindow + 8).image())
    check(resized == .mismatchLostOverlap && s.totalHeightPx == selection.count,
          "闲置时流的尺寸变化不能绕过原始取景校验")
}

/// 从页面中段向任一端滚，弹窗消失时，固定栏里的光标可能已经变样。
/// 不要求操作另一个方向，也不把弹窗作为条带补写。
private func testResumeWithoutReversing() {
    let page = effectArticle(), top = edgeBar(height: 30, seed: 31), bottom = edgeBar(height: 40, seed: 32)
    let start = 260, body = edgeWindow - top.height - bottom.height
    for direction in [-1, 1] {
        let s = ScrollContextStitcher()
        func send(_ distance: Int, cursor: Bool = false) -> ScrollStitchStepResult {
            var header = top, footer = bottom
            if cursor {
                header.fill(20, 6, 4, 16, 20, 20, 20)
                footer.fill(72, 9, 4, 16, 20, 20, 20)
            }
            return s.ingest(frame: edgeFrame(page, offset: start + direction * distance, top: header, bottom: footer))
        }
        for d in [0, 40, 80] { _ = send(d) }
        let covered = EffectRaster(width: page.width, height: edgeWindow, background: CGColor(gray: 0.2, alpha: 1))
        check(s.ingest(frame: covered.image()).lostOverlap && s.totalHeightPx == edgeWindow + 80,
              "遮挡时保留已确认的正文，方向 \(direction)")
        let resumed = send(80, cursor: true)
        let preview = s.renderPreview(crossPx: page.width, longPx: 800)
        check(resumed == .scrolledBackward && preview?.viewStartPx == (direction < 0 ? 0 : 80),
              "正文原位重现时无需反向滚动即可自动定位，方向 \(direction)，实际 \(resumed)")
        for d in [120, 160, 200] { _ = send(d) }
        let actual = s.finishAndRender().map(EffectRaster.init)
        let expected = page.slice(start + min(0, 200 * direction), body + 200)
        check(actual?.height == edgeWindow + 200 && actual?.slice(top.height, expected.height).px == expected.px,
              "向同一方向继续滚动，导出正文须逐像素连续，方向 \(direction)")
    }
}

/// 定位带与页端取景分开核对。统一成竖直坐标后，向左和向上、向右和向下须给出相同的原像素。
private func testWindowEdges() {
    let page = edgePage(height: 1200), w = page.width, h = 800
    for axis in ScrollStitchAxis.allCases {
        func orient(_ rect: CGRect) -> CGRect {
            axis == .vertical ? rect : CGRect(x: rect.minY, y: rect.minX, width: rect.height, height: rect.width)
        }
        func turn(_ img: CGImage) -> CGImage {
            axis == .vertical ? img : ImageTransform.rotateCounterClockwise90(img)!
        }
        for rows in [340..<460, 72..<192, 168..<632] {
            let plan = ScrollCapturePlan(selection: orient(CGRect(x: 0, y: rows.lowerBound, width: w, height: rows.count)),
                                         within: orient(CGRect(x: 0, y: 0, width: w, height: h)), scale: 1, axis: axis)
            check(plan.selection == rows && plan.length == h, "页端取景应保留窗口边界和原选区")
            for end in [true, false] {
                let s = ScrollContextStitcher(capture: plan)
                check(s.viewportLengthPx == rows.count, "自动起步只能使用选区长度 \(axis) \(rows)")
                for pos in stride(from: 0, through: 400, by: 80) {
                    _ = s.ingest(frame: turn(page.slice(end ? pos : 400 - pos, h).image()))
                }
                let middle = 400 + rows.count
                check(s.viewportLengthPx == (s.contextRows ?? rows).count, "自动续滚按已核准的正文调速 \(axis) \(rows)")
                check(s.totalHeightPx == middle, "中途只留选区 \(axis) \(rows)")
                let first = end ? rows.lowerBound : 0, last = 400 + (end ? h : rows.upperBound)
                let expected = turn(page.slice(first, last - first).image())
                check(s.confirmEdge(atEnd: end) == .reached(new: true) && s.totalHeightPx == last - first,
                      "第一个到达的页端应补到窗口边缘 \(axis) \(end) \(rows) 高 \(s.totalHeightPx)")
                let preview = s.renderPreview(crossPx: w, longPx: page.height)
                check(equalPixels(preview?.image, expected), "页端预览只能用原图 \(axis) \(end) \(rows)")
                check(equalPixels(s.finishAndRender(), expected), "页端导出无漏行、重复和错行 \(axis) \(end) \(rows)")
            }
        }
    }
    let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: 340, width: w, height: 120),
                                 within: CGRect(x: 0, y: 0, width: w, height: h), scale: 1)
    for end in [false, true] {
        let s = ScrollContextStitcher(capture: plan)
        _ = s.ingest(frame: page.slice(end ? 400 : 0, h).image())
        s.confirmEdge(atEnd: end)
        check(s.totalHeightPx == 120, "只有首帧时不能猜测框外区域")
        for pos in stride(from: 80, through: 400, by: 80) {
            _ = s.ingest(frame: page.slice(end ? 400 - pos : pos, h).image())
        }
        s.confirmEdge(atEnd: !end)
        check(equalPixels(s.finishAndRender(), page.image()), "先向外推确认起点，再滚向另一端，首屏同样需要补全 \(end)")
    }
    for undo in [false, true] {
        let s = ScrollContextStitcher(capture: plan)
        for pos in [240, 160, 80, 0] { _ = s.ingest(frame: page.slice(pos, h).image()) }
        s.confirmEdge(atEnd: false)
        for pos in [80, 160, 240, 320, 400] { _ = s.ingest(frame: page.slice(pos, h).image()) }
        s.confirmEdge(atEnd: true)
        check(s.edgeRows == (340, 340) && s.prependedLengthPx == 240, "折返后两端补齐，正文坐标应不受影响")
        if undo {
            check(s.undoLastAppend() && s.edgeRows == (340, 0), "撤回一端后丢弃对应的额外取景")
        }
        let count = undo ? 780 : page.height
        check(equalPixels(s.finishAndRender(), page.slice(0, count).image()), "上滚触顶、折返到底后，全文只出现一次")
    }
    let resize = ScrollContextStitcher(capture: plan)
    _ = resize.ingest(frame: page.slice(0, h).image())
    let rejected = resize.ingest(frame: page.slice(80, h + 1).image())
    check(rejected.lostOverlap && resize.positionPx == nil && resize.totalHeightPx == 120,
          "常规定位带尺寸相同也不能接受采集窗口变高的帧")
    let resumed = resize.ingest(frame: page.slice(80, h).image())
    check(!resumed.lostOverlap && resize.positionPx == 80, "采集窗口恢复后重新定位")
    let isolated = ScrollCapturePlan(selection: CGRect(x: 0, y: 340, width: w, height: 120),
                                     within: CGRect(x: 30, y: 0, width: w, height: h), scale: 2)
    check(isolated.selection == 0..<240 && isolated.length == 240, "明显跨窗的选区不得扩大取景")
    for fixed in [true, false] {
        let s = ScrollContextStitcher(capture: plan)
        for pos in stride(from: 0, through: 400, by: 80) {
            var view = page.slice(pos, h)
            let separate = page.slice(fixed ? 0 : 500 - pos / 2, 60)
            view.px.replaceSubrange((740 * w * 4)..<(h * w * 4), with: separate.px)
            _ = s.ingest(frame: view.image())
        }
        s.confirmEdge(atEnd: true)
        let output = s.finishAndRender()
        check((780...800).contains(output?.height ?? 0) && edgeRows(output, equal: page, from: 340) == nil,
              "同窗固定输入框或独立滚动区不能入图 \(fixed)，高 \(output?.height ?? -1)")
    }
}

/// 选到滚动面板的中间。面板外是另一种底色，边界处最后一行仍是有内容的原图。
private func testInsetViewportEdges() {
    let w = effectsWidth, h = 800, body = 540, start = 100
    var page = edgePage(height: body + 400)
    for y in 0..<page.height {
        for x in stride(from: 54, to: 94, by: 4) where y & (1 << ((x - 54) / 4)) != 0 {
            page.fill(x, y, 4, 1, 16, 65, 90)
        }
    }
    for axis in ScrollStitchAxis.allCases {
        func rect(_ y: Int, _ height: Int) -> CGRect {
            axis == .vertical ? CGRect(x: 0, y: y, width: w, height: height)
                              : CGRect(x: y, y: 0, width: height, height: w)
        }
        func turn(_ image: CGImage) -> CGImage {
            axis == .vertical ? image : ImageTransform.rotateCounterClockwise90(image)!
        }
        let plan = ScrollCapturePlan(selection: rect(300, 140), within: rect(0, h), scale: 1, axis: axis)
        for end in [true, false] {
            for step in [12, 47, 80] {
                let s = ScrollContextStitcher(capture: plan)
                for offset in [0, 40, 80, 160, 240, 320, 400 - step, 400] {
                    var frame = EffectRaster(width: w, height: h, background: CGColor(gray: 0.9, alpha: 1))
                    frame.px.replaceSubrange((start * w * 4)..<((start + body) * w * 4),
                                             with: page.slice(end ? offset : 400 - offset, body).px)
                    _ = s.ingest(frame: turn(frame.image()))
                }
                s.confirmEdge(atEnd: end)
                let expected = turn(page.slice(end ? 200 : 0, 740).image())
                let size = s.totalHeightPx
                check(equalPixels(s.finishAndRender(), expected),
                      "滚动面板应保留首末行并排除外部底色 \(axis) 末端 \(end) 步长 \(step)，高 \(size)")
            }
        }
    }
}

/// 视口下方可能是浏览器的同色空区。最后几行正文在选区里，不能凭它们把整片留白收入图中。
private func testPlainAreaOutsidePage() {
    let w = 320, h = 640, body = 520, end = 490
    var page = edgePage(height: body + end)
    page.fill(0, 0, w, 28, 255, 255, 255)
    page.fill(0, page.height - 28, w, 28, 255, 255, 255)
    for down in [true, false] {
        let top = down ? 0 : h - body
        for lastRow in [0, 1, 8] {
            let y = down ? top : top + lastRow
            let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: y, width: w, height: body - lastRow),
                                         within: CGRect(x: 0, y: 0, width: w, height: h), scale: 1)
            let s = ScrollContextStitcher(capture: plan)
            for offset in [0, 90, 194, 315, 440, 478, end] {
                let background = CGColor(gray: lastRow == 0 ? 1 : 0.4, alpha: 1)
                var v = EffectRaster(width: w, height: h, background: background)
                let first = top * w * 4
                v.px[first..<(first + body * w * 4)] = page.slice(down ? offset : end - offset, body).px[...]
                _ = s.ingest(frame: v.image())
            }
            s.confirmEdge(atEnd: down)
            check(equalPixels(s.finishAndRender(), page.image()),
                  "框外同色空区不能补入页端，紧邻异色边界的最后一行须保留，向下 \(down) 末行 \(lastRow)")
        }
    }
}

/// 没有系统滚轮事件时，键盘、拖动和应用内部的惯性也可能先拉出页端再退回。
/// 只有滑块确实向这一端移动、到头后原位不动，且退出的是底色，才可回收这次过冲。
private func testVisualRebound() {
    let h = edgeWindow, w = effectsWidth, end = 540
    let page = edgePage(height: h + end)
    for down in [true, false] {
        for scale in [1, 2] {
            func frame(_ offset: Int, inset: Int, ink: Int? = nil) -> CGImage {
                var f = EffectRaster(width: w, height: h, background: CGColor(gray: 1, alpha: 1))
                for y in 0..<h {
                    let src = y + (down ? offset : end - offset)
                    if (0..<page.height).contains(src) {
                        let i = page.i(0, src), j = f.i(0, y)
                        f.px[j..<(j + 4 * w)] = page.px[i..<(i + 4 * w)]
                    }
                }
                if let ink { f.fill(ink, down ? h - 3 : 2, ink == 0 ? w : 3, 1, 38, 48, 53) }
                let thumb = 74, top = inset + 3 * scale
                f.fill(w - 15 * scale, 0, 15 * scale, h, 44, 44, 44)
                f.fill(w - 11 * scale, down ? h - top - thumb : top, 8 * scale, thumb, 108, 108, 108)
                return f.image()
            }
            func start(_ extra: Int, inset: Int = 0, ink: Int? = nil, fixed: Bool = false) -> ScrollContextStitcher {
                let s = ScrollContextStitcher()
                for p in stride(from: 0, through: 480, by: 80) {
                    _ = s.ingest(frame: frame(p, inset: fixed ? 0 : (end - p) * 74 / h))
                }
                _ = s.ingest(frame: frame(end + extra, inset: inset, ink: ink))
                return s
            }
            for extra in [2, 12] {
                let s = start(extra)
                _ = s.ingest(frame: frame(end, inset: 0))
                let confirmed = s.confirmEdge(atEnd: down)
                check(confirmed == .reached(new: true) && s.totalHeightPx == page.height,
                      "可见滑块已到头时收回无滚轮标记的回弹，末端 \(down)，倍数 \(scale)，过冲 \(extra)，\(confirmed)")
                let out = s.finishAndRender().map(EffectRaster.init)
                check(out?.height == page.height && (0..<page.height).allSatisfy { y in
                    let i = page.i(0, y), j = page.i(w - 32, y)
                    return out?.px[i..<j].sameBytes(as: page.px[i..<j]) == true
                }, "按停稳帧重接后须保留全部正文像素")
            }
            // 左边几列的细字、滑块旁的刻度和横贯页面的分隔线也都可能是仅存的正文。
            let strokes: [Int?] = [nil, w / 2, nil, nil, 6, w - scale * 16 - 4, 0]
            for (mode, ink) in strokes.enumerated() {
                let s = start(12, inset: mode == 0 ? 9 : 0, ink: ink, fixed: mode == 2)
                _ = s.ingest(frame: frame(end, inset: mode == 3 ? 5 : (mode == 0 ? 9 : 0)))
                check(s.confirmEdge(atEnd: down) == .stale && s.totalHeightPx == page.height + 12,
                      "滑块未到头、末尾有笔画、静止边框或真实折返都不应裁图，模式 \(mode)")
            }
        }
    }
}

func testScrollContextEdges() {
    testVisualRebound()
    testPlainAreaOutsidePage()
    testInsetViewportEdges()
    testWindowEdges()
    testScrollPageBreaks()
    testResumeWithoutReversing()
    testFixedBarsAfterBounce()
    testGrowthAfterBounce()
    testFirstEdgeAfterIdle()
    testNoTrimInsideCapturedPage()
    testSelectedPanelCrossesText()
    testSettledNarrowStepStillVetoesFalseOverlap()
    testFirstFlingBelowChangingHeader()
    let page = edgePage(height: 700), toolbar = edgeBar(height: 30, seed: 61), input = edgeBar(height: 40, seed: 62)
    testLongStepsUnderToolbar(page: page)
    let down = Array(stride(from: 0, through: 440, by: 40)) + [470]
    func session(_ rows: Range<Int>, _ offsets: [Int], bottom: EffectRaster? = nil, strip: Int = 0) -> ScrollContextStitcher {
        let s = ScrollContextStitcher(); s.setSelection(rows: rows)
        for o in offsets { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: bottom, strip: strip)) }
        return s
    }

    // 选区贴着工具栏下沿，从页顶滚到页底再往下滚。上下文边上核对不了的空白行不算（这一页最后一行是空白）
    var s = session(30..<90, down + [470])
    check(s.edgeMark(atEnd: false) == nil, "画面不在长图开头时不记开头一端")
    let band = s.contextRows ?? 0..<0
    check(band.lowerBound == 30 && band.upperBound >= 256 && s.confirmEdge(atEnd: true) == .reached(new: true),
          "滚到页底时认出下端，上下文不含工具栏：\(band)")
    check(s.confirmEdge(atEnd: true) == .reached(new: false), "同一端再推一次不算新认定，不重复记日志")
    let pageEnd = 470 + band.upperBound - 30
    let preview = s.renderPreview(crossPx: 160, longPx: 800)
    check(preview?.totalLengthPx == pageEnd && preview?.viewLengthPx == 60 && preview?.viewStartPx == 470,
          "预览同样补上框外的行，定位框仍是选区")
    let full = s.finishAndRender()
    check(full?.height == pageEnd && edgeRows(full, equal: page, from: 0) == nil,
          "只框一条也截全整页：高 \(full?.height ?? -1)，应为 \(pageEnd)，\(edgeRows(full, equal: page, from: 0) ?? "逐行一致")")

    // 选区从屏幕边缘拖起，左边几列是窗口外原地不动的桌面：照样认出上下文
    s = session(30..<90, down + [470], strip: 7)
    let stripBand = s.contextRows ?? 0..<0, stripped = s.confirmEdge(atEnd: true) == .reached(new: true) ? s.finishAndRender() : nil
    check(stripBand.lowerBound == 30 && stripBand.upperBound >= band.upperBound && stripped?.height == 470 + stripBand.upperBound - 30
          && edgeRows(stripped, equal: page, from: 0, skip: 8) == nil,
          "左侧有桌面竖条时上下文 \(stripBand)、高 \(stripped?.height ?? -1)，\(edgeRows(stripped, equal: page, from: 0, skip: 8) ?? "逐行一致")")

    // 没往外滚就结束：仍按选区裁剪
    s = session(30..<90, down)
    let cropped = s.finishAndRender()
    check(cropped?.height == 530 && edgeRows(cropped, equal: page, from: 0) == nil, "没到头时按选区裁剪，高 \(cropped?.height ?? -1)")

    // 聊天窗口：底部输入框原地不动，补到它上沿为止
    s = session(30..<90, Array(stride(from: 0, through: 480, by: 40)) + [510], bottom: input)
    s.confirmEdge(atEnd: true)
    let chatBand = s.contextRows ?? 0..<0, chat = s.finishAndRender()
    check(chatBand.upperBound <= 220 && chatBand.upperBound >= 214 && chat?.height == 510 + chatBand.upperBound - 30
          && edgeRows(chat, equal: page, from: 0) == nil,
          "输入框不补进长图：上下文 \(chatBand)，高 \(chat?.height ?? -1)，\(edgeRows(chat, equal: page, from: 0) ?? "逐行一致")")

    // 选区在窗口中部，从页底往上滚到页顶：开头一端补上选区上方随正文移动的行，末尾一端没到头不补
    s = session(100..<160, down.reversed())
    check(s.edgeMark(atEnd: true) == nil, "画面不在长图末尾附近时不记末尾一端")
    s.confirmEdge(atEnd: false)
    let headBand = s.contextRows ?? 0..<0, head = s.finishAndRender(), headStart = headBand.lowerBound - 30
    check(headBand.lowerBound <= 34 && head?.height == 470 + 130 - headStart && edgeRows(head, equal: page, from: headStart) == nil,
          "滚到页顶时补上选区上方的行：上下文 \(headBand)，高 \(head?.height ?? -1)，\(edgeRows(head, equal: page, from: headStart) ?? "逐行一致")")

    // 页面加载出更多内容后又接上了：这一端回到按选区裁剪，之前记下的推动作废；撤回也清掉这一端
    s = session(30..<90, Array(down.prefix(6)))
    s.confirmEdge(atEnd: true)
    let stale = s.edgeMark(atEnd: true)
    for o in down.dropFirst(6) { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    check(stale.map { s.checkEdge($0) == .stale } ?? false, "这一端又变长后，之前记下的推动不能再认定到头")
    check(s.totalHeightPx == 530, "接上新内容后按选区裁剪，高 \(s.totalHeightPx)")
    s.confirmEdge(atEnd: true)
    check(s.totalHeightPx == pageEnd && s.undoLastAppend() && s.totalHeightPx < 530, "撤回后不再保留框外的行")

    // 撤回一端的扩展，另一端认定的页顶照旧保留
    s = session(100..<160, [200, 160, 120, 80, 40, 0])
    s.confirmEdge(atEnd: false)
    for o in down.dropFirst() { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
    s.confirmEdge(atEnd: true)
    let both = s.edgeRows
    check(both.top > 0 && both.bottom > 0 && s.undoLastAppend() && s.edgeRows.top == both.top && s.edgeRows.bottom == 0,
          "撤回末尾一段只清末尾：撤回前 \(both)，撤回后 \(s.edgeRows)")

    // 触控板回弹：推到页底后页面被拉出 32 行再弹回。按弹回后的画面截齐，露出的底色不进长图
    for start in [470, 440] {
        s = session(30..<90, Array(down.prefix(while: { $0 <= start })))
        let mark = s.edgeMark(atEnd: true)
        var checks: [ScrollContextStitcher.EdgeCheck] = []
        // 从 440 起步时，出去的途中没有正好采到 470，须从 440 补到停稳的位置。
        for o in [478, 490, 502] { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
        if let mark { checks.append(s.checkEdge(mark)) }
        for o in [496, 484, 474, 470, 470] { _ = s.ingest(frame: edgeFrame(page, offset: o, top: toolbar, bottom: nil)) }
        if let mark { checks += [s.checkEdge(mark), s.checkEdge(mark)] }
        let bounced = s.finishAndRender()
        check(checks == [.waiting, .waiting, .reached(new: true)] && bounced?.height == pageEnd && edgeRows(bounced, equal: page, from: 0) == nil,
              "从 \(start) 推到页底回弹：\(checks)，高 \(bounced?.height ?? -1)，应为 \(pageEnd)")
    }

    // 页面停在页底，画面中部却在原地播放动画（滚动驱动的动效）：不算到头
    s = session(30..<90, down)
    if let mark = s.edgeMark(atEnd: true) {
        for phase in 0..<4 { _ = s.ingest(frame: edgeFrame(page, offset: 470, top: toolbar, bottom: nil, animated: phase)) }
        let first = s.checkEdge(mark), second = s.checkEdge(mark)
        check(first != .reached(new: true) && second != .reached(new: true) && s.totalHeightPx == 530,
              "原地动画不算到头：\(first)、\(second)，高 \(s.totalHeightPx)")
    } else { check(false, "页底应能记下推动") }
}
