import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// 无损像素几何变换与多贴图边缘磁吸对齐纯算法库（保留原生 Display P3 / RGB ICC 色彩空间）
public enum ImageTransform {
    /// 将 `CGImage.cropping(to:)` 子图拷贝为独立紧致内存缓冲，避免小截图强引用整块 5K 全屏 `CGDataProvider`（保留原生色域）
    public static func detachedCopy(_ image: CGImage) -> CGImage {
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let ctx = CGContext(
                  data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: resolvedOutputColorSpace(for: image),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return image }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// 顺时针无损旋转 90°（精确交换宽高物理像素，零插值模糊）
    public static func rotateClockwise90(_ image: CGImage) -> CGImage? {
        let srcW = image.width, srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }
        let dstW = srcH, dstH = srcW
        let cs = resolvedOutputColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: dstW, height: dstH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        // CoreGraphics 左下角原点下：旋转 -90° 后平移 (0, dstH) 使原图左上角落至新图右上角
        ctx.translateBy(x: 0, y: CGFloat(dstH))
        ctx.rotate(by: -.pi / 2.0)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage()
    }

    /// 逆时针无损旋转 90°（与 `rotateClockwise90` 互为严格像素逆变换）
    public static func rotateCounterClockwise90(_ image: CGImage) -> CGImage? {
        let srcW = image.width, srcH = image.height
        guard srcW > 0, srcH > 0 else { return nil }
        let dstW = srcH, dstH = srcW
        let cs = resolvedOutputColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: dstW, height: dstH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.translateBy(x: CGFloat(dstW), y: 0)
        ctx.rotate(by: .pi / 2.0)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
        return ctx.makeImage()
    }

    /// 水平镜像翻转（零插值模糊）
    public static func flipHorizontal(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let cs = resolvedOutputColorSpace(for: image)
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .none
        ctx.translateBy(x: CGFloat(w), y: 0)
        ctx.scaleBy(x: -1, y: 1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// 计算多贴图窗口拖动时的边缘磁吸位置（独立对齐 X/Y 轴上的兄弟贴图边与屏幕可视区域边）
    public static func snapPinOrigin(
        _ proposed: CGPoint,
        size: CGSize,
        siblingFrames: [CGRect],
        visibleBounds: CGRect,
        threshold: CGFloat = 8.0
    ) -> CGPoint {
        guard threshold > 0 else { return proposed }
        var xTargets: [CGFloat] = [visibleBounds.minX, visibleBounds.maxX]
        var yTargets: [CGFloat] = [visibleBounds.minY, visibleBounds.maxY]
        for sib in siblingFrames {
            xTargets.append(contentsOf: [sib.minX, sib.maxX])
            yTargets.append(contentsOf: [sib.minY, sib.maxY])
        }

        var bestDx: CGFloat = 0
        var minAbsDx = threshold + 0.001
        let curMinX = proposed.x, curMaxX = proposed.x + size.width
        for tx in xTargets {
            let dLeft = tx - curMinX
            if abs(dLeft) < minAbsDx { minAbsDx = abs(dLeft); bestDx = dLeft }
            let dRight = tx - curMaxX
            if abs(dRight) < minAbsDx { minAbsDx = abs(dRight); bestDx = dRight }
        }

        var bestDy: CGFloat = 0
        var minAbsDy = threshold + 0.001
        let curMinY = proposed.y, curMaxY = proposed.y + size.height
        for ty in yTargets {
            let dBottom = ty - curMinY
            if abs(dBottom) < minAbsDy { minAbsDy = abs(dBottom); bestDy = dBottom }
            let dTop = ty - curMaxY
            if abs(dTop) < minAbsDy { minAbsDy = abs(dTop); bestDy = dTop }
        }

        return CGPoint(x: proposed.x + bestDx, y: proposed.y + bestDy)
    }

    /// 方向键微移贴图后的目标图像原点（AppKit 全局左下角坐标系）：
    /// - 绕开边缘磁吸，避免 1pt/10pt 微调被邻近贴图或屏幕边缘吸回；
    /// - 按 `scale` 对齐物理像素，并确保至少保留可拖回的边缘在屏幕可视区内，不移出所有屏幕之外。
    public static func nudgedPinOrigin(
        origin: CGPoint,
        size: CGSize,
        delta: CGPoint,
        visibleBounds: [CGRect],
        scale: CGFloat = 2.0,
        minVisibleEdge: CGFloat = 48
    ) -> CGPoint {
        let s = max(1.0, scale)
        let snap: (CGFloat) -> CGFloat = { ($0 * s).rounded() / s }
        var x = snap(origin.x + delta.x)
        var y = snap(origin.y + delta.y)
        guard let union = visibleBounds.reduce(Optional<CGRect>.none, { acc, r in
            acc.map { $0.union(r) } ?? r
        }), !union.isEmpty else {
            return CGPoint(x: x, y: y)
        }
        let keepX = min(minVisibleEdge, max(8, size.width))
        let keepY = min(minVisibleEdge, max(8, size.height))
        let minX = union.minX - size.width + keepX
        let maxX = max(minX, union.maxX - keepX)
        let minY = union.minY - size.height + keepY
        let maxY = max(minY, union.maxY - size.height)
        x = snap(min(max(x, minX), maxX))
        y = snap(min(max(y, minY), maxY))
        return CGPoint(x: x, y: y)
    }

    /// 计算贴图在可视屏幕内的自适应显示框与初始缩放比（原图超宽/超高或居中贴图时自动等比缩小不超出屏幕，保留原始高清像素）
    public static func fittedPinRect(
        baseSize: CGSize,
        visibleBounds: CGRect,
        preferredOrigin: CGPoint? = nil,
        cascadeOffset: CGPoint = .zero,
        marginX: CGFloat = 36,
        marginY: CGFloat = 52
    ) -> (frame: CGRect, zoom: CGFloat) {
        let bw = max(8, baseSize.width)
        let bh = max(8, baseSize.height)
        let availW = max(80, visibleBounds.width - marginX * 2)
        let availH = max(80, visibleBounds.height - marginY * 2)
        let exceedsVisible = bw > (visibleBounds.width - 24) || bh > (visibleBounds.height - 48)
        let shouldFit = (preferredOrigin == nil) || exceedsVisible

        let zoom: CGFloat = shouldFit
            ? min(1.0, min(availW / bw, availH / bh))
            : 1.0
        let w = max(24, (bw * zoom).rounded())
        let h = max(24, (bh * zoom).rounded())

        var ox: CGFloat
        var oy: CGFloat
        if let pref = preferredOrigin, zoom >= 0.999 {
            ox = pref.x
            oy = pref.y
        } else {
            ox = visibleBounds.midX - w * 0.5 + cascadeOffset.x
            oy = visibleBounds.midY - h * 0.5 + cascadeOffset.y
            let padX = min(16, max(0, (visibleBounds.width - w) * 0.5))
            let padY = min(16, max(0, (visibleBounds.height - h) * 0.5))
            let minX = visibleBounds.minX + padX, maxX = visibleBounds.maxX - w - padX
            let minY = visibleBounds.minY + padY, maxY = visibleBounds.maxY - h - padY
            ox = minX <= maxX ? min(max(ox, minX), maxX) : (visibleBounds.midX - w * 0.5)
            oy = minY <= maxY ? min(max(oy, minY), maxY) : (visibleBounds.midY - h * 0.5)
        }
        return (CGRect(x: ox, y: oy, width: w, height: h), zoom)
    }

    /// 拖动贴图任意 4 角或 4 边时的等比缩放矩形计算（macOS 左下角原点坐标系，严格锁定对角/对边锚点防跳动）
    public static func resizedPinFrame(
        edge: PinResizeEdge,
        initialFrame: CGRect,
        baseSize: CGSize,
        delta: CGPoint,
        minZoom: CGFloat = 0.08,
        maxZoom: CGFloat = 4.0
    ) -> (frame: CGRect, zoom: CGFloat) {
        let bw = max(8, baseSize.width)
        let bh = max(8, baseSize.height)
        let initZoom = max(0.01, initialFrame.width / bw)

        let proposedZoom: CGFloat
        switch edge {
        case .right:
            proposedZoom = (initialFrame.width + delta.x) / bw
        case .left:
            proposedZoom = (initialFrame.width - delta.x) / bw
        case .top:
            proposedZoom = (initialFrame.height + delta.y) / bh
        case .bottom:
            proposedZoom = (initialFrame.height - delta.y) / bh
        case .topRight, .topLeft, .bottomRight, .bottomLeft:
            let sx: CGFloat = (edge == .topRight || edge == .bottomRight) ? 1.0 : -1.0
            let sy: CGFloat = (edge == .topRight || edge == .topLeft) ? 1.0 : -1.0
            let vx = sx * bw
            let vy = sy * bh
            let denom = max(1.0, vx * vx + vy * vy)
            proposedZoom = initZoom + (delta.x * vx + delta.y * vy) / denom
        }

        let clampedZoom = min(maxZoom, max(minZoom, proposedZoom))
        let newW = max(24, (bw * clampedZoom).rounded())
        let newH = max(24, (bh * clampedZoom).rounded())

        let originX: CGFloat = (edge == .left || edge == .topLeft || edge == .bottomLeft) ? (initialFrame.maxX - newW)
            : (edge == .right || edge == .topRight || edge == .bottomRight) ? initialFrame.minX : (initialFrame.midX - newW * 0.5)
        let originY: CGFloat = (edge == .bottom || edge == .bottomLeft || edge == .bottomRight) ? (initialFrame.maxY - newH)
            : (edge == .top || edge == .topLeft || edge == .topRight) ? initialFrame.minY : (initialFrame.midY - newH * 0.5)
        return (CGRect(x: originX, y: originY, width: newW, height: newH), clampedZoom)
    }

    /// 从图像 Alpha 通道自动识别四角均匀圆角半径比例（`0...1`，相对 `min(w, h) * 0.5`）：
    /// - 供贴图外发光与描边紧贴圆角截图弧线，同时自动排除纯直角图、带四周透明阴影的独立窗口与 45° 斜切八边形。
    public static func detectRoundedCornerRadiusRatio(in image: CGImage) -> CGFloat {
        let w = image.width, h = image.height
        guard w >= 16, h >= 16 else { return 0 }
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return 0
        default: break
        }

        // 1) 四边中点必须接近不透明（排除自带透明阴影留白的独立窗口与透明贴纸）
        var midBuf = [UInt8](repeating: 0, count: 4 * 4)
        guard let midCtx = CGContext(
            data: &midBuf, width: 4, height: 1, bitsPerComponent: 8, bytesPerRow: 16,
            space: ColorSpaces.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        midCtx.interpolationQuality = .none
        let midRects = [
            CGRect(x: w / 2, y: 0, width: 1, height: 1),
            CGRect(x: w / 2, y: h - 1, width: 1, height: 1),
            CGRect(x: 0, y: h / 2, width: 1, height: 1),
            CGRect(x: w - 1, y: h / 2, width: 1, height: 1)
        ]
        for (i, r) in midRects.enumerated() {
            guard let px = image.cropping(to: r) else { return 0 }
            midCtx.draw(px, in: CGRect(x: i, y: 0, width: 1, height: 1))
        }
        for i in 0..<4 where midBuf[i * 4 + 3] < 200 { return 0 }

        // 2) 逐角采样（单块复用的有界小缓冲 ≤ 102 KB），沿 45° 对角线做亚像素交点求解
        let cropSide = min(w, h) / 2
        guard cropSide >= 4 else { return 0 }
        let grid = min(cropSide, 160)
        let scaleToOrig = Double(cropSide) / Double(grid)
        var buf = [UInt8](repeating: 0, count: grid * grid * 4)
        guard let ctx = CGContext(
            data: &buf, width: grid, height: grid, bitsPerComponent: 8, bytesPerRow: grid * 4,
            space: ColorSpaces.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.interpolationQuality = .low

        let corners: [(rect: CGRect, flipX: Bool, flipY: Bool)] = [
            (CGRect(x: 0, y: 0, width: cropSide, height: cropSide), false, false),
            (CGRect(x: w - cropSide, y: 0, width: cropSide, height: cropSide), true, false),
            (CGRect(x: 0, y: h - cropSide, width: cropSide, height: cropSide), false, true),
            (CGRect(x: w - cropSide, y: h - cropSide, width: cropSide, height: cropSide), true, true)
        ]
        let diagFactor = 1.0 - sqrt(0.5)
        let cos225 = cos(Double.pi / 8.0), sin225 = sin(Double.pi / 8.0)
        var radii: [Double] = []
        radii.reserveCapacity(4)

        for corner in corners {
            guard let sub = image.cropping(to: corner.rect) else { return 0 }
            ctx.clear(CGRect(x: 0, y: 0, width: grid, height: grid))
            ctx.draw(sub, in: CGRect(x: 0, y: 0, width: grid, height: grid))
            func alphaAt(_ u: Int, _ v: Int) -> UInt8 {
                let x = corner.flipX ? (grid - 1 - u) : u
                let y = corner.flipY ? (grid - 1 - v) : v
                return buf[(y * grid + x) * 4 + 3]
            }
            // 角点必须透明（快速排除直角截图）
            guard alphaAt(0, 0) < 64 else { return 0 }
            var crossK = -1
            for k in 1..<grid where alphaAt(k, k) >= 128 {
                crossK = k
                break
            }
            guard crossK >= 1 else { return 0 }
            let aPrev = Double(alphaAt(crossK - 1, crossK - 1))
            let aCurr = Double(alphaAt(crossK, crossK))
            let frac = (128.0 - aPrev) / max(1.0, aCurr - aPrev)
            let dGrid = (Double(crossK) - 0.5) + frac
            let rGrid = dGrid / diagFactor

            // 较大圆角核验偏轴弧度：排除 45° 斜切八边形与非圆角缺口
            if rGrid >= 14.0 {
                let yCirc = rGrid - sqrt(max(0.0, rGrid * rGrid - (rGrid - 0.5) * (rGrid - 0.5)))
                let yCham = 2.0 * dGrid - 0.5
                let rowOut = Int(floor(min(yCirc - 1.5, (yCirc + yCham) * 0.5)))
                if rowOut >= 1 && rowOut < grid {
                    if alphaAt(0, rowOut) >= 96 || alphaAt(rowOut, 0) >= 96 { return 0 }
                }
                let deltaIn = max(2.2, rGrid * 0.05)
                let uIn = Int(floor(rGrid * (1.0 - cos225) + deltaIn * cos225))
                let vIn = Int(floor(rGrid * (1.0 - sin225) + deltaIn * sin225))
                if uIn >= 0 && uIn < grid && vIn >= 0 && vIn < grid {
                    if alphaAt(uIn, vIn) < 160 || alphaAt(vIn, uIn) < 160 { return 0 }
                }
            }
            radii.append(rGrid * scaleToOrig)
        }

        guard let minR = radii.min(), let maxRFound = radii.max() else { return 0 }
        let avgR = radii.reduce(0, +) * 0.25
        let tol = max(3.5, max(scaleToOrig * 2.5, avgR * 0.12))
        guard avgR >= 2.5, (maxRFound - minR) <= tol else { return 0 }
        let maxPossibleR = Double(min(w, h)) * 0.5
        let ratio = CGFloat(avgR / max(1.0, maxPossibleR))
        return ratio >= 0.008 ? min(1.0, ratio) : 0
    }

    private static func resolvedOutputColorSpace(for image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb, cs.supportsOutput { return cs }
        return ColorSpaces.sRGB
    }
}

/// 贴图窗口 8 向边角缩放热区枚举（采用 macOS 窗口标准左下角原点坐标系：`+Y` 朝上）
public enum PinResizeEdge: CaseIterable, Equatable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    /// 在窗口局部坐标系中检测是否命中 4 角或 4 边拖拽热区（四角优先，支持向外延伸 `outerSlop` 覆盖外发光描边，并在圆角贴图上沿弧线命中）
    public static func hitTest(
        point: CGPoint,
        in bounds: CGRect,
        cornerSize: CGFloat = 14,
        edgeThickness: CGFloat = 7,
        outerSlop: CGFloat = 0,
        cornerRadiusRatio: CGFloat = 0
    ) -> PinResizeEdge? {
        let hitBounds = outerSlop > 0 ? bounds.insetBy(dx: -outerSlop, dy: -outerSlop) : bounds
        guard hitBounds.contains(point), bounds.width >= 32, bounds.height >= 32 else { return nil }
        let minDim = min(bounds.width, bounds.height)
        let c = min(cornerSize, max(6, minDim * 0.28)), e = min(edgeThickness, max(4, minDim * 0.18))
        let r = cornerRadiusRatio > 0.005 ? minDim * 0.5 * min(1.0, cornerRadiusRatio) : 0
        if r > 2.0 {
            let bandIn = max(e, min(11, c))
            let quadrants: [(cond: Bool, cx: CGFloat, cy: CGFloat, corner: PinResizeEdge, side: PinResizeEdge, vert: PinResizeEdge)] = [
                (point.x < bounds.minX + r && point.y > bounds.maxY - r, bounds.minX + r, bounds.maxY - r, .topLeft, .left, .top),
                (point.x > bounds.maxX - r && point.y > bounds.maxY - r, bounds.maxX - r, bounds.maxY - r, .topRight, .right, .top),
                (point.x < bounds.minX + r && point.y < bounds.minY + r, bounds.minX + r, bounds.minY + r, .bottomLeft, .left, .bottom),
                (point.x > bounds.maxX - r && point.y < bounds.minY + r, bounds.maxX - r, bounds.minY + r, .bottomRight, .right, .bottom)
            ]
            for q in quadrants where q.cond {
                let dx = abs(point.x - q.cx), dy = abs(point.y - q.cy)
                let dist = hypot(dx, dy)
                guard dist <= r + outerSlop, dist >= r - bandIn else { return nil }
                if r <= c { return q.corner }
                let angle = atan2(dy, dx)
                let edgeArc: CGFloat = 0.24
                if angle < edgeArc { return q.side }
                if angle > (.pi * 0.5 - edgeArc) { return q.vert }
                return q.corner
            }
            let dL = point.x - bounds.minX, dR = bounds.maxX - point.x
            let dB = point.y - bounds.minY, dT = bounds.maxY - point.y
            if dL <= c && dT <= c && (dL <= e || dT <= e) { return .topLeft }
            if dR <= c && dT <= c && (dR <= e || dT <= e) { return .topRight }
            if dL <= c && dB <= c && (dL <= e || dB <= e) { return .bottomLeft }
            if dR <= c && dB <= c && (dR <= e || dB <= e) { return .bottomRight }
            if dL <= e { return .left }
            if dR <= e { return .right }
            if dT <= e { return .top }
            if dB <= e { return .bottom }
            return nil
        }
        let dL = point.x - bounds.minX, dR = bounds.maxX - point.x
        let dB = point.y - bounds.minY, dT = bounds.maxY - point.y
        if dL <= c && dT <= c { return .topLeft }
        if dR <= c && dT <= c { return .topRight }
        if dL <= c && dB <= c { return .bottomLeft }
        if dR <= c && dB <= c { return .bottomRight }
        if dL <= e { return .left }
        if dR <= e { return .right }
        if dT <= e { return .top }
        if dB <= e { return .bottom }
        return nil
    }
}

/// 贴图外置悬浮操作条定位、桥接热区与窗口遮挡纯几何判定（100% 可单测）
public enum PinHoverGeometry {
    /// 闭区间命中判断，避免光标紧贴 `maxX` / `maxY` 物理边缘时因半开区间漏检
    public static func containsPointInclusive(_ rect: CGRect, _ point: CGPoint) -> Bool {
        guard !rect.isNull, !rect.isEmpty else { return false }
        return point.x >= rect.minX && point.x <= rect.maxX
            && point.y >= rect.minY && point.y <= rect.maxY
    }

    /// 计算外置悬浮条在目标屏幕可见区内的锚定矩形（优先置顶右对齐，触顶翻至下方；大尺寸贴图上下均无空间时内收于右上角）
    public static func hoverBarFrame(
        anchoringTo pinFrame: CGRect,
        barSize: CGSize,
        visibleBounds vf: CGRect,
        gap: CGFloat = 5
    ) -> CGRect {
        let minX = vf.minX + 4
        let maxX = max(minX, vf.maxX - barSize.width - 4)
        let x = min(max(minX, round(pinFrame.maxX - barSize.width)), maxX)
        let aboveY = round(pinFrame.maxY + gap)
        let belowY = round(pinFrame.minY - barSize.height - gap)
        if aboveY + barSize.height <= vf.maxY - 2 {
            return CGRect(x: x, y: aboveY, width: barSize.width, height: barSize.height)
        }
        if belowY >= vf.minY + 4 {
            return CGRect(x: x, y: belowY, width: barSize.width, height: barSize.height)
        }
        let insetX = min(max(minX, round(pinFrame.maxX - barSize.width - 8)), maxX)
        let insetTopY = min(vf.maxY - barSize.height - 6, round(pinFrame.maxY - barSize.height - 8))
        return CGRect(x: insetX, y: max(vf.minY + 6, insetTopY), width: barSize.width, height: barSize.height)
    }

    /// 贴图与悬浮条之间的窄桥接走廊（仅覆盖悬浮条下方/上方的 5pt 间隙，防止滑向操作条途中误隐藏）
    public static func bridgeCorridor(
        pinFrame: CGRect,
        barFrame: CGRect,
        horizontalSlop: CGFloat = 6
    ) -> CGRect {
        let minX = barFrame.minX - horizontalSlop
        let width = barFrame.width + horizontalSlop * 2
        if barFrame.minY >= pinFrame.maxY {
            return CGRect(x: minX, y: pinFrame.maxY - 2, width: width, height: (barFrame.minY - pinFrame.maxY) + 4)
        }
        if barFrame.maxY <= pinFrame.minY {
            return CGRect(x: minX, y: barFrame.maxY - 2, width: width, height: (pinFrame.minY - barFrame.maxY) + 4)
        }
        return barFrame.insetBy(dx: -2, dy: -2)
    }

    /// 光标是否落在贴图本体、可见悬浮条本体或二者桥接走廊内
    public static func isPointInHoverZone(
        point: CGPoint,
        pinFrame: CGRect,
        barFrame: CGRect?,
        isBarVisible: Bool
    ) -> Bool {
        if containsPointInclusive(pinFrame, point) { return true }
        guard isBarVisible, let bar = barFrame else { return false }
        return containsPointInclusive(bar, point)
            || containsPointInclusive(bridgeCorridor(pinFrame: pinFrame, barFrame: bar), point)
    }

    /// 判断目标窗口在当前光标点是否未被更高层级窗口遮挡（同时兼容独立窗口圆角/透明 PNG 的透明像素穿透）
    public static func isWindowUncovered(
        pinWindowNumber: Int,
        topWindowNumber: Int,
        belowPinWindowNumber: Int
    ) -> Bool {
        topWindowNumber == pinWindowNumber || topWindowNumber == belowPinWindowNumber
    }
}

// MARK: - EXIF 方向校正与安全解码

/// 带 EXIF 方向自动扶正与零全局缓存的图像读取及微缩略图工具（彻底杜绝 iPhone 竖拍 HEIC/JPEG 导入倒置与大图主线程重采样）
public enum ImageOrientationLoader {
    /// 读取文件并自动应用 EXIF 旋转/镜像方向（不写入 ImageIO 全局缓存，零常驻内存）
    public static func loadOrientedCGImage(from url: URL, maxPixelSize: Int? = nil) -> CGImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }

        // 当指定最大边长或文件存在非默认 EXIF 方向时，统一通过 CoreGraphics Transform 缩略管线一步扶正
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let orient = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
        let pixelW = (props?[kCGImagePropertyPixelWidth] as? Int) ?? 0
        let pixelH = (props?[kCGImagePropertyPixelHeight] as? Int) ?? 0
        let naturalMax = max(1, max(pixelW, pixelH))

        if maxPixelSize != nil || (orient != 1 && naturalMax > 1) {
            let targetMax = maxPixelSize ?? naturalMax
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(16, targetMax)
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                return ImageTransform.detachedCopy(cg)
            }
        }
        guard let raw = CGImageSourceCreateImageAtIndex(src, 0, srcOpts as CFDictionary) else { return nil }
        return ImageTransform.detachedCopy(raw)
    }

    /// 将高分辨率 `CGImage` 一次性降采样为轻量预览缩略图（避免在胶片条/预览卡上反复重采样 5K 位图）
    public static func makeThumbnailNSImage(from cgImage: CGImage, maxPixelSize: Int = 240) -> NSImage {
        let w = cgImage.width, h = cgImage.height
        let longest = max(1, max(w, h))
        let displayCG: CGImage
        if longest > maxPixelSize {
            let ratio = CGFloat(maxPixelSize) / CGFloat(longest)
            let nw = max(1, Int((CGFloat(w) * ratio).rounded()))
            let nh = max(1, Int((CGFloat(h) * ratio).rounded()))
            let cs = ColorSpaces.sRGB
            if let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.interpolationQuality = .medium
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: nw, height: nh))
                displayCG = ctx.makeImage() ?? cgImage
            } else {
                displayCG = cgImage
            }
        } else {
            displayCG = cgImage
        }
        return NSImage(cgImage: displayCG, size: NSSize(width: CGFloat(displayCG.width) * 0.5, height: CGFloat(displayCG.height) * 0.5))
    }
}

/// 贴图防误触双击关闭状态机：
/// 1. 常规双击要求实况文本分析已完成且落点不在文字及 6pt 缓冲带内，避免与双击选词或刚贴出时的懒加载冲突；
/// 2. 正在取消已有文字选区的点击序列绝不触发关闭；
/// 3. 两次点击间位移 ≤ 8pt 且单次无拖拽（位移 < 4pt），仅在松手时确认，杜绝与划词复制或拖窗误触；
/// 4. 按住 Option（`forceBypassText == true`）可忽略文字区直接关闭，方便满屏纯文字贴图。
public struct PinDoubleClickCloseGuard: Sendable {
    private var firstPoint: CGPoint?
    private var armedSecondPoint: CGPoint?
    private var suppressSequence = false

    public init() {}

    public mutating func reset() {
        firstPoint = nil
        armedSecondPoint = nil
        suppressSequence = false
    }

    public mutating func noteMouseDown(
        at point: CGPoint,
        clickCount: Int,
        nearText: Bool,
        hadActiveSelection: Bool,
        analysisSettled: Bool,
        forceBypassText: Bool
    ) {
        if clickCount <= 1 {
            armedSecondPoint = nil
            let blocked = !forceBypassText && (hadActiveSelection || !analysisSettled || nearText)
            if blocked {
                firstPoint = nil
                suppressSequence = true
            } else {
                firstPoint = point
                suppressSequence = false
            }
            return
        }
        guard clickCount == 2, !suppressSequence, let first = firstPoint else {
            armedSecondPoint = nil
            return
        }
        let blocked = !forceBypassText && (hadActiveSelection || !analysisSettled || nearText)
        let closeEnough = hypot(point.x - first.x, point.y - first.y) <= 8.0
        armedSecondPoint = (!blocked && closeEnough) ? point : nil
    }

    public mutating func noteDragged(to point: CGPoint) {
        if let first = firstPoint, hypot(point.x - first.x, point.y - first.y) >= 4.0 {
            firstPoint = nil
            suppressSequence = true
        }
        if let second = armedSecondPoint, hypot(point.x - second.x, point.y - second.y) >= 4.0 {
            armedSecondPoint = nil
        }
    }

    /// 在 `leftMouseUp` 调用：确认本次点击无拖拽且通过全部防误触校验时返回 `true`
    public mutating func shouldCloseOnMouseUp(at point: CGPoint) -> Bool {
        guard let second = armedSecondPoint else { return false }
        let ok = hypot(point.x - second.x, point.y - second.y) < 4.0
        reset()
        return ok
    }
}

/// 截屏选区双击复制防误触状态机：
/// - 必须两次静止点击（按下→松手位移均 < 4pt）都落在「已锁定且未变化的同一选区空白处」，且间隔在系统双击窗口内、相距 ≤ 8pt；
/// - 不盲信外部 `event.clickCount`（远程控制 / 触控板双击拖拽或刚建完选区后的首次点击常带 `clickCount == 2`），杜绝拉完框或点选后误触发复制直接关闭截屏面板。
public struct OverlayDoubleClickCopyGuard: Sendable {
    private var lastConfirmedClick: (time: TimeInterval, point: CGPoint, selection: CGRect)?
    private var activeDown: (point: CGPoint, selection: CGRect, armedCopy: Bool)?

    public init() {}

    public mutating func reset() {
        lastConfirmedClick = nil
        activeDown = nil
    }

    public mutating func noteSelectionChanged() {
        reset()
    }

    /// 仅当本次 `mouseDown` 落在已锁定选区空白内部（非控制柄、非已有标注、非文字/序号/橡皮工具）时调用
    public mutating func noteBlankInteriorMouseDown(
        at point: CGPoint,
        selection: CGRect,
        now: TimeInterval,
        doubleClickInterval: TimeInterval
    ) {
        let interval = max(0.15, min(1.0, doubleClickInterval))
        let armed: Bool
        if let prev = lastConfirmedClick,
           prev.selection == selection,
           now >= prev.time,
           (now - prev.time) <= interval,
           hypot(point.x - prev.point.x, point.y - prev.point.y) <= 8.0 {
            armed = true
        } else {
            armed = false
        }
        activeDown = (point: point, selection: selection, armedCopy: armed)
    }

    public mutating func noteDragged(to point: CGPoint) {
        guard let down = activeDown else { return }
        if hypot(point.x - down.point.x, point.y - down.point.y) >= 4.0 {
            reset()
        }
    }

    /// 在 `mouseUp` 调用：第二次静止点击返回 `true`（触发复制/录屏）并复位；首次静止点击记录为起点并返回 `false`
    public mutating func shouldFinishOnMouseUp(at point: CGPoint, selection: CGRect?, now: TimeInterval) -> Bool {
        guard let down = activeDown else { return false }
        activeDown = nil
        guard let sel = selection, sel == down.selection,
              hypot(point.x - down.point.x, point.y - down.point.y) < 4.0 else {
            lastConfirmedClick = nil
            return false
        }
        if down.armedCopy {
            lastConfirmedClick = nil
            return true
        }
        lastConfirmedClick = (time: now, point: point, selection: sel)
        return false
    }
}

/// 外部划词工具可能在拖动松手后发送复制。真实按住 Command 时保留按键映射工具的转发。
package struct OverlayDragCopyGuard {
    private var dragged = false
    private var ended: TimeInterval?
    package init() {}
    package mutating func begin() { dragged = false; ended = nil }
    package mutating func drag() { dragged = true }
    package mutating func end(at time: TimeInterval) { ended = dragged ? time : nil }
    package func blocksExternalCopy(at time: TimeInterval, hardwareCommand: Bool) -> Bool {
        guard let ended, !hardwareCommand else { return false }
        return (0..<0.25).contains(time - ended)
    }
}
