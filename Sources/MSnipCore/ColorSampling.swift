import AppKit
import CoreGraphics
import Foundation

/// PixPin 风格的屏幕取色复制格式（支持 Shift 循环切换并持久化）
public enum ColorCopyFormat: String, CaseIterable, Codable, Sendable {
    case hex = "hex"
    case rgb = "rgb"
    case hsl = "hsl"
    case hsv = "hsv"

    public var label: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .hsv: return "HSV"
        }
    }

    public var next: ColorCopyFormat {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .hex }
        return all[(idx + 1) % all.count]
    }

    public func format(r: Int, g: Int, b: Int) -> String {
        let cr = min(max(0, r), 255)
        let cg = min(max(0, g), 255)
        let cb = min(max(0, b), 255)
        switch self {
        case .hex:
            return String(format: "#%02X%02X%02X", cr, cg, cb)
        case .rgb:
            return "rgb(\(cr), \(cg), \(cb))"
        case .hsl:
            let (h, s, l) = Self.rgbToHSL(r: cr, g: cg, b: cb)
            return "hsl(\(h), \(s)%, \(l)%)"
        case .hsv:
            let (h, s, v) = Self.rgbToHSV(r: cr, g: cg, b: cb)
            return "hsv(\(h), \(s)%, \(v)%)"
        }
    }

    public static func rgbToHSL(r: Int, g: Int, b: Int) -> (h: Int, s: Int, l: Int) {
        let rf = Double(r) / 255.0, gf = Double(g) / 255.0, bf = Double(b) / 255.0
        let maxC = max(rf, max(gf, bf)), minC = min(rf, min(gf, bf))
        let delta = maxC - minC
        let l = (maxC + minC) * 0.5
        guard delta > 1e-6 else {
            return (0, 0, Int((l * 100.0).rounded()))
        }
        let s = delta / (1.0 - abs(2.0 * l - 1.0))
        let hDeg = computeHueDegrees(rf: rf, gf: gf, bf: bf, maxC: maxC, delta: delta)
        return (Int(hDeg.rounded()) % 360, Int((s * 100.0).rounded()), Int((l * 100.0).rounded()))
    }

    public static func rgbToHSV(r: Int, g: Int, b: Int) -> (h: Int, s: Int, v: Int) {
        let rf = Double(r) / 255.0, gf = Double(g) / 255.0, bf = Double(b) / 255.0
        let maxC = max(rf, max(gf, bf)), minC = min(rf, min(gf, bf))
        let delta = maxC - minC
        guard delta > 1e-6, maxC > 1e-6 else {
            return (0, 0, Int((maxC * 100.0).rounded()))
        }
        let s = delta / maxC
        let hDeg = computeHueDegrees(rf: rf, gf: gf, bf: bf, maxC: maxC, delta: delta)
        return (Int(hDeg.rounded()) % 360, Int((s * 100.0).rounded()), Int((maxC * 100.0).rounded()))
    }

    /// 将 HSV (`h: 0...360`, `s: 0...1`, `v: 0...1`) 转换为 8-bit `RGBAColor`
    public static func hsvToRGB(h: Double, s: Double, v: Double) -> RGBAColor {
        let ch = ((h.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let cs = min(1.0, max(0.0, s)), cv = min(1.0, max(0.0, v))
        let c = cv * cs
        let x = c * (1.0 - abs((ch / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = cv - c
        let (r1, g1, b1): (Double, Double, Double)
        switch ch {
        case 0..<60:    (r1, g1, b1) = (c, x, 0)
        case 60..<120:  (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default:        (r1, g1, b1) = (c, 0, x)
        }
        return RGBAColor(
            UInt8(min(255, max(0, Int(((r1 + m) * 255.0).rounded())))),
            UInt8(min(255, max(0, Int(((g1 + m) * 255.0).rounded())))),
            UInt8(min(255, max(0, Int(((b1 + m) * 255.0).rounded()))))
        )
    }

    private static func computeHueDegrees(rf: Double, gf: Double, bf: Double, maxC: Double, delta: Double) -> Double {
        var raw: Double
        if maxC == rf {
            raw = ((gf - bf) / delta).truncatingRemainder(dividingBy: 6.0)
        } else if maxC == gf {
            raw = ((bf - rf) / delta) + 2.0
        } else {
            raw = ((rf - gf) / delta) + 4.0
        }
        raw *= 60.0
        if raw < 0 { raw += 360.0 }
        return raw
    }
}

public extension RGBAColor {
    func formatted(as format: ColorCopyFormat) -> String {
        format.format(r: Int(r), g: Int(g), b: Int(b))
    }

    var relativeLuminance: Double {
        (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
    }

    /// 解析剪贴板中的 `#RRGGBB` / `#RGB` / `rgb(r, g, b)` 色值文本（供 `⌘2` 一键生成色彩贴图卡）
    static func parseColorString(_ raw: String) -> RGBAColor? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3, trimmed.count <= 32 else { return nil }

        let hexCandidate = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        if hexCandidate.count == 6, hexCandidate.allSatisfy(\.isHexDigit), let val = UInt32(hexCandidate, radix: 16) {
            return RGBAColor(UInt8((val >> 16) & 0xFF), UInt8((val >> 8) & 0xFF), UInt8(val & 0xFF))
        }
        if hexCandidate.count == 3, hexCandidate.allSatisfy(\.isHexDigit), let val = UInt32(hexCandidate, radix: 16) {
            return RGBAColor(UInt8(((val >> 8) & 0xF) * 17), UInt8(((val >> 4) & 0xF) * 17), UInt8((val & 0xF) * 17))
        }
        if trimmed.hasPrefix("#") { return nil }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("rgb("), lower.hasSuffix(")") {
            let body = String(lower.dropFirst(4).dropLast())
            let parts = body.components(separatedBy: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 3, parts.allSatisfy({ (0...255).contains($0) }) {
                return RGBAColor(UInt8(parts[0]), UInt8(parts[1]), UInt8(parts[2]))
            }
        }
        return nil
    }

    /// 渲染 PixPin 风格的高清色彩贴图卡片（左侧色块 + 右侧 HEX / RGB / HSL 对照）
    static func renderColorPinCard(_ color: RGBAColor, scale: CGFloat = 2.0) -> CGImage? {
        let wPt: CGFloat = 224
        let hPt: CGFloat = 92
        let s = max(1.0, scale)
        let outW = Int((wPt * s).rounded())
        let outH = Int((hPt * s).rounded())
        let cs = ColorSpaces.sRGB
        guard let ctx = CGContext(
            data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(outH))
        ctx.scaleBy(x: s, y: -s)

        let prev = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        defer { NSGraphicsContext.current = prev }

        let bg = CGPath(roundedRect: CGRect(x: 0, y: 0, width: wPt, height: hPt), cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(bg)
        ctx.clip()
        ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.125, blue: 0.145, alpha: 0.96).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: wPt, height: hPt))

        let swatchRect = CGRect(x: 12, y: 12, width: 68, height: 68)
        let swatchPath = CGPath(roundedRect: swatchRect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(swatchPath)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.addPath(swatchPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let hexStr = color.formatted(as: .hex) as NSString
        let rgbStr = "RGB: \(color.r), \(color.g), \(color.b)" as NSString
        let (h, sat, lig) = ColorCopyFormat.rgbToHSL(r: Int(color.r), g: Int(color.g), b: Int(color.b))
        let hslStr = "HSL: \(h)°, \(sat)%, \(lig)%" as NSString

        hexStr.draw(at: CGPoint(x: 92, y: 14), withAttributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .bold),
            .foregroundColor: NSColor.white
        ])
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor(white: 0.78, alpha: 1.0)
        ]
        rgbStr.draw(at: CGPoint(x: 92, y: 41), withAttributes: subAttrs)
        hslStr.draw(at: CGPoint(x: 92, y: 61), withAttributes: subAttrs)

        return ctx.makeImage()
    }
}

// MARK: - 屏幕抓取色彩空间分流与归一化

/// 屏幕抓取色彩空间分流与归一化（纯函数，100% 可单测）：
/// - 色度学等价 Display P3 的屏幕（含 `name == nil` 的 MacBook 内置 `Color LCD`）显式请求 `CGColorSpace.displayP3`；
/// - 其余屏幕（外接 HDR / BT.2020、厂商自定义 ICC、AdobeRGB、sRGB）显式请求 `CGColorSpace.sRGB`，
///   避免 `SCStreamConfiguration.colorSpaceName` 留空时吐出宽色域原始像素却丢失 ICC 标签导致严重偏色；
/// - 兜底路径拿到的 8-bit 非标自定义 ICC 抓图做真实像素矩阵转换到 `sRGB`，保留标准 `sRGB` / `Display P3` / `DeviceRGB`（不盲猜二次转换）。
public enum CaptureColorSpace {
    private static let displayP3: CGColorSpace? = CGColorSpace(name: CGColorSpace.displayP3)
    private static let extendedLinearSRGB: CGColorSpace? = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
    private static let deviceRGB: CGColorSpace = CGColorSpaceCreateDeviceRGB()

    /// 通过三原色、白点与中灰在 `extendedLinearSRGB` 下的色度学比对，判断任意 RGB 色彩空间（含无名 `Color LCD`）是否等价 Display P3。
    public static func isDisplayP3Equivalent(_ space: CGColorSpace?) -> Bool {
        guard let space, space.model == .rgb, let p3 = displayP3 else { return false }
        if CFEqual(space, p3) { return true }
        if CFEqual(space, ColorSpaces.sRGB) || CFEqual(space, deviceRGB) { return false }
        guard let ref = extendedLinearSRGB else { return false }
        let probes: [(CGFloat, CGFloat, CGFloat)] = [
            (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 1), (0.5, 0.5, 0.5)
        ]
        for (r, g, b) in probes {
            guard let actual = CGColor(colorSpace: space, components: [r, g, b, 1])?
                    .converted(to: ref, intent: .relativeColorimetric, options: nil)?.components,
                  let expected = CGColor(colorSpace: p3, components: [r, g, b, 1])?
                    .converted(to: ref, intent: .relativeColorimetric, options: nil)?.components,
                  actual.count >= 3, expected.count >= 3 else {
                return false
            }
            if abs(actual[0] - expected[0]) >= 0.01
                || abs(actual[1] - expected[1]) >= 0.01
                || abs(actual[2] - expected[2]) >= 0.01 {
                return false
            }
        }
        return true
    }

    /// 供 `SCStreamConfiguration.colorSpaceName` 使用：永远返回显式标准命名色域，绝不留空。
    /// 预留 `forceSRGB` 参数便于后续按需挂载用户开关。
    public static func preferredCaptureColorSpaceName(
        for displayColorSpace: CGColorSpace?,
        forceSRGB: Bool = false
    ) -> CFString {
        if !forceSRGB, isDisplayP3Equivalent(displayColorSpace) {
            return CGColorSpace.displayP3
        }
        return CGColorSpace.sRGB
    }

    /// 仅用于抓屏回退路径（如 `CGDisplayCreateImage` / `CGWindowListCreateImage` 或系统未遵从 `colorSpaceName`）的像素级归一化：
    /// - 8-bit 标准 `sRGB`、等价 `Display P3`、`DeviceRGB`（不盲猜源色域避免二次转换）以及非 RGB 图像零拷贝透传；
    /// - 其余自定义显示器 ICC、BT.2020 或 >8-bit HDR RGB 抓图，经 `CGContext(space: sRGB)` + `.relativeColorimetric` 真实转换像素值。
    public static func normalizedCapturedImage(_ image: CGImage, forceSRGB: Bool = false) -> CGImage {
        guard let src = image.colorSpace,
              src.model == .rgb else {
            return image
        }
        let srgb = ColorSpaces.sRGB
        if image.bitsPerComponent <= 8 {
            if CFEqual(src, srgb) || CFEqual(src, deviceRGB) {
                return image
            }
            if !forceSRGB, isDisplayP3Equivalent(src) {
                return image
            }
        }
        let w = image.width, h = image.height
        guard w > 0, h > 0,
              let ctx = CGContext(
                  data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return image
        }
        ctx.interpolationQuality = .none
        ctx.setRenderingIntent(.relativeColorimetric)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    /// 将指定色域的 8-bit 像素值换算为标准 sRGB 8-bit `RGBAColor`（供放大镜取色器在 Display P3 屏上仍输出准确网页/CSS 色值）
    public static func toSRGBColor(r: Int, g: Int, b: Int, from sourceSpace: CGColorSpace) -> RGBAColor {
        let cr = min(max(0, r), 255), cg = min(max(0, g), 255), cb = min(max(0, b), 255)
        if CFEqual(sourceSpace, ColorSpaces.sRGB) || CFEqual(sourceSpace, deviceRGB) {
            return RGBAColor(UInt8(cr), UInt8(cg), UInt8(cb))
        }
        // 标准 Display P3 走栈上零堆分配 3×3 线性矩阵直算（与 CoreGraphics `.relativeColorimetric` 逐值一致，~100 ns）
        if let p3 = displayP3, CFEqual(sourceSpace, p3) {
            let rl = srgbToLinear(Double(cr) / 255.0)
            let gl = srgbToLinear(Double(cg) / 255.0)
            let bl = srgbToLinear(Double(cb) / 255.0)
            let sr =  1.2249401762805588 * rl - 0.2249401762805588 * gl
            let sg = -0.0420569547096881 * rl + 1.0420569547096881 * gl
            let sb = -0.0196375545903343 * rl - 0.0786360455506324 * gl + 1.0982736001409667 * bl
            return RGBAColor(linearToSRGBByte(sr), linearToSRGBByte(sg), linearToSRGBByte(sb))
        }
        if let converted = CGColor(
            colorSpace: sourceSpace,
            components: [CGFloat(cr) / 255.0, CGFloat(cg) / 255.0, CGFloat(cb) / 255.0, 1.0]
        )?.converted(to: ColorSpaces.sRGB, intent: .relativeColorimetric, options: nil),
           let comps = converted.components, comps.count >= 3 {
            return RGBAColor(
                UInt8(min(255, max(0, Int((comps[0] * 255.0).rounded())))),
                UInt8(min(255, max(0, Int((comps[1] * 255.0).rounded())))),
                UInt8(min(255, max(0, Int((comps[2] * 255.0).rounded()))))
            )
        }
        return RGBAColor(UInt8(cr), UInt8(cg), UInt8(cb))
    }

    /// 供诊断日志使用的安全色域标签（不依赖 `String(describing:)` 反射）
    public static func diagnosticTag(for space: CGColorSpace?) -> String {
        guard let space else { return "none" }
        if CFEqual(space, deviceRGB) { return "kCGColorSpaceDeviceRGB" }
        if let name = space.name as String? { return name }
        if isDisplayP3Equivalent(space) { return "custom-P3" }
        return space.model == .rgb ? "custom-RGB" : "model-\(space.model.rawValue)"
    }

    private static func srgbToLinear(_ u: Double) -> Double {
        u <= 0.04045 ? (u / 12.92) : pow((u + 0.055) / 1.055, 2.4)
    }

    private static func linearToSRGBByte(_ v: Double) -> UInt8 {
        let clamped = min(1.0, max(0.0, v))
        let encoded = clamped <= 0.0031308 ? (12.92 * clamped) : (1.055 * pow(clamped, 1.0 / 2.4) - 0.055)
        return UInt8(min(255, max(0, Int((encoded * 255.0).rounded()))))
    }
}

public extension PixelSampler {
    /// 按物理像素坐标 `(px, py)`（左上角为原点）读取标准 sRGB `RGBAColor`（供取色器在 P3 屏上保持标准 CSS/HEX 读数）
    func sampleSRGB(px: Int, py: Int) -> RGBAColor {
        let (r, g, b) = sampleRGB(px: px, py: py)
        return CaptureColorSpace.toSRGBColor(r: r, g: g, b: b, from: samplingColorSpace)
    }
}
