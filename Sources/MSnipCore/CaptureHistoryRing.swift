import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 单条最近截图历史元数据（原图按需从磁盘缓存读取，闲置时零原图内存常驻）
public struct CaptureHistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let scaleFactor: CGFloat
    public let fileName: String
    public let isCollage: Bool

    var thumbFileName: String { "thumb-\(id.uuidString).png" }

    public init(id: UUID = UUID(), createdAt: Date = Date(), pixelWidth: Int, pixelHeight: Int, scaleFactor: CGFloat, fileName: String, isCollage: Bool = false) {
        self.id = id; self.createdAt = createdAt; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.scaleFactor = scaleFactor; self.fileName = fileName; self.isCollage = isCollage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); createdAt = try c.decode(Date.self, forKey: .createdAt)
        pixelWidth = try c.decode(Int.self, forKey: .pixelWidth); pixelHeight = try c.decode(Int.self, forKey: .pixelHeight)
        scaleFactor = try c.decode(CGFloat.self, forKey: .scaleFactor); fileName = try c.decode(String.self, forKey: .fileName)
        isCollage = try c.decodeIfPresent(Bool.self, forKey: .isCollage) ?? false
    }
}

/// 历史截图保留数量规则与解析（纯逻辑，可单测）
public enum CaptureHistoryLimitPolicy {
    public static let defaultLimit = 15
    public static let validRange = 0...200
    public static let stepSize = 5

    public static func clamped(_ value: Int) -> Int {
        min(validRange.upperBound, max(validRange.lowerBound, value))
    }

    public static func stepped(from value: Int, delta: Int) -> Int {
        clamped(clamped(value) + delta * stepSize)
    }

    /// 空串视为 0（不保留历史）；非法字符保留原值
    public static func parse(_ raw: String, fallback: Int) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        guard let parsed = Int(trimmed) else { return clamped(fallback) }
        return clamped(parsed)
    }
}

/// 底部悬浮轻提示停留时间规则与解析（单位秒，0 表示静音常规轻提示）
public enum ToastDurationPolicy {
    public static let defaultSeconds: Double = 2.0
    public static let validRange: ClosedRange<Double> = 0.0...30.0

    public static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultSeconds }
        let bounded = min(validRange.upperBound, max(validRange.lowerBound, seconds))
        let rounded = (bounded * 10.0).rounded() / 10.0
        return rounded < 0.05 ? 0.0 : rounded
    }

    /// 5 秒以内按 0.5 秒步进，5 秒以上按 1 秒步进（双向严格对称）
    public static func stepped(from seconds: Double, delta: Int) -> Double {
        var cur = clamped(seconds)
        guard delta != 0 else { return cur }
        let dir = delta > 0 ? 1 : -1
        for _ in 0..<abs(delta) {
            let inc: Double = (dir > 0) ? (cur < 5.0 - 0.001 ? 0.5 : 1.0) : (cur <= 5.0 + 0.001 ? 0.5 : 1.0)
            cur = clamped(cur + Double(dir) * inc)
        }
        return cur
    }

    /// 空串视为 0（关闭）；非法文本保留原值
    public static func parse(_ raw: String, fallback: Double) -> Double {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "s", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "秒", with: "")
            .trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return 0.0 }
        guard let parsed = Double(trimmed), parsed.isFinite else { return clamped(fallback) }
        return clamped(parsed)
    }

    public static func formatInput(_ seconds: Double) -> String {
        let c = clamped(seconds)
        if c <= 0 { return "0" }
        let whole = c.rounded()
        if abs(c - whole) < 0.01 { return "\(Int(whole))" }
        return String(format: "%.1f", c)
    }

    /// 计算实际停留时长：0 返回 nil（静音常规通知）；`keepWhenMuted` 为真（异常/报错/权限/关键交互）时仍保留停留；
    /// 带交互按钮的通知适当延长至 2 倍（封顶 12 秒）
    public static func resolvedHoldSeconds(configured: Double, isInteractive: Bool, keepWhenMuted: Bool = false) -> Double? {
        let base = clamped(configured)
        if base <= 0 {
            guard keepWhenMuted else { return nil }
            return isInteractive ? 5.0 : 2.3
        }
        return isInteractive ? max(base, min(base * 2.0, 12.0)) : base
    }

    /// 耗时任务进行中提示的延迟弹出秒数：常规提示开启时立即弹出（0）；关闭时延迟 0.8 秒，
    /// 避免离线识字/翻译等毫秒级任务闪现，真正耗时的任务仍显示交互卡以支持取消或切换双栏
    public static func pendingDelaySeconds(configured: Double) -> Double {
        clamped(configured) > 0 ? 0.0 : 0.8
    }
}

/// 磁盘持久化的线程安全最近截图环形历史库：
/// - 异步后台编码落盘，主线程 `record()` 亚毫秒返回；
/// - 预烘焙 `212×124 px` 紧凑卡片缩略图供菜单栏与顶部暂存架零阻塞共用（不常驻全尺寸原图、不阻塞主线程等待 PNG 落盘）；
///   它只在写盘前留在内存，写完即丢，之后用到时再从 thumb 文件读。
public final class CaptureHistoryRing: @unchecked Sendable {
    private static let ioQueue = DispatchQueue(label: "top.xy.msnip.history.io", qos: .utility)

    private var _maxCount: Int
    public var maxCount: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return _maxCount
    }
    public let directoryURL: URL
    private let indexURL: URL

    private let stateLock = NSLock()
    private var _entries: [CaptureHistoryEntry] = []
    private var inFlightImages: [UUID: (image: CGImage, file: DragFile)] = [:]
    /// 刚截的图预烘焙的大缩略图，只留到 thumb 文件写完；不放进 `thumbCache`，否则截图后没再打开过暂存架时会一直常驻（每张占 112 KB 位图内存）
    private var inFlightThumbs: [UUID: CGImage] = [:]
    /// 暂存架读过的大缩略图，暂存架闲置销毁时由 `releaseShelfThumbnailCache()` 清空
    private var thumbCache: [UUID: CGImage] = [:]
    private var menuIconCache: [UUID: NSImage] = [:]

    public var entries: [CaptureHistoryEntry] {
        stateLock.lock(); defer { stateLock.unlock() }
        return _entries
    }

    public var originalEntries: [CaptureHistoryEntry] {
        entries.filter { !$0.isCollage }
    }

    public init(directoryURL: URL? = nil, maxCount: Int = CaptureHistoryLimitPolicy.defaultLimit) {
        self._maxCount = CaptureHistoryLimitPolicy.clamped(maxCount)
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        self.directoryURL = directoryURL ?? base.appendingPathComponent("top.xy.msnip/History", isDirectory: true)
        self.indexURL = self.directoryURL.appendingPathComponent("index.json")
        try? FileManager.default.createDirectory(at: self.directoryURL, withIntermediateDirectories: true)
        loadIndex()
    }

    /// 动态调整历史截图保留上限（0 表示关闭历史并立即清空；调小时同步裁剪超出上限的最旧条目并清理磁盘文件）
    public func updateMaxCount(_ newMax: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(newMax)
        if clamped == 0 {
            stateLock.lock(); _maxCount = 0; stateLock.unlock()
            clearAll()
            return
        }
        var evictedList: [CaptureHistoryEntry] = []
        let snapshotEntries: [CaptureHistoryEntry]
        stateLock.lock()
        _maxCount = clamped
        while _entries.count > _maxCount {
            let evicted = _entries.removeLast()
            evictedList.append(evicted)
            inFlightImages.removeValue(forKey: evicted.id)
            inFlightThumbs.removeValue(forKey: evicted.id)
            thumbCache.removeValue(forKey: evicted.id)
            menuIconCache.removeValue(forKey: evicted.id)
        }
        snapshotEntries = _entries
        stateLock.unlock()

        guard !evictedList.isEmpty else { return }
        let dirURL = directoryURL, idxURL = indexURL
        Self.ioQueue.async {
            let fm = FileManager.default
            for evicted in evictedList {
                try? fm.removeItem(at: dirURL.appendingPathComponent(evicted.fileName))
                try? fm.removeItem(at: dirURL.appendingPathComponent(evicted.thumbFileName))
            }
            if let data = try? JSONEncoder().encode(snapshotEntries) {
                try? data.write(to: idxURL, options: .atomic)
            }
        }
    }

    /// 菜单栏展开时按需后台预热 56×36 轻量菜单图标（绝不在冷启动期解码 212×124 大缩略图，零冷启动 CG Raster 常驻）
    public func prewarmMenuIconsAsync() {
        let missing: [CaptureHistoryEntry] = {
            stateLock.lock(); defer { stateLock.unlock() }
            return _entries.filter { menuIconCache[$0.id] == nil }
        }()
        guard !missing.isEmpty else { return }
        Self.ioQueue.async { [weak self] in
            guard let self else { return }
            for e in missing { _ = self.menuThumbnail(for: e) }
        }
    }

    /// 内存里还留着的 212×124 大缩略图张数（写盘中的加暂存架读过的），供单测核对不会常驻
    public var residentShelfThumbnailCount: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return inFlightThumbs.count + thumbCache.count
    }

    /// 顶部暂存架闲置销毁时释放 212×124 大卡片缩略图缓存（磁盘 thumb 文件仍在，下次悬停毫秒级重读）
    public func releaseShelfThumbnailCache() {
        stateLock.lock()
        thumbCache.removeAll(keepingCapacity: false)
        stateLock.unlock()
    }

    @discardableResult
    public func record(cgImage: CGImage, scaleFactor: CGFloat, date: Date = Date(), isCollage: Bool = false) -> CaptureHistoryEntry? {
        guard cgImage.width > 0, cgImage.height > 0, maxCount > 0 else { return nil }
        let id = UUID(), normScale = max(1.0, scaleFactor)
        let entry = CaptureHistoryEntry(
            id: id, createdAt: date, pixelWidth: cgImage.width, pixelHeight: cgImage.height,
            scaleFactor: normScale, fileName: "shot-\(id.uuidString).png", isCollage: isCollage
        )

        let thumbCG = Self.makeThumbnailCGImage(from: cgImage)
        let menuNS = thumbCG.flatMap { Self.makeMenuNSImage(from: $0) }
        var evictedList: [CaptureHistoryEntry] = []
        let snapshotEntries: [CaptureHistoryEntry]

        stateLock.lock()
        guard _maxCount > 0 else { stateLock.unlock(); return nil }
        let file = DragFile(url: directoryURL.appendingPathComponent(entry.fileName))
        inFlightImages[id] = (cgImage, file)
        if let thumbCG { inFlightThumbs[id] = thumbCG }
        if let menuNS { menuIconCache[id] = menuNS }
        _entries.insert(entry, at: 0)
        while _entries.count > _maxCount {
            let evicted = _entries.removeLast()
            evictedList.append(evicted)
            inFlightImages.removeValue(forKey: evicted.id)
            inFlightThumbs.removeValue(forKey: evicted.id)
            thumbCache.removeValue(forKey: evicted.id)
            menuIconCache.removeValue(forKey: evicted.id)
        }
        snapshotEntries = _entries
        stateLock.unlock()

        let dirURL = directoryURL, idxURL = indexURL
        Self.ioQueue.async { [weak self] in
            let fm = FileManager.default
            for evicted in evictedList {
                try? fm.removeItem(at: dirURL.appendingPathComponent(evicted.fileName))
                try? fm.removeItem(at: dirURL.appendingPathComponent(evicted.thumbFileName))
            }
            let shouldWrite: Bool = {
                guard let self else { return true }
                self.stateLock.lock(); defer { self.stateLock.unlock() }
                return self.inFlightImages[id] != nil
            }()
            if shouldWrite {
                try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
                Self.writePNG(cgImage: cgImage, scaleFactor: normScale, to: dirURL.appendingPathComponent(entry.fileName))
            }
            file.finishWriting()
            if shouldWrite, let thumbCG {
                Self.writePNG(cgImage: thumbCG, scaleFactor: 2.0, to: dirURL.appendingPathComponent(entry.thumbFileName))
            }
            if let data = try? JSONEncoder().encode(snapshotEntries) {
                try? data.write(to: idxURL, options: .atomic)
            }
            if let self {
                self.stateLock.lock()
                self.inFlightImages.removeValue(forKey: id)
                self.inFlightThumbs.removeValue(forKey: id)
                self.stateLock.unlock()
            }
        }
        return entry
    }

    public func flushPendingWrites() { Self.ioQueue.sync {} }

    public func loadCGImage(for entry: CaptureHistoryEntry) -> CGImage? {
        stateLock.lock()
        if let pending = inFlightImages[entry.id] { stateLock.unlock(); return pending.image }
        stateLock.unlock()

        let url = directoryURL.appendingPathComponent(entry.fileName)
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts as CFDictionary) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
    }

    /// 未落盘的截图只提供延迟读取项，已落盘的截图直接拖原文件。
    package func dragWriter(for entry: CaptureHistoryEntry) -> NSPasteboardWriting? {
        if let file = stateLock.withLock({ inFlightImages[entry.id]?.file }) { return file.writer() }
        return fileURL(for: entry) as NSURL?
    }

    public func fileURL(for entry: CaptureHistoryEntry) -> URL? {
        if let file = stateLock.withLock({ inFlightImages[entry.id]?.file }) { return file.resolvedURL() }
        let url = directoryURL.appendingPathComponent(entry.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 返回顶部暂存架清晰卡片缩略图（零阻塞优先命中内存微缓存或小尺寸 thumb 文件，绝不等待 5K 原图写盘）
    public func shelfThumbnail(for entry: CaptureHistoryEntry) -> NSImage? {
        guard let cg = resolveThumbCG(for: entry) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * 0.5, height: CGFloat(cg.height) * 0.5))
    }

    /// 返回菜单栏轻量预解码 `@2x` 位图图标（`28 × 18 pt` / `56 × 36 px`），仅在菜单展开时按需生成，不常驻 `212×124` 暂存架大缩略图
    public func menuThumbnail(for entry: CaptureHistoryEntry) -> NSImage? {
        stateLock.lock()
        if let cached = menuIconCache[entry.id] { stateLock.unlock(); return cached }
        let cachedThumb = thumbCache[entry.id] ?? inFlightThumbs[entry.id]
        let pendingFull = inFlightImages[entry.id]?.image
        stateLock.unlock()

        let srcCG: CGImage?
        if let cachedThumb {
            srcCG = cachedThumb
        } else if let pendingFull {
            srcCG = pendingFull
        } else {
            let thumbURL = directoryURL.appendingPathComponent(entry.thumbFileName)
            let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
            if let src = CGImageSourceCreateWithURL(thumbURL as CFURL, opts as CFDictionary),
               let rawThumb = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary) {
                srcCG = rawThumb
            } else {
                let shotURL = directoryURL.appendingPathComponent(entry.fileName)
                let downOpts: [CFString: Any] = [
                    kCGImageSourceShouldCache: false,
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 120
                ]
                if let src = CGImageSourceCreateWithURL(shotURL as CFURL, opts as CFDictionary) {
                    srcCG = CGImageSourceCreateThumbnailAtIndex(src, 0, downOpts as CFDictionary)
                } else {
                    srcCG = nil
                }
            }
        }
        guard let srcCG, let icon = Self.makeMenuNSImage(from: srcCG) else { return nil }
        stateLock.lock(); menuIconCache[entry.id] = icon; stateLock.unlock()
        return icon
    }

    private func resolveThumbCG(for entry: CaptureHistoryEntry) -> CGImage? {
        stateLock.lock()
        if let cached = thumbCache[entry.id] { stateLock.unlock(); return cached }
        if let pendingThumb = inFlightThumbs[entry.id] { stateLock.unlock(); return pendingThumb }
        let pendingFull = inFlightImages[entry.id]?.image
        stateLock.unlock()

        if let pendingFull, let baked = Self.makeThumbnailCGImage(from: pendingFull) {
            stateLock.lock(); thumbCache[entry.id] = baked; stateLock.unlock()
            return baked
        }

        let thumbURL = directoryURL.appendingPathComponent(entry.thumbFileName)
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithURL(thumbURL as CFURL, opts as CFDictionary),
           let rawThumb = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary),
           let decoded = Self.makeAspectFillCGImage(from: rawThumb, width: max(1, rawThumb.width), height: max(1, rawThumb.height)) {
            stateLock.lock(); thumbCache[entry.id] = decoded; stateLock.unlock()
            return decoded
        }

        let shotURL = directoryURL.appendingPathComponent(entry.fileName)
        let downOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 224
        ]
        guard let src = CGImageSourceCreateWithURL(shotURL as CFURL, opts as CFDictionary),
              let downCG = CGImageSourceCreateThumbnailAtIndex(src, 0, downOpts as CFDictionary),
              let bakedCG = Self.makeThumbnailCGImage(from: downCG) else { return nil }
        stateLock.lock(); thumbCache[entry.id] = bakedCG; stateLock.unlock()
        // 缩略图解码期间可能已清空历史，不能在清理任务之后重新写回。
        Self.ioQueue.async { [weak self] in
            guard self?.entries.contains(where: { $0.id == entry.id }) == true else { return }
            Self.writePNG(cgImage: bakedCG, scaleFactor: 2.0, to: thumbURL)
        }
        return bakedCG
    }

    public func remove(id: UUID) {
        stateLock.lock()
        guard let idx = _entries.firstIndex(where: { $0.id == id }) else { stateLock.unlock(); return }
        let removed = _entries.remove(at: idx)
        let snapshot = _entries
        inFlightImages.removeValue(forKey: id); inFlightThumbs.removeValue(forKey: id)
        thumbCache.removeValue(forKey: id); menuIconCache.removeValue(forKey: id)
        stateLock.unlock()

        let dirURL = directoryURL, idxURL = indexURL
        Self.ioQueue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: dirURL.appendingPathComponent(removed.fileName))
            try? fm.removeItem(at: dirURL.appendingPathComponent(removed.thumbFileName))
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: idxURL, options: .atomic) }
        }
    }

    public func clearAll() {
        let dirURL = directoryURL, idxURL = indexURL
        stateLock.lock()
        _entries.removeAll(); inFlightImages.removeAll(); inFlightThumbs.removeAll()
        thumbCache.removeAll(); menuIconCache.removeAll()
        // 在释放锁前排队，确保后续新截图的写盘任务排在清理之后。
        Self.ioQueue.async {
            Self.pruneFiles(in: dirURL, keeping: [])
            Self.removeRegularFile(idxURL)
        }
        stateLock.unlock()
    }

    private static func removeRegularFile(_ url: URL) {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: url.path)[.type]) as? FileAttributeType == .typeRegular else { return }
        do { try fm.removeItem(at: url) }
        catch { MSnipLog.error(.app, "History cleanup failed", error: error) }
    }

    /// 索引写入中断会留下未登记的原图和缩略图。仅匹配本应用生成的文件名，不递归删除目录。
    private static func pruneFiles(in dir: URL, keeping entries: [CaptureHistoryEntry]) {
        let kept = Set(entries.flatMap { [$0.fileName, $0.thumbFileName] })
        do {
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where !kept.contains(name) {
                guard name.hasSuffix(".png"), name.hasPrefix("shot-") || name.hasPrefix("thumb-"),
                      let dash = name.firstIndex(of: "-"),
                      UUID(uuidString: String(name[dash...].dropFirst().dropLast(4))) != nil else { continue }
                removeRegularFile(dir.appendingPathComponent(name))
            }
        } catch { MSnipLog.error(.app, "History scan failed", error: error) }
    }

    private static func makeThumbnailCGImage(from src: CGImage) -> CGImage? {
        makeAspectFillCGImage(from: src, width: 212, height: 124)
    }

    private static func makeMenuNSImage(from src: CGImage) -> NSImage? {
        guard let cg = makeAspectFillCGImage(from: src, width: 56, height: 36, cornerRadius: 5.0, framed: true) else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: 28, height: 18)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep); img.cacheMode = .always
        return img
    }

    private static func makeAspectFillCGImage(from src: CGImage, width w: Int, height h: Int, cornerRadius: CGFloat = 0, framed: Bool = false) -> CGImage? {
        let cs = ColorSpaces.sRGB
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let dst = CGRect(x: 0, y: 0, width: w, height: h)
        if cornerRadius > 0 {
            ctx.addPath(CGPath(roundedRect: dst, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
            ctx.clip()
        }
        let srcRatio = CGFloat(src.width) / max(1.0, CGFloat(src.height)), dstRatio = dst.width / dst.height
        let drawRect = srcRatio > dstRatio
            ? CGRect(x: (dst.width - dst.height * srcRatio) * 0.5, y: 0, width: dst.height * srcRatio, height: dst.height)
            : CGRect(x: 0, y: (dst.height - dst.width / srcRatio) * 0.5, width: dst.width, height: dst.width / srcRatio)
        ctx.interpolationQuality = .medium
        ctx.draw(src, in: drawRect)
        if framed {
            ctx.setStrokeColor(CGColor(srgbRed: 0.52, green: 0.56, blue: 0.64, alpha: 0.34))
            ctx.setLineWidth(1.0)
            ctx.addPath(CGPath(roundedRect: dst.insetBy(dx: 0.5, dy: 0.5), cornerWidth: max(1, cornerRadius - 0.5), cornerHeight: max(1, cornerRadius - 0.5), transform: nil))
            ctx.strokePath()
        }
        return ctx.makeImage()
    }

    private static func writePNG(cgImage: CGImage, scaleFactor: CGFloat, to url: URL) {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
        let dpi = 72.0 * max(1.0, Double(scaleFactor))
        let props: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        if CGImageDestinationFinalize(dest) { try? (data as Data).write(to: url, options: .atomic) }
    }

    private func loadIndex() {
        if _maxCount == 0 { clearAll(); return }
        let fm = FileManager.default
        var decoded: [CaptureHistoryEntry] = []
        if fm.fileExists(atPath: indexURL.path) {
            // 暂时无法读取索引时保留原图，避免把有效历史误当成孤立文件。
            guard let data = try? Data(contentsOf: indexURL) else { return }
            decoded = (try? JSONDecoder().decode([CaptureHistoryEntry].self, from: data)) ?? []
        }
        let dir = directoryURL, index = indexURL
        let valid = decoded.filter {
            $0.fileName == "shot-\($0.id.uuidString).png" && fm.fileExists(atPath: dir.appendingPathComponent($0.fileName).path)
        }
        let kept = Array(valid.prefix(_maxCount))
        _entries = kept
        let needsRewrite = kept.count != decoded.count
        Self.ioQueue.async {
            Self.pruneFiles(in: dir, keeping: kept)
            if needsRewrite, let data = try? JSONEncoder().encode(kept) {
                try? data.write(to: index, options: .atomic)
            }
        }
    }
}
