import CoreGraphics
import Foundation
import MSnipCore

func testAnnotationEditingUpgrades() {
    let style = AnnotationStyle()

    // 1) 选中态内部拖动与 Document.hitMoveIndex 层级优先级
    let rectAnn = Annotation(payload: .rect(CGRect(x: 20, y: 30, width: 100, height: 60)), style: style)
    check(!rectAnn.hitMoveTarget(at: CGPoint(x: 70, y: 60), isSelected: false), "未选中空心矩形内部空白不应命中移动")
    check(rectAnn.hitMoveTarget(at: CGPoint(x: 70, y: 60), isSelected: true), "已选中空心矩形内部任意位置应可直接拖动")

    let topMosaic = Annotation(payload: .mosaic(CGRect(x: 0, y: 0, width: 200, height: 200)), style: style)
    var doc = AnnotationDocument()
    doc.append(rectAnn)
    doc.append(topMosaic)
    check(
        doc.hitMoveIndex(at: CGPoint(x: 20, y: 60), selectedIndex: nil, activeTool: .rect, commandHeld: false) == 0,
        "矩形工具下顶层未选中马赛克不应挡住下方红框的直拖命中"
    )
    check(
        doc.hitMoveIndex(at: CGPoint(x: 70, y: 60), selectedIndex: 0, activeTool: .rect, commandHeld: false) == 0,
        "已选中矩形内部应优先于上层重叠未选中对象命中移动"
    )

    let penAnn = Annotation(payload: .pen(points: [CGPoint(x: 10, y: 10), CGPoint(x: 110, y: 60)]), style: style)
    check(penAnn.canDirectlyGrab(activeTool: .rect, isSelected: false, commandHeld: false), "非画笔涂鸦工具下点击未选中笔迹应可直接拖动")
    check(!penAnn.canDirectlyGrab(activeTool: .pen, isSelected: false, commandHeld: false), "画笔工具连续涂鸦时不应抢占未选中笔迹")

    // 2) 小框与步骤序号中心移动保护区
    let smallRect = Annotation(payload: .rect(CGRect(x: 10, y: 10, width: 16, height: 16)), style: style)
    check(smallRect.hitEditableHandle(at: CGPoint(x: 18, y: 18), radius: 10.0) == nil, "小矩形中心区域应留给移动，不被 4 个角柄压死")
    check(smallRect.hitEditableHandle(at: CGPoint(x: 9, y: 9), radius: 10.0) == .topLeft, "小矩形外侧角点应仍可轻松命中缩放柄")

    var minStepStyle = AnnotationStyle()
    minStepStyle.lineWidth = 1.0 // stepBadgeRadius = 12.0
    let smallStep = Annotation(payload: .step(center: CGPoint(x: 50, y: 50), tail: nil, number: 1), style: minStepStyle)
    check(smallStep.editableHandles().count == 1 && smallStep.editableHandles()[0].handle == .stepRadius, "无尾针步骤序号应暴露单个圆周缩放柄")
    check(smallStep.selectionOutlineRect == nil, "步骤序号选中态应画圆环而非外接矩形框")
    check(smallStep.hitEditableHandle(at: CGPoint(x: 50, y: 50), radius: 10.0) == nil, "步骤序号圆心应专留给移动")
    check(smallStep.hitEditableHandle(at: CGPoint(x: 53, y: 53), radius: 10.0) == nil, "步骤序号内圈 60% 内应仍用于移动")
    let stepHandlePt = smallStep.editableHandles()[0].point
    check(smallStep.hitEditableHandle(at: stepHandlePt, radius: 10.0) == .stepRadius, "步骤序号圆周缩放柄应精准命中")

    // 3) 选中框四条边直接拖拽缩放（无需瞄准中点圆点）
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 45, y: 30), radius: 10.0) == .top, "矩形顶边任意非角点位置应命中 .top")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 45, y: 90), radius: 10.0) == .bottom, "矩形底边任意非角点位置应命中 .bottom")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 20, y: 48), radius: 10.0) == .left, "矩形左边任意非角点位置应命中 .left")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 120, y: 48), radius: 10.0) == .right, "矩形右边任意非角点位置应命中 .right")

    // 4) 单边控制柄拖过对边自然翻转
    if case .rect(let flippedTop) = Annotation.resizedPayload(from: rectAnn.payload, handle: .top, to: CGPoint(x: 70, y: 130), shift: false) {
        check(abs(flippedTop.minY - 90) < 0.01 && abs(flippedTop.maxY - 130) < 0.01 && abs(flippedTop.width - 100) < 0.01, "顶边拖过底边应自然翻转而非卡死")
    } else {
        check(false, "顶边翻转后应仍为矩形")
    }
    if case .rect(let flippedBottom) = Annotation.resizedPayload(from: rectAnn.payload, handle: .bottom, to: CGPoint(x: 70, y: 10), shift: false) {
        check(abs(flippedBottom.minY - 10) < 0.01 && abs(flippedBottom.maxY - 30) < 0.01, "底边拖过顶边应自然翻转")
    } else {
        check(false, "底边翻转后应仍为矩形")
    }
    if case .rect(let flippedLeft) = Annotation.resizedPayload(from: rectAnn.payload, handle: .left, to: CGPoint(x: 160, y: 60), shift: false) {
        check(abs(flippedLeft.minX - 120) < 0.01 && abs(flippedLeft.maxX - 160) < 0.01 && abs(flippedLeft.height - 60) < 0.01, "左边拖过右边应自然翻转")
    } else {
        check(false, "左边翻转后应仍为矩形")
    }
    if case .rect(let flippedRight) = Annotation.resizedPayload(from: rectAnn.payload, handle: .right, to: CGPoint(x: 0, y: 60), shift: false) {
        check(abs(flippedRight.minX - 0) < 0.01 && abs(flippedRight.maxX - 20) < 0.01, "右边拖过左边应自然翻转")
    } else {
        check(false, "右边翻转后应仍为矩形")
    }

    // 5) 步骤序号半径缩放与带尾针柄分离
    let tailedStep = Annotation(payload: .step(center: CGPoint(x: 50, y: 50), tail: CGPoint(x: 90, y: 50), number: 2), style: style)
    let tailedHandles = tailedStep.editableHandles()
    check(tailedHandles.count == 2, "带尾针步骤序号应同时暴露尾针柄与半径缩放柄")
    if let tailH = tailedHandles.first(where: { $0.handle == .stepTail }),
       let radH = tailedHandles.first(where: { $0.handle == .stepRadius }) {
        check(hypot(tailH.point.x - radH.point.x, tailH.point.y - radH.point.y) > 40, "半径柄应落在尾针反侧，不与尾针重叠")
    } else {
        check(false, "带尾针步骤序号应包含 .stepTail 与 .stepRadius")
    }
    let grownStep = Annotation.resizedAnnotation(from: smallStep, handle: .stepRadius, to: CGPoint(x: 78, y: 50))
    check(grownStep.style.lineWidth > smallStep.style.lineWidth && grownStep.style.stepBadgeRadius > 24.0, "向外拖步骤半径柄应同步放大徽章与线宽")
    let shrunkStep = Annotation.resizedAnnotation(from: grownStep, handle: .stepRadius, to: CGPoint(x: 54, y: 50))
    check(shrunkStep.style.lineWidth == 1.0 && shrunkStep.style.stepBadgeRadius == 12.0, "向内拖步骤半径柄应平滑缩回最小尺寸")

    // 6) 文字标注平滑缩放（纯竖拉响应均衡 + 对角 2x 精确翻倍 + 上下限保护）
    var txtStyle = AnnotationStyle()
    txtStyle.fontSize = 20
    let wideText = Annotation(payload: .text(origin: CGPoint(x: 50, y: 60), content: "Long Sample Text", measuredSize: CGSize(width: 160, height: 28)), style: txtStyle)
    let vertPulled = Annotation.resizedAnnotation(
        from: wideText,
        handle: .bottomRight,
        to: CGPoint(x: 210, y: 116),
        measureText: { _, font, _ in CGSize(width: font * 8.0, height: font * 1.4) }
    )
    check(abs(vertPulled.style.fontSize - 30.0) < 0.5, "宽文字纯竖向拉高 2 倍时应按均值平滑增至约 30pt，实际: \(vertPulled.style.fontSize)")
    let diag2x = Annotation.resizedAnnotation(
        from: wideText,
        handle: .bottomRight,
        to: CGPoint(x: 370, y: 116),
        measureText: { _, font, _ in CGSize(width: font * 8.0, height: font * 1.4) }
    )
    check(abs(diag2x.style.fontSize - 40.0) < 0.5, "宽文字对角拉大 2 倍应精确翻倍至 40pt，实际: \(diag2x.style.fontSize)")
    let tinyText = Annotation.resizedAnnotation(from: wideText, handle: .bottomRight, to: CGPoint(x: 52, y: 61))
    check(tinyText.style.fontSize >= 10.0, "文字缩放不应低于最小 10pt")

    // 7) 笔迹 Shift 等比缩放（保留原宽高比而非压成正方形）与跨锚点翻转
    if case .pen(let scaledPts) = Annotation.resizedPayload(from: penAnn.payload, handle: .bottomRight, to: CGPoint(x: 210, y: 70), shift: true) {
        let box = Annotation(payload: .pen(points: scaledPts), style: style).handleBox!
        check(abs(box.width - 200) < 0.5 && abs(box.height - 100) < 0.5, "按住 Shift 缩放 2:1 笔迹应锁定 2:1 原宽高比而非压成正方形，实际: \(box)")
    } else {
        check(false, "笔迹 Shift 缩放后应仍为笔迹载荷")
    }
    if case .pen(let flippedPts) = Annotation.resizedPayload(from: penAnn.payload, handle: .bottomRight, to: CGPoint(x: -40, y: -20), shift: false) {
        check(flippedPts[0].x > flippedPts[1].x && flippedPts[0].y > flippedPts[1].y, "笔迹拖过对角锚点后应完成镜像翻转")
    } else {
        check(false, "笔迹翻转后应仍为笔迹载荷")
    }

    // 8) 平移越界保护（不把标注整件拖出选区丢失）
    let sel = CGRect(x: 0, y: 0, width: 200, height: 200)
    let boxAnn = Annotation(payload: .rect(CGRect(x: 20, y: 20, width: 60, height: 40)), style: style)
    let farRight = boxAnn.clampedTranslationDelta(dx: 500, dy: 500, within: sel)
    var movedFar = boxAnn
    movedFar.translate(dx: farRight.x, dy: farRight.y)
    check(movedFar.bounds.minX <= sel.maxX - 20 && movedFar.bounds.minY <= sel.maxY - 20, "向右下猛拖应保留可抓回部分在选区内: \(movedFar.bounds)")
    let farLeft = boxAnn.clampedTranslationDelta(dx: -500, dy: -500, within: sel)
    var movedLeft = boxAnn
    movedLeft.translate(dx: farLeft.x, dy: farLeft.y)
    check(movedLeft.bounds.maxX >= sel.minX + 20 && movedLeft.bounds.maxY >= sel.minY + 20, "向左上猛拖应保留可抓回部分在选区内: \(movedLeft.bounds)")

    // 9) 实时缩放读数格式
    check(rectAnn.resizeReadoutText(for: .bottomRight) == "100 × 60", "矩形缩放读数应为宽 × 高")
    check(wideText.resizeReadoutText(for: .bottomRight) == "20 pt", "文字缩放读数应为字号 pt")
    let horizArrow = Annotation(payload: .arrow(from: CGPoint(x: 10, y: 50), to: CGPoint(x: 110, y: 50)), style: style)
    check(horizArrow.resizeReadoutText(for: .endPoint) == "100 px · 0°", "水平向右箭头读数应为 100 px · 0°")
    let upArrow = Annotation(payload: .arrow(from: CGPoint(x: 50, y: 150), to: CGPoint(x: 50, y: 50)), style: style)
    check(upArrow.resizeReadoutText(for: .endPoint) == "100 px · 90°", "竖直向上箭头读数应为 100 px · 90°")
    check(smallStep.resizeReadoutText(for: .stepRadius) == "24 px", "步骤徽章半径读数应为直径 px")
    check(tailedStep.resizeReadoutText(for: .stepTail) == "40 px", "步骤尾针拖拽读数应为尾针长度 px")

    // 10) 拖拽中断事务回滚（Esc / 右键中途取消移动或擦除时无脏状态且不污染撤销栈）
    var txDoc = AnnotationDocument()
    txDoc.append(boxAnn)
    let beforeBounds = txDoc.objects[0].bounds
    txDoc.beginTransaction()
    txDoc.updateWithoutHistory(at: 0) { $0.translate(dx: 40, dy: 30) }
    check(txDoc.objects[0].bounds != beforeBounds, "事务内拖拽中位置应已更新")
    txDoc.rollbackTransaction()
    check(txDoc.objects[0].bounds == beforeBounds && txDoc.undo() && txDoc.isEmpty, "事务回滚后应恢复拖拽前位置且不新增撤销记录")

    // 11) 直线/箭头多锚点平滑曲线：幽灵插点、拖动变弯、二次加点、双击删点、上限保护与整体平移
    let straightLine = Annotation(payload: .line(from: CGPoint(x: 20, y: 100), to: CGPoint(x: 180, y: 100)), style: style)
    let lineHandles = straightLine.editableHandles()
    check(lineHandles.count == 3 && lineHandles.last?.handle == .curveInsert(0), "长度 ≥ 24pt 的直线应暴露中点幽灵插点柄")
    check(straightLine.hitEditableHandle(at: CGPoint(x: 100, y: 100), radius: 10.0) == .curveInsert(0), "命中直线中点应返回 .curveInsert(0)")
    let shortLine = Annotation(payload: .line(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 34, y: 20)), style: style)
    check(shortLine.editableHandles().count == 2, "短于 24pt 的线段不应挤出幽灵插点柄")
    check(shortLine.hitEditableHandle(at: CGPoint(x: 21, y: 20), radius: 10.0) == .startPoint, "实体端点应严格优先命中")

    var curvedLine = Annotation.resizedAnnotation(from: straightLine, handle: .curveInsert(0), to: CGPoint(x: 100, y: 40))
    if case .line(let lf, let lt, let anchors) = curvedLine.payload {
        check(lf == CGPoint(x: 20, y: 100) && lt == CGPoint(x: 180, y: 100) && anchors == [CGPoint(x: 100, y: 40)], "拖中点应插入首个曲线锚点")
    } else {
        check(false, "拖动幽灵柄后应仍为 .line")
    }
    check(curvedLine.hitEditableHandle(at: CGPoint(x: 100, y: 40), radius: 10.0) == .curveAnchor(0), "新插入的曲线锚点应可再次命中拖拽")
    check(curvedLine.hitTest(CGPoint(x: 100, y: 40), tolerance: 6.0) && !curvedLine.hitTest(CGPoint(x: 100, y: 100), tolerance: 6.0), "弯成弧线后应命中新曲线路径而非原直弦")
    check(curvedLine.editableHandles().filter { $0.handle.isGhostHandle }.count == 2, "单锚点曲线应为左右两段分别暴露幽灵插点柄")

    let twoAnchor = Annotation.resizedAnnotation(from: curvedLine, handle: .curveInsert(1), to: CGPoint(x: 145, y: 150))
    if case .line(_, _, let anchors2) = twoAnchor.payload {
        check(anchors2.count == 2 && anchors2[1] == CGPoint(x: 145, y: 150), "在第二段继续拖幽灵柄应支持多锚点 S 形曲线")
    } else { check(false, "多锚点曲线载荷异常") }

    curvedLine.translate(dx: 10, dy: -5)
    if case .line(let tf, let tt, let ta) = curvedLine.payload {
        check(tf == CGPoint(x: 30, y: 95) && tt == CGPoint(x: 190, y: 95) && ta == [CGPoint(x: 110, y: 35)], "平移曲线应同步移动端点与全部中间锚点")
    }
    if let removed = curvedLine.removingCurveAnchor(at: 0), case .line(_, _, let remA) = removed.payload {
        check(remA.isEmpty, "双击移除唯一曲线锚点后应还原为直线")
    } else {
        check(false, "removingCurveAnchor 应正确移除指定锚点")
    }

    let cappedAnchors = (0..<AnnotationCurve.maxAnchors).map { CGPoint(x: 20 + CGFloat($0 + 1) * 30, y: 60) }
    let cappedCurve = Annotation(payload: .arrow(from: CGPoint(x: 10, y: 60), to: CGPoint(x: 320, y: 60), anchors: cappedAnchors), style: style)
    check(cappedCurve.editableHandles().allSatisfy { !$0.handle.isGhostHandle }, "达到最大锚点数上限后不再暴露新增幽灵柄")

    // 12) 图层叠放次序调整（⌘[ / ⌘] 单步与 ⌘⇧[ / ⌘⇧] 置顶置底）+ 撤销支持
    var zDoc = AnnotationDocument()
    let objA = Annotation(payload: .rect(CGRect(x: 10, y: 10, width: 30, height: 30)), style: style)
    let objB = Annotation(payload: .rect(CGRect(x: 20, y: 20, width: 30, height: 30)), style: style)
    let objC = Annotation(payload: .rect(CGRect(x: 30, y: 30, width: 30, height: 30)), style: style)
    zDoc.append(objA); zDoc.append(objB); zDoc.append(objC)
    check(zDoc.reorder(at: 0, forward: false) == nil, "底层对象下移应返回 nil 且不入历史")
    check(zDoc.reorder(at: 0, forward: true) == 1 && zDoc.objects[1].id == objA.id, "单步上移应将对象移至上一层")
    check(zDoc.reorder(at: 0, forward: true, toExtreme: true) == 2 && zDoc.objects[2].id == objB.id, "置顶应将对象移至最顶层")
    check(zDoc.reorder(at: 2, forward: false, toExtreme: true) == 0 && zDoc.objects[0].id == objB.id, "置底应将对象移至最底层")
    check(zDoc.undo() && zDoc.objects[2].id == objB.id, "图层排序应支持一步撤销")

    // 13) 箭头 4 形态、虚线、半透明填充框与多行文本像素级渲染验证 + 样式向后兼容解码
    let filledStyle = AnnotationStyle(color: RGBAColor(255, 59, 48), lineWidth: 3.0, shapeStyle: .filled)
    let filledRect = Annotation(payload: .rect(CGRect(x: 20, y: 96, width: 80, height: 50)), style: filledStyle)
    check(filledRect.hitTest(CGPoint(x: 60, y: 120)), "半透明填充矩形未选中时点击内部也应直接命中")
    let filledEll = Annotation(payload: .ellipse(CGRect(x: 20, y: 96, width: 80, height: 50)), style: filledStyle)
    check(filledEll.hitTest(CGPoint(x: 60, y: 120)), "半透明填充椭圆内部应直接命中")

    let cw = 220, ch = 160
    let whiteCtx = CGContext(
        data: nil, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    whiteCtx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    whiteCtx.fill(CGRect(x: 0, y: 0, width: cw, height: ch))
    let whiteSampler = PixelSampler(cgImage: whiteCtx.makeImage()!)

    let curvedTapered = Annotation(
        payload: .arrow(from: CGPoint(x: 20, y: 120), to: CGPoint(x: 200, y: 120), anchors: [CGPoint(x: 110, y: 30)]),
        style: AnnotationStyle(color: RGBAColor(255, 0, 0), lineWidth: 4.0, arrowStyle: .tapered)
    )
    let doubleArrow = Annotation(
        payload: .arrow(from: CGPoint(x: 20, y: 145), to: CGPoint(x: 200, y: 145)),
        style: AnnotationStyle(color: RGBAColor(0, 122, 255), lineWidth: 4.0, arrowStyle: .double)
    )
    if let bakedArrows = AnnotationRenderer.bakeExportImage(
        sampler: whiteSampler, selection: CGRect(x: 0, y: 0, width: cw, height: ch),
        imageScale: 1.0, annotations: [curvedTapered, doubleArrow]
    ) {
        let out = PixelSampler(cgImage: bakedArrows)
        let peak = out.sampleRGB(px: 110, py: 30)
        let straightMid = out.sampleRGB(px: 110, py: 120)
        check(peak.0 > 200 && peak.1 < 80, "渐宽曲线箭头应在锚点峰值处绘制红色像素: \(peak)")
        check(straightMid.0 > 245 && straightMid.1 > 245 && straightMid.2 > 245, "弯曲后原直弦中点应保持白底洁净: \(straightMid)")
        let startHead = out.sampleRGB(px: 26, py: 145)
        let endHead = out.sampleRGB(px: 194, py: 145)
        check(startHead.2 > 180 && startHead.0 < 80 && endHead.2 > 180 && endHead.0 < 80, "双向箭头起止两端均应渲染箭尖: start=\(startHead), end=\(endHead)")
    } else {
        check(false, "多形态曲线箭头烘焙失败")
    }

    let openVArrow = Annotation(
        payload: .arrow(from: CGPoint(x: 20, y: 40), to: CGPoint(x: 180, y: 40)),
        style: AnnotationStyle(color: RGBAColor(0, 122, 255), lineWidth: 3.0, arrowStyle: .openV, dashed: true)
    )
    let dashedLine = Annotation(
        payload: .line(from: CGPoint(x: 20, y: 80), to: CGPoint(x: 180, y: 80)),
        style: AnnotationStyle(color: RGBAColor(255, 0, 0), lineWidth: 3.0, dashed: true)
    )
    if let bakedDash = AnnotationRenderer.bakeExportImage(
        sampler: whiteSampler, selection: CGRect(x: 0, y: 0, width: cw, height: ch),
        imageScale: 1.0, annotations: [openVArrow, dashedLine, filledRect]
    ) {
        let out = PixelSampler(cgImage: bakedDash)
        var redCount = 0, whiteGapCount = 0
        for x in 24..<176 {
            let p = out.sampleRGB(px: x, py: 80)
            if p.0 > 200 && p.1 < 90 { redCount += 1 }
            else if p.0 > 220 && p.1 > 220 && p.2 > 220 { whiteGapCount += 1 }
        }
        check(redCount > 40 && whiteGapCount > 25, "虚线直线应呈现清晰的红白交替段: red=\(redCount), gap=\(whiteGapCount)")
        let tintCenter = out.sampleRGB(px: 60, py: 120)
        check(tintCenter.0 > 235 && tintCenter.1 < 225 && tintCenter.1 > 160, "半透明填充框内部应呈柔和浅红着底: \(tintCenter)")
    } else {
        check(false, "虚线与填充框烘焙失败")
    }

    // 多行文本测量与绘制
    let singleSz = AnnotationRenderer.measureText("Hello", fontSize: 18, capsule: false)
    let multiSz = AnnotationRenderer.measureText("Line One\nLine Two", fontSize: 18, capsule: false)
    check(multiSz.height > singleSz.height * 1.6, "多行文字高度应明显高于单行: single=\(singleSz.height), multi=\(multiSz.height)")
    let multiAnn = Annotation(
        payload: .text(origin: CGPoint(x: 16, y: 16), content: "AAAA\nBBBB", measuredSize: multiSz),
        style: AnnotationStyle(color: RGBAColor(255, 0, 0), fontSize: 18)
    )
    if let bakedMulti = AnnotationRenderer.bakeExportImage(
        sampler: whiteSampler, selection: CGRect(x: 0, y: 0, width: cw, height: ch),
        imageScale: 1.0, annotations: [multiAnn]
    ) {
        let out = PixelSampler(cgImage: bakedMulti)
        let midY = Int(16 + multiSz.height * 0.5)
        var topInk = 0, botInk = 0
        for y in 16..<midY { for x in 16..<90 { if out.sampleRGB(px: x, py: y).1 < 180 { topInk += 1 } } }
        for y in midY..<Int(16 + multiSz.height + 4) { for x in 16..<90 { if out.sampleRGB(px: x, py: y).1 < 180 { botInk += 1 } } }
        check(topInk > 20 && botInk > 20, "多行文字应在上下两行均渲染出清晰笔画: top=\(topInk), bot=\(botInk)")
    } else { check(false, "多行文字烘焙失败") }

    // 旧版 JSON 缺省字段兼容与新字段往返编码
    let legacyJSON = #"{"color":{"r":255,"g":0,"b":0,"a":255},"lineWidth":3,"fontSize":18,"mosaicBlockSize":10}"#.data(using: .utf8)!
    if let decoded = try? JSONDecoder().decode(AnnotationStyle.self, from: legacyJSON) {
        check(decoded.arrowStyle == .classic && decoded.shapeStyle == .stroke && !decoded.dashed && !decoded.textCapsule, "旧版 AnnotationStyle JSON 应安全回落默认值")
    } else { check(false, "旧版 AnnotationStyle JSON 解码失败") }
    let fullStyle = AnnotationStyle(color: RGBAColor(0, 122, 255), lineWidth: 5, fontSize: 22, mosaicBlockSize: 12, textCapsule: true, arrowStyle: .tapered, shapeStyle: .dashed, dashed: true)
    if let data = try? JSONEncoder().encode(fullStyle), let roundTrip = try? JSONDecoder().decode(AnnotationStyle.self, from: data) {
        check(roundTrip == fullStyle, "新版 AnnotationStyle 应完整往返编解码")
    } else { check(false, "新版 AnnotationStyle 编解码失败") }

    // 14) 聚光灯多块重叠高亮不反黑 + 移动严格贴合选区边界
    let spot1 = Annotation(payload: .spotlight(CGRect(x: 20, y: 20, width: 90, height: 70)), style: style)
    let spot2 = Annotation(payload: .spotlight(CGRect(x: 60, y: 40, width: 90, height: 70)), style: style)
    if let bakedSpots = AnnotationRenderer.bakeExportImage(
        sampler: whiteSampler, selection: CGRect(x: 0, y: 0, width: cw, height: ch),
        imageScale: 1.0, annotations: [spot1, spot2]
    ) {
        let out = PixelSampler(cgImage: bakedSpots)
        let overlap = out.sampleRGB(px: 80, py: 60)
        let outside = out.sampleRGB(px: 190, py: 140)
        check(overlap.0 > 245 && overlap.1 > 245 && overlap.2 > 245, "两块聚光灯重叠区域应保持原图高亮不被 even-odd 反黑: \(overlap)")
        check(outside.0 < 150 && outside.1 < 150 && outside.2 < 150, "聚光灯外侧区域应保持柔和压暗: \(outside)")
    } else { check(false, "重叠聚光灯烘焙失败") }
    let spotClamp = spot1.clampedTranslationDelta(dx: -500, dy: 500, within: CGRect(x: 0, y: 0, width: 200, height: 150))
    var movedSpot = spot1; movedSpot.translate(dx: spotClamp.x, dy: spotClamp.y)
    check(movedSpot.bounds.minX == 0 && movedSpot.bounds.maxY == 150, "聚光灯平移至边界时应严格贴合选区内侧不越界: \(movedSpot.bounds)")

    // 15) 1Capture 风格引导线文本备注：方向放置、折线锚点、尾针拖拽/移除、整体平移与像素渲染
    let calloutOriginR = AnnotationCurve.calloutBoxOrigin(
        target: CGPoint(x: 40, y: 80), dragEnd: CGPoint(x: 110, y: 60),
        boxSize: CGSize(width: 80, height: 28), within: CGRect(x: 0, y: 0, width: 220, height: 160)
    )
    check(calloutOriginR.x == 110 && abs(calloutOriginR.y - 46) <= 1, "向右拖拽引导线应将文本框左缘贴近落点: \(calloutOriginR)")
    let calloutOriginL = AnnotationCurve.calloutBoxOrigin(
        target: CGPoint(x: 160, y: 80), dragEnd: CGPoint(x: 100, y: 80),
        boxSize: CGSize(width: 80, height: 28), within: CGRect(x: 0, y: 0, width: 220, height: 160)
    )
    check(calloutOriginL.x == 20, "向左拖拽引导线应将文本框右缘贴近落点: \(calloutOriginL)")

    let calloutStyle = AnnotationStyle(color: RGBAColor(0, 122, 255), lineWidth: 3.0, fontSize: 16, textCapsule: true)
    let calloutSz = AnnotationRenderer.measureText("备注", fontSize: 16, capsule: true)
    var callout = Annotation(
        payload: .text(origin: CGPoint(x: 110, y: 50), content: "备注", measuredSize: calloutSz, tail: CGPoint(x: 35, y: 110)),
        style: calloutStyle
    )
    check(callout.editableHandles().contains(where: { $0.handle == .textTail }), "带引导线文本应暴露 .textTail 控制柄")
    check(callout.hitEditableHandle(at: CGPoint(x: 35, y: 110), radius: 10.0) == .textTail, "点击目标锚点应命中 .textTail")
    check(callout.hitTest(CGPoint(x: 35, y: 110)), "点击引导线锚点应命中备注对象")
    let retargeted = Annotation.resizedAnnotation(from: callout, handle: .textTail, to: CGPoint(x: 25, y: 125))
    if case .text(let ro, _, _, let rt) = retargeted.payload {
        check(ro == CGPoint(x: 110, y: 50) && rt == CGPoint(x: 25, y: 125), "拖动 .textTail 应仅移动指向端点，保持文本框原位")
    } else { check(false, "拖动引导线端点后应仍为 .text") }
    callout.translate(dx: 8, dy: 4)
    if case .text(let to, _, _, let tt) = callout.payload {
        check(to == CGPoint(x: 118, y: 54) && tt == CGPoint(x: 43, y: 114), "整体平移引导线备注应同步移动文本框与指向点")
    }
    if let detached = callout.removingTextTail(), case .text(_, _, _, let dt) = detached.payload {
        check(dt == nil, "双击移除引导线端点后应退回普通文字标注")
    } else { check(false, "removingTextTail 应移除 tail") }
    if let bakedCallout = AnnotationRenderer.bakeExportImage(
        sampler: whiteSampler, selection: CGRect(x: 0, y: 0, width: cw, height: ch),
        imageScale: 1.0, annotations: [retargeted]
    ) {
        let out = PixelSampler(cgImage: bakedCallout)
        let dotPx = out.sampleRGB(px: 25, py: 125)
        check(dotPx.2 > 180 && dotPx.0 < 80, "引导线目标锚点应渲染蓝色圆点: \(dotPx)")
    } else { check(false, "引导线备注烘焙失败") }

    // 16) 审阅回归：.textTail 落入文本框内仍可命中拖出、侧边 4–12pt 窄带不切角、10pt 水平拖拽保留引线、限宽测高随换行增长
    let trappedCallout = Annotation(
        payload: .text(origin: CGPoint(x: 100, y: 100), content: "很长的备注内容", measuredSize: CGSize(width: 140, height: 34), tail: CGPoint(x: 165, y: 117)),
        style: calloutStyle
    )
    check(trappedCallout.hitEditableHandle(at: CGPoint(x: 165, y: 117), radius: 10.0) == .textTail,
          ".textTail 落入文本框内侧保留区时仍应优先命中控制柄避免锁死")
    let narrowBandPts = AnnotationCurve.calloutLeaderPoints(
        box: CGRect(x: 100, y: 100, width: 100, height: 30), tail: CGPoint(x: 88, y: 115)
    )
    check(narrowBandPts?.first?.x == 100, "左右 4–12pt 窄带引导线应连到侧边而不斜穿文本框角: \(String(describing: narrowBandPts))")
    let shortHorizOrigin = AnnotationCurve.calloutBoxOrigin(
        target: CGPoint(x: 50, y: 80), dragEnd: CGPoint(x: 60, y: 80),
        boxSize: CGSize(width: 96, height: 28), within: CGRect(x: 0, y: 0, width: 300, height: 200)
    )
    let shortHorizPts = AnnotationCurve.calloutLeaderPoints(
        box: CGRect(origin: shortHorizOrigin, size: CGSize(width: 96, height: 28)), tail: CGPoint(x: 50, y: 80)
    )
    check(shortHorizOrigin.x == 60 && shortHorizPts != nil, "10pt 水平拖拽应将文本框置于右侧并保留有效引导线")
    let unwrappedSz = AnnotationRenderer.measureText("这是一段足够长的自动换行测试文本内容", fontSize: 18, capsule: false)
    let wrappedSz = AnnotationRenderer.measureText("这是一段足够长的自动换行测试文本内容", fontSize: 18, capsule: false, maxWidth: 96)
    check(wrappedSz.height > unwrappedSz.height * 1.6, "受 maxWidth 约束时 measureText 应返回折行后的多行高度: \(unwrappedSz) vs \(wrappedSz)")
}

func testSharedAnnotationInput() {
    var sized = AnnotationStyle()
    sized.setSize(40)
    check(sized.lineWidth == 18 && sized.fontSize == 64 && sized.mosaicBlockSize == 36, "标注大小不能超过上限")
    sized.setSize(0.2)
    check(sized.lineWidth == 1 && sized.fontSize == 13 && sized.mosaicBlockSize == 6, "标注大小不能低于下限")
    sized.setSize(4.4)
    check(sized.lineWidth == 4 && sized.fontSize == 22 && sized.mosaicBlockSize == 11, "线宽、字号与颗粒应按同一数值换算")
    var red = AnnotationStyle(); red.color = RGBAColor.presets[1]
    var text = Annotation(payload: .text(origin: .zero, content: "ab", measuredSize: .zero, tail: nil), style: red)
    text.resize(like: sized)
    if case .text(_, _, let size, _) = text.payload {
        check(size == AnnotationRenderer.measureText("ab", fontSize: 22, capsule: red.textCapsule) && text.style.color == red.color,
              "调大小应重新测量文字并保留颜色")
    }

    let a = CGPoint(x: 10, y: 10)
    func points(_ annotation: Annotation?) -> [CGPoint] {
        switch annotation?.payload { case .pen(let p), .highlighter(let p): p; default: [] }
    }
    let pen = Annotation(payload: .pen(points: [a]), style: red), marker = Annotation(payload: .highlighter(points: [a, a]), style: red)
    check(points(pen.extendingStroke(from: a, to: CGPoint(x: 11, y: 10), shift: false)) == [a], "移动不足 2 点时不加点")
    check(points(pen.extendingStroke(from: a, to: CGPoint(x: 13, y: 14), shift: true)) == [a, CGPoint(x: 13, y: 14)], "画笔不受 Shift 影响")
    check(points(marker.extendingStroke(from: a, to: CGPoint(x: 13, y: 10), shift: false)).count == 3, "荧光笔应接着画")
    let snapped = points(marker.extendingStroke(from: a, to: CGPoint(x: 90, y: 12), shift: true))
    check(snapped.count == 2 && abs(snapped[1].y - 10) < 0.001, "荧光笔按住 Shift 应拉直")
    let box = Annotation(payload: .rect(CGRect(x: 20, y: 20, width: 40, height: 40)), style: red)
    check(box.extendingStroke(from: a, to: a, shift: false) == nil, "形状不是笔迹，应重建草稿")

    func origin(_ x: CGFloat, _ y: CGFloat, shift: Bool, within limit: CGRect? = nil) -> CGPoint {
        guard case .rect(let r) = box.moved(from: a, to: CGPoint(x: 10 + x, y: 10 + y), shift: shift, within: limit).payload else { return .zero }
        return r.origin
    }
    check(origin(9, 5, shift: false) == CGPoint(x: 29, y: 25), "不按 Shift 应自由移动")
    check(origin(9, 5, shift: true) == CGPoint(x: 29, y: 20) && origin(5, 9, shift: true) == CGPoint(x: 20, y: 29)
          && origin(5, 5, shift: true) == CGPoint(x: 25, y: 20), "按住 Shift 只沿较大的方向移动")
    check(origin(900, 0, shift: false, within: CGRect(x: 0, y: 0, width: 200, height: 200)).x < 200, "拖出边界后仍须能抓回")
}
