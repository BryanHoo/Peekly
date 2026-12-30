import AppKit
import CoreGraphics
import Foundation
import MSnipCore

var passedCount = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
    if !condition() {
        fputs("❌ Test failed (\(file):\(line)): \(message)\n", stderr)
        exit(1)
    }
    passedCount += 1
}

private func testGeometry() {
    let r = Geometry.normalizedRect(from: CGPoint(x: 120, y: 90), to: CGPoint(x: 20, y: 30))
    check(r == CGRect(x: 20, y: 30, width: 100, height: 60), "反向拖拽应生成标准化正宽高矩形")

    let sq = Geometry.squareConstrainedEnd(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 50, y: -10))
    check(sq == CGPoint(x: 50, y: -30), "Shift 正方形约束应取较长边并保留象限符号")

    let asp = ResizeHandle.bottomRight.resizedRect(from: CGRect(x: 10, y: 20, width: 100, height: 50), delta: CGPoint(x: 50, y: 10), preserveAspect: true)
    check(abs(asp.width - 150) < 0.01 && abs(asp.height - 75) < 0.01 && asp.origin == CGPoint(x: 10, y: 20), "Shift 拖拽选区控制柄应锁定原宽高比")

    let snapped = Geometry.angleSnappedEnd(from: .zero, to: CGPoint(x: 100, y: 8))
    check(abs(snapped.y) < 0.01 && snapped.x > 99, "接近水平的线段按 Shift 应吸附到 0°")

    let d = Geometry.distanceToSegment(point: CGPoint(x: 50, y: 12), a: CGPoint(x: 0, y: 0), b: CGPoint(x: 100, y: 0))
    check(abs(d - 12.0) < 0.001, "点到线段距离应等于垂距")

    // 按比例缩放居中：扁长图放进较高的栏位上下留白，竖长图左右留白，比例相同铺满，不放大时小图按原尺寸居中
    func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1e-6 && abs(a.minY - b.minY) < 1e-6 && abs(a.width - b.width) < 1e-6 && abs(a.height - b.height) < 1e-6
    }
    let wide = Geometry.aspectFitUnitRect(content: CGSize(width: 600, height: 100), container: CGSize(width: 460, height: 300))
    check(near(wide, CGRect(x: 0, y: (1 - 460.0 / 6 / 300) / 2, width: 1, height: 460.0 / 6 / 300)), "扁长图应铺满宽度、上下等量留白")
    let tall = Geometry.aspectFitUnitRect(content: CGSize(width: 100, height: 400), container: CGSize(width: 400, height: 200))
    check(near(tall, CGRect(x: 0.4375, y: 0, width: 0.125, height: 1)), "竖长图应铺满高度、左右等量留白")
    check(near(Geometry.aspectFitUnitRect(content: CGSize(width: 40, height: 30), container: CGSize(width: 400, height: 300)),
               CGRect(x: 0, y: 0, width: 1, height: 1)), "比例相同的图应铺满")
    check(near(Geometry.aspectFitUnitRect(content: CGSize(width: 100, height: 50), container: CGSize(width: 400, height: 200), allowUpscale: false),
               CGRect(x: 0.375, y: 0.375, width: 0.25, height: 0.25)), "不放大时小图应按原尺寸居中")
    check(near(Geometry.aspectFitUnitRect(content: .zero, container: CGSize(width: 400, height: 300)), CGRect(x: 0, y: 0, width: 1, height: 1)),
          "尺寸为 0 时应返回整块")

    let arrow = Geometry.arrowGeometry(from: .zero, to: CGPoint(x: 100, y: 0), lineWidth: 4.0)
    check(arrow != nil && arrow!.shaftEnd.x < 100.0 && arrow!.headPoints[0] == CGPoint(x: 100, y: 0), "箭杆终点应缩入箭头内部防穿模")
}

private func testAnnotationsAndHitTesting() {
    let style = AnnotationStyle(color: RGBAColor.presets[0], lineWidth: 4.0)
    var rectObj = Annotation(payload: .rect(CGRect(x: 20, y: 20, width: 100, height: 80)), style: style)
    check(!rectObj.isTrivial, "正常尺寸矩形不应判定为退化图形")
    check(rectObj.hitTest(CGPoint(x: 20, y: 50)), "矩形左边框应命中")
    check(!rectObj.hitTest(CGPoint(x: 70, y: 60)), "空心矩形中心空白处不应命中")

    rectObj.translate(dx: 15, dy: -5)
    check(rectObj.hitTest(CGPoint(x: 35, y: 45)), "平移后新边框应命中")

    let ellipseObj = Annotation(payload: .ellipse(CGRect(x: 0, y: 0, width: 200, height: 100)), style: style)
    check(ellipseObj.hitTest(CGPoint(x: 200, y: 50)), "椭圆右极点应命中轮廓")
    check(!ellipseObj.hitTest(CGPoint(x: 100, y: 50)), "椭圆圆心不应命中描边轮廓")

    let tiny = Annotation(payload: .rect(CGRect(x: 0, y: 0, width: 1, height: 1)), style: style)
    check(tiny.isTrivial, "1x1 误触图形应判定为退化丢弃")
}

private func testDocumentUndoRedoAndDelete() {
    var doc = AnnotationDocument()
    let style = AnnotationStyle()
    let a1 = Annotation(payload: .rect(CGRect(x: 10, y: 10, width: 40, height: 40)), style: style)
    let a2 = Annotation(payload: .arrow(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 80, y: 80)), style: style)

    doc.append(a1)
    doc.append(a2)
    check(doc.objects.count == 2 && doc.canUndo && !doc.canRedo, "追加两个对象后应可撤销")

    // 单独删除第一个对象，且一步撤销可恢复
    doc.remove(at: 0)
    check(doc.objects.count == 1 && doc.objects[0].id == a2.id, "Delete 应仅删除目标对象")
    check(doc.undo(), "删除后应支持一步撤销恢复")
    check(doc.objects.count == 2 && doc.objects[0].id == a1.id, "撤销后被删对象应原位恢复")
    check(doc.redo() && doc.objects.count == 1, "重做后应再次移除")

    // 连续拖拽事务合并为一步撤销
    doc.beginTransaction()
    doc.updateWithoutHistory(at: 0) { $0.translate(dx: 5, dy: 5) }
    doc.updateWithoutHistory(at: 0) { $0.translate(dx: 10, dy: 10) }
    doc.commitTransaction(changed: true)
    check(doc.undo(), "整段拖拽应合并为一步撤销")
    if case .arrow(let from, _, _) = doc.objects[0].payload {
        check(from == .zero, "撤销拖拽后应回到拖拽前初始位置")
    } else {
        check(false, "对象类型不应改变")
    }
}

private func testRetinaExportOrientationAndAnnotationBaking() {
    // 构造一张 100x80 物理像素（对应 50x40 @ 2x Retina）测试图：上半部纯蓝、下半部纯绿
    let w = 100, h = 80
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // 标准 CGContext 原点在左下：y in 0..<40 是图像下半部（绿），y in 40..<80 是上半部（蓝）
    ctx.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: 40))
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 40, width: w, height: 40))

    let srcImage = ctx.makeImage()!
    let sampler = PixelSampler(cgImage: srcImage)

    // 在逻辑选区 (0, 0, 50, 40) 的左上角 (5, 5) 画一条纯红粗线到 (45, 5)
    let redLine = Annotation(
        payload: .line(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 45, y: 5)),
        style: AnnotationStyle(color: RGBAColor(255, 0, 0), lineWidth: 4.0)
    )
    let exported = AnnotationRenderer.bakeExportImage(
        sampler: sampler,
        selection: CGRect(x: 0, y: 0, width: 50, height: 40),
        imageScale: 2.0,
        annotations: [redLine]
    )
    check(exported != nil && exported!.width == 100 && exported!.height == 80, "2x Retina 导出必须保留完整物理像素尺寸")

    let outSampler = PixelSampler(cgImage: exported!)
    // 校验顶部红线像素 (px: 50, py: 10) 为红色
    let topRed = outSampler.sampleColor(px: 50, py: 10).components ?? []
    check(topRed.count >= 3 && topRed[0] > 0.8 && topRed[2] < 0.2, "左上角逻辑 y=5 处应渲染出红色直线")

    // 校验上半部未画线处 (px: 50, py: 25) 仍为蓝色（证明底图未上下颠倒）
    let upperBlue = outSampler.sampleColor(px: 50, py: 25).components ?? []
    check(upperBlue.count >= 3 && upperBlue[2] > 0.8 && upperBlue[1] < 0.2, "图像上半部应保持蓝色不颠倒")

    // 校验下半部 (px: 50, py: 65) 仍为绿色
    let lowerGreen = outSampler.sampleColor(px: 50, py: 65).components ?? []
    check(lowerGreen.count >= 3 && lowerGreen[1] > 0.8 && lowerGreen[2] < 0.2, "图像下半部应保持绿色不颠倒")
}

private func testFlippedNSViewDrawsCGImageUpright() {
    // 回归测试：验证在 isFlipped=true 的 NSView 中使用 respectFlipped=true 绘制截屏图像不会上下倒置或镜像
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // 左上角 (x: 0..<10, CG y: 10..<20) 涂纯红，其余涂纯黑
    ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 10, width: 10, height: 10))
    let cg = ctx.makeImage()!

    final class ProbeFlippedView: NSView {
        let nsImage: NSImage
        init(cg: CGImage) {
            self.nsImage = NSImage(cgImage: cg, size: NSSize(width: 20, height: 20))
            super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            nsImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0, respectFlipped: true, hints: nil)
        }
    }

    let view = ProbeFlippedView(cg: cg)
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)

    // 离屏位图也可能使用 Retina backing scale，按实际像素采样各象限中心。
    let left = rep.pixelsWide / 4, right = rep.pixelsWide * 3 / 4
    let top = rep.pixelsHigh / 4, bottom = rep.pixelsHigh * 3 / 4
    let topLeft = rep.colorAt(x: left, y: top)!
    let bottomLeft = rep.colorAt(x: left, y: bottom)!
    let topRight = rep.colorAt(x: right, y: top)!
    check(topLeft.redComponent > 0.8 && topLeft.blueComponent < 0.2, "左上角像素应保持红色（不上下倒置）")
    check(bottomLeft.redComponent < 0.2, "左下角像素应保持黑色")
    check(topRight.redComponent < 0.2, "右上角像素应保持黑色（不左右镜像）")
}

private func testVisualDetectorFindsNestedCardAndButton() {
    // 构造 400x300 @ 1x 模拟界面（左上角逻辑原点）：
    // - 深灰窗口底色 (30, 30, 35)
    // - 居中白色卡片: (60, 50, 280, 200)
    // - 卡片内蓝色按钮: (140, 120, 120, 44)
    let w = 400, h = 300
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // 翻转 CGContext 使绘图坐标与左上角原点一致
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)

    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

    let cardRect = CGRect(x: 60, y: 50, width: 280, height: 200)
    ctx.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1))
    ctx.fill(cardRect)

    let buttonRect = CGRect(x: 140, y: 120, width: 120, height: 44)
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.48, blue: 0.96, alpha: 1))
    ctx.fill(buttonRect)

    let sampler = PixelSampler(cgImage: ctx.makeImage()!)
    let winBounds = CGRect(x: 0, y: 0, width: w, height: h)

    // 光标停在蓝色按钮中心 (200, 142)：应按从小到大顺序识别出 [按钮框, 白色卡片框]
    let hierarchyAtBtn = VisualDetector.detectVisualRects(
        at: CGPoint(x: 200, y: 142),
        within: winBounds,
        sampler: sampler,
        scale: 1.0
    )
    check(hierarchyAtBtn.count >= 2, "停在嵌套按钮内部应至少识别出『内层按钮 + 外层卡片』两级矩阵")
    let first = hierarchyAtBtn[0]
    let second = hierarchyAtBtn[1]
    check(
        abs(first.minX - buttonRect.minX) <= 2 &&
        abs(first.minY - buttonRect.minY) <= 2 &&
        abs(first.width - buttonRect.width) <= 4 &&
        abs(first.height - buttonRect.height) <= 4,
        "第 1 层（最小矩阵）应精准吸附内层蓝色按钮: got \(first)"
    )
    check(
        abs(second.minX - cardRect.minX) <= 2 &&
        abs(second.minY - cardRect.minY) <= 2 &&
        abs(second.width - cardRect.width) <= 4 &&
        abs(second.height - cardRect.height) <= 4,
        "第 2 层（父容器矩阵）应精准吸附外层白色卡片: got \(second)"
    )

    // 验证相似矩形去重与从小到大归一化
    let merged = VisualDetector.normalizeHierarchy([
        winBounds,
        CGRect(x: 141, y: 121, width: 119, height: 43),
        buttonRect,
        cardRect
    ])
    check(merged.count == 3, "误差 <5pt 的重复框应自动合并为单一矩阵层级")
    check(merged[0].width < merged[1].width && merged[1].width < merged[2].width, "层级栈必须严格按从小到大排列")
}

private func testVisualDetectorRejectsPhantomCrosshairsAndFindsOutlinedBox() {
    let w = 420, h = 300
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)

    // 深色背景 + 同底色 1pt 细线描边大卡片 (50, 30, 320, 230)
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let card = CGRect(x: 50, y: 30, width: 320, height: 230)
    ctx.setStrokeColor(CGColor(srgbRed: 0.42, green: 0.42, blue: 0.46, alpha: 1))
    ctx.setLineWidth(1.0)
    ctx.stroke(card.insetBy(dx: 0.5, dy: 0.5))

    // 在卡片内放入互不闭合的干扰色块（左侧头像块 + 上方短标签），测试十字射线不会误拼幽灵框
    ctx.setFillColor(CGColor(srgbRed: 0.90, green: 0.35, blue: 0.30, alpha: 1))
    ctx.fill(CGRect(x: 74, y: 95, width: 36, height: 42))
    ctx.setFillColor(CGColor(srgbRed: 0.30, green: 0.75, blue: 0.45, alpha: 1))
    ctx.fill(CGRect(x: 185, y: 52, width: 64, height: 22))

    let sampler = PixelSampler(cgImage: ctx.makeImage()!)
    let winBounds = CGRect(x: 0, y: 0, width: w, height: h)
    // 光标位于 (210, 116)：水平正对左侧红块，垂直正对上方绿条，但不处于任何小闭合框内
    let hits = VisualDetector.detectVisualRects(
        at: CGPoint(x: 210, y: 116),
        within: winBounds,
        sampler: sampler,
        scale: 1.0
    )
    check(hits.count == 1, "十字干扰块不应拼出幽灵矩形，应唯一识别出外层 1pt 描边卡片，实际得到: \(hits)")
    if let only = hits.first {
        check(
            abs(only.minX - card.minX) <= 3 && abs(only.width - card.width) <= 6,
            "1pt 细线描边同底色卡片应被精准识别: got \(only)"
        )
    }
}

func testWindowPlacementFollowsTargetScreen() {
    let primary = CGRect(x: 0, y: 0, width: 1920, height: 1055)
    let secondary = CGRect(x: 1920, y: 0, width: 2560, height: 1415)
    let minSz = CGSize(width: 640, height: 420)
    let defSz = CGSize(width: 840, height: 520)

    // 1) 上次在主屏保存过位置，现在在副屏打开双栏翻译：必须跟随到副屏居中，且保留用户习惯尺寸
    let savedOnPrimary = CGRect(x: 120, y: 180, width: 960, height: 600)
    let onSecondary = WindowPlacementGeometry.resolveFrame(
        saved: savedOnPrimary, defaultSize: defSz, minSize: minSz, targetVisibleFrame: secondary
    )
    check(secondary.contains(onSecondary), "跨屏打开应落在副屏内，实际: \(onSecondary)")
    check(onSecondary.size == CGSize(width: 960, height: 600), "跨屏后应保留用户记忆尺寸，实际: \(onSecondary.size)")
    check(abs(onSecondary.midX - secondary.midX) <= 1 && abs(onSecondary.midY - secondary.midY) <= 1,
          "跨屏后应在目标屏居中，实际: \(onSecondary)")

    // 2) 在同一屏幕再次打开：恢复用户记忆坐标
    let onPrimary = WindowPlacementGeometry.resolveFrame(
        saved: savedOnPrimary, defaultSize: defSz, minSize: minSz, targetVisibleFrame: primary
    )
    check(onPrimary == savedOnPrimary, "同屏再次打开应恢复记忆位置，实际: \(onPrimary)")

    // 3) 记忆尺寸比小副屏更大时自动夹紧在目标屏可视区内
    let smallScreen = CGRect(x: -1280, y: 0, width: 1280, height: 720)
    let savedHuge = CGRect(x: 100, y: 100, width: 1600, height: 900)
    let onSmall = WindowPlacementGeometry.resolveFrame(
        saved: savedHuge, defaultSize: defSz, minSize: minSz, targetVisibleFrame: smallScreen
    )
    check(onSmall == smallScreen, "超出小屏尺寸时应夹紧至目标屏可视区，实际: \(onSmall)")

    // 4) 窗口已可见：在同屏不挪动，在另一块屏幕时自动迁回目标屏居中
    check(WindowPlacementGeometry.repositionVisibleFrame(savedOnPrimary, onto: primary) == nil,
          "窗口已在当前目标屏时不应无故挪动")
    let moved = WindowPlacementGeometry.repositionVisibleFrame(savedOnPrimary, onto: secondary)
    check(moved != nil && secondary.contains(moved!) && moved!.size == savedOnPrimary.size,
          "窗口可见但停在主屏时，在副屏触发应迁回副屏并保持尺寸，实际: \(String(describing: moved))")

    // 5) 文本翻译浮窗「固定位置」：首次打开在屏幕视觉中央；拖动记忆后同屏按顶边 maxY 锁位（短词/长段不漂移）；跨屏居中并保留宽度
    let tDef = CGSize(width: 450, height: 260)
    let tMin = CGSize(width: 410, height: 230)
    let firstFixed = WindowPlacementGeometry.resolveTopAnchoredFrame(
        saved: nil, defaultSize: tDef, minSize: tMin, targetVisibleFrame: primary
    )
    check(primary.contains(firstFixed) && abs(firstFixed.midX - primary.midX) <= 1,
          "固定位置首次打开应在屏幕水平居中，实际: \(firstFixed)")
    check(firstFixed.size == tDef, "首次打开应采用默认尺寸，实际: \(firstFixed.size)")

    // 用户把高 520pt 的翻译窗拖到右上（maxY = 780，x = 900），下次以 260pt 初始高度打开时顶边仍锁定在 780
    let draggedTall = CGRect(x: 900, y: 260, width: 520, height: 520)
    let restoredShort = WindowPlacementGeometry.resolveTopAnchoredFrame(
        saved: draggedTall, defaultSize: tDef, minSize: tMin, targetVisibleFrame: primary
    )
    check(restoredShort.origin.x == 900 && restoredShort.width == 520 && restoredShort.height == 260,
          "同屏恢复固定位置应保留 X、记忆宽度与初始高度，实际: \(restoredShort)")
    check(restoredShort.maxY == 780, "短内容重新打开时顶边应锚定在记忆 maxY=780，实际: \(restoredShort.maxY)")

    // 跨到副屏时应居中在副屏且保留记忆宽度 520
    let fixedOnSecondary = WindowPlacementGeometry.resolveTopAnchoredFrame(
        saved: draggedTall, defaultSize: tDef, minSize: tMin, targetVisibleFrame: secondary
    )
    check(secondary.contains(fixedOnSecondary) && fixedOnSecondary.width == 520 && abs(fixedOnSecondary.midX - secondary.midX) <= 1,
          "跨屏打开固定位置应在副屏水平居中并保留记忆宽度，实际: \(fixedOnSecondary)")

    // 6) 「跟随鼠标」模式：靠近屏幕左下角时自动夹紧在可视区安全边距内
    let nearBottomEdge = WindowPlacementGeometry.resolveCursorAnchoredFrame(
        near: CGPoint(x: 40, y: 20), savedWidth: 480, defaultSize: tDef, minSize: tMin, targetVisibleFrame: primary
    )
    check(nearBottomEdge.minX >= primary.minX + 12 && nearBottomEdge.minY >= primary.minY + 12 && nearBottomEdge.width == 480,
          "跟随鼠标靠底边弹出时应夹紧在屏幕安全边距内并保留习惯宽度，实际: \(nearBottomEdge)")
}

func testToastDurationAndHistoryLimit() {
    // 1) 通知停留时间解析、钳位与 0 关闭行为
    check(ToastDurationPolicy.parse("0", fallback: 2.0) == 0.0, "0 应解析为关闭通知")
    check(ToastDurationPolicy.parse("", fallback: 2.0) == 0.0, "留空应解析为关闭通知")
    check(ToastDurationPolicy.parse("1.5s", fallback: 2.0) == 1.5, "带单位小数应正常解析")
    check(ToastDurationPolicy.parse("45", fallback: 2.0) == 30.0, "超过上限应钳位到 30 秒")
    check(ToastDurationPolicy.parse("-3", fallback: 2.0) == 0.0, "负数应钳位到 0")
    check(ToastDurationPolicy.parse("abc", fallback: 3.5) == 3.5, "非法输入应保留原值")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 0, isInteractive: false) == nil, "0 秒时常规通知应返回 nil 跳过显示")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 0, isInteractive: true) == nil, "0 秒时普通交互通知应返回 nil 跳过显示")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 0, isInteractive: false, keepWhenMuted: true) == 2.3, "0 秒时报错/关键提示应保留显示")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 0, isInteractive: true, keepWhenMuted: true) == 5.0, "0 秒时带按钮报错/关键提示应保留较长停留")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 2.0, isInteractive: false) == 2.0, "常规通知应严格使用配置秒数")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 2.0, isInteractive: true) == 4.0, "带按钮通知应适当延长便于点击")
    check(ToastDurationPolicy.resolvedHoldSeconds(configured: 10.0, isInteractive: true) == 12.0, "交互通知延长后应封顶 12 秒")
    check(ToastDurationPolicy.pendingDelaySeconds(configured: 0.0) > 0.0, "关闭常规通知时耗时任务提示应延迟弹出以避免快任务闪现")
    check(ToastDurationPolicy.pendingDelaySeconds(configured: 2.0) == 0.0, "开启常规通知时耗时任务提示应立即弹出")
    check(ToastDurationPolicy.stepped(from: 2.0, delta: -1) == 1.5 && ToastDurationPolicy.stepped(from: 2.0, delta: 1) == 2.5, "5 秒以内应按 0.5 秒对称步进")
    check(ToastDurationPolicy.stepped(from: 5.0, delta: 1) == 6.0 && ToastDurationPolicy.stepped(from: 6.0, delta: -1) == 5.0, "5 秒以上应按 1 秒对称步进")
    check(ToastDurationPolicy.stepped(from: 5.0, delta: -1) == 4.5 && ToastDurationPolicy.stepped(from: 0.0, delta: -1) == 0.0, "边界步进应正确钳位")

    // 2) 历史截图保留数量解析、步进、动态裁剪与 0 关闭行为
    check(CaptureHistoryLimitPolicy.stepped(from: 15, delta: -1) == 10 && CaptureHistoryLimitPolicy.stepped(from: 15, delta: 1) == 20, "历史数量应按 5 张步进")
    check(CaptureHistoryLimitPolicy.stepped(from: 3, delta: -1) == 0 && CaptureHistoryLimitPolicy.stepped(from: 198, delta: 1) == 200, "历史数量步进应正确钳位至 0–200")
    check(CaptureHistoryLimitPolicy.parse("0", fallback: 15) == 0, "0 应关闭历史记录")
    check(CaptureHistoryLimitPolicy.parse("", fallback: 15) == 0, "留空应关闭历史记录")
    check(CaptureHistoryLimitPolicy.parse("999", fallback: 15) == 200, "超过上限应钳位到 200")
    check(CaptureHistoryLimitPolicy.parse("bad", fallback: 30) == 30, "非法文本应保留原值")

    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("msnip_hist_limit_\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: dir) }
    let ring = CaptureHistoryRing(directoryURL: dir, maxCount: 5)
    let ctx = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 160,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
    let img = ctx.makeImage()!
    for _ in 0..<5 { _ = ring.record(cgImage: img, scaleFactor: 1.0) }
    ring.flushPendingWrites()
    check(ring.entries.count == 5, "上限 5 时应保留 5 条，实际 \(ring.entries.count)")

    // 动态调小上限：立即裁剪旧条目并删盘
    let evictedID = ring.entries.last!.id
    let evictedFile = dir.appendingPathComponent(ring.entries.last!.fileName)
    ring.updateMaxCount(2)
    ring.flushPendingWrites()
    check(ring.entries.count == 2 && !ring.entries.contains(where: { $0.id == evictedID }), "上限调小至 2 应裁剪最旧条目")
    check(!fm.fileExists(atPath: evictedFile.path), "被裁剪条目的磁盘图片应同步删除")

    // 设为 0：立即清空，且后续 record 不再写入
    ring.updateMaxCount(0)
    ring.flushPendingWrites()
    check(ring.entries.isEmpty, "上限设为 0 应清空全部历史")
    check(ring.record(cgImage: img, scaleFactor: 1.0) == nil && ring.entries.isEmpty, "上限为 0 时不应再记录新历史")
}

try testRegressionProperties()
testPeeklyStorage()
testInputEventSafety()
testKeylessTranslation()
testStorageAndExportFailures()
testTemporaryMediaRetention()
testTranslationCacheProvenance()
try testSaveAndPasteSafety()
testGeometry()
testImageProperties()
testGeometryProperties()
testWindowPlacementFollowsTargetScreen()
testToastDurationAndHistoryLimit()
testAnnotationsAndHitTesting()
testDocumentUndoRedoAndDelete()
testRetinaExportOrientationAndAnnotationBaking()
testFlippedNSViewDrawsCGImageUpright()
testVisualDetectorFindsNestedCardAndButton()
testVisualDetectorRejectsPhantomCrosshairsAndFindsOutlinedBox()
testVisualDetectorRoundedLowContrastAndBoundaryFilter()
testColorSamplingAndRoundedBake()
testCaptureColorSpaceNormalizationAndSampling()
testPixelCaliperMeasurement()
testShortcutPresetsOverridesAndCanvasSwap()
testScrollStitcherWithStickyChromeAndBackscroll()
testOCRTextFormatterModes()
testOCRProperties()
testOCRLayoutRegressions()
testMilestone1AnnotationUpgrades()
testMilestone3To5Features()
testWindowCapsuleAndRecordingHUD()
testScrollStitcherSidebarFastJumpAndRecovery()
testScrollStitcherRealWorldPages()
testScrollStitcherPageEffects()
testScrollContextBand()
testScrollContextEdges()
testScrollPanelCoverage()
testScrollPanelTransferEdge()
testScrollSidebarExposure()
testScrollViewTrackerEvidence()
testScrollMotionEvidence()
testScrollLayoutGuides()
testScrollForegroundLayout()
testScrollInputActivity()
testScrollAutoPilot()
testTranslationConfigAndModels()
testReplaceTargetLang()
testAnnotationEraserAndLatexModels()
testV030Features()
testV031Features()
testAutomaticCopyPolicy()
testSelectionTrigger()
testCollageAlignmentAndAspectRatios()
testReviewHardening()
testDiagnosticLog()
testLocalization()
testUpdateCheck()
testAutoSnapPolicy()
testPanelSnapping()
testSnapGlide()
testCollageExportSizing()
testTranslationPatchLayout()
testRowLabelMatcher()
testVisionWorkerAndIdleGuards()
testAnnotationEditingUpgrades()
testSharedAnnotationInput()
testMediaClipEditingAndConversion()
testInputReplacementCore()
testCaptureWatermarkAndQR()
print("✅ All \(passedCount) assertions in MSnipTests passed!")
