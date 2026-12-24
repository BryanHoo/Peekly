#if DEBUG
import AppKit
import Foundation
import MSnipCore
import VisionKit

/// 仅 Debug（`--debug-render-settings` 的一部分）：识字窗口左栏的实况文本对位检查。
/// 扁长截图按比例缩放进较高的栏位时上下会留白；系统图层若仍按「原图铺满」换算，高亮字块与拖选会整体偏到留白里。
/// 用一张文字靠上的合成图放进与识字窗口同款的视图：文字真实所在的位置必须命中文字，按铺满换算的位置不能命中。
@MainActor
enum LiveTextAlignmentAudit {
    private final class Box { var analysis: ImageAnalysis?; var done = false }

    /// 返回 false 表示对位错误（调用方以退出码 4 结束）；系统不支持实况文本时跳过并返回 true
    static func run(to dir: URL) -> Bool {
        let reportURL = dir.appendingPathComponent("livetext-report.txt")
        guard ImageAnalyzer.isSupported, let image = sampleImage() else {
            try? "SKIPPED: Live Text is not supported on this Mac.\n".write(to: reportURL, atomically: true, encoding: .utf8)
            return true
        }
        let box = Box()
        Task { @MainActor in
            var cfg = ImageAnalyzer.Configuration([.text])
            cfg.locales = ["en-US"]
            box.analysis = try? await SharedLiveAnalyzer.analyze(image, configuration: cfg)
            box.done = true
        }
        let deadline = Date().addingTimeInterval(20)
        while !box.done && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }

        // 与识字窗口左栏相同：按比例缩放、居中；栏位 460×300，图片 1200×200 像素（逻辑 600×100）
        let paneSize = NSSize(width: 460, height: 300)
        let view = LiveTextImageView(scaling: .scaleProportionallyUpOrDown)
        view.frame = NSRect(origin: .zero, size: paneSize)
        view.setPreviewImageOnly(cgImage: image, logicalSize: NSSize(width: 600, height: 100))
        view.applyPrecomputedAnalysis(box.analysis, highlightBlocks: true)
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        // 文字竖直中心在图片顶部往下 45/200 处；以下坐标都从栏位顶部量起
        let shownHeight = paneSize.width / 1200 * 200
        let realY = (paneSize.height - shownHeight) / 2 + shownHeight * 45 / 200
        let stretchedY = paneSize.height * 45 / 200
        let x = paneSize.width * 300 / 1200
        let hitsReal = view.debugHasText(atPointFromTop: CGPoint(x: x, y: realY))
        let hitsStretched = view.debugHasText(atPointFromTop: CGPoint(x: x, y: stretchedY))
        let pinFailure = pinSelectionFailure(image: image)

        // 同步校验贴图场景（非翻转窗口 + 拉伸铺满）：顶部文字的窗口坐标必须命中，底部镜像位置不能误命中
        let pinSize = NSSize(width: 600, height: 200)
        let pinWin = NSWindow(contentRect: NSRect(origin: .zero, size: pinSize), styleMask: .borderless, backing: .buffered, defer: false)
        let pinView = LiveTextImageView(scaling: .scaleAxesIndependently)
        pinView.frame = NSRect(origin: .zero, size: pinSize)
        pinWin.contentView?.addSubview(pinView)
        pinView.setPreviewImageOnly(cgImage: image, logicalSize: NSSize(width: 600, height: 100))
        pinView.applyPrecomputedAnalysis(box.analysis, highlightBlocks: false)
        pinWin.contentView?.layoutSubtreeIfNeeded()
        // 文字位于顶部 45/200 处，AppKit 窗口坐标（底部为 0）中位于 y = 200 - 45 = 155
        let pinHitsTop = pinView.hasInteractiveItem(atWindowPoint: NSPoint(x: 150, y: 155))
        let pinHitsMirror = pinView.hasInteractiveItem(atWindowPoint: NSPoint(x: 150, y: 45))
        pinView.clearAll()

        let ok = box.analysis != nil && hitsReal && !hitsStretched && pinFailure == nil && pinHitsTop && !pinHitsMirror
        let report: String
        if box.analysis == nil {
            report = "FAILED: Live Text analysis did not finish.\n"
        } else if let pinFailure {
            report = "FAILED: \(pinFailure)\n"
        } else if ok {
            report = "Live Text alignment, pin hit-testing, lazy selection and teardown passed.\n"
        } else {
            report = String(format: "MISALIGNED: letterbox(real=%@, stretched=%@) pin(top=%@, mirror=%@).\n",
                            hitsReal ? "hit" : "miss", hitsStretched ? "hit" : "miss",
                            pinHitsTop ? "hit" : "miss", pinHitsMirror ? "hit" : "miss")
        }
        try? report.write(to: reportURL, atomically: true, encoding: .utf8)
        print("[livetext-audit] " + report, terminator: "")
        return ok
    }

    /// 走贴图实际的异步识字路径，确认纯预览不会创建交互层，识字后能选字、关图后能回收。
    private static func pinSelectionFailure(image: CGImage) -> String? {
        let size = NSSize(width: 600, height: 100)
        let view = LiveTextImageView(scaling: .scaleAxesIndependently, reusesPinOverlay: true)
        view.frame = NSRect(origin: .zero, size: size)
        func overlay() -> ImageAnalysisOverlayView? { view.subviews.compactMap { $0 as? ImageAnalysisOverlayView }.first }
        view.setPreviewImageOnly(cgImage: image, logicalSize: size)
        view.applyPrecomputedAnalysis(nil, highlightBlocks: false)
        guard overlay() == nil else { return "Plain pin preview created a Live Text overlay." }

        // 快速翻页时图片已可见，但上一页尚未启动识字，关窗后不能再挂回交互层。
        view.configure(cgImage: image, logicalSize: size, delay: .milliseconds(800))
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        guard view.imageView.image != nil, !view.isAnalysisSettled, overlay() == nil else { return "Preview did not defer Live Text." }
        view.clearAll()
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard view.imageView.image == nil, overlay() == nil else { return "Closed preview resumed Live Text." }

        view.configure(cgImage: image, logicalSize: size, highlightBlocks: true)
        let deadline = Date().addingTimeInterval(20)
        while overlay() == nil && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
        guard let active = overlay(), active.selectableItemsHighlighted,
              let word = active.text.range(of: "LAUNCH", options: .caseInsensitive) else { return "Pin did not recognize and highlight the sample text." }
        active.selectedRanges = [word]
        guard view.hasSelection, view.selectedText.uppercased() == "LAUNCH" else { return "Cannot select recognized pin text." }
        let recognized = active.analysis
        view.clearAll()
        guard overlay() == nil, active.analysis == nil, active.trackingImageView == nil,
              !view.hasSelection, view.imageView.image == nil else { return "Pin retained its overlay, image or selection after closing." }
        let next = LiveTextImageView(scaling: .scaleAxesIndependently, reusesPinOverlay: true)
        next.setPreviewImageOnly(cgImage: image, logicalSize: size)
        next.applyPrecomputedAnalysis(recognized, highlightBlocks: false)
        defer { next.clearAll() }
        guard active.superview === next, active.trackingImageView === next.imageView,
              !active.selectableItemsHighlighted, !next.hasSelection, next.selectedText.isEmpty else { return "Reused pin overlay retained old state." }
        return nil
    }

    /// 1200×200 白底黑字，一行英文靠近顶部（像素 y≈125–185，原点在左下）
    private static func sampleImage() -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 1200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: ColorSpaces.sRGB,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 200))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        ("LAUNCH July 16 1969" as NSString).draw(at: NSPoint(x: 60, y: 125),
                                                  withAttributes: [.font: NSFont.systemFont(ofSize: 56, weight: .semibold),
                                                                   .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}
#endif
