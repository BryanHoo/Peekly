import AppKit
import CoreGraphics
import Foundation
import ImageIO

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
    // 与大图写盘分开。一次展开最多请求 24 张，限制并发，避免缺少缩略图时同时解码大量原图。
    private static let thumbnailQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private var _maxCount: Int
    public var maxCount: Int {
        stateLock.lock(); defer { stateLock.unlock() }
        return _maxCount
    }
    public let directoryURL: URL
    private let indexURL: URL
    private let onWriteFailure: (@MainActor @Sendable () -> Void)?

    private let stateLock = NSLock()
    private var _entries: [CaptureHistoryEntry] = []
    private var inFlightImages: [UUID: (image: CGImage, file: DragFile)] = [:]
    /// 刚截的图预烘焙的大缩略图，只留到 thumb 文件写完；不放进 `thumbCache`，否则截图后没再打开过暂存架时会一直常驻（每张占 112 KB 位图内存）
    private var inFlightThumbs: [UUID: CGImage] = [:]
    /// 暂存架读过的大缩略图，暂存架闲置销毁时由 `releaseShelfThumbnailCache()` 清空
    private var thumbCache: [UUID: CGImage] = [:]
    private var shelfGeneration: UInt = 0
    private var menuIconCache: [UUID: NSImage] = [:]

    public var entries: [CaptureHistoryEntry] {
        stateLock.lock(); defer { stateLock.unlock() }
        return Array(_entries.prefix(_maxCount))
    }

    public var originalEntries: [CaptureHistoryEntry] {
        entries.filter { !$0.isCollage }
    }

    public init(directoryURL: URL? = nil, maxCount: Int = CaptureHistoryLimitPolicy.defaultLimit,
                onWriteFailure: (@MainActor @Sendable () -> Void)? = nil) {
        self.onWriteFailure = onWriteFailure
        self._maxCount = CaptureHistoryLimitPolicy.clamped(maxCount)
        self.directoryURL = directoryURL ?? PeeklyIdentity.supportDirectory.appendingPathComponent("History", isDirectory: true)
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
        stateLock.withLock {
            _maxCount = clamped
            let evicted = trimCommittedLocked()
            if !evicted.isEmpty { enqueueRemoval(evicted) }
        }
    }

    /// 待写入项可以立即展示，但只有原图和索引都提交后才占用持久化名额。
    private func trimCommittedLocked() -> [CaptureHistoryEntry] {
        let committed = _entries.filter { inFlightImages[$0.id] == nil }
        let evicted = Array(committed.dropFirst(_maxCount))
        for entry in evicted { discardLocked(entry.id) }
        return evicted
    }

    private func discardLocked(_ id: UUID) {
        _entries.removeAll { $0.id == id }
        inFlightImages[id] = nil
        inFlightThumbs[id] = nil
        thumbCache[id] = nil
        menuIconCache[id] = nil
    }

    private func removeFiles(_ entry: CaptureHistoryEntry) {
        Self.removeRegularFile(directoryURL.appendingPathComponent(entry.fileName))
        Self.removeRegularFile(directoryURL.appendingPathComponent(entry.thumbFileName))
    }

    private func writeIndex(including id: UUID? = nil) throws {
        // 串行队列执行时再取快照，避免把之前失败或被清空的条目写回索引。
        let snapshot = stateLock.withLock {
            _entries.filter { $0.id == id || inFlightImages[$0.id] == nil }.prefix(_maxCount)
        }
        try JSONEncoder().encode(Array(snapshot)).write(to: indexURL, options: .atomic)
    }

    private func enqueueRemoval(_ removed: [CaptureHistoryEntry]) {
        Self.ioQueue.async { [self] in
            removed.forEach(removeFiles)
            do { try writeIndex() }
            catch { MSnipLog.error(.app, "History index update failed", error: error) }
        }
    }

    /// 菜单栏展开时按需后台预热 56×36 轻量菜单图标（绝不在冷启动期解码 212×124 大缩略图，零冷启动 CG Raster 常驻）
    public func prewarmMenuIconsAsync() {
        let missing: [CaptureHistoryEntry] = {
            stateLock.lock(); defer { stateLock.unlock() }
            return _entries.prefix(_maxCount).filter { menuIconCache[$0.id] == nil }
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
        shelfGeneration &+= 1
        thumbCache.removeAll(keepingCapacity: false)
        stateLock.unlock()
    }

    @discardableResult
    public func record(cgImage: CGImage, scaleFactor: CGFloat, date: Date = Date(), isCollage: Bool = false,
                       clipboard: ClipboardImageBacking? = nil) -> CaptureHistoryEntry? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let id = UUID(), normScale = max(1.0, scaleFactor)
        // 只共享同一张原图、同一逻辑 DPI 的编码。排队期间剪贴板可能被覆盖，始终保留原图用于独立落盘。
        let shared = clipboard?.matches(cgImage, scale: normScale) == true ? clipboard : nil
        let entry = CaptureHistoryEntry(
            id: id, createdAt: date, pixelWidth: cgImage.width, pixelHeight: cgImage.height,
            scaleFactor: normScale, fileName: "shot-\(id.uuidString).png", isCollage: isCollage
        )

        stateLock.lock()
        guard _maxCount > 0 else { stateLock.unlock(); return nil }
        let file = DragFile(url: directoryURL.appendingPathComponent(entry.fileName))
        inFlightImages[id] = (cgImage, file)
        _entries.insert(entry, at: 0)
        // 入队和插入同步排序，避免清空、删除或后续截图抢先写盘。
        Self.ioQueue.async { [self] in
            defer { file.finishWriting() }
            guard stateLock.withLock({ inFlightImages[id] != nil }) else { return }
            // 缩图随写盘任务执行。暂存架若已抢先请求，直接复用同一份缩图；菜单图标等展开时再生成。
            let thumbCG = resolveThumbCG(for: entry)
            do {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                try Self.writePNG(cgImage: cgImage, scaleFactor: normScale, to: directoryURL.appendingPathComponent(entry.fileName), shared: shared)
                try writeIndex(including: id)
                // 缩略图可从原图重建，失败时仍保留截图。
                if let thumbCG {
                    try? Self.writePNG(cgImage: thumbCG, scaleFactor: 2, to: directoryURL.appendingPathComponent(entry.thumbFileName))
                }
                let evicted = stateLock.withLock {
                    inFlightImages[id] = nil
                    inFlightThumbs[id] = nil
                    return trimCommittedLocked()
                }
                evicted.forEach(removeFiles)
            } catch {
                removeFiles(entry)
                MSnipLog.error(.app, "History write failed", error: error)
                let active = stateLock.withLock {
                    guard inFlightImages[id] != nil else { return false }
                    discardLocked(id)
                    return true
                }
                if active, let onWriteFailure { Task { @MainActor in onWriteFailure() } }
            }
        }
        stateLock.unlock()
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

    /// 同步读取缩略图。界面通过 loadShelfThumbnail 请求，避免在主线程解码文件。
    public func shelfThumbnail(for entry: CaptureHistoryEntry) -> NSImage? {
        resolveThumbCG(for: entry).map(Self.shelfImage)
    }

    private static func shelfImage(_ cg: CGImage) -> NSImage {
        NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) * 0.5, height: CGFloat(cg.height) * 0.5))
    }

    /// 命中时直接填充卡片。冷读在后台完成，回到主线程时再确认卡片所属历史仍有效。
    @MainActor
    package func loadShelfThumbnail(for entry: CaptureHistoryEntry, completion: @escaping @MainActor @Sendable (NSImage) -> Void) {
        let (cached, generation) = stateLock.withLock { (thumbCache[entry.id] ?? inFlightThumbs[entry.id], shelfGeneration) }
        if let cached { return completion(Self.shelfImage(cached)) }
        Self.thumbnailQueue.addOperation { [weak self] in
            guard let self, let cg = self.resolveThumbCG(for: entry, generation: generation) else { return }
            DispatchQueue.main.async {
                guard self.stateLock.withLock({ self.shelfGeneration == generation && self._entries.contains { $0.id == entry.id } }) else { return }
                completion(Self.shelfImage(cg))
            }
        }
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
        return stateLock.withLock {
            // 后台预热期间可能已经清空历史或撤回写入失败的条目。
            guard _entries.contains(where: { $0.id == entry.id }) else { return nil }
            menuIconCache[entry.id] = icon
            return icon
        }
    }

    private func resolveThumbCG(for entry: CaptureHistoryEntry, generation: UInt? = nil) -> CGImage? {
        stateLock.lock()
        let current = shelfGeneration
        if let generation, generation != current { stateLock.unlock(); return nil }
        if let cached = thumbCache[entry.id] { stateLock.unlock(); return cached }
        if let pendingThumb = inFlightThumbs[entry.id] { stateLock.unlock(); return pendingThumb }
        let pendingFull = inFlightImages[entry.id]?.image
        stateLock.unlock()

        if let pendingFull {
            guard let baked = Self.makeThumbnailCGImage(from: pendingFull) else { return nil }
            stateLock.withLock {
                if inFlightImages[entry.id] != nil { inFlightThumbs[entry.id] = baked }
            }
            return baked
        }

        guard let decoded = readThumbCG(for: entry) else { return nil }
        return stateLock.withLock {
            // 解码期间暂存架可能已销毁或条目已被删除，不能让旧任务重新填满缓存。
            guard current == shelfGeneration, _entries.contains(where: { $0.id == entry.id }) else { return nil }
            thumbCache[entry.id] = decoded
            return decoded
        }
    }

    private func readThumbCG(for entry: CaptureHistoryEntry) -> CGImage? {
        let thumbURL = directoryURL.appendingPathComponent(entry.thumbFileName)
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let src = CGImageSourceCreateWithURL(thumbURL as CFURL, opts as CFDictionary),
           let rawThumb = CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary),
           let decoded = Self.makeAspectFillCGImage(from: rawThumb, width: max(1, rawThumb.width), height: max(1, rawThumb.height)) {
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
        // 缩略图解码期间可能已清空历史，不能在清理任务之后重新写回。
        Self.ioQueue.async { [weak self] in
            guard self?.entries.contains(where: { $0.id == entry.id }) == true else { return }
            try? Self.writePNG(cgImage: bakedCG, scaleFactor: 2.0, to: thumbURL)
        }
        return bakedCG
    }

    public func remove(id: UUID) {
        stateLock.withLock {
            guard let entry = _entries.first(where: { $0.id == id }) else { return }
            discardLocked(id)
            enqueueRemoval([entry])
        }
    }

    public func clearAll() {
        let dirURL = directoryURL, idxURL = indexURL
        stateLock.lock()
        _entries.removeAll(); inFlightImages.removeAll(); inFlightThumbs.removeAll()
        shelfGeneration &+= 1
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

    private static func writePNG(cgImage: CGImage, scaleFactor: CGFloat, to url: URL, shared: ClipboardImageBacking? = nil) throws {
        guard let data = shared?.obtainPNGData() ?? ClipboardImagePromise.encodePNG(cgImage: cgImage, scaleFactor: scaleFactor) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: url, options: .atomic)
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
