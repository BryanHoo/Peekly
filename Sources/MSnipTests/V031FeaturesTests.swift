import CoreGraphics
import Foundation
import MSnipCore

func testV031Features() {
    var guardCopy = OverlayDragCopyGuard()
    guardCopy.begin()
    guardCopy.drag()
    guardCopy.end(at: 1)
    check(guardCopy.blocksExternalCopy(at: 1.2, hardwareCommand: false), "松手后拦截外部划词工具复制")
    check(!guardCopy.blocksExternalCopy(at: 1.2, hardwareCommand: true)
          && !guardCopy.blocksExternalCopy(at: 1.25, hardwareCommand: false), "真实按键和超过窗口的复制应放行")
    guardCopy.begin()
    guardCopy.end(at: 1.21)
    check(!guardCopy.blocksExternalCopy(at: 1.22, hardwareCommand: false), "点击不能触发拖选保护")

    // 1) SensitiveTextDetector：精确匹配 API Key / JWT / 邮箱 / 手机号 / 18 位身份证 / IPv4 / 银行卡，忽略环回地址
    let apiHits = SensitiveTextDetector.detect(in: "export OPENAI_API_KEY=sk-proj-AbCdEf1234567890XyZ")
    check(apiHits.count == 1 && apiHits[0].kind == .apiKey && apiHits[0].matchedText.hasPrefix("sk-proj-"), "应精准定位 sk-proj API Key 子串")

    let multiLine = "联系邮箱 dev.user@example.com，手机 138-0013-8000，服务器 192.168.10.24 (本地 127.0.0.1 忽略)"
    let multiHits = SensitiveTextDetector.detect(in: multiLine)
    check(multiHits.map(\.kind) == [.email, .phone, .ipv4], "应按序命中邮箱、手机号与非环回 IP，实际: \(multiHits.map(\.kind))")

    let idHits = SensitiveTextDetector.detect(in: "身份证 11010519900307123X 与 GitHub ghp_1234567890abcdefghij123456")
    check(idHits.count == 2 && idHits[0].kind == .idCard && idHits[1].kind == .apiKey, "18 位身份证不应被误拆成手机号，且应同时命中 ghp_ token")

    let cleanHits = SensitiveTextDetector.detect(in: "Hello MSnip v0.3.1 release notes 2026")
    check(cleanHits.isEmpty, "普通文案不应误报敏感隐私信息")

    // 识字把 @ 认成 0、两侧多出空格时仍算邮箱；网址不算
    let misread = SensitiveTextDetector.detect(in: "会把权益绑死到 dev20480gmail.com 上，或 dev2048 @qq.com")
    check(misread.map(\.kind) == [.email, .email] && misread[0].matchedText == "dev20480gmail.com", "@ 被认错或多出空格的邮箱也应命中，实际 \(misread.map(\.matchedText))")
    check(SensitiveTextDetector.detect(in: "打开 www.qq.com 或 mail.163.com 查看 Outlook.com").isEmpty, "网址和域名本身不应被当成邮箱")
    // 同一个邮箱一处认对，别处认错的写法也找得出来；info 这类常见词不拿来比对
    let cores = SensitiveTextDetector.secretCores(of: SensitiveTextDetector.detect(in: "联系 dev2048@gmail.com 或 info@example.com"))
    check(cores == ["dev2048"], "只取带数字或足够长的用户名，实际 \(cores)")
    let line = "备用 DEV2048＃gmail.com 与 dev2048 以及 dev2048x 和 information"
    let echoes = SensitiveTextDetector.echoes(of: cores, in: line, excluding: SensitiveTextDetector.detect(in: line)).map { String(line[$0]) }
    check(echoes == ["DEV2048", "dev2048"], "应找出同一用户名的其他写法，不误伤相似的普通词，实际 \(echoes)")
    let boxes = SensitiveTextDetector.mergeBoxes([CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.05), CGRect(x: 0.11, y: 0.1, width: 0.2, height: 0.05),
                                                 CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.05)])
    check(boxes.count == 2, "两遍识字给出的同一处框应合并成一个，实际 \(boxes.count)")

    // 2) Spotlight 聚光灯标注：控制柄、碰撞检测与压暗框外渲染
    let spot = Annotation(payload: .spotlight(CGRect(x: 40, y: 30, width: 60, height: 40)), style: AnnotationStyle())
    check(spot.editableHandles().count == 8 && spot.hitTest(CGPoint(x: 70, y: 50)), "聚光灯应支持 8 向控制柄与区域命中")
    let whiteBg = makeSolidTestImage(w: 160, h: 120, r: 1, g: 1, b: 1)
    let spotSampler = PixelSampler(cgImage: whiteBg)
    if let bakedSpot = AnnotationRenderer.bakeExportImage(
        sampler: spotSampler,
        selection: CGRect(x: 0, y: 0, width: 160, height: 120),
        imageScale: 1.0,
        annotations: [spot]
    ) {
        let bs = PixelSampler(cgImage: bakedSpot)
        let inside = bs.sampleRGB(px: 70, py: 50)
        let outside = bs.sampleRGB(px: 10, py: 10)
        check(inside.0 > 245 && outside.0 < 160, "聚光灯框内应保持原亮度、框外应明显压暗: in=\(inside) out=\(outside)")
    } else {
        check(false, "聚光灯标注烘焙导出不应失败")
    }

    // 3) ImageCollageStitcher：横向并排与纵向长图拼接
    let redImg = makeSolidTestImage(w: 120, h: 80, r: 0.9, g: 0.15, b: 0.15)
    let blueImg = makeSolidTestImage(w: 160, h: 80, r: 0.12, g: 0.4, b: 0.95)
    if let hCol = ImageCollageStitcher.stitch(images: [redImg, blueImg], direction: .horizontal, gapPx: 20, padPx: 20) {
        check(hCol.width == 20 * 2 + 120 + 160 + 20 && hCol.height == 20 * 2 + 80, "横向拼图尺寸应精确为 340×120，实际: \(hCol.width)×\(hCol.height)")
    } else {
        check(false, "横向对比拼图应合成成功")
    }
    if let vCol = ImageCollageStitcher.stitch(images: [redImg, blueImg], direction: .vertical, gapPx: 20, padPx: 20) {
        check(vCol.height > vCol.width, "纵向拼图总高应大于总宽，实际: \(vCol.width)×\(vCol.height)")
    } else {
        check(false, "纵向对比拼图应合成成功")
    }

    // 4) SaveFilenameTemplate：占位符渲染与路径穿越安全清洗
    let refDate = Date(timeIntervalSince1970: 1_700_000_000)
    let customName = SaveFilenameTemplate.render(template: "截屏_{w}x{h}_{date}", date: refDate, pixelWidth: 800, pixelHeight: 600, fileExtension: "png")
    check(customName.hasPrefix("截屏_800x600_") && customName.hasSuffix(".png"), "自定义文件名模板应正确替换宽高与日期: \(customName)")
    let evilName = SaveFilenameTemplate.render(template: "../../etc:passwd/bad*name", date: refDate, fileExtension: "jpg")
    check(!evilName.contains("/") && !evilName.contains("..") && !evilName.contains(":") && evilName.hasSuffix(".jpg"), "非法路径字符必须彻底清洗: \(evilName)")

    // 5) BackdropBeautifier：16:9 / 1:1 比例扩展与文字水印
    let card = makeSolidTestImage(w: 200, h: 200, r: 1, g: 1, b: 1)
    if let wideCard = BackdropBeautifier.apply(
        to: card, style: .oceanAurora, imageScale: 1.0,
        aspectRatio: .ratio16x9, watermarkText: "@MSnip"
    ) {
        let ratio = CGFloat(wideCard.width) / CGFloat(wideCard.height)
        check(abs(ratio - (16.0 / 9.0)) < 0.03, "16:9 衬底画幅比例应精准对齐 1.778，实际: \(ratio)")
    } else {
        check(false, "带 16:9 比例与水印的美化衬底应烘焙成功")
    }
    if let squareCard = BackdropBeautifier.apply(
        to: makeSolidTestImage(w: 300, h: 120, r: 1, g: 1, b: 1),
        style: .cleanStudio, imageScale: 1.0, aspectRatio: .ratio1x1
    ) {
        check(abs(squareCard.width - squareCard.height) <= 2, "1:1 衬底画幅宽高应相等: \(squareCard.width)×\(squareCard.height)")
    } else {
        check(false, "1:1 比例美化衬底应烘焙成功")
    }

    // 6) 贴图自适应屏幕边界 + 8 向边角拖拽等比缩放算法
    let screenVF = CGRect(x: 0, y: 40, width: 1440, height: 830)
    let hugeCollage = CGSize(width: 3600, height: 900)
    let fitted = ImageTransform.fittedPinRect(baseSize: hugeCollage, visibleBounds: screenVF)
    check(fitted.zoom < 1.0 && fitted.frame.width <= screenVF.width && fitted.frame.height <= screenVF.height, "超宽多图拼图贴图应自动缩入屏幕可视区: \(fitted)")
    check(screenVF.contains(fitted.frame), "自适应后的贴图必须完全落在屏幕可见区域内: \(fitted.frame)")
    check(abs((fitted.frame.width / fitted.frame.height) - (hugeCollage.width / hugeCollage.height)) < 0.05, "自适应缩放必须严格保持原图宽高比")

    let smallPin = CGSize(width: 320, height: 200)
    let smallFit = ImageTransform.fittedPinRect(baseSize: smallPin, visibleBounds: screenVF)
    check(abs(smallFit.zoom - 1.0) < 0.001 && smallFit.frame.size == smallPin, "小于屏幕的贴图应保持 100% 原始尺寸")

    let pinBounds = CGRect(x: 0, y: 0, width: 300, height: 200)
    check(PinResizeEdge.hitTest(point: CGPoint(x: 4, y: 196), in: pinBounds) == .topLeft, "左上角应命中 .topLeft")
    check(PinResizeEdge.hitTest(point: CGPoint(x: 296, y: 4), in: pinBounds) == .bottomRight, "右下角应命中 .bottomRight")
    check(PinResizeEdge.hitTest(point: CGPoint(x: 298, y: 100), in: pinBounds) == .right, "右侧边缘应命中 .right")
    check(PinResizeEdge.hitTest(point: CGPoint(x: 150, y: 100), in: pinBounds) == nil, "贴图中心区域不应命中缩放热区")

    let initFrame = CGRect(x: 100, y: 200, width: 400, height: 200)
    let resizedBR = ImageTransform.resizedPinFrame(edge: .bottomRight, initialFrame: initFrame, baseSize: CGSize(width: 400, height: 200), delta: CGPoint(x: 200, y: -100))
    check(abs(resizedBR.zoom - 1.5) < 0.01 && abs(resizedBR.frame.minX - initFrame.minX) < 1 && abs(resizedBR.frame.maxY - initFrame.maxY) < 1, "拖拽右下角放大 1.5× 时左上角锚点必须纹丝不动: \(resizedBR)")

    let resizedTL = ImageTransform.resizedPinFrame(edge: .topLeft, initialFrame: initFrame, baseSize: CGSize(width: 400, height: 200), delta: CGPoint(x: -200, y: 100))
    check(abs(resizedTL.zoom - 1.5) < 0.01 && abs(resizedTL.frame.maxX - initFrame.maxX) < 1 && abs(resizedTL.frame.minY - initFrame.minY) < 1, "拖拽左上角放大 1.5× 时右下角锚点必须纹丝不动: \(resizedTL)")

    // 6.1 贴图方向键微移（1pt / 10pt、像素对齐、屏幕边保底不丢窗、多屏跨屏）
    let nudged1 = ImageTransform.nudgedPinOrigin(origin: CGPoint(x: 100, y: 200), size: CGSize(width: 200, height: 120), delta: CGPoint(x: 1, y: -1), visibleBounds: [screenVF], scale: 2.0)
    check(nudged1 == CGPoint(x: 101, y: 199), "贴图 1pt 方向键微移应精确落点且不被磁吸拉回: \(nudged1)")
    let nudged10 = ImageTransform.nudgedPinOrigin(origin: CGPoint(x: 100.5, y: 200), size: CGSize(width: 200, height: 120), delta: CGPoint(x: -10, y: 10), visibleBounds: [screenVF], scale: 2.0)
    check(nudged10 == CGPoint(x: 90.5, y: 210), "Shift 10pt 微移应保留 2x 物理像素对齐: \(nudged10)")
    let clampedTop = ImageTransform.nudgedPinOrigin(origin: CGPoint(x: 100, y: 748), size: CGSize(width: 200, height: 120), delta: CGPoint(x: 0, y: 10), visibleBounds: [screenVF], scale: 2.0)
    check(clampedTop.y == screenVF.maxY - 120, "贴图向上微移不得超出可视区顶部: \(clampedTop)")
    let clampedLeft = ImageTransform.nudgedPinOrigin(origin: CGPoint(x: -150, y: 200), size: CGSize(width: 200, height: 120), delta: CGPoint(x: -20, y: 0), visibleBounds: [screenVF], scale: 2.0)
    check(clampedLeft.x == screenVF.minX - 200 + 48, "贴图向左微移至少保留 48pt 可拖回边缘: \(clampedLeft)")
    let secondVF = CGRect(x: 1440, y: 0, width: 1920, height: 1055)
    let acrossScreen = ImageTransform.nudgedPinOrigin(origin: CGPoint(x: 1435, y: 200), size: CGSize(width: 200, height: 120), delta: CGPoint(x: 10, y: 0), visibleBounds: [screenVF, secondVF], scale: 2.0)
    check(acrossScreen == CGPoint(x: 1445, y: 200), "双屏排列时方向键微移应允许平滑跨过主副屏边界: \(acrossScreen)")

    // 7) 历史环拼图标记过滤：拼图入库后不得被再次当作原图递归套娃拼接
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-collage-hist-\(UUID().uuidString)", isDirectory: true)
    let ring = CaptureHistoryRing(directoryURL: tmpDir, maxCount: 6)
    ring.record(cgImage: redImg, scaleFactor: 2.0)
    ring.record(cgImage: blueImg, scaleFactor: 2.0)
    ring.record(cgImage: redImg, scaleFactor: 2.0, isCollage: true)
    ring.flushPendingWrites()
    check(ring.entries.count == 3 && ring.entries[0].isCollage, "生成的拼图应保留在最近历史中并标记 isCollage=true")
    check(ring.originalEntries.count == 2 && ring.originalEntries.allSatisfy { !$0.isCollage }, "originalEntries 必须自动排除历史拼图防止套娃")
    try? FileManager.default.removeItem(at: tmpDir)

    // 8) BackdropBeautifier 发光白边导出（0% 零改动，>0% 生成透明外边距柔和发光晕）
    let noGlow = BackdropBeautifier.applyLuminousGlow(to: card, imageScale: 1.0, glowIntensity: 0.0)
    check(noGlow?.width == card.width && noGlow?.height == card.height, "发光强度为 0 时应原样直出不扩边")
    if let glowed = BackdropBeautifier.applyLuminousGlow(to: card, imageScale: 1.0, glowIntensity: 0.6, innerCornerRadiusPt: 8) {
        check(glowed.width > card.width && glowed.height > card.height, "发光边 >0% 应向外扩展透明光晕边距: \(glowed.width)×\(glowed.height)")
        if let data = glowed.dataProvider?.data, let ptr = CFDataGetBytePtr(data) {
            let cornerAlpha = ptr[3]
            check(cornerAlpha < 40, "发光边最外角应柔和衰减至接近透明，实际 alpha=\(cornerAlpha)")
        }
    } else {
        check(false, "发光边烘焙导出不应失败")
    }

    // 9) 标注图形复制粘贴 (⌘C / ⌘V / ⌘D)：独立 UUID、步骤序号自增、边界约束与单步撤销
    var copyDoc = AnnotationDocument()
    let rectAnn = Annotation(payload: .rect(CGRect(x: 20, y: 20, width: 60, height: 40)), style: AnnotationStyle())
    copyDoc.append(rectAnn)
    let pastedIdx = copyDoc.pasteClone(of: rectAnn, offset: CGPoint(x: 16, y: 16), within: CGRect(x: 0, y: 0, width: 120, height: 100))
    check(pastedIdx == 1 && copyDoc.objects.count == 2 && copyDoc.objects[1].id != rectAnn.id, "粘贴副本应生成新 UUID 并追加至文档")
    if case .rect(let r2) = copyDoc.objects[1].payload {
        check(abs(r2.minX - 36) < 0.5 && abs(r2.minY - 36) < 0.5, "粘贴副本应精确偏移 +16pt，实际: \(r2)")
    } else { check(false, "粘贴副本应保持 .rect 载荷") }

    let step1 = Annotation(payload: .step(center: CGPoint(x: 40, y: 40), tail: nil, number: 1), style: AnnotationStyle())
    copyDoc.append(step1)
    let dupStepIdx = copyDoc.duplicate(at: copyDoc.objects.count - 1, offset: CGPoint(x: 20, y: 20), within: CGRect(x: 0, y: 0, width: 200, height: 200))
    if let i = dupStepIdx, case .step(let c2, _, let n2) = copyDoc.objects[i].payload {
        check(n2 == 2 && abs(c2.x - 60) < 0.5, "克隆步骤序号 ① 应自动自增为 ② 且偏移，实际: n=\(n2), c=\(c2)")
    } else { check(false, "克隆步骤序号应返回有效新副本") }
    check(copyDoc.undo() && copyDoc.objects.count == 3, "克隆标注应支持单步 ⌘Z 精确撤回")

    // 10) CLI 命令行参数与 peekly:// URL Scheme 直达解析 + OCR 三模式与暂存架模型
    check(MSnipLaunchCommand.parse(arguments: ["MSnip", "--enter=ocr"]) == .ocr, "--enter=ocr 应解析为 .ocr")
    check(MSnipLaunchCommand.parse(arguments: ["MSnip", "--enter=video"]) == .record, "--enter=video 应解析为 .record")
    check(MSnipLaunchCommand.parse(arguments: ["MSnip", "--shelf"]) == .shelf, "--shelf 应解析为 .shelf")
    check(MSnipLaunchCommand.parse(arguments: ["MSnip", "--silent-ocr"]) == .silentOCR, "--silent-ocr 应解析为 .silentOCR")
    check(MSnipLaunchCommand.parse(url: URL(string: "msnip://silent-ocr")!) == .silentOCR, "msnip://silent-ocr URL Scheme 应解析为 .silentOCR")
    check(MSnipLaunchCommand.parse(url: URL(string: "peekly://shelf")!) == .shelf, "peekly://shelf URL Scheme 应解析为 .shelf")
    check(MSnipLaunchCommand.parse(arguments: ["Peekly", "peekly://ocr"]) == .ocr, "命令行应能直接接收 Peekly 链接")
    check(MSnipLaunchCommand.parse(url: URL(string: "msnip://long")!) == .long, "msnip://long URL Scheme 应解析为 .long")
    check(OCRDefaultPresentation.allCases == [.auto, .silentCopy, .dualPane], "OCR 默认方式依次为自动、静默直拷、双栏面板（页内划词已移除）")
    check(OCRDefaultPresentation(rawValue: "inPlace") == nil, "旧配置里的页内划词解码失败，由配置层回落到自动")
    check(GlobalHotKeyAction.allCases.contains(.toggleShelf), "全局热键应包含顶部暂存架开关")

    let textShelf = ShelfCustomItem(kind: .text, title: "Demo", textContent: "Hello MSnip Shelf")
    if let data = try? JSONEncoder().encode(textShelf),
       let decoded = try? JSONDecoder().decode(ShelfCustomItem.self, from: data) {
        check(decoded == textShelf && decoded.isValidOnDisk, "暂存架文本条目应完整支持 JSON 编解码且有效")
    } else { check(false, "暂存架条目编解码不应失败") }

    // 11) 顶部暂存架闭区间贴顶触发与菜单栏贯通安全保持区
    let scr = CGRect(x: 0, y: 0, width: 1512, height: 982)
    check(ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: 756, y: 982), screenFrame: scr, isDragging: false),
          "光标紧贴物理顶边 y == maxY 时必须 100% 命中顶部暂存架触发区")
    check(!ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: 60, y: 982), screenFrame: scr, isDragging: false),
          "光标在左上角系统菜单区不应误触发顶部暂存架")
    let panelF = CGRect(x: 410, y: 795, width: 692, height: 148) // 刘海屏菜单栏下方 39pt
    let safeF = ShelfTriggerGeometry.safeKeepRect(panelFrame: panelF, screenFrame: scr)
    check(ShelfTriggerGeometry.containsInclusive(safeF, point: CGPoint(x: 756, y: 982)),
          "展开后的安全保持区必须向上贯通至顶边，防止刚弹出即被菜单栏间隙误收")
    let wheelRight = ShelfTriggerGeometry.nextHorizontalScrollX(currentX: 0, maxX: 600, deltaX: 0, deltaY: -3, hasPreciseDeltas: false)
    let wheelClamp = ShelfTriggerGeometry.nextHorizontalScrollX(currentX: 580, maxX: 600, deltaX: 0, deltaY: -10, hasPreciseDeltas: false)
    check(wheelRight > 40 && wheelClamp == 600, "普通鼠标上下滚轮应平滑映射为横向滚动并精确钳位，实际: \(wheelRight), \(wheelClamp)")
    check(HotKeyPreset.optASD.defaultCombo(for: .toggleShelf)?.displayString == "⌥Q"
          && HotKeyPreset.ctrl123.defaultCombo(for: .toggleShelf)?.displayString == "⌃0"
          && HotKeyPreset.fnKeys.defaultCombo(for: .toggleShelf)?.displayString == "F10"
          && HotKeyPreset.ctrlCmd.defaultCombo(for: .toggleShelf)?.displayString == "⌃⌘K",
          "4 套快捷键预设应为顶部暂存架分配零冲突默认键位")

    // 12) 贴图外置悬浮操作条锚定、桥接走廊与遮挡/透明像素穿透判定
    let vf = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let barSz = CGSize(width: 196, height: 28)
    let normalPin = CGRect(x: 200, y: 300, width: 320, height: 200)
    let aboveBar = PinHoverGeometry.hoverBarFrame(anchoringTo: normalPin, barSize: barSz, visibleBounds: vf)
    check(aboveBar.minY == 505 && aboveBar.maxX == 520, "常规贴图悬浮条应右对齐并锚定于贴图上方 5pt 处，实际: \(aboveBar)")
    check(PinHoverGeometry.isPointInHoverZone(point: CGPoint(x: 420, y: 502), pinFrame: normalPin, barFrame: aboveBar, isBarVisible: true),
          "鼠标跨过贴图与悬浮条之间的 5pt 桥接走廊时应保持悬浮态不闪退")
    check(!PinHoverGeometry.isPointInHoverZone(point: CGPoint(x: 210, y: 502), pinFrame: normalPin, barFrame: aboveBar, isBarVisible: true),
          "远离悬浮条横向范围的贴图外空白区不应误入桥接热区")
    check(PinHoverGeometry.isPointInHoverZone(point: CGPoint(x: 520, y: 500), pinFrame: normalPin, barFrame: nil, isBarVisible: false),
          "贴图右上角精确物理边线 (maxX, maxY) 必须闭区间命中")

    let topPin = CGRect(x: 200, y: 660, width: 320, height: 205) // 触顶
    let belowBar = PinHoverGeometry.hoverBarFrame(anchoringTo: topPin, barSize: barSz, visibleBounds: vf)
    check(belowBar.maxY == 655, "贴图贴顶时悬浮条应自动翻至贴图下方 5pt 处，实际: \(belowBar)")
    check(PinHoverGeometry.isPointInHoverZone(point: CGPoint(x: 420, y: 658), pinFrame: topPin, barFrame: belowBar, isBarVisible: true),
          "下置悬浮条的 5pt 桥接走廊同样应无缝衔接")

    let fullPin = CGRect(x: 10, y: 10, width: 1420, height: 855) // 占满屏幕上下无外置空间
    let insetBar = PinHoverGeometry.hoverBarFrame(anchoringTo: fullPin, barSize: barSz, visibleBounds: vf)
    check(insetBar.minY >= 800 && insetBar.maxX == 1422, "占满屏幕的大贴图应将悬浮条内收于右上角内侧而非跳至屏幕底边，实际: \(insetBar)")

    check(PinHoverGeometry.isWindowUncovered(pinWindowNumber: 101, topWindowNumber: 101, belowPinWindowNumber: 55),
          "顶层窗口就是贴图自身时应判定未被遮挡")
    check(PinHoverGeometry.isWindowUncovered(pinWindowNumber: 101, topWindowNumber: 55, belowPinWindowNumber: 55),
          "悬停在透明圆角/透明 PNG 区域时 topWin == belowPinWin 应仍判定未被遮挡")
    check(!PinHoverGeometry.isWindowUncovered(pinWindowNumber: 101, topWindowNumber: 202, belowPinWindowNumber: 55),
          "上方存在菜单/Spotlight/另一张贴图时 topWin != belowPinWin 必须正确识别遮挡")

    check(PinResizeEdge.hitTest(point: CGPoint(x: -3, y: 100), in: pinBounds, outerSlop: 4) == .left,
          "贴图外发光轮廓外侧 3pt 内应命中左向缩放热区")
    check(PinResizeEdge.hitTest(point: CGPoint(x: 303, y: 203), in: pinBounds, outerSlop: 4) == .topRight,
          "贴图右上角外侧 3pt 内应命中右上角对角缩放热区")
    check(PinResizeEdge.hitTest(point: CGPoint(x: -6, y: 100), in: pinBounds, outerSlop: 4) == nil,
          "超出外沿 4pt 的柔和光晕区应继续穿透不截获缩放热区")

    // 13) 轻盈晾衣架 3 模式迁移、悬链弧线公式与顶栏秒收热区
    check(TopShelfTriggerMode.allCases == [.topEdgeHover, .manualOnly, .alwaysShown],
          "晾衣架显示方式应包含悬停展开/快捷键切换/常驻显示 3 项")
    if let legacyData = "\"smartDragAndOption\"".data(using: .utf8),
       let migrated = try? JSONDecoder().decode(TopShelfTriggerMode.self, from: legacyData) {
        check(migrated == .topEdgeHover, "旧配置 smartDragAndOption 应平滑迁移至悬停展开")
    } else { check(false, "旧配置字符串应成功解码迁移") }
    let midRopeY = ShelfTriggerGeometry.ropeY(atX: 400, startX: 0, endX: 800, baseY: 10, sag: 8)
    let endRopeY = ShelfTriggerGeometry.ropeY(atX: 0, startX: 0, endX: 800, baseY: 10, sag: 8)
    check(abs(midRopeY - 18.0) < 0.01 && abs(endRopeY - 10.0) < 0.01, "悬链晾衣绳中点应自然下垂 sag，两端回归 baseY")
    check(ShelfTriggerGeometry.hitsTopBarDismissBand(point: CGPoint(x: 120, y: 970), screenFrame: scr),
          "点击屏幕顶部 30pt 菜单栏带应触发晾衣架秒收")
    check(!ShelfTriggerGeometry.hitsTopBarDismissBand(point: CGPoint(x: 120, y: 920), screenFrame: scr),
          "菜单栏下方常规工作区点击不应误判为顶栏秒收")
    let compactW = ShelfTriggerGeometry.dockPanelWidth(itemCount: 2, maxWidth: 1140)
    let fullW = ShelfTriggerGeometry.dockPanelWidth(itemCount: 18, maxWidth: 1140)
    check(compactW < 400 && fullW == 1140, "实用暂存条应按条目数自适应宽窄并上限钳位，实际: \(compactW), \(fullW)")

    // 13b) 右下角预览速览卡 3 档触发矩阵与解码容错
    check(QuickAccessDisplayMode.allCases == [.off, .saveAndCapture, .all],
          "右下角预览速览卡应包含 关闭 / 保存与录屏 / 全部截图 3 档")
    check(!QuickAccessDisplayMode.off.shouldShow(for: .fileOrRecording)
          && !QuickAccessDisplayMode.off.shouldShow(for: .blindCapture)
          && !QuickAccessDisplayMode.off.shouldShow(for: .interactiveCopy),
          "关闭模式应禁止一切场景弹出速览卡")
    check(QuickAccessDisplayMode.saveAndCapture.shouldShow(for: .fileOrRecording)
          && QuickAccessDisplayMode.saveAndCapture.shouldShow(for: .blindCapture)
          && !QuickAccessDisplayMode.saveAndCapture.shouldShow(for: .interactiveCopy),
          "保存与录屏模式应在保存/录屏与一键盲抓时弹出速览卡，常规框选复制保持静默")
    check(QuickAccessDisplayMode.all.shouldShow(for: .fileOrRecording)
          && QuickAccessDisplayMode.all.shouldShow(for: .blindCapture)
          && QuickAccessDisplayMode.all.shouldShow(for: .interactiveCopy),
          "全部截图模式应对所有截图/录屏场景弹出速览卡")
    if let unknownQA = "\"futureMode\"".data(using: .utf8),
       let decodedQA = try? JSONDecoder().decode(QuickAccessDisplayMode.self, from: unknownQA) {
        check(decodedQA == .saveAndCapture, "未知速览卡模式值应安全回退至默认保存与录屏模式")
    } else { check(false, "QuickAccessDisplayMode 宽松解码不应抛错") }

    // 13c) 灵动岛兼容：双翼触发区、顶栏岛区镂空安全区、第三方灵动岛几何探测与就近展开
    check(TopShelfTriggerZone.allCases == [.auto, .center, .avoidNotch],
          "暂存架悬停热区应包含 自动避让 / 顶边中央 / 避开灵动岛 3 项")
    if let unknownZone = "\"futureZone\"".data(using: .utf8),
       let decodedZone = try? JSONDecoder().decode(TopShelfTriggerZone.self, from: unknownZone) {
        check(decodedZone == .auto, "未知悬停热区值应安全回退至默认自动避让")
    } else { check(false, "TopShelfTriggerZone 宽松解码不应抛错") }

    let notchScr = ShelfScreenMetrics(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
        hardwareNotchSpanX: 664...848
    )
    let wingRects = ShelfTriggerGeometry.sensorRects(for: notchScr, avoidNotch: true)
    check(wingRects.count == 2 && wingRects[0].maxX < 664 && wingRects[1].minX > 848,
          "开启灵动岛避让时应在物理刘海左右两侧生成两条不重叠翼区感应条，实际: \(wingRects)")
    check(!ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 756, y: 982), metrics: notchScr, avoidNotch: true, isDragging: false),
          "刘海正中悬停不应触发 MSnip 暂存架")
    check(!ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 756, y: 982), metrics: notchScr, avoidNotch: true, isDragging: true),
          "拖文件到刘海正中应交由灵动岛处理，不触发 MSnip 暂存架")
    check(ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 450, y: 982), metrics: notchScr, avoidNotch: true, isDragging: false)
          && ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 1040, y: 982), metrics: notchScr, avoidNotch: true, isDragging: true),
          "顶边左右双翼悬停与拖拽均应正常触发 MSnip 暂存架")
    check(!ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 60, y: 982), metrics: notchScr, avoidNotch: true, isDragging: false)
          && !ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 1450, y: 982), metrics: notchScr, avoidNotch: true, isDragging: false),
          "左上苹果菜单与右上时钟控制中心区域不应误触发暂存架")

    let extScr = ShelfScreenMetrics(
        frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
        hardwareNotchSpanX: nil
    )
    let extWings = ShelfTriggerGeometry.sensorRects(for: extScr, avoidNotch: true)
    check(extWings.count == 2 && !ShelfTriggerGeometry.hitsTrigger(point: CGPoint(x: 2792, y: 1440), metrics: extScr, avoidNotch: true, isDragging: false),
          "无刘海外接屏开启避让后同样应预留居中虚拟灵动岛禁区")

    let widePanel = CGRect(x: 200, y: 843, width: 1112, height: 98)
    check(ShelfTriggerGeometry.isPointInSafeKeep(CGPoint(x: 756, y: 900), panelFrame: widePanel, metrics: notchScr, avoidNotch: true),
          "光标停留在暂存架主体内部（即使位于刘海正下方）应保持展开不闪退")
    check(ShelfTriggerGeometry.isPointInSafeKeep(CGPoint(x: 450, y: 982), panelFrame: widePanel, metrics: notchScr, avoidNotch: true),
          "光标在左翼菜单栏带应仍属安全保持区，不会刚触发就误收")
    check(ShelfTriggerGeometry.isPointInSafeKeep(CGPoint(x: wingRects[0].maxX, y: 982), panelFrame: widePanel, metrics: notchScr, avoidNotch: true)
          && ShelfTriggerGeometry.isPointInSafeKeep(CGPoint(x: wingRects[1].minX, y: 982), panelFrame: widePanel, metrics: notchScr, avoidNotch: true),
          "光标贴在双翼内侧触发边界像素上时应仍留在安全保持区内，不与 hitsTrigger 互相打架")
    check(!ShelfTriggerGeometry.isPointInSafeKeep(CGPoint(x: 756, y: 970), panelFrame: widePanel, metrics: notchScr, avoidNotch: true),
          "光标上移进入顶栏中央刘海/灵动岛区应立刻判定离开安全保持区并让路收起")

    let benignWindows = [
        ShelfExternalWindow(frame: CGRect(x: 100, y: 100, width: 1200, height: 882), layer: 0, ownerName: "Safari", bundleIdentifier: "com.apple.Safari"),
        ShelfExternalWindow(frame: CGRect(x: 0, y: 944, width: 1512, height: 38), layer: 24, ownerName: "Window Server"),
        ShelfExternalWindow(frame: CGRect(x: 630, y: 944, width: 252, height: 38), layer: 25, ownerName: "Control Center", bundleIdentifier: "com.apple.controlcenter"),
        ShelfExternalWindow(frame: CGRect(x: 630, y: 944, width: 252, height: 38), layer: 20, ownerName: "程序坞", bundleIdentifier: "com.apple.dock"),
        ShelfExternalWindow(frame: CGRect(x: 630, y: 944, width: 252, height: 38), layer: 25, ownerName: "控制中心", bundleIdentifier: "com.apple.controlcenter"),
        ShelfExternalWindow(frame: CGRect(x: 630, y: 944, width: 252, height: 38), layer: 25, ownerName: "聚焦", bundleIdentifier: "com.apple.Spotlight"),
        ShelfExternalWindow(frame: CGRect(x: 630, y: 944, width: 252, height: 38), layer: 25, ownerName: "通知中心", bundleIdentifier: "com.apple.notificationcenterui"),
        ShelfExternalWindow(frame: CGRect(x: 630, y: 944, width: 252, height: 38), layer: 25, ownerName: "Peekly", bundleIdentifier: nil)
    ]
    check(ShelfDynamicIslandDetector.detectedIslandSpanX(on: notchScr, in: benignWindows) == nil,
          "普通应用主窗、系统菜单栏、中英文系统原生组件与 MSnip 自身不应被误判为第三方灵动岛")
    check(!ShelfDynamicIslandDetector.resolveAvoidance(zone: .auto, on: notchScr, externalWindows: benignWindows).avoidNotch,
          "未检测到灵动岛时自动模式应沿用顶边中央热区")
    check(ShelfDynamicIslandDetector.resolveAvoidance(zone: .avoidNotch, on: notchScr, externalWindows: benignWindows).avoidNotch,
          "手动选避开灵动岛时即使未检出常驻窗也应强制启用双翼热区")

    let compactIsland = [ShelfExternalWindow(frame: CGRect(x: 636, y: 944, width: 240, height: 38), layer: 27, ownerName: "Vorssaint")]
    let autoCompact = ShelfDynamicIslandDetector.resolveAvoidance(zone: .auto, on: notchScr, externalWindows: compactIsland)
    check(autoCompact.avoidNotch && autoCompact.observedIslandSpanX != nil,
          "检测到顶边居中第三方灵动岛浮窗时自动模式应切换为双翼避让")
    check(!ShelfDynamicIslandDetector.resolveAvoidance(zone: .center, on: notchScr, externalWindows: compactIsland).avoidNotch,
          "手动选顶边中央时应尊重用户选择关闭避让")

    let swiftUIBoxIsland = [ShelfExternalWindow(frame: CGRect(x: 436, y: 762, width: 640, height: 220), layer: 25, ownerName: "boringNotch")]
    let autoBox = ShelfDynamicIslandDetector.resolveAvoidance(zone: .auto, on: notchScr, externalWindows: swiftUIBoxIsland)
    let boxWings = ShelfTriggerGeometry.sensorRects(for: notchScr, avoidNotch: autoBox.avoidNotch, observedIslandSpanX: autoBox.observedIslandSpanX)
    check(autoBox.avoidNotch && boxWings.count == 2 && boxWings[0].width >= 180 && boxWings[1].width >= 180,
          "SwiftUI 宽透明容器型灵动岛（如 640×220）应被检出避让且不吞噬左右触发翼，实际: \(boxWings)")

    let rightBiasedX = ShelfTriggerGeometry.panelOriginX(panelWidth: 420, metrics: notchScr, triggerAnchorX: 1060, avoidNotch: true)
    check(rightBiasedX > notchScr.frame.midX && rightBiasedX + 420 <= notchScr.frame.maxX - 20,
          "右翼触发窄暂存条应向右翼就近对齐并钳制在屏幕右边距内，实际 x=\(rightBiasedX)")
    let hotkeyCenteredX = ShelfTriggerGeometry.panelOriginX(panelWidth: 420, metrics: notchScr, triggerAnchorX: nil, avoidNotch: true)
    check(abs((hotkeyCenteredX + 210) - notchScr.frame.midX) <= 1.0,
          "快捷键呼出或无触发锚点时暂存条仍居中展开")

    // 13d) 界面质感 3 档枚举（经典 / 磨砂 / 液态玻璃）与宽松解码回退
    check(AppSurfaceStyle.allCases == [.classic, .frosted, .liquidGlass],
          "界面质感枚举应包含 经典 / 磨砂 / 液态玻璃 3 档")
    for st in AppSurfaceStyle.allCases {
        if let data = try? JSONEncoder().encode(st),
           let back = try? JSONDecoder().decode(AppSurfaceStyle.self, from: data) {
            check(back == st && !st.title.isEmpty, "界面质感 \(st.rawValue) 应支持编解码与非空标题")
        } else {
            check(false, "界面质感 \(st.rawValue) 编解码不应失败")
        }
    }
    if let unknownSurface = "\"futureGlass\"".data(using: .utf8),
       let decodedSurface = try? JSONDecoder().decode(AppSurfaceStyle.self, from: unknownSurface) {
        check(decodedSurface == .classic, "未知界面质感值应安全回退至经典实色")
    } else { check(false, "AppSurfaceStyle 宽松解码不应抛错") }

    // 14) 多图网格拼图与透明底导出
    let c1 = makeSolidTestImage(w: 200, h: 120, r: 0.9, g: 0.2, b: 0.2)
    let c2 = makeSolidTestImage(w: 200, h: 120, r: 0.2, g: 0.7, b: 0.3)
    let c3 = makeSolidTestImage(w: 200, h: 120, r: 0.2, g: 0.4, b: 0.9)
    let gridOpts = CollageOptions(layout: .grid, gridColumns: 2, gapPx: 16, padPx: 20, cornerRadiusPx: 10, background: .transparent)
    if let gridImg = ImageCollageStitcher.stitch(images: [c1, c2, c3], options: gridOpts) {
        check(gridImg.width == 20 * 2 + 200 * 2 + 16 && gridImg.height > 240, "2 列网格拼图尺寸应精准对齐，实际: \(gridImg.width)x\(gridImg.height)")
    } else { check(false, "网格透明底拼图不应失败") }

    // 15) 极光渐变衬底 + Before/After 角标 + 水印渲染验证
    let proOpts = CollageOptions(
        layout: .horizontal, gapPx: 20, padPx: 32, cornerRadiusPx: 14,
        background: .gradient, cardShadow: false, badge: .beforeAfter,
        watermark: .corner, watermarkText: "MSnip Pro"
    )
    if let proImg = ImageCollageStitcher.stitch(images: [c1, c2], options: proOpts) {
        check(proImg.width == 32 * 2 + 200 * 2 + 20 && proImg.height == 32 * 2 + 120,
              "极光渐变+对比角标+水印拼图尺寸应精准对齐，实际: \(proImg.width)x\(proImg.height)")
    } else { check(false, "极光渐变+对比角标+水印拼图不应失败") }

    // 16) PixelSampler 8-bit 灰度图防越界采样 & ImageTransform.detachedCopy 独立裁剪校验
    let grayCS = CGColorSpaceCreateDeviceGray()
    if let gCtx = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 64, space: grayCS, bitmapInfo: CGImageAlphaInfo.none.rawValue) {
        gCtx.setFillColor(gray: 0.75, alpha: 1.0)
        gCtx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        if let grayImg = gCtx.makeImage() {
            let gs = PixelSampler(cgImage: grayImg)
            let cornerRGB = gs.sampleRGB(px: 63, py: 47)
            check(cornerRGB.0 >= 180 && cornerRGB.0 <= 205 && cornerRGB.0 == cornerRGB.1 && cornerRGB.1 == cornerRGB.2,
                  "8-bit 单通道灰度图右下角采样不应越界且亮度应准确，实际: \(cornerRGB)")
        }
    }
    if let sub = c1.cropping(to: CGRect(x: 10, y: 10, width: 40, height: 30)) {
        let detached = ImageTransform.detachedCopy(sub)
        check(detached.width == 40 && detached.height == 30, "detachedCopy 应保留精确像素尺寸")
    }

    // 17) HSV ↔ RGB 互转、无井号 HEX 解析与自定义底色/多渐变拼图渲染
    let coral = ColorCopyFormat.hsvToRGB(h: 12, s: 0.72, v: 0.96)
    let backHSV = ColorCopyFormat.rgbToHSV(r: Int(coral.r), g: Int(coral.g), b: Int(coral.b))
    check(abs(backHSV.h - 12) <= 2 && abs(backHSV.s - 72) <= 2 && abs(backHSV.v - 96) <= 2, "HSV ↔ RGB 往返转换应准确，实际: \(backHSV)")
    check(RGBAColor.parseColorString("1E293B") == RGBAColor(0x1E, 0x29, 0x3B), "无 # 前缀 6 位 HEX 应可解析")
    let customBgOpts = CollageOptions(padPx: 20, background: .lightGray, customBackgroundColor: RGBAColor(0x1E, 0x29, 0x3B))
    check(customBgOpts.effectiveIsDarkBackground && ImageCollageStitcher.stitch(images: [c1, c2], options: customBgOpts) != nil,
          "自定义深色背景应自动判定为暗色并成功合成拼图")

    // 18) PinDoubleClickCloseGuard：贴图空白处防误触双击关闭状态机
    do {
        var g = PinDoubleClickCloseGuard()
        let p = CGPoint(x: 120, y: 80)

        // 18.1 空白处正常双击（允许 ≤2pt 手抖）应在松手时关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteDragged(to: CGPoint(x: p.x + 1.5, y: p.y + 1.0))
        check(!g.shouldCloseOnMouseUp(at: CGPoint(x: p.x + 1.5, y: p.y + 1.0)), "单击松手不应关闭贴图")
        g.noteMouseDown(at: CGPoint(x: p.x + 3, y: p.y + 2), clickCount: 2, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        check(g.shouldCloseOnMouseUp(at: CGPoint(x: p.x + 4, y: p.y + 2)), "空白处常规双击松手应触发关闭")

        // 18.2 靠近文字（6pt 缓冲带内）绝不触发关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: true, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteMouseDown(at: p, clickCount: 2, nearText: true, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        check(!g.shouldCloseOnMouseUp(at: p), "命中文字或其 6pt 缓冲带的双击绝不应关闭贴图")

        // 18.3 实况文本分析未收尾时绝不抢跑关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: false, analysisSettled: false, forceBypassText: false)
        g.noteMouseDown(at: p, clickCount: 2, nearText: false, hadActiveSelection: false, analysisSettled: false, forceBypassText: false)
        check(!g.shouldCloseOnMouseUp(at: p), "实况文本懒加载未完成前的常规双击不应抢跑关闭贴图")

        // 18.4 首击正在取消已有文字选区时，后续双击绝不触发关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: true, analysisSettled: true, forceBypassText: false)
        g.noteMouseDown(at: p, clickCount: 2, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        check(!g.shouldCloseOnMouseUp(at: p), "取消文字选区的点击序列不应误触双击关闭")

        // 18.5 首击发生拖拽（≥4pt）后，后续第二次点击不应触发关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteDragged(to: CGPoint(x: p.x + 6, y: p.y))
        g.noteMouseDown(at: CGPoint(x: p.x + 6, y: p.y), clickCount: 2, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        check(!g.shouldCloseOnMouseUp(at: CGPoint(x: p.x + 6, y: p.y)), "首击拖窗后再点不应触发双击关闭")

        // 18.6 次击松手前发生拖拽（≥4pt）不应触发关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteMouseDown(at: p, clickCount: 2, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteDragged(to: CGPoint(x: p.x + 5, y: p.y))
        check(!g.shouldCloseOnMouseUp(at: CGPoint(x: p.x + 5, y: p.y)), "次击拖拽时松手不应触发双击关闭")

        // 18.7 两次点击落点相距 >8pt 不应触发关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteMouseDown(at: CGPoint(x: p.x + 12, y: p.y), clickCount: 2, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        check(!g.shouldCloseOnMouseUp(at: CGPoint(x: p.x + 12, y: p.y)), "两次点击相距超过 8pt 不应视为双击关闭")

        // 18.8 三击不应触发关闭
        g.noteMouseDown(at: p, clickCount: 1, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        g.noteMouseDown(at: p, clickCount: 3, nearText: false, hadActiveSelection: false, analysisSettled: true, forceBypassText: false)
        check(!g.shouldCloseOnMouseUp(at: p), "三击序列不应触发双击关闭")

        // 18.9 ⌥ + 双击（forceBypassText）可绕过文字区、未收尾与选区，直接关闭满屏文字贴图
        g.noteMouseDown(at: p, clickCount: 1, nearText: true, hadActiveSelection: true, analysisSettled: false, forceBypassText: true)
        g.noteMouseDown(at: p, clickCount: 2, nearText: true, hadActiveSelection: false, analysisSettled: false, forceBypassText: true)
        check(g.shouldCloseOnMouseUp(at: p), "按住 Option 双击应绕过文字保护直接关闭贴图")
    }

    // 19) OverlayDoubleClickCopyGuard：截屏选区双击复制防误触（远程控制 / 双击拖拽 / 刚建完选区不误退出）
    do {
        var g = OverlayDoubleClickCopyGuard()
        let sel = CGRect(x: 100, y: 100, width: 320, height: 220)
        let p = CGPoint(x: 200, y: 180)

        // 19.1 刚创建/变更选区后的首次点击（即便远程桌面带来 clickCount==2）绝不应直接复制退出
        g.noteSelectionChanged()
        g.noteBlankInteriorMouseDown(at: p, selection: sel, now: 10.0, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: p, selection: sel, now: 10.05), "锁定选区后的首次静止点击仅作为双击起点，不应直接退出")

        // 19.2 同一选区空白处连续第二次静止点击（在双击时间窗与 8pt 内）应触发复制退出
        g.noteBlankInteriorMouseDown(at: CGPoint(x: p.x + 3, y: p.y - 2), selection: sel, now: 10.25, doubleClickInterval: 0.5)
        check(g.shouldFinishOnMouseUp(at: CGPoint(x: p.x + 4, y: p.y - 2), selection: sel, now: 10.28), "已锁定选区空白处连续两次静止点击应触发复制")

        // 19.3 双击拖拽（第二次按下后拖拽 ≥4pt，如远程控制/触控板拖移）绝不应退出
        g.noteBlankInteriorMouseDown(at: p, selection: sel, now: 20.0, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: p, selection: sel, now: 20.03), "第一次点击不应退出")
        g.noteBlankInteriorMouseDown(at: p, selection: sel, now: 20.20, doubleClickInterval: 0.5)
        g.noteDragged(to: CGPoint(x: p.x + 12, y: p.y))
        check(!g.shouldFinishOnMouseUp(at: CGPoint(x: p.x + 12, y: p.y), selection: sel, now: 20.30), "双击拖拽不应误触发复制退出")

        // 19.4 超过双击时间窗或两次点击相距 >8pt 不应退出
        g.noteBlankInteriorMouseDown(at: p, selection: sel, now: 30.0, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: p, selection: sel, now: 30.02), "首次点击不应退出")
        g.noteBlankInteriorMouseDown(at: p, selection: sel, now: 30.80, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: p, selection: sel, now: 30.82), "超时后的第二次点击不应触发双击复制")
        g.noteBlankInteriorMouseDown(at: CGPoint(x: p.x + 20, y: p.y), selection: sel, now: 30.95, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: CGPoint(x: p.x + 20, y: p.y), selection: sel, now: 30.97), "相距 >8pt 的点击不应触发双击复制")

        // 19.5 选区移动/变更后自动失效
        g.noteBlankInteriorMouseDown(at: p, selection: sel, now: 40.0, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: p, selection: sel, now: 40.02), "首次点击不应退出")
        let movedSel = sel.offsetBy(dx: 10, dy: 0)
        g.noteSelectionChanged()
        g.noteBlankInteriorMouseDown(at: p, selection: movedSel, now: 40.15, doubleClickInterval: 0.5)
        check(!g.shouldFinishOnMouseUp(at: p, selection: movedSel, now: 40.17), "选区变更后点击不应触发双击复制")
    }

    // 20) ImageTransform.detectRoundedCornerRadiusRatio：贴图发光边自适应圆角探测
    do {
        // 20.1 纯色不透明直角图返回 0
        let opaqueRect = makeSolidTestImage(w: 240, h: 160, r: 0.2, g: 0.3, b: 0.4)
        check(ImageTransform.detectRoundedCornerRadiusRatio(in: opaqueRect) == 0, "直角矩形图不应识别出圆角")

        // 20.2 圆角烘焙图（16% / 60% / 100%）精准反推出圆角比例
        let sampler = PixelSampler(cgImage: opaqueRect)
        let sel = CGRect(x: 0, y: 0, width: 240, height: 160)
        for targetRatio in [CGFloat(0.16), CGFloat(0.60), CGFloat(1.0)] {
            let rPt = min(sel.width, sel.height) * 0.5 * targetRatio
            if let rounded = AnnotationRenderer.bakeExportImage(sampler: sampler, selection: sel, imageScale: 1.0, annotations: [], cornerRadiusPt: rPt) {
                let detected = ImageTransform.detectRoundedCornerRadiusRatio(in: rounded)
                check(abs(detected - targetRatio) < 0.03, "圆角比例 \(targetRatio) 应精准识别，实际=\(detected)")
            } else {
                check(false, "圆角测试图烘焙失败")
            }
        }

        // 20.3 带透明阴影外边距的独立窗口图（四边中点全透明）应返回 0，避免误加圆角框
        if let shadowed = BackdropBeautifier.applyTransparentWindowShadow(to: opaqueRect, imageScale: 1.0) {
            check(ImageTransform.detectRoundedCornerRadiusRatio(in: shadowed) == 0, "带透明阴影边距的独立窗口图应返回 0")
        }

        // 20.4 45° 斜切八边形不应被误认为圆角
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let octCtx = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 200 * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        octCtx.clear(CGRect(x: 0, y: 0, width: 200, height: 200))
        octCtx.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.4, alpha: 1))
        let cut: CGFloat = 40
        octCtx.move(to: CGPoint(x: cut, y: 0))
        octCtx.addLine(to: CGPoint(x: 200 - cut, y: 0))
        octCtx.addLine(to: CGPoint(x: 200, y: cut))
        octCtx.addLine(to: CGPoint(x: 200, y: 200 - cut))
        octCtx.addLine(to: CGPoint(x: 200 - cut, y: 200))
        octCtx.addLine(to: CGPoint(x: cut, y: 200))
        octCtx.addLine(to: CGPoint(x: 0, y: 200 - cut))
        octCtx.addLine(to: CGPoint(x: 0, y: cut))
        octCtx.closePath()
        octCtx.fillPath()
        if let octImg = octCtx.makeImage() {
            check(ImageTransform.detectRoundedCornerRadiusRatio(in: octImg) == 0, "45° 直线斜切角不应误识别为圆角")
        }
    }

    // 21) 圆角锚点与热区跟随圆角弧线（截屏选区四角控制柄 + 贴图圆角缩放热区）
    do {
        let sel = CGRect(x: 100, y: 50, width: 400, height: 200)
        let r: CGFloat = 100 // 100% 胶囊圆角
        let expectedInset = r * (1.0 - sqrt(0.5))
        let tl = ResizeHandle.topLeft.point(in: sel, cornerRadius: r)
        let br = ResizeHandle.bottomRight.point(in: sel, cornerRadius: r)
        let topMid = ResizeHandle.top.point(in: sel, cornerRadius: r)
        check(abs(tl.x - (sel.minX + expectedInset)) < 0.01 && abs(tl.y - (sel.minY + expectedInset)) < 0.01,
              "圆角选区左上锚点应贴合 45° 圆角弧线，实际=\(tl)")
        check(abs(br.x - (sel.maxX - expectedInset)) < 0.01 && abs(br.y - (sel.maxY - expectedInset)) < 0.01,
              "圆角选区右下锚点应贴合 45° 圆角弧线，实际=\(br)")
        check(topMid == CGPoint(x: sel.midX, y: sel.minY), "四边中点锚点不应偏移")
        check(Geometry.hitHandle(at: tl, in: sel, cornerRadius: r) == .topLeft, "点击圆角弧线上的左上锚点应命中 .topLeft")
        check(Geometry.hitHandle(at: CGPoint(x: sel.minX, y: sel.minY), in: sel, cornerRadius: r) == nil,
              "大圆角外部直角空区不应再误命中 .topLeft 锚点")

        // 贴图大圆角缩放热区：命中 45° 弧线、放行外部透明角区、放行内部画面
        let pinBounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let pr: CGFloat = 60 // 60% 圆角
        let arcOffset = pr * (1.0 - sqrt(0.5))
        check(PinResizeEdge.hitTest(point: CGPoint(x: arcOffset, y: 200 - arcOffset), in: pinBounds, outerSlop: 4, cornerRadiusRatio: 0.6) == .topLeft,
              "圆角贴图左上 45° 弧线应命中 .topLeft")
        check(PinResizeEdge.hitTest(point: CGPoint(x: 300 - arcOffset, y: arcOffset), in: pinBounds, outerSlop: 4, cornerRadiusRatio: 0.6) == .bottomRight,
              "圆角贴图右下 45° 弧线应命中 .bottomRight")
        check(PinResizeEdge.hitTest(point: CGPoint(x: 4, y: 196), in: pinBounds, outerSlop: 4, cornerRadiusRatio: 0.6) == nil,
              "圆角贴图外侧透明角空区不应命中缩放热区")
        check(PinResizeEdge.hitTest(point: CGPoint(x: 40, y: 160), in: pinBounds, outerSlop: 4, cornerRadiusRatio: 0.6) == nil,
              "圆角贴图内部文字区不应命中缩放热区")
        check(PinResizeEdge.hitTest(point: CGPoint(x: 150, y: 198), in: pinBounds, outerSlop: 4, cornerRadiusRatio: 0.6) == .top,
              "圆角贴图直边中段仍应命中 .top")
    }
}

private func makeSolidTestImage(w: Int, h: Int, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage()!
}
