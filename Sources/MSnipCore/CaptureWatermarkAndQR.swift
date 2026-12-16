import CoreGraphics
import Foundation

/// 截图窗口快捷水印记忆配置（默认关闭，单击选区右侧水印圆钮按上次样式/文案/大小/透明度即时开启）
public struct CaptureWatermarkConfig: Codable, Equatable, Sendable {
    public var preferredStyle: CollageWatermarkStyle
    public var text: String
    public var opacity: CGFloat
    public var sizeScale: CGFloat
    public var includeDate: Bool

    public static let minOpacity: CGFloat = 0.15
    public static let maxOpacity: CGFloat = 1.0
    public static let defaultOpacity: CGFloat = 0.78

    public static let minSizeScale: CGFloat = 0.32
    public static let maxSizeScale: CGFloat = 5.8
    public static let defaultSizeScale: CGFloat = 1.0

    public static let minSizeLevel: Int = 1
    public static let maxSizeLevel: Int = 100
    public static let defaultSizeLevel: Int = 40

    /// 1–100 整数档位（感知对数映射：1 → 0.32×，40 → ~1.0×，100 → 5.8×，比值约 18×）
    public var sizeLevel: Int {
        get { Self.sizeLevel(forScale: sizeScale) }
        set { sizeScale = Self.sizeScale(forLevel: newValue) }
    }

    public init(
        preferredStyle: CollageWatermarkStyle = .corner,
        text: String = "",
        opacity: CGFloat = CaptureWatermarkConfig.defaultOpacity,
        sizeScale: CGFloat = CaptureWatermarkConfig.defaultSizeScale,
        includeDate: Bool = false
    ) {
        self.preferredStyle = (preferredStyle == .none) ? .corner : preferredStyle
        self.text = text
        self.opacity = Self.clampedOpacity(opacity)
        self.sizeScale = Self.clampedSizeScale(sizeScale)
        self.includeDate = includeDate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let style = (try? c.decodeIfPresent(CollageWatermarkStyle.self, forKey: .preferredStyle)) ?? .corner
        preferredStyle = (style == .none) ? .corner : style
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? ""
        opacity = Self.clampedOpacity((try? c.decodeIfPresent(CGFloat.self, forKey: .opacity)) ?? Self.defaultOpacity)
        sizeScale = Self.clampedSizeScale((try? c.decodeIfPresent(CGFloat.self, forKey: .sizeScale)) ?? Self.defaultSizeScale)
        includeDate = (try? c.decodeIfPresent(Bool.self, forKey: .includeDate)) ?? false
    }

    public static func clampedOpacity(_ raw: CGFloat) -> CGFloat {
        min(maxOpacity, max(minOpacity, raw))
    }

    public static func clampedSizeScale(_ raw: CGFloat) -> CGFloat {
        min(maxSizeScale, max(minSizeScale, raw))
    }

    public static func clampedSizeLevel(_ raw: Int) -> Int {
        min(maxSizeLevel, max(minSizeLevel, raw))
    }

    /// 1–100 档位 → 实际字号倍率（指数曲线保证小字精细、大字跨度充足，且 1...100 逐档可逆）
    public static func sizeScale(forLevel level: Int) -> CGFloat {
        let clamped = clampedSizeLevel(level)
        if clamped == minSizeLevel { return minSizeScale }
        if clamped == maxSizeLevel { return maxSizeScale }
        if clamped == defaultSizeLevel { return defaultSizeScale }
        let t = Double(clamped - minSizeLevel) / Double(maxSizeLevel - minSizeLevel)
        let ratio = Double(maxSizeScale / minSizeScale)
        return clampedSizeScale(CGFloat(Double(minSizeScale) * pow(ratio, t)))
    }

    /// 实际字号倍率 → 1–100 档位
    public static func sizeLevel(forScale scale: CGFloat) -> Int {
        let s = Double(clampedSizeScale(scale))
        let minS = Double(minSizeScale)
        let maxS = Double(maxSizeScale)
        let t = log(s / minS) / log(maxS / minS)
        let raw = Int((t * Double(maxSizeLevel - minSizeLevel)).rounded()) + minSizeLevel
        return clampedSizeLevel(raw)
    }

    /// 供水印渲染使用的最终文本：去首尾空白，空文案回落为 `MSnip`，开启「附加日期」时自动拼 ` · yyyy.MM.dd`
    public func resolvedText(now: Date = Date()) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Peekly" : trimmed
        guard includeDate else { return base }
        return "\(base) · \(Self.formatDate(now))"
    }

    private static func formatDate(_ date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 2026
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        let mm = m < 10 ? "0\(m)" : "\(m)"
        let dd = d < 10 ? "0\(d)" : "\(d)"
        return "\(y).\(mm).\(dd)"
    }

    /// 采样选区内 6×6 网格像素估算底图明暗（Rec.709 相对亮度 < 0.52 视为深色），用于水印自适应高对比配色
    public static func estimateIsDark(sampler: PixelSampler, selection: CGRect, scale: CGFloat) -> Bool {
        let s = max(1.0, scale)
        let minX = max(0, Int(round(selection.minX * s)))
        let minY = max(0, Int(round(selection.minY * s)))
        let maxX = min(sampler.width - 1, Int(round(selection.maxX * s)) - 1)
        let maxY = min(sampler.height - 1, Int(round(selection.maxY * s)) - 1)
        guard maxX >= minX, maxY >= minY else { return false }

        let grid = 6
        var lumaSum: Double = 0
        var count = 0
        for gy in 0..<grid {
            let py = minY + ((maxY - minY) * (2 * gy + 1)) / (2 * grid)
            for gx in 0..<grid {
                let px = minX + ((maxX - minX) * (2 * gx + 1)) / (2 * grid)
                let (r, g, b) = sampler.sampleRGB(px: px, py: py)
                lumaSum += (0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)) / 255.0
                count += 1
            }
        }
        guard count > 0 else { return false }
        return (lumaSum / Double(count)) < 0.52
    }

    /// 从任意 `CGImage` 缩采样估算明暗（供无 `PixelSampler` 场景如原位翻译导出复用）
    public static func estimateIsDark(image: CGImage) -> Bool {
        let side = 8
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let ok: Bool = bytes.withUnsafeMutableBytes { buf in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(
                      data: ptr, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                      space: ColorSpaces.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return false }
        var lumaSum: Double = 0
        let n = side * side
        for i in 0..<n {
            let r = Double(bytes[i * 4]) / 255.0
            let g = Double(bytes[i * 4 + 1]) / 255.0
            let b = Double(bytes[i * 4 + 2]) / 255.0
            lumaSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return (lumaSum / Double(n)) < 0.52
    }
}

// MARK: - 二维码 / 条形码检测结果与语义解析

/// 单个识别到的二维码 / 条形码条目（含归一化左下角坐标 `0...1`，供画布原位高亮与多码交互）
public struct DetectedBarcode: Equatable, Sendable {
    public let payload: String
    /// Vision 归一化坐标系（左下角原点 `0...1`）；无法定位时为 `.zero`
    public let box: CGRect
    public let isQRCode: Bool

    public init(payload: String, box: CGRect = .zero, isQRCode: Bool = true) {
        self.payload = payload
        self.box = box
        self.isQRCode = isQRCode
    }

    /// 映射为覆盖层翻转坐标（左上角原点逻辑点）中位于 `selection` 内的精确位置框
    public func overlayRect(in selection: CGRect) -> CGRect {
        guard box.width > 0.001, box.height > 0.001, selection.width > 1, selection.height > 1 else { return .zero }
        let nx = min(1, max(0, box.minX))
        let ny = min(1, max(0, box.minY))
        let nw = min(1 - nx, max(0, box.width))
        let nh = min(1 - ny, max(0, box.height))
        let x = selection.minX + nx * selection.width
        let y = selection.minY + (1.0 - (ny + nh)) * selection.height
        return CGRect(x: x, y: y, width: nw * selection.width, height: nh * selection.height)
    }

    /// 去重并按视觉阅读顺序排序（先上后下、再左到右）：
    /// - 仅合并「载荷相同且空间高度重叠」的重复检出；
    /// - 不同位置的多张二维码即便内容完全相同也全部保留，各自拥有原位气泡。
    public static func deduplicated(_ rawItems: [DetectedBarcode]) -> [DetectedBarcode] {
        var kept: [DetectedBarcode] = []
        for item in rawItems {
            let trimmed = item.payload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let normalized = DetectedBarcode(payload: trimmed, box: item.box, isQRCode: item.isQRCode)
            let isSpatialDup = kept.contains { existing in
                guard existing.payload == normalized.payload else { return false }
                let a = existing.box, b = normalized.box
                if a.width <= 0.001 || a.height <= 0.001 || b.width <= 0.001 || b.height <= 0.001 {
                    return true
                }
                let inter = a.intersection(b)
                guard !inter.isNull, inter.width > 0, inter.height > 0 else { return false }
                let interArea = inter.width * inter.height
                let unionArea = a.width * a.height + b.width * b.height - interArea
                return unionArea > 0 && (interArea / unionArea) > 0.25
            }
            if !isSpatialDup { kept.append(normalized) }
        }
        return kept.sorted { a, b in
            if abs(a.box.maxY - b.box.maxY) > 0.06 { return a.box.maxY > b.box.maxY }
            return a.box.minX < b.box.minX
        }
    }
}

/// 截图浮层使用左上角原点。横条在屏幕左缘会伸到选区右侧，矮选区的三个侧边按钮也可能高过选区。
public struct OverlayToolbarLayout {
    public let safeBounds: CGRect
    public var obstacles: [CGRect] = []
    private let selection: CGRect
    private let anchor: CGRect
    private let gap: CGFloat = 8

    public init(selection: CGRect, pillSize: CGSize, safeBounds safe: CGRect) {
        safeBounds = safe
        self.selection = selection
        let left = selection.minX - pillSize.width - 10
        var x = selection.maxX + 10, y = selection.minY + 2
        if x + pillSize.width > safe.maxX {
            if left >= safe.minX + 2 {
                x = left
            } else {
                // 选区几乎占满整屏时，在框内右上角留出控制柄的位置。
                x = min(selection.maxX - 12, safe.maxX - 2) - pillSize.width
                y = max(safe.minY + 4, selection.minY + 12)
            }
        }
        anchor = CGRect(x: x.rounded(), y: y.rounded(), width: pillSize.width, height: pillSize.height)
    }

    /// 优先放在选区下方。靠近屏幕顶底且两栏横向相撞时，给竖条留出最小高度，避免两栏隔开。
    public func automaticOrigin(size: CGSize, showPills: Bool) -> CGPoint {
        let x = min(max(safeBounds.minX + 10, selection.maxX - size.width), safeBounds.maxX - size.width - 10).rounded()
        var below = selection.maxY + 10
        var above = selection.minY - 10 - size.height
        if showPills && x < anchor.maxX + gap && x + size.width + gap > anchor.minX {
            below = max(below, safeBounds.minY + anchor.height + gap)
            above = min(above, safeBounds.maxY - anchor.height - gap - size.height)
        }
        let y: CGFloat
        if below + size.height + 40 <= safeBounds.maxY {
            y = below
        } else if above >= safeBounds.minY {
            y = above
        } else {
            y = max(safeBounds.minY, min(selection.maxY - size.height - 12, safeBounds.maxY - size.height))
        }
        return CGPoint(x: x, y: y.rounded())
    }

    public func pills() -> CGRect {
        place(anchor, near: min(selection.midY, anchor.midY))
    }

    public func panel(beside pills: CGRect, slotCenterY: CGFloat, size: CGSize) -> CGRect {
        let right = pills.maxX + gap
        let left = pills.minX - size.width - gap
        let fitsRight = right + size.width <= safeBounds.maxX
        let center = pills.minY + slotCenterY
        let rect = CGRect(x: fitsRight ? right : left, y: center - size.height / 2, width: size.width, height: size.height)
        // 同侧被长菜单占满时，先尝试贴着按钮的另一侧，最后才绕到菜单边缘。
        var layout = self
        layout.obstacles.append(pills)
        return layout.place(rect, near: center, alternateX: fitsRight ? left : right)
    }

    /// 优先沿原来的列向上或向下让开。保存菜单占满该列时，才尝试从障碍物两侧绕开。
    private func place(_ rect: CGRect, near centerY: CGFloat, alternateX: CGFloat? = nil) -> CGRect {
        let x = max(safeBounds.minX, min(rect.minX.rounded(), safeBounds.maxX - rect.width))
        let y = max(safeBounds.minY, min(rect.minY.rounded(), safeBounds.maxY - rect.height))
        let preferred = CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
        func clear(_ frame: CGRect) -> Bool {
            let padded = frame.insetBy(dx: -gap, dy: -gap)
            return !obstacles.contains(where: padded.intersects)
        }
        if clear(preferred) { return preferred }

        var best: CGRect?
        var distance = CGFloat.infinity
        func tryColumn(_ cx: CGFloat) {
            guard cx >= safeBounds.minX, cx + rect.width <= safeBounds.maxX else { return }
            func consider(_ cy: CGFloat) {
                let frame = CGRect(origin: CGPoint(x: cx, y: cy), size: rect.size)
                let d = abs(cx - x) + abs(frame.midY - centerY)
                guard d < distance, safeBounds.contains(frame), clear(frame) else { return }
                best = frame
                distance = d
            }
            consider(y)
            for bar in obstacles {
                consider(bar.minY - gap - rect.height)
                consider(bar.maxY + gap)
            }
        }
        tryColumn(x)
        if best == nil, let alternateX { tryColumn(alternateX) }
        if best == nil {
            for bar in obstacles {
                tryColumn(bar.minX - gap - rect.width)
                tryColumn(bar.maxX + gap)
            }
        }
        return best ?? preferred
    }
}

/// 选区内多个原位二维码气泡的居中防重叠排布（优先贴于每个二维码正上方居中，自动避让边缘、工具栏、尺寸胶囊与相邻气泡）
public enum OverlayQRBannerLayout {
    public static func place(
        qrRects: [CGRect],
        pillSizes: [CGSize],
        selection: CGRect,
        canvasWidth: CGFloat,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        hudPillFrame: CGRect?,
        obstacles: [CGRect]
    ) -> [CGPoint] {
        let count = min(qrRects.count, pillSizes.count)
        guard count > 0 else { return [] }
        let padX: CGFloat = 10
        let gapY: CGFloat = 6
        var placedRects: [CGRect] = []
        var origins: [CGPoint] = []
        origins.reserveCapacity(count)

        func clampX(_ x: CGFloat, width: CGFloat) -> CGFloat {
            let maxX = max(padX, canvasWidth - width - padX)
            return round(min(max(padX, x), maxX))
        }

        func isValidY(_ y: CGFloat, height: CGFloat) -> Bool {
            y >= safeTop && (y + height) <= safeBottom
        }

        func hitsHardObstacle(_ rect: CGRect, includeHUD: Bool) -> Bool {
            for obs in obstacles where !obs.isEmpty && rect.intersects(obs.insetBy(dx: -4, dy: -2)) {
                return true
            }
            if includeHUD, let hud = hudPillFrame, !hud.isEmpty, rect.intersects(hud.insetBy(dx: -4, dy: -2)) {
                return true
            }
            for prev in placedRects where rect.intersects(prev.insetBy(dx: -3, dy: -2)) {
                return true
            }
            return false
        }

        for i in 0..<count {
            let sz = pillSizes[i]
            let rawQR = qrRects[i]
            let anchor = (rawQR.width >= 6 && rawQR.height >= 6) ? rawQR : selection
            let centerX = clampX(anchor.midX - sz.width * 0.5, width: sz.width)
            let aboveY = round(anchor.minY - sz.height - gapY)
            let belowY = round(anchor.maxY + gapY)
            let insideTopY = round(anchor.minY + gapY)

            var chosen: CGRect?

            // 1) 首选：二维码正上方水平居中
            let aboveRect = CGRect(x: centerX, y: aboveY, width: sz.width, height: sz.height)
            if isValidY(aboveY, height: sz.height) {
                if !hitsHardObstacle(aboveRect, includeHUD: true) {
                    chosen = aboveRect
                } else if !hitsHardObstacle(aboveRect, includeHUD: false),
                          let hud = hudPillFrame, !hud.isEmpty, hud.maxX < anchor.maxX {
                    // 仅擦到左上角尺寸胶囊时，尝试沿同一水平线微右移以保持多码气泡齐平
                    let nudgedX = clampX(hud.maxX + 6, width: sz.width)
                    let nudged = CGRect(x: nudgedX, y: aboveY, width: sz.width, height: sz.height)
                    if !hitsHardObstacle(nudged, includeHUD: true) {
                        chosen = nudged
                    }
                }
            }

            // 2) 次选：二维码正下方水平居中（不遮挡二维码本体）
            if chosen == nil, isValidY(belowY, height: sz.height) {
                let belowRect = CGRect(x: centerX, y: belowY, width: sz.width, height: sz.height)
                if !hitsHardObstacle(belowRect, includeHUD: true) {
                    chosen = belowRect
                }
            }

            // 3) 多码紧贴时尝试在相撞气泡正上方错层一层
            if chosen == nil {
                let colliding = placedRects.filter {
                    CGRect(x: centerX, y: aboveY, width: sz.width, height: sz.height).intersects($0.insetBy(dx: -3, dy: -2))
                }
                if let topMost = colliding.map(\.minY).min() {
                    let staggeredY = round(topMost - sz.height - 4)
                    let staggered = CGRect(x: centerX, y: staggeredY, width: sz.width, height: sz.height)
                    if isValidY(staggeredY, height: sz.height), !hitsHardObstacle(staggered, includeHUD: true) {
                        chosen = staggered
                    }
                }
            }

            // 4) 兜底：二维码内部靠上居中
            if chosen == nil {
                let clampedY = round(min(max(safeTop, insideTopY), max(safeTop, safeBottom - sz.height)))
                let inside = CGRect(x: centerX, y: clampedY, width: sz.width, height: sz.height)
                if !hitsHardObstacle(inside, includeHUD: false) {
                    chosen = inside
                } else {
                    let fallbackY = round(min(max(safeTop, aboveY), max(safeTop, safeBottom - sz.height)))
                    chosen = CGRect(x: centerX, y: fallbackY, width: sz.width, height: sz.height)
                }
            }

            let finalRect = chosen!
            placedRects.append(finalRect)
            origins.append(finalRect.origin)
        }
        return origins
    }
}

/// 二维码 / 条形码载荷语义解析（链接 / Wi-Fi / 邮箱 / 电话 / 纯文本）
public enum ParsedBarcodePayload: Equatable, Sendable {
    case url(URL, hostDisplay: String, raw: String)
    case wifi(ssid: String, password: String?, security: String?, hidden: Bool, raw: String)
    case email(address: String, raw: String)
    case phone(number: String, raw: String)
    case text(String)

    public static func parse(_ rawInput: String) -> ParsedBarcodePayload {
        let raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = raw.lowercased()

        // 1) HTTP / HTTPS 链接
        if (lower.hasPrefix("http://") || lower.hasPrefix("https://")),
           let url = URL(string: raw),
           let host = url.host, !host.isEmpty {
            let path = (url.path == "/" || url.path.isEmpty) ? "" : url.path
            let display = host + (path.count > 22 ? String(path.prefix(22)) + "…" : path)
            return .url(url, hostDisplay: display, raw: raw)
        }

        // 2) 标准 Wi-Fi 二维码：WIFI:T:WPA;S:MyNet;P:secret;H:true;;
        if lower.hasPrefix("wifi:") {
            let fields = parseWiFiFields(String(raw.dropFirst(5)))
            if let ssid = fields["S"], !ssid.isEmpty {
                let rawPass = fields["P"]
                let password = (rawPass?.isEmpty == false) ? rawPass : nil
                let rawSec = fields["T"]?.uppercased()
                let security = (rawSec?.isEmpty == false && rawSec != "NOPASS") ? rawSec : nil
                let hidden = fields["H"]?.lowercased() == "true"
                return .wifi(ssid: ssid, password: password, security: security, hidden: hidden, raw: raw)
            }
        }

        // 3) 邮件 mailto:
        if lower.hasPrefix("mailto:") {
            let body = String(raw.dropFirst(7))
            let addr = body.split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
            if addr.contains("@"), let url = URL(string: raw) {
                _ = url
                return .email(address: addr, raw: raw)
            }
        }

        // 4) 电话 tel:
        if lower.hasPrefix("tel:") {
            let num = String(raw.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if !num.isEmpty {
                return .phone(number: num, raw: raw)
            }
        }

        return .text(raw)
    }

    /// 完整原始内容
    public var rawPayload: String {
        switch self {
        case .url(_, _, let raw): return raw
        case .wifi(_, _, _, _, let raw): return raw
        case .email(_, let raw): return raw
        case .phone(_, let raw): return raw
        case .text(let raw): return raw
        }
    }

    /// 主复制按钮写入剪贴板的内容（Wi-Fi 有密码时直接复制密码，其余复制完整内容）
    public var primaryCopyValue: String {
        switch self {
        case .wifi(_, let password, _, _, let raw):
            return password ?? raw
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .url(_, _, let raw):
            return raw
        case .text(let raw):
            return raw
        }
    }

    public var primaryCopyLabel: String {
        switch self {
        case .wifi(_, let password, _, _, _) where password != nil:
            return L("复制密码")
        case .url:
            return L("复制链接")
        default:
            return L("复制")
        }
    }

    public var copiedToastMessage: String {
        switch self {
        case .wifi(_, let password, _, _, _) where password != nil:
            return L("✓ 已复制 Wi-Fi 密码")
        case .url:
            return L("✓ 已复制二维码链接")
        default:
            return L("✓ 已复制二维码/条码内容")
        }
    }

    /// 可用系统打开的目标链接（仅安全协议 `http` / `https` / `mailto` / `tel`）
    public var openableURL: URL? {
        switch self {
        case .url(let url, _, _): return url
        case .email(_, let raw):  return URL(string: raw)
        case .phone(_, let raw):  return URL(string: raw)
        case .wifi, .text:        return nil
        }
    }

    public var openActionLabel: String? {
        switch self {
        case .url:   return L("打开")
        case .email: return L("写邮件")
        case .phone: return L("呼叫")
        case .wifi, .text: return nil
        }
    }

    public var symbolName: String {
        switch self {
        case .url:   return "link"
        case .wifi:  return "wifi"
        case .email: return "envelope"
        case .phone: return "phone"
        case .text:  return "qrcode"
        }
    }

    /// 紧凑单行摘要标题（供画布悬浮胶囊与多码菜单展示）
    public var shortTitle: String {
        switch self {
        case .url(_, let hostDisplay, _):
            return hostDisplay
        case .wifi(let ssid, let password, _, _, _):
            if let password {
                return L("Wi-Fi · %@（密码 %@）", ssid, password)
            }
            return L("Wi-Fi · %@（无密码）", ssid)
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .text(let s):
            let oneLine = s.replacingOccurrences(of: "\n", with: " ")
            return oneLine.count > 42 ? String(oneLine.prefix(42)) + "…" : oneLine
        }
    }

    /// 完整辅助详情（悬停提示或副标题）
    public var detailText: String {
        switch self {
        case .url(_, _, let raw):
            return raw
        case .wifi(let ssid, let password, let security, _, _):
            var segs = [L("网络：%@", ssid)]
            if let password { segs.append(L("密码：%@", password)) }
            if let security { segs.append(security) }
            return segs.joined(separator: " · ")
        case .email(let addr, _):
            return addr
        case .phone(let num, _):
            return num
        case .text(let s):
            return s
        }
    }

    /// 解析 `T:WPA;S:My\;Net;P:a\\b;;` 字段（正确处理反斜杠转义）
    private static func parseWiFiFields(_ body: String) -> [String: String] {
        var result: [String: String] = [:]
        var key = ""
        var value = ""
        var readingValue = false
        var escaped = false

        func commit() {
            if !key.isEmpty {
                result[key.uppercased()] = value
            }
            key = ""
            value = ""
            readingValue = false
        }

        for ch in body {
            if escaped {
                if readingValue { value.append(ch) } else { key.append(ch) }
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == ";" {
                commit()
                continue
            }
            if ch == ":", !readingValue {
                readingValue = true
                continue
            }
            if readingValue {
                value.append(ch)
            } else {
                key.append(ch)
            }
        }
        commit()
        return result
    }
}
