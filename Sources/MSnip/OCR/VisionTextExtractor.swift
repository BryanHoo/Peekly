import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import CoreML
import Vision
import VisionKit

/// 离线识别结构化输出（含多语种文本、二维码/条码载荷、表格结构、双模式排版文本及可复用的系统实况分析句柄）
final class OCRRecognitionOutput: @unchecked Sendable {
    let qrPayloads: [String]
    let preservedText: String
    let mergedText: String
    let tableResult: OCRTableResult?
    let liveAnalysisObject: AnyObject?

    init(qrPayloads: [String], preservedText: String, mergedText: String, tableResult: OCRTableResult?, liveAnalysisObject: AnyObject?) {
        self.qrPayloads = qrPayloads; self.preservedText = preservedText; self.mergedText = mergedText
        self.tableResult = tableResult; self.liveAnalysisObject = liveAnalysisObject
    }

    var isEmpty: Bool {
        preservedText.isEmpty && qrPayloads.isEmpty
    }

    func formattedText(for mode: OCRLayoutMode) -> String {
        switch mode {
        case .preserveLines:   return preservedText
        case .mergeParagraphs: return mergedText
        }
    }

    var initialClipboardText: String {
        if !preservedText.isEmpty { return preservedText }
        return qrPayloads.joined(separator: "\n")
    }
}

@MainActor
enum SharedLiveAnalyzer {
    private static var cached: ImageAnalyzer?
    private static var inFlightCount: Int = 0
    private static var releaseWork: DispatchWorkItem?

    /// 按需懒加载并在闲置 60s 后自动释放 VisionKit / Neural Engine 神经缓冲（减少重复冷连接卡顿，同时兼顾低待机内存）
    static var instance: ImageAnalyzer {
        let inst = cached ?? { let a = ImageAnalyzer(); cached = a; return a }()
        scheduleIdleRelease()
        return inst
    }

    static func analyze(_ image: CGImage, configuration: ImageAnalyzer.Configuration) async throws -> ImageAnalysis {
        inFlightCount += 1
        releaseWork?.cancel()
        defer {
            inFlightCount = max(0, inFlightCount - 1)
            if inFlightCount == 0 { scheduleIdleRelease() }
        }
        return try await instance.analyze(image, orientation: .up, configuration: configuration)
    }

    private static func scheduleIdleRelease() {
        releaseWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                if inFlightCount == 0 { cached = nil }
            }
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60.0, execute: work)
    }
}

/// 高精度离线文字与二维码双管线并行提取引擎：
/// 1. 文本主干：对 @1x / 小图执行自适应 1.5×~2.5× 超分放大、同色安全留白与 SIMD 温和锐化，再调用
///    `VNRecognizeTextRequest`（锁定 `Revision3` + `.accurate` + 自动语种检测），配合空间重排与双栏/缩进还原；
/// 2. 实况图层：并发运行 `VisionKit.ImageAnalyzer` 驱动左侧原图划词交互，同时作为特殊艺术字兜底。
enum VisionTextExtractor {
    private static let ocrLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]

    /// 轻量后台二维码/条形码快速扫描（返回归一化位置框与类型，优先走独立 Vision 子进程，主进程零神经网络内存驻留）
    static func detectBarcodeItemsOffMain(cgImage: CGImage) async -> [DetectedBarcode] {
        let resp = await VisionWorkerClient.shared.request(op: .barcodes, image: cgImage)
        if !resp.barcodeItems.isEmpty { return resp.barcodeItems }
        return resp.barcodes.map { DetectedBarcode(payload: $0) }
    }

    /// 轻量后台二维码/条形码快速扫描（仅载荷字符串，兼容既有调用方）
    static func detectBarcodesOffMain(cgImage: CGImage) async -> [String] {
        (await detectBarcodeItemsOffMain(cgImage: cgImage)).map(\.payload)
    }

    /// 离线扫描选区中的隐私敏感子串（API Key / 邮箱 / 手机号 / 身份证 / IP / 银行卡），返回精确局部归一化边界框（左下角 `0..1`）。
    /// 识字偶尔会整行漏掉（如已经很清晰的 2x 截图再放大锐化后）或把 @ 认成 0：增强图与原图各识别一遍，结果取并集；
    /// 同一个邮箱只要有一处认对，图里其他被认错的写法也一并遮住
    static func detectSensitiveBoxesOffMain(cgImage: CGImage) async -> [CGRect] {
        (await VisionWorkerClient.shared.request(op: .sensitiveBoxes, image: cgImage)).sensitiveBoxes
    }

    /// 提取段落级聚合块（归一化左下角坐标系 `0..1`），供页内段落原位翻译渲染
    static func recognizeParagraphsOffMain(cgImage: CGImage) async -> [OCRParagraphBlock] {
        let (observations, _) = await performAccurateVisionOCR(cgImage: cgImage, exactCodeMode: false, detectBarcodes: false)
        return OCRParagraphGrouper.group(observations)
    }

    private static let supportedBarcodes: [VNBarcodeSymbology] = [
        .qr, .ean13, .ean8, .code128, .code39, .upce, .aztec, .pdf417, .dataMatrix
    ]

    /// 提取带精确归一化边界框 (`0..1` 左下角原点) 的视觉合并行，供页内原位覆盖翻译渲染
    static func recognizeVisualLinesOffMain(cgImage: CGImage) async -> [OCRLineObservation] {
        let (observations, _) = await performAccurateVisionOCR(cgImage: cgImage, exactCodeMode: false, detectBarcodes: false)
        let grouped = OCRTextFormatter.groupIntoVisualRows(observations)
        return grouped.map { segs in
            var txt = ""
            for (i, seg) in segs.enumerated() {
                txt += (i == 0) ? seg.text : (OCRTextFormatter.smartInlineJoiner(left: txt, right: seg.text) + seg.text)
            }
            let minX = segs.map(\.box.minX).min() ?? 0
            let maxX = segs.map(\.box.maxX).max() ?? 1
            let minY = segs.map(\.box.minY).min() ?? 0
            let maxY = segs.map(\.box.maxY).max() ?? 0
            return OCRLineObservation(
                box: CGRect(x: minX, y: minY, width: max(0.01, maxX - minX), height: max(0.01, maxY - minY)),
                text: txt
            )
        }
    }

    /// 仅跑纯 Vision 文字 + 二维码管线（不启动 80–120 MB 的 VisionKit Live Text 引擎，供静默识字 / 公式离线回退 / 测试连接使用）
    static func recognizeTextOnlyOffMain(cgImage: CGImage, exactCodeMode: Bool = false) async -> OCRRecognitionOutput {
        let (observations, qrList) = await performAccurateVisionOCR(cgImage: cgImage, exactCodeMode: exactCodeMode)
        let preserved = OCRTextFormatter.format(observations, mode: .preserveLines)
        let merged = OCRTextFormatter.format(observations, mode: .mergeParagraphs)
        let table = OCRTableFormatter.extractTable(from: observations, imageSize: CGSize(width: cgImage.width, height: cgImage.height))
        return OCRRecognitionOutput(qrPayloads: qrList, preservedText: preserved, mergedText: merged, tableResult: table, liveAnalysisObject: nil)
    }

    // MARK: - Live Text & Vision Pipelines

    /// 将 VisionKit `ImageAnalysis` 转成兜底识字结果（仅在主 Vision 引擎未识别出艺术字/竖排文字时补位）
    static func fallbackOutput(from liveAnalysis: AnyObject?, existingQR: [String] = []) -> OCRRecognitionOutput? {
        guard let analysis = liveAnalysis as? ImageAnalysis else { return nil }
        let fallback = OCRTextFormatter.sanitizeLine(analysis.transcript)
        guard !fallback.isEmpty else { return nil }
        let merged = OCRTextFormatter.mergeTranscriptLines(fallback)
        return OCRRecognitionOutput(
            qrPayloads: existingQR,
            preservedText: fallback,
            mergedText: merged,
            tableResult: nil,
            liveAnalysisObject: liveAnalysis
        )
    }

    @MainActor
    static func analyzeLiveTextOverlay(cgImage: CGImage, timeoutSeconds: Double = 12.0) async -> AnyObject? {
        guard ImageAnalyzer.isSupported else { return nil }
        var cfg = ImageAnalyzer.Configuration([.text, .machineReadableCode])
        cfg.locales = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]
        // 不用 withTaskGroup：VisionKit 的 ImageAnalyzer.analyze 不响应 Swift 取消，
        // 若 mediaanalysisd 挂起，withTaskGroup 退出作用域仍会死等；改用单次续体保证超时立返。
        return await withCheckedContinuation { cont in
            var resumed = false
            let finish: @MainActor (AnyObject?) -> Void = { obj in
                guard !resumed else { return }
                resumed = true
                cont.resume(returning: obj)
            }
            let work = Task { @MainActor in
                let obj = (try? await SharedLiveAnalyzer.analyze(cgImage, configuration: cfg)) as AnyObject?
                finish(obj)
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(max(1.0, timeoutSeconds) * 1_000_000_000))
                work.cancel()
                finish(nil)
            }
        }
    }

    private static func performAccurateVisionOCR(
        cgImage: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool = true
    ) async -> ([OCRLineObservation], [String]) {
        let resp = await VisionWorkerClient.shared.request(
            op: .ocr,
            image: cgImage,
            exactCodeMode: exactCodeMode,
            detectBarcodes: detectBarcodes
        )
        return (resp.observations, resp.barcodes)
    }

    /// 进程内实际 Vision 统一执行入口（由 `--vision-worker` 子进程直接调用，亦作为子进程不可用/超时时的透明回退）
    static func runInProcess(
        op: VisionWorkerOp,
        cgImage: CGImage,
        exactCodeMode: Bool = false,
        detectBarcodes: Bool = false,
        cpuFallback: Bool = false
    ) -> VisionWorkerResponse {
        switch op {
        case .ocr:
            let (obs, codes) = runAccurateVisionOCRInProcess(
                cgImage: cgImage, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes, cpuFallback: cpuFallback
            )
            let repaired = cpuFallback ? obs : recoveringTableCells(in: cgImage, observations: obs)
            return VisionWorkerResponse(observations: repaired, barcodes: codes)
        case .formula:
            if !cpuFallback, let line = recognizeInlineFormula(in: cgImage) {
                return VisionWorkerResponse(observations: [line])
            }
            let (obs, _) = runAccurateVisionOCRInProcess(
                cgImage: cgImage, exactCodeMode: false, detectBarcodes: false, cpuFallback: cpuFallback
            )
            return VisionWorkerResponse(observations: obs)
        case .barcodes:
            return VisionWorkerResponse(barcodeItems: runDetectBarcodesInProcess(cgImage: cgImage))
        case .sensitiveBoxes:
            return VisionWorkerResponse(sensitiveBoxes: runDetectSensitiveBoxesInProcess(cgImage: cgImage, cpuFallback: cpuFallback))
        }
    }

    private static func runDetectBarcodesInProcess(cgImage: CGImage) -> [DetectedBarcode] {
        let req = VNDetectBarcodesRequest()
        req.symbologies = supportedBarcodes
        try? VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([req])
        let rawItems: [DetectedBarcode] = (req.results ?? []).compactMap { item in
            guard let s = item.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !s.isEmpty else { return nil }
            return DetectedBarcode(
                payload: s,
                box: item.boundingBox,
                isQRCode: item.symbology == .qr
            )
        }
        return DetectedBarcode.deduplicated(rawItems)
    }

    private static func runDetectSensitiveBoxesInProcess(cgImage: CGImage, cpuFallback: Bool = false) -> [CGRect] {
        let prepared = OCRImagePreprocessor.prepare(cgImage)
        var lines: [(item: VNRecognizedTextObservation, text: VNRecognizedText, enhanced: Bool)] = []
        let passes = cpuFallback ? [false] : [true, false]
        for enhanced in passes {
            let target = enhanced ? prepared.cgImage : cgImage
            let textReq = makeAccurateTextRequest(exactCodeMode: true, imageHeight: target.height, cpuFallback: cpuFallback)
            try? VNImageRequestHandler(cgImage: target, options: [:]).perform([textReq])
            for item in textReq.results ?? [] {
                if let best = item.topCandidates(1).first { lines.append((item, best, enhanced)) }
            }
        }
        let hits = lines.map { SensitiveTextDetector.detect(in: $0.text.string) }
        let cores = SensitiveTextDetector.secretCores(of: hits.flatMap { $0 })
        let echoes = SensitiveTextDetector.echoMatcher(for: cores)

        var boxes: [CGRect] = []
        for (i, line) in lines.enumerated() {
            var ranges = echoes(line.text.string, hits[i])
            for hit in hits[i] { ranges.append(hit.range) }
            for range in ranges {
                let raw = (try? line.text.boundingBox(for: range))?.boundingBox ?? line.item.boundingBox
                let normBox = line.enhanced ? prepared.mapBoxBack(raw) : raw
                if normBox.width > 0.002 && normBox.height > 0.002 {
                    boxes.append(normBox)
                }
            }
        }
        return SensitiveTextDetector.mergeBoxes(boxes)
    }

    private static func runAccurateVisionOCRInProcess(
        cgImage: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool = true,
        cpuFallback: Bool = false
    ) -> ([OCRLineObservation], [String]) {
        // 超长图分段识别（见 OCRStripPlanner）：整张交给 Vision 会一个字都认不出
        let vertical = cgImage.height >= cgImage.width
        let longLength = vertical ? cgImage.height : cgImage.width
        let strips = OCRStripPlanner.strips(longLength: longLength, crossLength: vertical ? cgImage.width : cgImage.height)
        return OCRStripPlanner.recognize(cgImage, vertical: vertical, strips: strips) { piece in
            recognizeSingleImage(piece, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes, cpuFallback: cpuFallback)
        } ?? ([], [])
    }

    static func recognizeSingleImage(
        _ cgImage: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool,
        cpuFallback: Bool = false
    ) -> ([OCRLineObservation], [String]) {
        let prepared = OCRImagePreprocessor.prepare(cgImage)
        let textReq = makeAccurateTextRequest(exactCodeMode: exactCodeMode, imageHeight: prepared.cgImage.height, cpuFallback: cpuFallback)
        var requests: [VNRequest] = [textReq]
        var barcodeReq: VNDetectBarcodesRequest?
        if detectBarcodes {
            let bReq = VNDetectBarcodesRequest()
            bReq.symbologies = supportedBarcodes
            barcodeReq = bReq
            requests.append(bReq)
        }

        try? VNImageRequestHandler(cgImage: prepared.cgImage, options: [:]).perform(requests)

        var observations: [OCRLineObservation] = []
        for item in textReq.results ?? [] {
            guard let best = item.topCandidates(1).first else { continue }
            let text = OCRTextFormatter.sanitizeLine(best.string)
            guard !text.isEmpty else { continue }
            // 过滤极低置信度单字符随机噪点（防止图片纹理/图标被误识为孤立杂符）
            if text.count == 1 && best.confidence < 0.28 { continue }
            observations.append(OCRLineObservation(box: prepared.mapBoxBack(item.boundingBox), text: text))
        }

        var qrPayloads: [String] = []
        for item in barcodeReq?.results ?? [] {
            if let s = item.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
               !s.isEmpty, !qrPayloads.contains(s) {
                qrPayloads.append(s)
            }
        }
        return (observations, qrPayloads)
    }

    static func makeAccurateTextRequest(
        exactCodeMode: Bool,
        imageHeight: Int = 0,
        cpuFallback: Bool = false
    ) -> VNRecognizeTextRequest {
        let req = VNRecognizeTextRequest()
        req.revision = VNRecognizeTextRequestRevision3
        req.automaticallyDetectsLanguage = true
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = !exactCodeMode
        req.recognitionLanguages = ocrLanguages
        // 过滤小于 6px 的图标微噪点，防止大图/复杂 UI 上 Vision 耗时暴涨，同时完整保留 8–9px 小号字
        req.minimumTextHeight = imageHeight > 0 ? Float(min(0.006, 6.0 / CGFloat(imageHeight))) : 0.0
        if cpuFallback { pinToCPU(req) }
        return req
    }

    /// 子进程超时后的回退：仍用高精度（`.fast` 只认 6 种拉丁语言，中日韩会认不出），只用处理器计算，避开可能卡住的神经网络引擎。
    /// 模型没编译过时这条路一样要先编译（实测约 17 秒），所以第一次编译期间不走回退，而是等子进程编完
    private static func pinToCPU(_ req: VNRequest) {
        guard let stages = try? req.supportedComputeStageDevices else { return }
        for (stage, devices) in stages {
            if let cpu = devices.first(where: { if case .cpu = $0 { return true }; return false }) {
                req.setComputeDevice(cpu, for: stage)
            }
        }
    }
}
