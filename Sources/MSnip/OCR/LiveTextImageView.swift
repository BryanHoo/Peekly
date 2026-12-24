import AppKit
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import VisionKit

/// 原生实况文本（Live Text）图像容器：
/// - 有识别结果时才挂载系统 `ImageAnalysisOverlayView`，直接支持原图 `I` 光标划词复制与链接点击；
/// - 强制开启 `isSupplementaryInterfaceHidden = true` 隐藏右下角系统自带的「翻译/实况文本」冗余悬浮角标；
/// - 自己告诉系统原图实际画在哪（`contentsRect(for:)`）：按比例缩放留白时，高亮字块与拖选才能对准文字。
@MainActor
final class LiveTextImageView: NSView, ImageAnalysisOverlayViewDelegate {
    let imageView = NSImageView()
    private let reusesPinOverlay: Bool
    private var overlay: ImageAnalysisOverlayView?
    // 连续划词时重复创建系统交互层会积累内存。只短暂保留已脱离窗口、无分析结果和原图的空层。
    private static var sparePinOverlays: [ImageAnalysisOverlayView] = []
    private static var discardSpares: DispatchWorkItem?
    private var analysisTask: Task<Void, Never>?
    /// 实况文本分析是否已收尾（或当前硬件不支持实况文本）；贴图空白处双击关闭仅在收尾后启用，避免刚贴出文字图时抢跑误关
    private(set) var isAnalysisSettled: Bool = !ImageAnalyzer.isSupported

    var highlightBlocks: Bool = false {
        didSet {
            if let ov = overlay {
                ov.selectableItemsHighlighted = highlightBlocks
            }
        }
    }

    /// 原位识字模式开启后隐藏自身 `NSImageView` 绘制（`alphaValue = 0`），仅保留精确坐标追踪与实况划词交互，确保底层冻结截图 0 像素变化
    var hidesImageContent: Bool = false {
        didSet {
            imageView.alphaValue = hidesImageContent ? 0.0 : 1.0
        }
    }

    var hasSelection: Bool {
        if let ov = overlay {
            return ov.hasActiveTextSelection
        }
        return false
    }

    var selectedText: String {
        if let ov = overlay {
            return ov.selectedText
        }
        return ""
    }

    @discardableResult
    func copySelectionIfActive() -> Bool {
        guard hasSelection else { return false }
        if let ov = overlay, !ov.selectedText.isEmpty {
            ClipboardAndSave.copyText(ov.selectedText)
            return true
        }
        return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
    }

    init(scaling: NSImageScaling, reusesPinOverlay: Bool = false) {
        self.reusesPinOverlay = reusesPinOverlay
        super.init(frame: .zero)
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.imageScaling = scaling
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.allowsCutCopyPaste = false
        addSubview(imageView)
    }

    /// 普通贴图只需要 NSImageView。有结果可划选时再挂载系统交互层。
    private func overlayForAnalysis() -> ImageAnalysisOverlayView {
        if let overlay { return overlay }
        let spare = reusesPinOverlay ? Self.sparePinOverlays.popLast() : nil
        let view = spare ?? ImageAnalysisOverlayView(frame: bounds)
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        view.trackingImageView = imageView
        view.preferredInteractionTypes = [.textSelection, .dataDetectors]
        view.isSupplementaryInterfaceHidden = true
        view.delegate = self
        addSubview(view)
        overlay = view
        return view
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    deinit {
        analysisTask?.cancel()
    }

    /// 系统图层即使设置了 `trackingImageView`，也按「原图铺满整个视图」换算字块位置（`contentsRect` 恒为整块）。
    /// 识字窗口左栏按比例缩放、上下或左右留白时，高亮框和拖选会整体偏进留白里，所以按 NSImageView 的缩放方式
    /// 算出原图实际所占区域（单位坐标，原图始终居中）。拉伸铺满时返回整块，与系统默认一致。
    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect {
        let imageSize = imageView.image?.size ?? .zero
        switch imageView.imageScaling {
        case .scaleAxesIndependently:
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        case .scaleProportionallyUpOrDown:
            return Geometry.aspectFitUnitRect(content: imageSize, container: overlayView.bounds.size)
        default:
            return Geometry.aspectFitUnitRect(content: imageSize, container: overlayView.bounds.size, allowUpscale: false)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        overlay?.setContentsRectNeedsUpdate()
    }

    func setPreviewImageOnly(cgImage: CGImage, logicalSize: NSSize, highlightBlocks: Bool = false) {
        analysisTask?.cancel()
        analysisTask = nil
        isAnalysisSettled = !ImageAnalyzer.isSupported
        self.highlightBlocks = highlightBlocks
        imageView.image = NSImage(cgImage: cgImage, size: logicalSize)
        if let ov = overlay {
            ov.analysis = nil
            ov.isSupplementaryInterfaceHidden = true
            ov.setContentsRectNeedsUpdate()
        }
    }

    /// 直接复用 `VisionTextExtractor` 已经跑完的 `ImageAnalysis`，零重复推理开销
    func applyPrecomputedAnalysis(_ analysisObj: AnyObject?, highlightBlocks: Bool) {
        self.highlightBlocks = highlightBlocks
        guard let analysis = analysisObj as? ImageAnalysis else { return }
        isAnalysisSettled = true
        let view = overlayForAnalysis()
        view.analysis = analysis
        view.isSupplementaryInterfaceHidden = true
        view.selectableItemsHighlighted = highlightBlocks
        view.setContentsRectNeedsUpdate()
        view.window?.invalidateCursorRects(for: view)
    }

    /// 历史预览只在停留后识别，翻页和关窗通过同一个 analysisTask 取消等待。
    func configure(cgImage: CGImage, logicalSize: NSSize, highlightBlocks: Bool = false, delay: Duration = .zero) {
        setPreviewImageOnly(cgImage: cgImage, logicalSize: logicalSize, highlightBlocks: highlightBlocks)
        guard ImageAnalyzer.isSupported else { return }

        analysisTask = Task { @MainActor [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            var cfg = ImageAnalyzer.Configuration([.text, .machineReadableCode])
            cfg.locales = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]
            let analysis = try? await SharedLiveAnalyzer.analyze(cgImage, configuration: cfg)
            guard !Task.isCancelled, let self else { return }
            if let analysis {
                self.applyPrecomputedAnalysis(analysis, highlightBlocks: self.highlightBlocks)
            }
            self.isAnalysisSettled = true
        }
    }

    func hasInteractiveItem(atWindowPoint windowPoint: NSPoint) -> Bool {
        hasInteractiveItemNear(atWindowPoint: windowPoint, radius: 0)
    }

    /// 探测落点及其周围 `radius` pt 缓冲带内是否存在可划选文字、链接或二维码（供贴图空白处双击防误触使用）
    func hasInteractiveItemNear(atWindowPoint windowPoint: NSPoint, radius: CGFloat = 6) -> Bool {
        guard let ov = overlay, ov.analysis != nil else { return false }
        let localPt = ov.convert(windowPoint, from: nil)
        guard ov.bounds.contains(localPt) else { return false }
        // ImageAnalysisOverlayView.isFlipped 为 false，但 hasInteractiveItem(at:) / hasText(at:) 均按顶部原点坐标判定
        let cx = localPt.x
        let cy = ov.isFlipped ? localPt.y : (ov.bounds.height - localPt.y)
        let center = NSPoint(x: cx, y: cy)
        if ov.hasInteractiveItem(at: center) || ov.hasText(at: center) { return true }
        guard radius > 0 else { return false }
        let d = radius * 0.72
        let offsets: [(CGFloat, CGFloat)] = [
            (-radius, 0), (radius, 0), (0, -radius), (0, radius),
            (-d, -d), (d, -d), (-d, d), (d, d)
        ]
        for (dx, dy) in offsets {
            let p = NSPoint(x: cx + dx, y: cy + dy)
            if p.x >= 0, p.x <= ov.bounds.width, p.y >= 0, p.y <= ov.bounds.height,
               (ov.hasInteractiveItem(at: p) || ov.hasText(at: p)) {
                return true
            }
        }
        return false
    }

    func clearSelection() {
        if let ov = overlay {
            ov.resetSelection()
        }
    }

    #if DEBUG
    /// 仅供对位检查：`point` 的 y 从视图顶部量起（与系统图层 `hasText(at:)` 的约定一致，见 `LiveTextAlignmentAudit`）
    func debugHasText(atPointFromTop point: CGPoint) -> Bool {
        overlay?.hasText(at: point) ?? false
    }
    #endif

    func clearAll() {
        analysisTask?.cancel()
        analysisTask = nil
        highlightBlocks = false
        imageView.image = nil
        if let ov = overlay {
            ov.resetSelection()
            ov.analysis = nil
            ov.delegate = nil
            ov.trackingImageView = nil
            ov.removeFromSuperview()
            overlay = nil
            if reusesPinOverlay { Self.recyclePinOverlay(ov) }
        }
    }

    private static func recyclePinOverlay(_ view: ImageAnalysisOverlayView) {
        guard sparePinOverlays.count < 4 else { return }
        view.frame = .zero
        sparePinOverlays.append(view)
        discardSpares?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                sparePinOverlays.removeAll()
                discardSpares = nil
            }
        }
        discardSpares = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: work)
    }
}
