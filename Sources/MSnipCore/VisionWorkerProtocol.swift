import CoreGraphics
import Foundation

/// 离线 Vision 子进程（`--vision-worker`）极简二进制管道协议：
/// - 零临时文件、零 Codable 泛型膨胀，主进程通过 stdin/stdout 管道发送原始 8-bit sRGB RGBA 像素，
///   子进程执行 `VNRecognizeTextRequest` / `VNDetectBarcodesRequest` 后返回结果，闲置 25 秒自动退出以 100% 归还系统内存。
public enum VisionWorkerOp: UInt8, Sendable {
    case ocr = 1
    case barcodes = 2
    case sensitiveBoxes = 3
    case formula = 4
}

public struct VisionWorkerRequestHeader: Equatable, Sendable {
    public static let magic: UInt32 = 0x4D53_5657 // 'MSVW'
    public static let byteSize = 20
    public static let maxPayloadBytes = 64 * 1024 * 1024

    /// 先检查边长，再计算 RGBA 字节数，避免无效尺寸导致乘法溢出。
    public static func canTransfer(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= 16_384 && height <= 16_384 && width * height * 4 <= maxPayloadBytes
    }

    public let op: VisionWorkerOp
    public let exactCodeMode: Bool
    public let detectBarcodes: Bool
    public let width: Int
    public let height: Int
    public let payloadLength: Int

    public init(op: VisionWorkerOp, exactCodeMode: Bool = false, detectBarcodes: Bool = false, width: Int, height: Int, payloadLength: Int) {
        self.op = op
        self.exactCodeMode = exactCodeMode
        self.detectBarcodes = detectBarcodes
        self.width = width
        self.height = height
        self.payloadLength = payloadLength
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.byteSize)
        VisionWorkerCodec.appendU32(Self.magic, to: &out)
        out.append(op.rawValue)
        let flags: UInt8 = (exactCodeMode ? 1 : 0) | (detectBarcodes ? 2 : 0)
        out.append(flags)
        out.append(0)
        out.append(0)
        VisionWorkerCodec.appendU32(UInt32(max(0, width)), to: &out)
        VisionWorkerCodec.appendU32(UInt32(max(0, height)), to: &out)
        VisionWorkerCodec.appendU32(UInt32(max(0, payloadLength)), to: &out)
        return out
    }

    public static func decode(_ data: Data) -> VisionWorkerRequestHeader? {
        guard data.count == Self.byteSize else { return nil }
        var off = 0
        guard VisionWorkerCodec.readU32(data, &off) == Self.magic,
              let opByte = VisionWorkerCodec.readU8(data, &off),
              let op = VisionWorkerOp(rawValue: opByte),
              let flags = VisionWorkerCodec.readU8(data, &off) else { return nil }
        off += 2
        guard let w = VisionWorkerCodec.readU32(data, &off),
              let h = VisionWorkerCodec.readU32(data, &off),
              let len = VisionWorkerCodec.readU32(data, &off) else { return nil }
        let wi = Int(w), hi = Int(h), li = Int(len)
        guard canTransfer(width: wi, height: hi), li == wi * hi * 4 else { return nil }
        return VisionWorkerRequestHeader(
            op: op,
            exactCodeMode: (flags & 1) != 0,
            detectBarcodes: (flags & 2) != 0,
            width: wi,
            height: hi,
            payloadLength: li
        )
    }
}

public struct VisionWorkerResponse: Equatable, Sendable {
    public static let magic: UInt32 = 0x4D53_5652 // 'MSVR'
    public static let headerByteSize = 12
    public static let maxPayloadBytes = 8 * 1024 * 1024

    public let observations: [OCRLineObservation]
    public let barcodes: [String]
    public let sensitiveBoxes: [CGRect]
    public let barcodeItems: [DetectedBarcode]

    public init(
        observations: [OCRLineObservation] = [],
        barcodes: [String] = [],
        sensitiveBoxes: [CGRect] = [],
        barcodeItems: [DetectedBarcode] = []
    ) {
        self.observations = observations
        self.barcodes = barcodes.isEmpty && !barcodeItems.isEmpty ? barcodeItems.map(\.payload) : barcodes
        self.sensitiveBoxes = sensitiveBoxes
        self.barcodeItems = barcodeItems
    }

    public func encodeFrame() -> Data {
        var body = Data()
        VisionWorkerCodec.appendU32(UInt32(observations.count), to: &body)
        for obs in observations {
            VisionWorkerCodec.appendRect(obs.box, to: &body)
            VisionWorkerCodec.appendString(obs.text, to: &body)
        }
        VisionWorkerCodec.appendU32(UInt32(barcodes.count), to: &body)
        for code in barcodes {
            VisionWorkerCodec.appendString(code, to: &body)
        }
        VisionWorkerCodec.appendU32(UInt32(sensitiveBoxes.count), to: &body)
        for box in sensitiveBoxes {
            VisionWorkerCodec.appendRect(box, to: &body)
        }
        if !barcodeItems.isEmpty {
            VisionWorkerCodec.appendU32(UInt32(barcodeItems.count), to: &body)
            for item in barcodeItems {
                VisionWorkerCodec.appendRect(item.box, to: &body)
                body.append(item.isQRCode ? 1 : 0)
                VisionWorkerCodec.appendString(item.payload, to: &body)
            }
        }

        var frame = Data(capacity: Self.headerByteSize + body.count)
        VisionWorkerCodec.appendU32(Self.magic, to: &frame)
        VisionWorkerCodec.appendU32(0, to: &frame) // status = ok
        VisionWorkerCodec.appendU32(UInt32(body.count), to: &frame)
        frame.append(body)
        return frame
    }

    public static func decodeHeader(_ data: Data) -> (ok: Bool, payloadLength: Int)? {
        guard data.count == Self.headerByteSize else { return nil }
        var off = 0
        guard VisionWorkerCodec.readU32(data, &off) == Self.magic,
              let status = VisionWorkerCodec.readU32(data, &off),
              let len = VisionWorkerCodec.readU32(data, &off),
              Int(len) <= Self.maxPayloadBytes else { return nil }
        return (status == 0, Int(len))
    }

    public static func decodeBody(_ data: Data) -> VisionWorkerResponse? {
        var off = 0
        guard let obsCount = VisionWorkerCodec.readU32(data, &off) else { return nil }
        var obs: [OCRLineObservation] = []
        obs.reserveCapacity(min(Int(obsCount), 4096))
        for _ in 0..<obsCount {
            guard let box = VisionWorkerCodec.readRect(data, &off),
                  let text = VisionWorkerCodec.readString(data, &off) else { return nil }
            obs.append(OCRLineObservation(box: box, text: text))
        }
        guard let codeCount = VisionWorkerCodec.readU32(data, &off) else { return nil }
        var codes: [String] = []
        codes.reserveCapacity(min(Int(codeCount), 256))
        for _ in 0..<codeCount {
            guard let s = VisionWorkerCodec.readString(data, &off) else { return nil }
            codes.append(s)
        }
        guard let boxCount = VisionWorkerCodec.readU32(data, &off) else { return nil }
        var boxes: [CGRect] = []
        boxes.reserveCapacity(min(Int(boxCount), 1024))
        for _ in 0..<boxCount {
            guard let r = VisionWorkerCodec.readRect(data, &off) else { return nil }
            boxes.append(r)
        }
        var items: [DetectedBarcode] = []
        if off < data.count {
            guard let itemCount = VisionWorkerCodec.readU32(data, &off) else { return nil }
            items.reserveCapacity(min(Int(itemCount), 256))
            for _ in 0..<itemCount {
                guard let rect = VisionWorkerCodec.readRect(data, &off),
                      let qrByte = VisionWorkerCodec.readU8(data, &off),
                      let payload = VisionWorkerCodec.readString(data, &off) else { return nil }
                items.append(DetectedBarcode(payload: payload, box: rect, isQRCode: qrByte != 0))
            }
        }
        return VisionWorkerResponse(observations: obs, barcodes: codes, sensitiveBoxes: boxes, barcodeItems: items)
    }
}

public enum VisionWorkerCodec {
    private static let sRGB = ColorSpaces.sRGB

    /// 将 `CGImage` 转为紧凑的 8-bit sRGB RGBA 原始像素（省去 PNG 编解码开销与临时文件）
    public static func extractRGBA(from image: CGImage) -> (width: Int, height: Int, data: Data)? {
        let w = image.width, h = image.height
        guard VisionWorkerRequestHeader.canTransfer(width: w, height: h) else { return nil }
        let total = w * h * 4
        var data = Data(count: total)
        let ok: Bool = data.withUnsafeMutableBytes { buf in
            guard let ptr = buf.baseAddress,
                  let ctx = CGContext(
                      data: ptr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? (w, h, data) : nil
    }

    /// 从原始 8-bit sRGB RGBA 像素零拷贝重建 `CGImage`
    public static func makeCGImage(rgba: Data, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, rgba.count == width * height * 4,
              let provider = CGDataProvider(data: rgba as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    static func appendU32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    static func appendF32(_ value: CGFloat, to data: inout Data) {
        appendU32(Float32(value).bitPattern, to: &data)
    }

    static func appendRect(_ r: CGRect, to data: inout Data) {
        appendF32(r.origin.x, to: &data); appendF32(r.origin.y, to: &data)
        appendF32(r.size.width, to: &data); appendF32(r.size.height, to: &data)
    }

    static func appendString(_ s: String, to data: inout Data) {
        var copy = s
        copy.withUTF8 { buf in
            appendU32(UInt32(buf.count), to: &data)
            if let base = buf.baseAddress, buf.count > 0 {
                data.append(base, count: buf.count)
            }
        }
    }

    static func readU8(_ data: Data, _ off: inout Int) -> UInt8? {
        guard off + 1 <= data.count else { return nil }
        let v = data[data.startIndex + off]
        off += 1
        return v
    }

    static func readU32(_ data: Data, _ off: inout Int) -> UInt32? {
        guard off + 4 <= data.count else { return nil }
        let base = data.startIndex + off
        let v = UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
        off += 4
        return v
    }

    static func readRect(_ data: Data, _ off: inout Int) -> CGRect? {
        guard let x = readU32(data, &off), let y = readU32(data, &off),
              let w = readU32(data, &off), let h = readU32(data, &off) else { return nil }
        return CGRect(
            x: CGFloat(Float32(bitPattern: x)), y: CGFloat(Float32(bitPattern: y)),
            width: CGFloat(Float32(bitPattern: w)), height: CGFloat(Float32(bitPattern: h))
        )
    }

    static func readString(_ data: Data, _ off: inout Int) -> String? {
        guard let len = readU32(data, &off) else { return nil }
        let n = Int(len)
        guard n >= 0, off + n <= data.count else { return nil }
        let slice = data[(data.startIndex + off)..<(data.startIndex + off + n)]
        off += n
        return String(data: slice, encoding: .utf8)
    }
}

/// 离线识字模型分组：系统第一次用到某组模型时要先编译（在系统的 ANECompilerService 里进行，本机实测识字约 21 秒、公式约 16 秒），
/// 编译结果按 macOS 版本缓存在 `~/Library/Caches/<应用>/com.apple.e5rt.e5bundlecache/<系统版本号>`，之后新起的子进程直接复用。
public enum VisionModelGroup: Sendable {
    /// 识字、一键隐码与扫码共用的文字检测 / 识别与条码模型
    case text
    /// 公式识别额外用到的模型
    case formula

    public init(op: VisionWorkerOp) {
        self = op == .formula ? .formula : .text
    }

    /// 日志与存储里的名称
    public var name: String { self == .formula ? "formula" : "text" }

    /// 这个请求成功后能否说明本组模型已编译好（单独扫码不经过文字模型）
    public static func provesPrepared(op: VisionWorkerOp) -> Bool { op != .barcodes }
}

/// 本机已为哪个系统版本准备好哪些模型（存在 UserDefaults，导出配置不带走）。
/// 只有两组，用两个开关而不是 `Set`：集合与排序的泛型特化在 `-Osize` 下要多出约 6 KB 代码
public struct VisionModelPreparationRecord: Equatable, Sendable {
    public var osBuild: String
    public var textReady: Bool
    public var formulaReady: Bool
    /// 准备好时系统的编译缓存目录是否存在：存在过才把「目录没了」当成缓存被清理，以后系统换了缓存位置也不会每次都重新准备
    public var cacheDirSeen: Bool

    public init(osBuild: String, textReady: Bool = false, formulaReady: Bool = false, cacheDirSeen: Bool = false) {
        self.osBuild = osBuild
        self.textReady = textReady
        self.formulaReady = formulaReady
        self.cacheDirSeen = cacheDirSeen
    }

    /// 存储格式：`系统版本号|分组,分组|缓存目录是否见过(0/1)`，分组按名称排序（formula 在前）
    public init?(serialized: String) {
        let parts = serialized.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty else { return nil }
        osBuild = String(parts[0])
        let names = parts[1].split(separator: ",")
        textReady = names.contains("text")
        formulaReady = names.contains("formula")
        cacheDirSeen = parts[2] == "1"
    }

    public var serialized: String {
        let names = formulaReady ? (textReady ? "formula,text" : "formula") : (textReady ? "text" : "")
        return osBuild + "|" + names + "|" + (cacheDirSeen ? "1" : "0")
    }

    public func isPrepared(_ group: VisionModelGroup) -> Bool {
        group == .formula ? formulaReady : textReady
    }

    /// 按当前系统版本与缓存目录校正记录：系统版本变了或缓存目录被清掉时，已准备好的分组全部作废。
    /// 发现作废时要立即存回：某一组重新编译后目录又会出现，到那时已分不清其他组的模型是否还在。
    /// 「见过缓存目录」一直保留：缓存刚被清掉时，还在内存里的子进程不用编译就能答完，此时目录仍不存在，
    /// 不能因此改成「不看目录」，否则子进程退出后真正需要编译时会按普通上限中途结束
    public static func validated(
        _ record: VisionModelPreparationRecord?, currentBuild: String, cacheDirPresent: Bool
    ) -> VisionModelPreparationRecord {
        var next = record ?? VisionModelPreparationRecord(osBuild: currentBuild)
        if next.osBuild != currentBuild || (next.cacheDirSeen && !cacheDirPresent) {
            next = VisionModelPreparationRecord(osBuild: currentBuild, cacheDirSeen: next.cacheDirSeen)
        }
        next.cacheDirSeen = next.cacheDirSeen || cacheDirPresent
        return next
    }

    /// 系统版本没变、记录过这组模型、缓存目录也没被清掉时才算准备好
    public static func needsPreparation(
        _ group: VisionModelGroup, record: VisionModelPreparationRecord?, currentBuild: String, cacheDirPresent: Bool
    ) -> Bool {
        !validated(record, currentBuild: currentBuild, cacheDirPresent: cacheDirPresent).isPrepared(group)
    }

    /// 记下一组模型已准备好
    public static func marking(
        _ group: VisionModelGroup, record: VisionModelPreparationRecord?, currentBuild: String, cacheDirPresent: Bool
    ) -> VisionModelPreparationRecord {
        var next = validated(record, currentBuild: currentBuild, cacheDirPresent: cacheDirPresent)
        if group == .formula { next.formulaReady = true } else { next.textReady = true }
        return next
    }
}

/// 子进程读结果的等待上限
public enum VisionWorkerTimeouts {
    /// 模型还没准备好（正在第一次编译）时的上限。编译到一半被结束时进度基本不保留，下次还得从头编，所以给较慢的 Mac 留足时间
    public static let preparationMs: Int32 = 120_000

    public static func readTimeoutMs(op: VisionWorkerOp, isLongStrip: Bool, workerWarm: Bool, needsPreparation: Bool) -> Int32 {
        if needsPreparation { return preparationMs }
        let base: Int32 = op == .barcodes ? 6_000 : (isLongStrip ? 22_000 : 12_000)
        // 刚拉起的子进程还要从缓存加载模型，第一次请求多给 10 秒
        return base + (workerWarm ? 0 : 10_000)
    }
}
