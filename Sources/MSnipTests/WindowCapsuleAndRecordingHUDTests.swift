import AppKit
import CoreGraphics
import Foundation
import MSnipCore

func testWindowCapsuleAndRecordingHUD() {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // 1) 独立窗口透明柔和阴影合成测试（四角全透明 Alpha + 底部阴影半透明过渡 + 中心原色不偏）
    let rawWinCtx = CGContext(
        data: nil, width: 200, height: 140, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    rawWinCtx.setFillColor(CGColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1.0))
    rawWinCtx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 200, height: 140), cornerWidth: 16, cornerHeight: 16, transform: nil))
    rawWinCtx.fillPath()
    let rawWinImg = rawWinCtx.makeImage()!

    if let shadowed = BackdropBeautifier.applyTransparentWindowShadow(to: rawWinImg, imageScale: 2.0) {
        check(shadowed.width == 200 + 136 && shadowed.height == 140 + 48 + 88, "2x 独立窗口阴影画布应包含四周标准阴影边距，实际: \(shadowed.width)×\(shadowed.height)")
        if let cfData = shadowed.dataProvider?.data, let ptr = CFDataGetBytePtr(cfData) {
            let bpr = shadowed.bytesPerRow
            let cornerAlpha = ptr[2 * bpr + 2 * 4 + 3]
            let centerOffset = (shadowed.height / 2) * bpr + (shadowed.width / 2) * 4
            let centerAlpha = ptr[centerOffset + 3]
            let bottomShadowY = shadowed.height - 76
            let bottomShadowAlpha = ptr[bottomShadowY * bpr + (shadowed.width / 2) * 4 + 3]
            check(cornerAlpha == 0, "独立窗口导出 PNG 最外角必须为全透明 Alpha=0，实际: \(cornerAlpha)")
            check(centerAlpha == 255, "窗口中心内容区域应保持完全不透明 Alpha=255")
            check(bottomShadowAlpha > 8 && bottomShadowAlpha < 180, "窗口下边缘外侧应呈现半透明柔和阴影过渡，实际 Alpha: \(bottomShadowAlpha)")
        }
    } else {
        check(false, "applyTransparentWindowShadow 不应返回 nil")
    }

    // 2) 圆角胶囊底色文字标注（排版加宽、Codable 兼容与烘焙底色验证）
    let plainSz = AnnotationRenderer.measureText("重点批注", fontSize: 18, capsule: false)
    let capSz = AnnotationRenderer.measureText("重点批注", fontSize: 18, capsule: true)
    check(capSz.width > plainSz.width + 8 && capSz.height > plainSz.height + 4, "胶囊底色文字应包含均衡圆角内边距")

    let darkBgCtx = CGContext(
        data: nil, width: 320, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    darkBgCtx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1.0))
    darkBgCtx.fill(CGRect(x: 0, y: 0, width: 320, height: 160))
    let darkBg = darkBgCtx.makeImage()!
    let bgSampler = PixelSampler(cgImage: darkBg)

    // 普通标注中的交叠笔画也要和编辑时的实心字一致，描边不能穿过笔画内部。
    let text = "嘎A"
    let origin = CGPoint(x: 8, y: 2)
    let size = AnnotationRenderer.measureText(text, fontSize: 56)
    let note = Annotation(payload: .text(origin: origin, content: text, measuredSize: size),
                          style: AnnotationStyle(color: RGBAColor(255, 255, 255), fontSize: 56))
    let exported = AnnotationRenderer.bakeExportImage(sampler: bgSampler, selection: CGRect(x: 0, y: 0, width: 160, height: 80),
                                                     imageScale: 2, annotations: [note])!
    let raster = PixelSampler(cgImage: exported)
    darkBgCtx.translateBy(x: 0, y: 160)
    darkBgCtx.scaleBy(x: 2, y: -2)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: darkBgCtx, flipped: true)
    (text as NSString).draw(at: origin, withAttributes: [
        .font: NSFont.systemFont(ofSize: 56, weight: .semibold), .foregroundColor: NSColor.white
    ])
    NSGraphicsContext.restoreGraphicsState()
    let editor = PixelSampler(cgImage: darkBgCtx.makeImage()!)
    var ink = 0, gaps = 0
    for y in 0..<160 {
        for x in 0..<320 where editor.sampleRGB(px: x, py: y).0 >= 253 {
            ink += 1
            if raster.sampleRGB(px: x, py: y).0 < 230 { gaps += 1 }
        }
    }
    check(ink > 1000 && gaps * 100 < ink, "标注前景应完整覆盖笔画交点，缺失像素 \(gaps)/\(ink)")

    let capStyle = AnnotationStyle(color: RGBAColor(255, 59, 48), lineWidth: 3, fontSize: 18, textCapsule: true)
    let capNote = Annotation(
        payload: .text(origin: CGPoint(x: 24, y: 20), content: "修复此处偏移", measuredSize: capSz),
        style: capStyle
    )
    if let bakedCap = AnnotationRenderer.bakeExportImage(
        sampler: bgSampler,
        selection: CGRect(x: 0, y: 0, width: 160, height: 80),
        imageScale: 2.0,
        annotations: [capNote]
    ) {
        let outSampler = PixelSampler(cgImage: bakedCap)
        // 采样胶囊左内侧边缘纯底色区 (28pt, 32pt) -> (56px, 64px)
        let pillEdge = outSampler.sampleRGB(px: 54, py: 52)
        check(pillEdge.0 > 200 && pillEdge.2 < 90, "胶囊文字标签背景应渲染为鲜明预设红底，实际: \(pillEdge)")
    } else {
        check(false, "胶囊底色文字烘焙不应失败")
    }

    // 3) RecordingOverlayCompositor 录屏点击波纹与快捷键胶囊叠加（含空闲零拷贝直通校验）
    let compositor = RecordingOverlayCompositor(isEnabled: true)
    let idleOut = compositor.compositeIfNeeded(onto: darkBg, at: 1.0)
    check(idleOut === darkBg, "无活跃点击或快捷键时录屏合成器应 O(1) 零拷贝直通原帧对象")

    compositor.recordClick(normalizedX: 0.5, normalizedY: 0.5, isRightClick: false, at: 2.0)
    compositor.recordKeyBadge("⌘C", at: 2.0)
    let activeOut = compositor.compositeIfNeeded(onto: darkBg, at: 2.15)
    check(activeOut !== darkBg && activeOut.width == darkBg.width, "存在点击波纹与按键角标时应合成叠加帧")

    // 验证底部居中快捷键角标与波纹过期自动消退
    let expiredOut = compositor.compositeIfNeeded(onto: darkBg, at: 4.0)
    check(expiredOut === darkBg, "点击波纹与按键角标超时消退后应恢复零拷贝直通")

    // 4) 录屏多工具实时标注合成（矩形 / 箭头 / 荧光笔 / 步骤序号 / 胶囊文字 / 聚光灯 / 渐隐自动消退与逻辑比例缩放）
    let richComp = RecordingOverlayCompositor(isEnabled: false)
    richComp.setLogicalSize(CGSize(width: 160, height: 80))
    let items: [RecordingLiveAnnotation] = [
        RecordingLiveAnnotation(
            kind: .spotlight(CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)),
            color: RGBAColor.presets[0], lineWidth: 3, isAutoFade: false, updatedAt: 1.0
        ),
        RecordingLiveAnnotation(
            kind: .rect(CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.4)),
            color: RGBAColor(255, 59, 48), lineWidth: 4, isAutoFade: false, updatedAt: 1.0
        ),
        RecordingLiveAnnotation(
            kind: .arrow(from: CGPoint(x: 0.15, y: 0.8), to: CGPoint(x: 0.45, y: 0.5)),
            color: RGBAColor(0, 122, 255), lineWidth: 4, isAutoFade: true, updatedAt: 1.0
        ),
        RecordingLiveAnnotation(
            kind: .highlighter([CGPoint(x: 0.5, y: 0.25), CGPoint(x: 0.85, y: 0.25)]),
            color: RGBAColor(255, 204, 0), lineWidth: 4, isAutoFade: false, updatedAt: 1.0
        ),
        RecordingLiveAnnotation(
            kind: .step(center: CGPoint(x: 0.75, y: 0.65), tail: CGPoint(x: 0.60, y: 0.55), number: 1),
            color: RGBAColor(52, 199, 89), lineWidth: 4, isAutoFade: false, updatedAt: 1.0
        ),
        RecordingLiveAnnotation(
            kind: .text(origin: CGPoint(x: 0.05, y: 0.6), content: "重点"),
            color: RGBAColor(255, 59, 48), lineWidth: 4, isAutoFade: false, updatedAt: 1.0
        )
    ]
    richComp.setAnnotations(items)
    check(richComp.hasActiveVisuals(at: 1.2), "存在录屏多工具标注时 hasActiveVisuals 应为 true")
    let annotatedFrame = richComp.compositeIfNeeded(onto: darkBg, at: 1.2)
    check(annotatedFrame !== darkBg && annotatedFrame.width == darkBg.width, "多工具录屏标注应成功合成到视频帧")

    // 验证聚光灯遮罩使框外像素变暗、框内保持原亮度
    let brightCtx = CGContext(
        data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    brightCtx.setFillColor(CGColor(srgbRed: 0.90, green: 0.90, blue: 0.90, alpha: 1.0))
    brightCtx.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    let brightImg = brightCtx.makeImage()!
    let spotComp = RecordingOverlayCompositor(isEnabled: false)
    spotComp.setLogicalSize(CGSize(width: 200, height: 100))
    spotComp.setAnnotations([
        RecordingLiveAnnotation(
            kind: .spotlight(CGRect(x: 0.3, y: 0.2, width: 0.4, height: 0.6)),
            color: RGBAColor.presets[0], lineWidth: 3, isAutoFade: true, updatedAt: 2.0
        )
    ])
    let spotOut = spotComp.compositeIfNeeded(onto: brightImg, at: 2.2)
    let spotSampler = PixelSampler(cgImage: spotOut)
    let outsidePx = spotSampler.sampleRGB(px: 10, py: 50)
    let insidePx = spotSampler.sampleRGB(px: 100, py: 50)
    check(insidePx.0 > 215 && outsidePx.0 < 140, "聚光灯应压暗框外区域并保持聚焦区原亮，实际 inside=\(insidePx) outside=\(outsidePx)")
    check(!spotComp.hasActiveVisuals(at: 6.0), "渐隐聚光灯超过 2.6s 后应自动过期并恢复零拷贝")

    // 验证多块重叠聚光灯：交集区域必须保持并集照亮（不得被 even-odd 奇偶规则反相压暗）
    spotComp.setAnnotations([
        RecordingLiveAnnotation(
            kind: .spotlight(CGRect(x: 0.15, y: 0.15, width: 0.45, height: 0.7)),
            color: RGBAColor.presets[0], lineWidth: 3, isAutoFade: false, updatedAt: 3.0
        ),
        RecordingLiveAnnotation(
            kind: .spotlight(CGRect(x: 0.40, y: 0.15, width: 0.45, height: 0.7)),
            color: RGBAColor.presets[1], lineWidth: 3, isAutoFade: false, updatedAt: 3.0
        )
    ])
    let overlapSpotOut = spotComp.compositeIfNeeded(onto: brightImg, at: 3.2)
    let overlapSampler = PixelSampler(cgImage: overlapSpotOut)
    let leftOnlyPx = overlapSampler.sampleRGB(px: 50, py: 50)
    let overlapCenterPx = overlapSampler.sampleRGB(px: 100, py: 50)
    let rightOnlyPx = overlapSampler.sampleRGB(px: 150, py: 50)
    let farOutPx = overlapSampler.sampleRGB(px: 6, py: 50)
    check(
        leftOnlyPx.0 > 215 && overlapCenterPx.0 > 215 && rightOnlyPx.0 > 215 && farOutPx.0 < 140,
        "两块重叠聚光灯的各自区域与交集中心均应保持高亮，框外压暗，实际 left=\(leftOnlyPx) overlap=\(overlapCenterPx) right=\(rightOnlyPx) out=\(farOutPx)"
    )

    // 验证渐隐标注过期后的撤销栈同步裁剪（消除空操作 ⌘Z 与悬空 canUndo）
    let permStroke = RecordingLiveAnnotation(
        kind: .rect(CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)),
        color: RGBAColor.presets[0], lineWidth: 3, isAutoFade: false, updatedAt: 1.0
    )
    let fadeStroke1 = RecordingLiveAnnotation(
        kind: .pen([CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.4, y: 0.4)]),
        color: RGBAColor.presets[1], lineWidth: 3, isAutoFade: true, updatedAt: 1.5
    )
    let fadeStroke2 = RecordingLiveAnnotation(
        kind: .arrow(from: CGPoint(x: 0.3, y: 0.3), to: CGPoint(x: 0.6, y: 0.6)),
        color: RGBAColor.presets[2], lineWidth: 3, isAutoFade: true, updatedAt: 2.0
    )
    var activeAnns = [permStroke, fadeStroke1, fadeStroke2]
    var undoSnaps: [[RecordingLiveAnnotation]] = [[], [permStroke], [permStroke, fadeStroke1]]
    let pruneDiff = RecordingLiveAnnotation.pruneExpiredHistory(
        annotations: &activeAnns, undoStack: &undoSnaps, at: 6.0, fadeDuration: 2.6
    )
    check(pruneDiff.annotationsChanged && pruneDiff.undoChanged, "渐隐笔迹过期时应同时报告画布与撤销栈变化")
    check(activeAnns == [permStroke] && undoSnaps == [[]], "过期渐隐笔迹剔除后撤销栈应只保留一步直达常驻标注前状态，实际深度=\(undoSnaps.count)")

    var onlyFadeAnns = [fadeStroke1, fadeStroke2]
    var onlyFadeUndo: [[RecordingLiveAnnotation]] = [[], [fadeStroke1]]
    _ = RecordingLiveAnnotation.pruneExpiredHistory(
        annotations: &onlyFadeAnns, undoStack: &onlyFadeUndo, at: 6.0, fadeDuration: 2.6
    )
    check(onlyFadeAnns.isEmpty && onlyFadeUndo.isEmpty, "仅绘制渐隐笔迹且全部自然消退后撤销栈应自动归零")

    // 验证静止画面下交互角标 pollTransientHUD 生命周期与 GIF 尾帧强制刷新
    let hudPollComp = RecordingOverlayCompositor(isEnabled: true)
    check(!hudPollComp.pollTransientHUD(at: 1.0), "无交互事件时 pollTransientHUD 应为 false")
    hudPollComp.recordKeyBadge("⌘K", at: 2.0)
    check(hudPollComp.pollTransientHUD(at: 2.5), "快捷键角标显示期内 pollTransientHUD 应返回 true")
    check(hudPollComp.pollTransientHUD(at: 3.5), "快捷键角标刚过期首拍应返回 true 以刷新擦除残影")
    check(!hudPollComp.pollTransientHUD(at: 3.7), "擦除残影后后续轮询应恢复 false 零开销")

    let tmpGIFURL = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-flush-test-\(UUID().uuidString).gif")
    defer { try? FileManager.default.removeItem(at: tmpGIFURL) }
    let gifEnc = MediaClipEncoder(format: .gif, outputURL: tmpGIFURL)
    gifEnc.appendFrame(brightImg, at: 1.000)
    gifEnc.appendFrame(darkBg, at: 1.005)
    check(gifEnc.capturedFrameCount == 1, "常规 5ms 间隔帧应受 GIF 帧率节流保护")
    gifEnc.allowImmediateNextFrame()
    gifEnc.appendFrame(darkBg, at: 1.010)
    check(gifEnc.capturedFrameCount == 2, "allowImmediateNextFrame 应放行清屏后立即结束录制的尾帧")
    gifEnc.cancel()

    // 验证拖拽草稿态（isDraft = true）在鼠标按住期间不会提前过期
    let draftLaser = RecordingLiveAnnotation(
        kind: .pen([CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.8, y: 0.8)]),
        color: RGBAColor.presets[0], lineWidth: 3, isAutoFade: true, updatedAt: 1.0, isDraft: true
    )
    check(draftLaser.isVisible(at: 10.0, fadeDuration: 2.6), "拖拽草稿态的渐隐笔迹在松手前不应超时消失")
    check(draftLaser.opacity(at: 10.0, fadeDuration: 2.6) == 1.0, "拖拽草稿态的不透明度应保持 1.0")

    // 验证 CompactSort 边界、逆序与等键稳定性（与 Swift 标准库 Timsort 语义一致）
    check(([Int]()).compactSorted().isEmpty, "CompactSort 空数组应返回空")
    check([42].compactSorted() == [42], "CompactSort 单元素数组应保持不变")
    var rev = [9, 7, 5, 3, 1, 8, 6, 4, 2, 0]
    rev.compactSort()
    check(rev == [0, 1, 2, 3, 4, 5, 6, 7, 8, 9], "CompactSort 应对乱序数组精确升序排列")
    // 最后一段可能只有一个元素，也可能恰好没有右半段；跨多轮归并仍须按原下标打破平局。
    for count in [2, 3, 8, 9, 17, 33, 129] {
        let keys = (0..<count).map { $0 * 13 % 7 }
        let order = CompactSort.sortedIndices(count: count) { keys[$0] > keys[$1] }
        let expected = keys.indices.sorted { keys[$0] == keys[$1] ? $0 < $1 : keys[$0] > keys[$1] }
        check(order == expected, "CompactSort 在 \(count) 个元素时应完整且稳定地降序归并")
    }
    let pairs = [(2, "a"), (1, "b"), (2, "c"), (1, "d"), (2, "e"), (0, "f"), (1, "g")]
    let stable = pairs.compactSorted { $0.0 < $1.0 }
    check(stable.map(\.1) == ["f", "b", "d", "g", "a", "c", "e"], "CompactSort 必须严格保持相等元素的原始相对顺序")
}
