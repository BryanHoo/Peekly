import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import MSnipCore

func testV030Features() {
    // 1) AnnotationHandles：8 向框体缩放柄、文字字号四角缩放、笔迹整体缩放、箭头双端点柄、步骤序号尾针柄与直拖策略
    let rectAnn = Annotation(payload: .rect(CGRect(x: 20, y: 30, width: 100, height: 60)), style: AnnotationStyle())
    check(rectAnn.editableHandles().count == 8, "正常尺寸矩形标注应暴露 8 个角点与边中点控制柄，实际: \(rectAnn.editableHandles().count)")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 121, y: 89)) == .bottomRight, "应精准命中右下角控制柄")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 70, y: 30)) == .top, "应精准命中顶边中点控制柄")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 120, y: 60)) == .right, "应精准命中右边中点控制柄")
    check(rectAnn.hitEditableHandle(at: CGPoint(x: 70, y: 60)) == nil, "中心非控制柄区域不应误命中")
    let smallRectAnn = Annotation(payload: .rect(CGRect(x: 10, y: 10, width: 16, height: 16)), style: AnnotationStyle())
    check(smallRectAnn.editableHandles().count == 4, "极小矩形(<24pt)应仅保留 4 个角点柄避免挤叠")
    let resizedRect = Annotation.resizedPayload(from: rectAnn.payload, handle: .bottomRight, to: CGPoint(x: 160, y: 120), shift: true)
    if case .rect(let rr) = resizedRect {
        check(abs(rr.width - rr.height) < 0.01 && rr.origin == CGPoint(x: 20, y: 30), "按住 Shift 拖拽右下柄应锁定正方形缩放")
    } else {
        check(false, "矩形缩放后应仍为矩形载荷")
    }
    if case .rect(let rightDragged) = Annotation.resizedPayload(from: rectAnn.payload, handle: .right, to: CGPoint(x: 170, y: 60), shift: false) {
        check(abs(rightDragged.width - 150) < 0.01 && abs(rightDragged.height - 60) < 0.01 && rightDragged.origin == CGPoint(x: 20, y: 30), "拖拽右边中点柄应仅横向扩宽")
    } else {
        check(false, "右边中点拖拽后应仍为矩形载荷")
    }
    if case .rect(let topDragged) = Annotation.resizedPayload(from: rectAnn.payload, handle: .top, to: CGPoint(x: 70, y: 10), shift: false) {
        check(abs(topDragged.minY - 10) < 0.01 && abs(topDragged.maxY - 90) < 0.01 && abs(topDragged.width - 100) < 0.01, "拖拽顶边中点柄应保持底边与宽度不变")
    } else {
        check(false, "顶边中点拖拽后应仍为矩形载荷")
    }
    let tinyRect = Annotation.resizedPayload(from: rectAnn.payload, handle: .bottomRight, to: CGPoint(x: 21, y: 31), shift: false, minBoxSize: 8)
    if case .rect(let tr) = tinyRect {
        check(tr.width >= 8 && tr.height >= 8, "缩放矩形不应小于最小边长约束")
    }

    // 文字标注四角等比缩放字号（对角锚定）
    var txtStyle = AnnotationStyle()
    txtStyle.fontSize = 20
    let textAnn = Annotation(payload: .text(origin: CGPoint(x: 50, y: 60), content: "Hello", measuredSize: CGSize(width: 80, height: 28)), style: txtStyle)
    check(textAnn.editableHandles().count == 4, "文字标注应暴露 4 个角点缩放控制柄")
    check(textAnn.selectionOutlineRect == CGRect(x: 50, y: 60, width: 80, height: 28), "文字选中框应与控制柄框精确重合")
    let grownText = Annotation.resizedAnnotation(
        from: textAnn,
        handle: .bottomRight,
        to: CGPoint(x: 210, y: 116),
        measureText: { _, font, _ in CGSize(width: font * 4.0, height: font * 1.4) }
    )
    if case .text(let origin, _, let sz, _) = grownText.payload {
        check(abs(grownText.style.fontSize - 40.0) < 0.5, "右下角拉大 2 倍后字号应约升至 40pt，实际: \(grownText.style.fontSize)")
        check(abs(origin.x - 50) < 0.01 && abs(origin.y - 60) < 0.01 && sz.width > 150, "拉右下角缩放文字时左上角锚点应保持不动")
    } else {
        check(false, "文字缩放后应仍为文字载荷")
    }
    let tlText = Annotation.resizedAnnotation(
        from: textAnn,
        handle: .topLeft,
        to: CGPoint(x: 10, y: 46),
        measureText: { _, font, _ in CGSize(width: font * 4.0, height: font * 1.4) }
    )
    if case .text(let origin, _, let sz, _) = tlText.payload {
        check(tlText.style.fontSize > 20 && abs((origin.x + sz.width) - 130) < 0.5 && abs((origin.y + sz.height) - 88) < 0.5, "拉左上角缩放文字时右下角锚点应保持不动")
    }

    // 自由画笔 / 荧光笔四角整体缩放
    let penAnn = Annotation(payload: .pen(points: [CGPoint(x: 10, y: 10), CGPoint(x: 60, y: 40)]), style: AnnotationStyle())
    check(penAnn.editableHandles().count == 4, "画笔笔迹应暴露 4 个角点控制柄")
    if case .pen(let pts) = Annotation.resizedPayload(from: penAnn.payload, handle: .bottomRight, to: CGPoint(x: 110, y: 70), shift: false) {
        check(pts.count == 2 && abs(pts[0].x - 10) < 0.01 && abs(pts[1].x - 110) < 0.01 && abs(pts[1].y - 70) < 0.01, "拖拽画笔右下角柄应按包围盒缩放全部点位")
    } else {
        check(false, "画笔缩放后应仍为画笔载荷")
    }

    // PixPin 风格工具激活态直拖判定规则
    let mosaicAnn = Annotation(payload: .mosaic(CGRect(x: 0, y: 0, width: 100, height: 100)), style: AnnotationStyle())
    check(rectAnn.canDirectlyGrab(activeTool: .rect, isSelected: false, commandHeld: false), "矩形工具激活时点击已有矩形边框应可直接拖动")
    check(textAnn.canDirectlyGrab(activeTool: .text, isSelected: false, commandHeld: false), "文字工具激活时点击已有文字应可直接拖动")
    check(!rectAnn.canDirectlyGrab(activeTool: .pen, isSelected: false, commandHeld: false), "自由画笔涂鸦期间不应抢占未选中图形")
    check(!rectAnn.canDirectlyGrab(activeTool: .eraser, isSelected: true, commandHeld: true), "橡皮擦工具下始终擦除而不拖动")
    check(mosaicAnn.canDirectlyGrab(activeTool: .mosaic, isSelected: false, commandHeld: false), "同类打码工具下点击打码区可直接拖动")
    check(!mosaicAnn.canDirectlyGrab(activeTool: .rect, isSelected: false, commandHeld: false), "在未选中打码区上方画红框时不应误拖底层打码")
    check(mosaicAnn.canDirectlyGrab(activeTool: .rect, isSelected: true, commandHeld: false), "已选中的打码区应允许直接拖动")
    check(penAnn.canDirectlyGrab(activeTool: nil, isSelected: false, commandHeld: false), "无工具选择态下点击任意笔迹应可直接拖动")

    let arrowAnn = Annotation(payload: .arrow(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 110, y: 10)), style: AnnotationStyle())
    check(arrowAnn.editableHandles().filter { !$0.handle.isGhostHandle }.count == 2 && arrowAnn.selectionOutlineRect == nil && arrowAnn.hitEditableHandle(at: CGPoint(x: 10, y: 10)) == .startPoint, "箭头应支持首尾双端点控制柄且不画外接虚线框")
    let movedArrow = Annotation.resizedPayload(from: arrowAnn.payload, handle: .endPoint, to: CGPoint(x: 110, y: 112), shift: true)
    if case .arrow(let a, let b, _) = movedArrow {
        check(a == CGPoint(x: 10, y: 10) && abs((b.x - a.x) - (b.y - a.y)) < 1.5, "按住 Shift 拖拽箭头端点应吸附至 45°")
    }

    let stepAnn = Annotation(payload: .step(center: CGPoint(x: 50, y: 50), tail: CGPoint(x: 90, y: 50), number: 1), style: AnnotationStyle())
    check(stepAnn.hitEditableHandle(at: CGPoint(x: 90, y: 50)) == .stepTail, "带尾针步骤序号应支持尾针端点控制柄")

    // 2) ImageTransform：90° 顺/逆时针无损互逆旋转、水平翻转与多贴图边缘磁吸
    let quadImg = makeFourQuadrantImage(w: 80, h: 40)
    if let cw = ImageTransform.rotateClockwise90(quadImg),
       let back = ImageTransform.rotateCounterClockwise90(cw),
       let flipped = ImageTransform.flipHorizontal(quadImg) {
        check(cw.width == 40 && cw.height == 80, "顺时针 90° 旋转应交换宽高 (80×40 -> 40×80)")
        check(back.width == 80 && back.height == 40, "顺逆 90° 连续旋转应还原原始尺寸")
        let sOrig = PixelSampler(cgImage: quadImg)
        let sCW = PixelSampler(cgImage: cw)
        let sBack = PixelSampler(cgImage: back)
        let sFlip = PixelSampler(cgImage: flipped)
        // 原图左上角为红色 (240, 20, 20) -> 顺时针 90° 后应在右上角 (x=35, y=5)
        let cwTopRight = sCW.sampleRGB(px: 35, py: 5)
        check(cwTopRight.0 > 200 && cwTopRight.1 < 50 && cwTopRight.2 < 50, "顺时针 90° 后原左上红块应落至右上角: \(cwTopRight)")
        // 逆时针转回后左上角恢复红、右上角恢复绿
        let backTL = sBack.sampleRGB(px: 5, py: 5), origTL = sOrig.sampleRGB(px: 5, py: 5)
        let backTR = sBack.sampleRGB(px: 75, py: 5), origTR = sOrig.sampleRGB(px: 75, py: 5)
        check(abs(backTL.0 - origTL.0) <= 2 && abs(backTR.1 - origTR.1) <= 2, "CW + CCW 旋转必须像素级互逆")
        // 水平翻转后原左上红块应移至右上角 (x=75, y=5)
        let flipTR = sFlip.sampleRGB(px: 75, py: 5)
        check(flipTR.0 > 200 && flipTR.1 < 50, "水平翻转后原左上红块应移至右上角: \(flipTR)")
    } else {
        check(false, "ImageTransform 像素变换不应返回 nil")
    }

    let snapped = ImageTransform.snapPinOrigin(
        CGPoint(x: 205, y: 103),
        size: CGSize(width: 120, height: 80),
        siblingFrames: [CGRect(x: 100, y: 100, width: 100, height: 80)],
        visibleBounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
        threshold: 8.0
    )
    check(abs(snapped.x - 200) < 0.01 && abs(snapped.y - 100) < 0.01, "多贴图边缘磁吸应在 8pt 内精准对齐兄弟贴图右边与底边")

    // 3) OCRTableFormatter：3×3 多列表格还原为 Markdown 与 TSV，非表格正文不误判
    let tableObs: [OCRLineObservation] = [
        OCRLineObservation(box: CGRect(x: 0.05, y: 0.80, width: 0.18, height: 0.04), text: "Name"),
        OCRLineObservation(box: CGRect(x: 0.40, y: 0.80, width: 0.16, height: 0.04), text: "Role"),
        OCRLineObservation(box: CGRect(x: 0.72, y: 0.80, width: 0.15, height: 0.04), text: "Score"),
        OCRLineObservation(box: CGRect(x: 0.05, y: 0.65, width: 0.18, height: 0.04), text: "Alice"),
        OCRLineObservation(box: CGRect(x: 0.40, y: 0.65, width: 0.18, height: 0.04), text: "Eng|Core"),
        OCRLineObservation(box: CGRect(x: 0.72, y: 0.65, width: 0.12, height: 0.04), text: "98"),
        OCRLineObservation(box: CGRect(x: 0.05, y: 0.50, width: 0.16, height: 0.04), text: "Bob"),
        OCRLineObservation(box: CGRect(x: 0.40, y: 0.50, width: 0.15, height: 0.04), text: "Design"),
        OCRLineObservation(box: CGRect(x: 0.72, y: 0.50, width: 0.12, height: 0.04), text: "95")
    ]
    if let tbl = OCRTableFormatter.extractTable(from: tableObs) {
        check(tbl.rows.count == 3 && tbl.columnCount == 3, "应识别出 3×3 表格，实际: \(tbl.rows.count)×\(tbl.columnCount)")
        check(tbl.markdown.contains("| Name | Role | Score |") && tbl.markdown.contains("Eng\\|Core"), "Markdown 表格应正确转义竖线并生成表头分隔行")
        check(tbl.tsv.contains("Alice\tEng|Core\t98"), "TSV 应使用制表符分列")
    } else {
        check(false, "规则 3×3 表格文本块应被正确还原为表格")
    }
    let proseObs = [
        OCRLineObservation(box: CGRect(x: 0.10, y: 0.80, width: 0.75, height: 0.04), text: "This is the first line of a normal paragraph"),
        OCRLineObservation(box: CGRect(x: 0.10, y: 0.74, width: 0.72, height: 0.04), text: "and it continues smoothly onto a second line.")
    ]
    check(OCRTableFormatter.extractTable(from: proseObs) == nil, "普通单栏正文不应被误判为表格")

    // 4) OCRParagraphGrouper：同段合并与分栏/列表拆分
    let grouped = OCRParagraphGrouper.group(proseObs)
    check(grouped.count == 1 && grouped[0].lineCount == 2 && grouped[0].text.contains("paragraph and it"), "同段两行英文应聚合为单个翻译段落")
    let splitCols = OCRParagraphGrouper.group([
        OCRLineObservation(box: CGRect(x: 0.05, y: 0.80, width: 0.15, height: 0.04), text: "Save"),
        OCRLineObservation(box: CGRect(x: 0.65, y: 0.80, width: 0.15, height: 0.04), text: "Cancel")
    ])
    check(splitCols.count == 2, "同行大间距独立按钮应拆分为 2 个独立翻译块")

    // 列表编号（4. / #32）与无空格项目符号（•内容）不得误并入上一段，且合并后绝不跨越覆盖中间段落
    let listBlocks = OCRParagraphGrouper.group([
        OCRLineObservation(box: CGRect(x: 0.03, y: 0.80, width: 0.70, height: 0.025), text: "•最新进展：作者刚回复了复测数据"),
        OCRLineObservation(box: CGRect(x: 0.03, y: 0.76, width: 0.65, height: 0.025), text: "#32 截图圆角不能设置默认配置"),
        OCRLineObservation(box: CGRect(x: 0.03, y: 0.72, width: 0.65, height: 0.025), text: "4. #30 建议增加晾衣架模式")
    ])
    check(listBlocks.count == 3, "不同编号/项目符号/工单头应保持各自独立段落，实际=\(listBlocks.count)")
    let bridgeBlocked = OCRParagraphGrouper.group([
        OCRLineObservation(box: CGRect(x: 0.03, y: 0.80, width: 0.70, height: 0.025), text: "First paragraph line"),
        OCRLineObservation(box: CGRect(x: 0.03, y: 0.765, width: 0.70, height: 0.025), text: "• Bullet separating two lines"),
        OCRLineObservation(box: CGRect(x: 0.03, y: 0.73, width: 0.70, height: 0.025), text: "continuation below bullet")
    ])
    check(bridgeBlocked.count == 2 && bridgeBlocked[1].text.contains("Bullet"),
          "续行不应跨越中间独立条目并入更上方段落导致包围盒重叠: \(bridgeBlocked.map(\.text))")
    // 竖长截图里的中文段首空两格（900px 宽栏、16px 字，缩进约 0.036）：首行与后续行仍是同一段
    let indented = OCRParagraphGrouper.group([
        OCRLineObservation(box: CGRect(x: 0.086, y: 0.800, width: 0.86, height: 0.008), text: "段首空两格的第一行正文内容"),
        OCRLineObservation(box: CGRect(x: 0.050, y: 0.788, width: 0.90, height: 0.008), text: "第二行顶格接着写下去的正文内容"),
        OCRLineObservation(box: CGRect(x: 0.050, y: 0.776, width: 0.60, height: 0.008), text: "第三行收尾。")
    ])
    check(indented.count == 1, "段首缩进两字的中文段落不应被拆开，实际=\(indented.map(\.text))")

    // 5) BidirectionalScrollStitcher：撤回上一段与横向向右长截图
    let tallCanvas = makeTexturedStripCanvas(width: 240, height: 500)
    let vStitcher = BidirectionalScrollStitcher(axis: .vertical)
    let vf0 = tallCanvas.cropping(to: CGRect(x: 0, y: 0, width: 240, height: 220))!
    let vf1 = tallCanvas.cropping(to: CGRect(x: 0, y: 90, width: 240, height: 220))!
    let vf2 = tallCanvas.cropping(to: CGRect(x: 0, y: 180, width: 240, height: 220))!
    _ = vStitcher.ingest(frame: vf0)
    _ = vStitcher.ingest(frame: vf1)
    let hAfter1 = vStitcher.outputSizePx.height
    _ = vStitcher.ingest(frame: vf2)
    check(vStitcher.canUndoAppend && vStitcher.outputSizePx.height > hAfter1, "追加第二段后总高度应增长且支持撤回")
    check(vStitcher.undoLastAppend() && vStitcher.outputSizePx.height == hAfter1, "undoLastAppend 应精确回退至上一段高度")

    let wideCanvas = makeHorizontalTexturedCanvas(width: 520, height: 200)
    let hStitcher = BidirectionalScrollStitcher(axis: .horizontal)
    _ = hStitcher.ingest(frame: wideCanvas.cropping(to: CGRect(x: 0, y: 0, width: 240, height: 200))!)
    _ = hStitcher.ingest(frame: wideCanvas.cropping(to: CGRect(x: 110, y: 0, width: 240, height: 200))!)
    _ = hStitcher.ingest(frame: wideCanvas.cropping(to: CGRect(x: 220, y: 0, width: 240, height: 200))!)
    if let hFinal = hStitcher.renderFinalImage() {
        check(hFinal.height == 200 && abs(hFinal.width - 460) <= 4, "横向长截图应正确拼接宽度 ~460×200，实际: \(hFinal.width)×\(hFinal.height)")
    } else {
        check(false, "横向长截图应成功导出合成图")
    }

    // 6) RecordingOverlayCompositor 实时画笔合成与激光自动过期 + RecordingOptions 自定义 GIF 宽度
    let comp = RecordingOverlayCompositor(isEnabled: false)
    comp.beginLiveStroke(normalizedPoint: CGPoint(x: 0.2, y: 0.5), isLaser: true, at: 1.0)
    comp.appendLiveStrokePoint(CGPoint(x: 0.8, y: 0.5), at: 1.05)
    check(comp.hasActiveVisuals(at: 1.5), "即便关闭点击回显，存在活跃实时画笔时 hasActiveVisuals 仍应为 true")
    check(!comp.hasActiveVisuals(at: 5.0), "激光笔迹超时后 hasActiveVisuals 应恢复为 false")
    comp.clearLiveStrokes()
    let opts = RecordingOptions(gifFPS: 15, gifMaxLongSide: 1280, mp4FPS: 120, mp4FPSMode: .displayNative, mp4Resolution: .high, showsCursor: false, captureSystemAudio: true)
    check(opts.clampedGifFPS == 15 && opts.clampedGifMaxLongSide == 1280 && opts.maxGIFFrames == 450, "15fps GIF 30秒帧上限应为 450 而非 360")
    check(MP4ResolutionPreset.standard.scaledEvenSize(width: 2560, height: 1440) == (1280, 720), "MP4 标准档应等比缩至 1280×720")
    check(MP4ResolutionPreset.high.scaledEvenSize(width: 1200, height: 800) == (1200, 800), "源图小于 1920px 时 MP4 高清档不应放大")
    check(MP4ResolutionPreset.native.scaledEvenSize(width: 2561, height: 1441) == (2560, 1440), "MP4 原画档应保留原生分辨率并偶数对齐")
    check(MP4FrameRateMode.displayNative.resolveFPS(displayMaxFPS: 120, outputWidth: 1920, outputHeight: 1080) == 120, "120Hz 屏高清档应原生输出 120fps")
    check(MP4FrameRateMode.displayNative.resolveFPS(displayMaxFPS: 240, outputWidth: 1920, outputHeight: 1080) == 120, "240Hz 屏应安全封顶 120fps")
    check(MP4FrameRateMode.displayNative.resolveFPS(displayMaxFPS: 120, outputWidth: 3840, outputHeight: 2160) == 60, "超 2560px 原画应自动稳帧 60fps 防硬件掉帧")
    let br30 = RecordingOptions.recommendedMP4Bitrate(width: 1920, height: 1080, fps: 30)
    let br60 = RecordingOptions.recommendedMP4Bitrate(width: 1920, height: 1080, fps: 60)
    let br120 = RecordingOptions.recommendedMP4Bitrate(width: 1920, height: 1080, fps: 120)
    check(br30 < br60 && br60 < br120 && br120 <= 32_000_000, "MP4 码率应随 30→60→120fps 平滑抬升且不超 32Mbps 上限")

    // 验证 120fps 高精度 60_000 时基零拷贝 CVPixelBuffer 编码（帧间隔 8.33ms 不被降帧）
    let dir120 = FileManager.default.temporaryDirectory.appendingPathComponent("MSnip120-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir120, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir120) }
    let url120 = dir120.appendingPathComponent("pro120.mp4")
    let enc120 = MediaClipEncoder(format: .mp4, outputURL: url120, options: RecordingOptions(mp4FPSMode: .displayNative, mp4Resolution: .high), targetMP4FPS: 120)
    var pb120: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, nil, &pb120)
    if let pb120 {
        for i in 0..<6 {
            check(enc120.appendPixelBuffer(pb120, at: Double(i) * (1.0 / 120.0)), "120fps 零拷贝帧应逐帧写入成功")
        }
    }
    check(enc120.capturedFrameCount == 6, "120fps 8.33ms 间隔应完整采集全部 6 帧，实际: \(enc120.capturedFrameCount)")
    enc120.cancel()
}

private func makeFourQuadrantImage(w: Int, h: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // CoreGraphics 原点左下，上方 y=h/2..h 对应视觉顶部
    ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.08, blue: 0.08, alpha: 1)); ctx.fill(CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2))       // 视觉左上：红
    ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.90, blue: 0.12, alpha: 1)); ctx.fill(CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2))   // 视觉右上：绿
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.25, blue: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w / 2, height: h / 2))           // 视觉左下：蓝
    ctx.setFillColor(CGColor(srgbRed: 0.95, green: 0.85, blue: 0.10, alpha: 1)); ctx.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2))       // 视觉右下：黄
    return ctx.makeImage()!
}

private func makeTexturedStripCanvas(width: Int, height: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for row in stride(from: 8, to: height - 10, by: 18) {
        let r = CGFloat((row * 37) % 200) / 255.0
        let g = CGFloat((row * 73) % 200) / 255.0
        let b = CGFloat((row * 113) % 200) / 255.0
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        let barW = 40 + ((row * 29) % (width - 60))
        ctx.fill(CGRect(x: 16, y: row, width: barW, height: 9))
    }
    return ctx.makeImage()!
}

private func makeHorizontalTexturedCanvas(width: Int, height: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    for col in stride(from: 8, to: width - 10, by: 18) {
        let r = CGFloat((col * 41) % 200) / 255.0
        let g = CGFloat((col * 83) % 200) / 255.0
        let b = CGFloat((col * 127) % 200) / 255.0
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        let barH = 36 + ((col * 31) % (height - 56))
        ctx.fill(CGRect(x: col, y: 14, width: 9, height: barH))
    }
    return ctx.makeImage()!
}
