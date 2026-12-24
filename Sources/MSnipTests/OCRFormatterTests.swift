import CoreGraphics
import Foundation
import MSnipCore

func testOCRTextFormatterModes() {
    testOCRBorderSampling()
    // 1. 测试中文折行自动无空格合并，以及分段保留
    let items: [OCRLineObservation] = [
        // 第一段第 1 行（铺满右侧 0.92）
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.80, width: 0.84, height: 0.06), text: "MSnip 是一款纯原生超轻量级"),
        // 第一段第 2 行（短尾句 + 句号结尾）
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.72, width: 0.42, height: 0.06), text: "截图与贴图工具。"),
        // 第二段英文连字符跨行 + 正常词跨行（与上段有明显垂直间距）
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.54, width: 0.83, height: 0.06), text: "Pure native frame-"),
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.46, width: 0.82, height: 0.06), text: "work with zero external"),
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.38, width: 0.38, height: 0.06), text: "dependencies."),
        // 列表项保持独立行段
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.28, width: 0.50, height: 0.06), text: "• 支持左图实况划词"),
        OCRLineObservation(box: CGRect(x: 0.08, y: 0.20, width: 0.52, height: 0.06), text: "• 支持桌面贴图直接取字")
    ]

    let preserved = OCRTextFormatter.format(items, mode: .preserveLines)
    let preservedLines = preserved.components(separatedBy: "\n")
    check(preservedLines.count == 7, "保持换行模式应完整保留 7 行视觉行，实际: \(preservedLines.count)")

    let merged = OCRTextFormatter.format(items, mode: .mergeParagraphs)
    check(
        merged.contains("MSnip 是一款纯原生超轻量级截图与贴图工具。"),
        "中文跨行合并应无多余空格: got \(merged)"
    )
    check(
        merged.contains("Pure native framework with zero external dependencies."),
        "英文跨行应自动消去连字符并在普通单词间补空格: got \(merged)"
    )
    check(
        merged.contains("\n\n• 支持左图实况划词\n\n• 支持桌面贴图直接取字"),
        "列表项应保持独立分段不被吞并: got \(merged)"
    )

    // 2. 测试同行左右分栏按 X 排序与制表间隔拼接
    let rowSegments: [OCRLineObservation] = [
        OCRLineObservation(box: CGRect(x: 0.62, y: 0.50, width: 0.25, height: 0.05), text: "⌘3 识字"),
        OCRLineObservation(box: CGRect(x: 0.10, y: 0.51, width: 0.25, height: 0.05), text: "⌘1 截图")
    ]
    let rowOut = OCRTextFormatter.format(rowSegments, mode: .preserveLines)
    check(rowOut == "⌘1 截图    ⌘3 识字", "同行多列应按从左到右排序并保留列间距，实际: \(rowOut)")

    // 3. 测试 VisionKit transcript 纯文本跨行合段与连字符消去
    let rawTranscript = """
    第一行铺满整段宽度的中文内容测试文本在这里继续延伸
    接着第二行句尾结束。
    - 列表项一独立保留
    Build ultra-lightweight na-
    tive macOS apps.
    """
    let mergedTrans = OCRTextFormatter.mergeTranscriptLines(rawTranscript)
    check(
        mergedTrans.contains("延伸接着第二行句尾结束。"),
        "transcript 中文折行合段不应插入空格: got \(mergedTrans)"
    )
    check(
        mergedTrans.contains("native macOS apps."),
        "transcript 英文跨行连字符应自动消去: got \(mergedTrans)"
    )

    // 4. 识字呈现方式：自动按区域大小分流，⌥ 换成另一种，自动选了静默时大段文字仍打开双栏核对
    let screen = CGSize(width: 1920, height: 1080)
    let small = CGSize(width: 600, height: 120), tall = CGSize(width: 500, height: 520), wide = CGSize(width: 1500, height: 480)
    check(OCRDefaultPresentation.auto.decide(imageSizePt: small, screenSizePt: screen) == OCRPresentationDecision(opensDualPane: false, reviewsLongResult: true),
          "自动：小块区域静默直拷，结果太长时再打开双栏")
    check(OCRDefaultPresentation.auto.decide(imageSizePt: tall, screenSizePt: screen).opensDualPane, "自动：高于 400 点的区域直接打开双栏")
    check(OCRDefaultPresentation.auto.decide(imageSizePt: wide, screenSizePt: screen).opensDualPane, "自动：超过屏幕三分之一面积的区域直接打开双栏")
    check(!OCRDefaultPresentation.auto.decide(imageSizePt: CGSize(width: 1500, height: 300), screenSizePt: screen).opensDualPane,
          "自动：又宽又矮、面积不到三分之一的区域仍静默直拷")
    check(OCRDefaultPresentation.auto.decide(imageSizePt: small, screenSizePt: screen, isLongImage: true).opensDualPane, "自动：长截图总是打开双栏")
    check(OCRDefaultPresentation.auto.decide(imageSizePt: small, screenSizePt: screen, optionHeld: true) == OCRPresentationDecision(opensDualPane: true, reviewsLongResult: false),
          "自动：按住 ⌥ 换成双栏")
    check(OCRDefaultPresentation.auto.decide(imageSizePt: tall, screenSizePt: screen, optionHeld: true) == OCRPresentationDecision(opensDualPane: false, reviewsLongResult: false),
          "自动：大区域按住 ⌥ 换成静默直拷，且不再自动弹出双栏")
    check(OCRDefaultPresentation.silentCopy.decide(imageSizePt: tall, screenSizePt: screen, isLongImage: true) == OCRPresentationDecision(opensDualPane: false, reviewsLongResult: false),
          "静默直拷：不论大小都静默，也不自动弹出双栏")
    check(OCRDefaultPresentation.silentCopy.decide(imageSizePt: small, screenSizePt: screen, optionHeld: true).opensDualPane, "静默直拷：按住 ⌥ 换成双栏")
    check(OCRDefaultPresentation.dualPane.decide(imageSizePt: small, screenSizePt: screen).opensDualPane, "双栏面板：小区域也打开双栏")
    check(OCRDefaultPresentation.dualPane.decide(imageSizePt: small, screenSizePt: screen, optionHeld: true) == OCRPresentationDecision(opensDualPane: false, reviewsLongResult: false),
          "双栏面板：按住 ⌥ 换成静默直拷")
    let fifteen = (1...15).map { "line \($0)" }.joined(separator: "\n")
    check(!OCRAutoPresentation.needsReview(text: fifteen + "\n\n  \n", hasTable: false), "15 行以内（空行不算）不需要核对")
    check(OCRAutoPresentation.needsReview(text: fifteen + "\nline 16", hasTable: false), "超过 15 行需要打开双栏核对")
    check(OCRAutoPresentation.needsReview(text: "a\tb", hasTable: true), "认出表格需要打开双栏核对")

    // 4a. 自定义自动策略：自定义行数/字数/表格/大区域开关及解析与持久化
    let customPolicy = OCRAutoOpenPolicy(maxSilentLines: 5, maxSilentChars: 40, openOnTable: false, openOnLargeRegion: false)
    check(OCRDefaultPresentation.auto.decide(imageSizePt: tall, screenSizePt: screen, isLongImage: true, policy: customPolicy)
          == OCRPresentationDecision(opensDualPane: false, reviewsLongResult: true),
          "关闭「大区域或长截图直接双栏」后，大区域与长图先静默识别再按行数/字数决定")
    check(!OCRAutoPresentation.needsReview(text: "a\tb", hasTable: true, policy: customPolicy), "关闭「识别出表格时打开双栏」后，短表格不自动弹窗")
    check(OCRAutoPresentation.needsReview(text: (1...6).map { "L\($0)" }.joined(separator: "\n"), hasTable: false, policy: customPolicy), "超过自定义 5 行阈值应打开双栏")
    check(OCRAutoPresentation.needsReview(text: String(repeating: "字", count: 41), hasTable: false, policy: customPolicy), "超过自定义 40 字阈值（不含空白）应打开双栏")
    check(!OCRAutoPresentation.needsReview(text: String(repeating: "字 ", count: 30), hasTable: false, policy: customPolicy), "空白字符不计入字数阈值")
    let allOff = OCRAutoOpenPolicy(maxSilentLines: 0, maxSilentChars: 0, openOnTable: false, openOnLargeRegion: false)
    check(!OCRDefaultPresentation.auto.decide(imageSizePt: small, screenSizePt: screen, policy: allOff).reviewsLongResult
          && !OCRAutoPresentation.needsReview(text: String(repeating: "a\n", count: 50), hasTable: true, policy: allOff),
          "全部自动条件关闭或设为不限时，不再触发双栏核对")
    check(OCRAutoOpenPolicy.parseLimit("", range: OCRAutoOpenPolicy.lineLimitRange, fallback: 15) == 0
          && OCRAutoOpenPolicy.parseLimit("不限", range: OCRAutoOpenPolicy.lineLimitRange, fallback: 15) == 0
          && OCRAutoOpenPolicy.parseLimit("20行", range: OCRAutoOpenPolicy.lineLimitRange, fallback: 15) == 20
          && OCRAutoOpenPolicy.parseLimit("999", range: OCRAutoOpenPolicy.lineLimitRange, fallback: 15) == 200
          && OCRAutoOpenPolicy.parseLimit("abc", range: OCRAutoOpenPolicy.lineLimitRange, fallback: 15) == 15,
          "自定义阈值解析应支持留空/不限/带单位数字/上限钳位与非法文本回退")
    if let encoded = try? JSONEncoder().encode(customPolicy),
       let decoded = try? JSONDecoder().decode(OCRAutoOpenPolicy.self, from: encoded) {
        check(decoded == customPolicy, "OCRAutoOpenPolicy 应支持完整 Codable 往返")
    } else {
        check(false, "OCRAutoOpenPolicy Codable 编解码失败")
    }

    // 4b. 超长图分段：不超过 6 倍不切；超过时每段覆盖全图、相邻重叠，归属区首尾相接，坐标换回整图后每行只保留一次
    check(OCRStripPlanner.strips(longLength: 3600, crossLength: 620).count == 1, "长宽比不超过 6 时整张识别")
    let plan = OCRStripPlanner.strips(longLength: 11468, crossLength: 620)
    check(plan.count >= 5 && plan.first?.range.lowerBound == 0 && plan.last?.range.upperBound == 11468, "超长图分段覆盖整张图")
    check(plan.allSatisfy { $0.range.count == 2480 }, "每段长度为宽度的 4 倍")
    check(zip(plan, plan.dropFirst()).allSatisfy { $0.range.upperBound - $1.range.lowerBound >= OCRStripPlanner.defaultOverlap }, "相邻两段至少重叠 200 像素")
    check(zip(plan, plan.dropFirst()).allSatisfy { $0.owned.upperBound == $1.owned.lowerBound } && plan.first?.owned.lowerBound == 0 && plan.last?.owned.upperBound == 11468,
          "归属区首尾相接，不漏也不重")
    check(plan.allSatisfy { $0.range.lowerBound <= $0.owned.lowerBound && $0.owned.upperBound <= $0.range.upperBound }, "归属区在本段范围内")
    // 一行字在整图第 2400–2430 行（落在第一、二段的重叠区），两段都认出它，只能留一次
    let lineTop = 2400, lineBottom = 2430
    var kept = 0
    for strip in plan where strip.range.lowerBound <= lineTop && lineBottom <= strip.range.upperBound {
        let span = CGFloat(strip.range.count)
        let local = CGRect(x: 0.1, y: (CGFloat(strip.range.upperBound - lineBottom)) / span, width: 0.5, height: CGFloat(lineBottom - lineTop) / span)
        let full = OCRStripPlanner.mapBox(local, strip: strip.range, longLength: 11468, vertical: true)
        check(abs(full.minY - CGFloat(11468 - lineBottom) / 11468) < 1e-6 && abs(full.height - 30.0 / 11468) < 1e-6, "分段框换回整图坐标")
        if strip.owned.contains(OCRStripPlanner.centerPosition(of: full, longLength: 11468, vertical: true)) { kept += 1 }
    }
    check(kept == 1, "重叠区里的同一行只保留一次")
    let widePlan = OCRStripPlanner.strips(longLength: 9000, crossLength: 400)
    let wbox = OCRStripPlanner.mapBox(CGRect(x: 0.5, y: 0.2, width: 0.1, height: 0.3), strip: widePlan[1].range, longLength: 9000, vertical: false)
    check(abs(wbox.minX - (CGFloat(widePlan[1].range.lowerBound) + 0.5 * CGFloat(widePlan[1].range.count)) / 9000) < 1e-6 && wbox.minY == 0.2, "横向长图按列换回整图坐标")

    // 4c. 预处理留白：不放大的竖长图左右不留白（否则 Vision 漏掉一半以上的行），其他图四边留白
    func blankImage(_ w: Int, _ h: Int) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }
    let tallPrep = OCRImagePreprocessor.prepare(blankImage(620, 2480))
    check(tallPrep.cgImage.width == 620 && tallPrep.contentNormalizedRect.minX == 0 && tallPrep.contentNormalizedRect.width == 1
          && tallPrep.cgImage.height > 2480, "不放大的竖长图只在上下留白")
    let tallMapped = tallPrep.mapBoxBack(CGRect(x: 0.2, y: tallPrep.contentNormalizedRect.minY, width: 0.5, height: tallPrep.contentNormalizedRect.height))
    check(abs(tallMapped.minX - 0.2) < 1e-6 && abs(tallMapped.minY) < 1e-6 && abs(tallMapped.height - 1) < 1e-6, "只留上下白时框仍能换回原图坐标")
    let screenPrep = OCRImagePreprocessor.prepare(blankImage(1920, 1080))
    check(screenPrep.cgImage.width > 1920 && screenPrep.contentNormalizedRect.minX > 0, "整屏这类横图仍四边留白")
    let smallTall = OCRImagePreprocessor.prepare(blankImage(300, 900))
    check(smallTall.upscaleFactor > 1.05 && smallTall.contentNormalizedRect.minX > 0, "放大过的竖图仍四边留白")

    // 5. 测试统一 OCR 识字配置持久化与多模态大模型解析优先级（指定接口 → 当前活跃大模型 → 首个已就绪大模型）
    let tmpOCR = FileManager.default.temporaryDirectory.appendingPathComponent("msnip_ocr_cfg_\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmpOCR) }
    var appleProf = TranslationProviderProfile.makePreset(.appleNative)
    var llm1 = TranslationProviderProfile(name: "Relay1", kind: .openAIResponses, isEnabled: true, endpoint: "https://relay.example.com", apiKey: "sk-1", model: "gpt-5-mini")
    var llm2 = TranslationProviderProfile(name: "Relay2", kind: .anthropicCompatible, isEnabled: true, endpoint: "https://claude.example.com", apiKey: "sk-2", model: "claude-sonnet-4")
    appleProf.isEnabled = true; llm1.isEnabled = true; llm2.isEnabled = true
    let cfgToSave = OCRRecognitionConfig(engineKind: .visionLLM, visionProfileID: llm2.id, visionModelOverride: "qwen-vl-plus")
    cfgToSave.save(to: tmpOCR)
    let reloadedOCR = OCRRecognitionConfig.load(from: tmpOCR)
    check(reloadedOCR == cfgToSave, "OCRRecognitionConfig 应完整支持本地 JSON 持久化与回读")
    check(
        OCRRecognitionConfig.resolveVisionProfile(preferredID: llm2.id, activeID: llm1.id, profiles: [appleProf, llm1, llm2])?.id == llm2.id
            && OCRRecognitionConfig.resolveVisionProfile(preferredID: nil, activeID: llm1.id, profiles: [appleProf, llm1, llm2])?.id == llm1.id
            && OCRRecognitionConfig.resolveVisionProfile(preferredID: nil, activeID: appleProf.id, profiles: [appleProf, llm1, llm2])?.id == llm1.id,
        "多模态视觉接口解析应按「指定接口 → 当前活跃大模型 → 首个已就绪大模型」降级并自动跳过 Apple 离线翻译"
    )
    check(OCREngineKind.allCases.count == 6 && OCREngineKind.allCases.contains(.baiduOCR) && OCREngineKind.allCases.contains(.customHTTP),
          "OCR 引擎列表应完整涵盖离线/视觉大模型/百度/腾讯/有道/自定义 HTTP 6 大选项")
    let umiJSON = Data("{\"code\":100,\"data\":[{\"text\":\"第一行\"},{\"text\":\"第二行\"}]}".utf8)
    let baiduLikeJSON = Data("{\"words_result\":[{\"words\":\"Hello\"},{\"words\":\"MSnip\"}]}".utf8)
    check(
        OCRRecognitionConfig.extractCustomOCRText(from: umiJSON, path: "data.*.text") == "第一行\n第二行"
            && OCRRecognitionConfig.extractCustomOCRText(from: baiduLikeJSON, path: "words_result.*.words") == "Hello\nMSnip",
        "通用自定义 HTTP OCR 路径提取器应支持 * 数组通配符并按行拼接"
    )
}

private func testOCRBorderSampling() {
    // 小图放大、竖图零横向留白、横图四边留白。BGRA 原图的边缘与中心故意不同。
    for (w, h) in [(120, 80), (460, 1900), (1800, 360)] {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)
        ctx.fill(bounds)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(bounds.insetBy(dx: 5, dy: 5))
        ctx.clear(CGRect(x: w / 2 - 8, y: h / 2 - 8, width: 16, height: 16))
        let prepared = OCRImagePreprocessor.prepare(ctx.makeImage()!).cgImage
        let data = VisionWorkerCodec.extractRGBA(from: prepared)!.data
        for pixel in [0, (prepared.height / 2 * prepared.width + prepared.width / 2) * 4, data.count - 4] {
            check(abs(Int(data[pixel]) - 51) <= 1 && abs(Int(data[pixel + 1]) - 102) <= 1 &&
                  abs(Int(data[pixel + 2]) - 204) <= 1 && data[pixel + 3] == 255,
                  "OCR 补边与透明区域应使用相同的不透明边缘中位色")
        }
        let white = (prepared.height / 2 * prepared.width + prepared.width / 3) * 4
        check(data[white] == 255 && data[white + 1] == 255 && data[white + 2] == 255, "补底色不能覆盖原图内容")
    }
}
