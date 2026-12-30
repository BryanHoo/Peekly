import Accelerate
import CoreGraphics
import Foundation

/// OCR 识别图像预处理结果：包含自适应超分放大、同色延展留白后的高清图，以及用于将归一化框精确还原回原图的映射参数
public struct OCRPreprocessedImage: @unchecked Sendable {
    public let cgImage: CGImage
    public let upscaleFactor: CGFloat
    /// 原图内容区在增强图中的归一化矩形（Vision 左下角原点 `0..1`）
    public let contentNormalizedRect: CGRect

    /// 将 Vision 在增强图上返回的归一化边界框精确映射回原始截图坐标系（左下角原点 `0..1`）
    public func mapBoxBack(_ box: CGRect) -> CGRect {
        let cw = max(0.0001, contentNormalizedRect.width)
        let ch = max(0.0001, contentNormalizedRect.height)
        let x0 = (box.minX - contentNormalizedRect.minX) / cw
        let y0 = (box.minY - contentNormalizedRect.minY) / ch
        let x1 = (box.maxX - contentNormalizedRect.minX) / cw
        let y1 = (box.maxY - contentNormalizedRect.minY) / ch
        let cx0 = min(1.0, max(0.0, x0))
        let cy0 = min(1.0, max(0.0, y0))
        let cx1 = min(1.0, max(cx0, x1))
        let cy1 = min(1.0, max(cy0, y1))
        return CGRect(x: cx0, y: cy0, width: max(0.001, cx1 - cx0), height: max(0.001, cy1 - cy0))
    }
}

/// 纯原生零依赖 OCR 图像增强管线：
/// 1. 对 @1x 低分屏与小选区执行自适应 1.5×~2.5× 高质量双三次超分放大（上限 2400px 兼顾速度与内存）；
/// 2. 采样四边主底色并向外补足 16~32px 同色安全留白，消除贴边字符漏识与首尾截断（不放大的竖长图只补上下）；
/// 3. 放大后执行硬件 SIMD (`vImageConvolve_ARGB8888`) 轻微边缘锐化，显著改善 `1/l/I`、`0/O` 与密集小号汉字识别率。
public enum OCRImagePreprocessor {
    private static let sRGB = ColorSpaces.sRGB

    public static func prepare(_ source: CGImage) -> OCRPreprocessedImage {
        let srcW = source.width
        let srcH = source.height
        guard srcW >= 4, srcH >= 4 else {
            return OCRPreprocessedImage(cgImage: source, upscaleFactor: 1.0, contentNormalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        }

        let longSide = max(srcW, srcH)
        let shortSide = min(srcW, srcH)
        let rawScale: CGFloat
        if shortSide < 90 || longSide < 420 {
            rawScale = 2.5
        } else if shortSide < 280 || longSide < 1100 {
            rawScale = 2.0
        } else if longSide < 1700 {
            rawScale = 1.5
        } else {
            rawScale = 1.0
        }
        let maxOutDim: CGFloat = 2400.0
        let cappedScale = min(rawScale, max(1.0, maxOutDim / CGFloat(longSide)))
        let scaledW = max(srcW, Int((CGFloat(srcW) * cappedScale).rounded()))
        let scaledH = max(srcH, Int((CGFloat(srcH) * cappedScale).rounded()))
        let pad = min(32, max(16, Int((CGFloat(min(scaledW, scaledH)) * 0.08).rounded())))
        // 不放大的竖长图左右不留白：实测 620×1860 起左右各补 16–32px 会让 Vision 漏掉一半以上的行
        // （249 行降到 118 行），只补上下则不受影响；放大过的图和横图补四边没有这个问题
        let padX = (cappedScale <= 1.05 && srcH >= srcW * 2) ? 0 : pad
        let padY = pad

        let outW = scaledW + padX * 2
        let outH = scaledH + padY * 2

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return OCRPreprocessedImage(cgImage: source, upscaleFactor: 1.0, contentNormalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        }

        // 从本来就要绘制的 RGBA 缓冲取色，避免为 32 个点复制整份 CGDataProvider。
        let bounds = CGRect(x: 0, y: 0, width: outW, height: outH)
        ctx.clear(bounds)
        ctx.interpolationQuality = .high
        ctx.draw(source, in: CGRect(x: padX, y: padY, width: scaledW, height: scaledH))
        let bg = sampleBorderBackground(ctx, padX: padX, padY: padY)
        ctx.setBlendMode(.destinationOver)
        ctx.setFillColor(red: bg.r, green: bg.g, blue: bg.b, alpha: 1)
        ctx.fill(bounds)

        let normRect = CGRect(
            x: CGFloat(padX) / CGFloat(outW),
            y: CGFloat(padY) / CGFloat(outH),
            width: CGFloat(scaledW) / CGFloat(outW),
            height: CGFloat(scaledH) / CGFloat(outH)
        )

        if cappedScale > 1.05, let sharpened = applyGentleSharpen(in: ctx, width: outW, height: outH) {
            return OCRPreprocessedImage(cgImage: sharpened, upscaleFactor: cappedScale, contentNormalizedRect: normRect)
        }
        guard let img = ctx.makeImage() else {
            return OCRPreprocessedImage(cgImage: source, upscaleFactor: 1.0, contentNormalizedRect: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return OCRPreprocessedImage(cgImage: img, upscaleFactor: cappedScale, contentNormalizedRect: normRect)
    }

    /// 在内容区四边均匀取 32 个点，跳过尚未填色的留白。
    private static func sampleBorderBackground(_ ctx: CGContext, padX: Int, padY: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        guard let data = ctx.data else { return (1, 1, 1) }
        let stride = ctx.bytesPerRow
        let lastX = ctx.width - padX * 2 - 1, lastY = ctx.height - padY * 2 - 1
        let origin = data.assumingMemoryBound(to: UInt8.self) + padY * stride + padX * 4
        func median(_ channel: Int) -> CGFloat {
            let bytes = origin + channel
            var samples = [Int](repeating: 0, count: 32)
            for i in 0..<8 {
                let col = (lastX * i / 7) * 4, row = (lastY * i / 7) * stride
                samples[i] = Int(bytes[col])
                samples[i + 8] = Int(bytes[lastY * stride + col])
                samples[i + 16] = Int(bytes[row])
                samples[i + 24] = Int(bytes[row + lastX * 4])
            }
            samples.compactSort()
            return CGFloat(samples[16]) / 255
        }
        return (median(0), median(1), median(2))
    }

    /// 硬件 SIMD 温和 3×3 拉普拉斯锐化（强度 0.25，避免过锐白边同时增强细小笔画对比度）
    private static func applyGentleSharpen(in ctx: CGContext, width: Int, height: Int) -> CGImage? {
        guard let srcBase = ctx.data else { return nil }
        let rowBytes = ctx.bytesPerRow
        let total = rowBytes * height
        var outBuf = [UInt8](repeating: 255, count: total)

        var kernel: [Int16] = [
             0, -1,  0,
            -1, 12, -1,
             0, -1,  0
        ]
        let divisor: Int32 = 8

        let err: vImage_Error = outBuf.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return kvImageNullPointerArgument }
            var srcV = vImage_Buffer(data: srcBase, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
            var dstV = vImage_Buffer(data: dstBase, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
            return vImageConvolve_ARGB8888(&srcV, &dstV, nil, 0, 0, &kernel, 3, 3, divisor, nil, vImage_Flags(kvImageEdgeExtend))
        }
        guard err == kvImageNoError else { return nil }

        // 还原不透明 Alpha（卷积通道对全 255 保持不变，但显式锁死避免浮点边角误差）
        let pixelCount = width * height
        outBuf.withUnsafeMutableBufferPointer { buf in
            guard let p = buf.baseAddress else { return }
            for i in 0..<pixelCount { p[i * 4 + 3] = 255 }
        }

        guard let provider = CGDataProvider(data: Data(outBuf) as CFData) else { return nil }
        return CGImage(
            width: width, height: height,
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
            space: sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }
}

/// 超长图分段识字的一段：`range` 是沿长边的像素范围（竖图为自上而下的行），`owned` 内的行归这一段，
/// 重叠区里同一行只保留一次
public struct OCRStrip: Equatable, Sendable {
    public let range: Range<Int>
    public let owned: Range<Int>

    public init(range: Range<Int>, owned: Range<Int>) {
        self.range = range
        self.owned = owned
    }
}

/// Vision 对长宽比超过约 8 的图一个字都认不出（实测 620×4998 正常，620×6000 起返回空），长截图很容易超过。
/// 超过 `maxAspect` 时沿长边切成长宽比约 `stripAspect`、相邻重叠 `overlap` 像素的几段分别识别再合并
public enum OCRStripPlanner {
    public static let maxAspect = 6
    public static let stripAspect = 4
    public static let defaultOverlap = 200

    public static func strips(longLength: Int, crossLength: Int, overlap: Int = defaultOverlap) -> [OCRStrip] {
        // 负重叠会使两段之间漏行。先用除法判断是否只需整图，避免极大输入乘以比例时溢出。
        let overlap = max(0, overlap)
        guard longLength > 0, crossLength > 0, crossLength <= (longLength - 1) / maxAspect,
              overlap <= (longLength - 1) / 4 else {
            let all = 0..<max(0, longLength)
            return [OCRStrip(range: all, owned: all)]
        }
        return strips(longLength: longLength, stripLength: max(crossLength * stripAspect, overlap * 4), overlap: overlap)
    }

    private static func strips(longLength: Int, stripLength: Int, overlap: Int) -> [OCRStrip] {
        var result: [OCRStrip] = []
        var start = 0, lower = 0
        while true {
            let end = start + stripLength
            // 尾段回拉后实际重叠可能更大。以实际交集的中点为唯一归属边界，下一段直接沿用。
            let next = min(end - overlap, longLength - stripLength)
            let upper = end == longLength ? end : next + (end - next) / 2
            result.append(OCRStrip(range: start..<end, owned: lower..<upper))
            if end == longLength { return result }
            start = next
            lower = upper
        }
    }

    /// 超出管道上限才拆分。细长截图沿用识字的段长，普通宽屏尽量保留完整文字行。
    /// 其余图片均分四段，接缝两侧各多取 200 像素。比对半切更省临时内存，也让 Vision 看清小字。
    /// 横屏按行只分两段，避免窄条过宽又被横向切字。分片仍超限时可沿另一轴继续拆分。
    public static func transferStrips(width: Int, height: Int) -> (vertical: Bool, strips: [OCRStrip]) {
        let vertical = height >= width / 2
        let length = vertical ? height : width, cross = vertical ? width : height
        if length <= defaultOverlap * 2 || cross <= (length - 1) / maxAspect {
            return (vertical, strips(longLength: length, crossLength: cross))
        }
        let count = length < cross ? 2 : 4
        let overlap = 2 * defaultOverlap
        let span = overlap + (length - overlap + count - 1) / count
        return (vertical, strips(longLength: length, stripLength: span, overlap: overlap))
    }

    /// 传输前分段和 Vision 内部分段共用裁切、归属及坐标换算。取消或裁切失败不返回部分结果。
    public static func recognize(
        _ cgImage: CGImage, vertical: Bool, strips: [OCRStrip],
        using read: (CGImage) -> ([OCRLineObservation], [String])?
    ) -> ([OCRLineObservation], [String])? {
        guard strips.count > 1 else { return read(cgImage) }
        let longLength = vertical ? cgImage.height : cgImage.width
        var observations: [OCRLineObservation] = []
        var barcodes: [String] = []
        let total = CGFloat(max(1, longLength))
        var previousStart = 0
        for strip in strips {
            let r = strip.range
            let crop = vertical
                ? CGRect(x: 0, y: r.lowerBound, width: cgImage.width, height: r.count)
                : CGRect(x: r.lowerBound, y: 0, width: r.count, height: cgImage.height)
            guard let (obs, found) = autoreleasepool(invoking: {
                cgImage.cropping(to: crop).flatMap(read)
            }) else { return nil }
            let currentStart = observations.count
            for o in obs {
                let box = mapBox(o.box, strip: r, longLength: longLength, vertical: vertical)
                // 同一行在两段中的中心可能相差几像素。跨过归属边界的框也参与核对，
                // 只对上一段同位置的相同文字去重，防止两个中心同时被选中或同时被丢弃。
                let center = centerPosition(of: box, longLength: longLength, vertical: vertical)
                let radius = min(defaultOverlap / 2, Int((vertical ? box.height : box.width) * total / 2))
                guard center + radius >= strip.owned.lowerBound, center - radius < strip.owned.upperBound else { continue }
                if center - radius < strip.owned.lowerBound,
                   observations[previousStart..<currentStart].contains(where: {
                       $0.text == o.text && $0.box.contains(CGPoint(x: box.midX, y: box.midY))
                   }) { continue }
                observations.append(OCRLineObservation(box: box, text: o.text))
            }
            previousStart = currentStart
            for code in found where !barcodes.contains(code) { barcodes.append(code) }
        }
        return (observations, barcodes)
    }

    /// 把一段里的归一化框（Vision 坐标，左下原点）换回整张图的归一化框
    public static func mapBox(_ box: CGRect, strip: Range<Int>, longLength: Int, vertical: Bool) -> CGRect {
        let total = CGFloat(max(1, longLength)), span = CGFloat(strip.count)
        if vertical {
            let bottom = total - CGFloat(strip.upperBound)
            return CGRect(x: box.minX, y: (bottom + box.minY * span) / total, width: box.width, height: box.height * span / total)
        }
        return CGRect(x: (CGFloat(strip.lowerBound) + box.minX * span) / total, y: box.minY, width: box.width * span / total, height: box.height)
    }

    /// 整张图里的归一化框中心沿长边落在第几像素（竖图自上而下数）
    public static func centerPosition(of box: CGRect, longLength: Int, vertical: Bool) -> Int {
        let total = CGFloat(longLength)
        return Int(((vertical ? 1 - box.midY : box.midX) * total).rounded(.down))
    }
}
