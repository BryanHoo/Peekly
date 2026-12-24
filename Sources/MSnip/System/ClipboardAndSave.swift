import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import MSnipCore
import UniformTypeIdentifiers

/// 常用快捷保存目录描述符
struct QuickSaveFolder: Equatable {
    let title: String
    let path: String
    let symbol: String
    let isDefault: Bool
}

/// 剪贴板读写、临时拖拽文件生成与 PNG / 动图导出工具
enum ClipboardAndSave {
    /// 将纯文本（如色值、坐标、OCR 识别结果）写入系统剪贴板
    static func copyText(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    /// 从剪贴板文本尝试解析颜色值（支持 `#RRGGBB` / `#RGB` / `rgb(r, g, b)`）
    static func readColorFromClipboard() -> RGBAColor? {
        guard let str = NSPasteboard.general.string(forType: .string) else { return nil }
        return RGBAColor.parseColorString(str)
    }

    /// 从剪贴板读取非空纯文本（供贴图快捷键直接生成置顶文本便签卡）
    static func readTextFromClipboard() -> String? {
        guard let str = NSPasteboard.general.string(forType: .string) else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : str
    }

    /// 将 `CGImage` 编码为保留逻辑 DPI 尺寸的 PNG 数据
    static func encodePNG(cgImage: CGImage, scaleFactor: CGFloat) -> Data? {
        ClipboardImagePromise.encodePNG(cgImage: cgImage, scaleFactor: scaleFactor)
    }

    /// 将 Retina 高清 `CGImage` 零阻塞写入系统剪贴板（切到终端/访达时自动动态适配路径与文件 URL，切回普通应用保持纯净图像）
    @MainActor
    static func copyToClipboard(cgImage: CGImage, scaleFactor: CGFloat, forceIncludePath: Bool = false) {
        SmartClipboardProjectionManager.shared.writeImage(cgImage, scaleFactor: scaleFactor, forceIncludePath: forceIncludePath)
    }

    /// 在访达中打开并高亮定位目标文件（先在点击事件上下文内激活应用，再显式置顶 Finder 突破 macOS 14+ 后台焦点拦截）
    @MainActor
    static func revealInFinder(_ fileURL: URL) {
        NSApp.activate()
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
        let bringFinderFront: @MainActor @Sendable () -> Void = {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder") {
                _ = app.activate(options: [.activateAllWindows])
            }
        }
        bringFinderFront()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: bringFinderFront)
    }

    private static let copiedRecordingKey = "PeeklyCopiedTemporaryRecording"
    private static let retainedClipsKey = "PeeklyRetainedTemporaryRecordings"
    private static let recoveryLock = NSLock()

    static func copyMediaFileToClipboard(fileURL: URL) {
        copyMediaFileToClipboard(fileURL: fileURL, board: .general, defaults: .standard, root: FileManager.default.temporaryDirectory)
    }

    /// 只记录本程序生成的临时录屏文件名和剪贴板序号，重启后仍可保护同一次复制。
    static func copyMediaFileToClipboard(fileURL: URL, board: NSPasteboard, defaults: UserDefaults, root: URL) {
        let count = board.clearContents()
        guard board.writeObjects([fileURL as NSURL]), board.changeCount == count,
              fileURL.deletingLastPathComponent().standardizedFileURL.path == TemporaryMedia.recordings.directory(in: root).standardizedFileURL.path
        else { return }
        defaults.set([String(count), fileURL.lastPathComponent], forKey: copiedRecordingKey)
    }

    static func retainTemporaryRecording(_ url: URL, defaults: UserDefaults) {
        recoveryLock.lock(); defer { recoveryLock.unlock() }
        var names = defaults.stringArray(forKey: retainedClipsKey) ?? []
        guard !names.contains(url.lastPathComponent) else { return }
        names.append(url.lastPathComponent)
        defaults.set(names, forKey: retainedClipsKey)
    }

    static func scheduleMediaCleanup(atLaunch: Bool) {
        DispatchQueue.global(qos: .utility).async {
            pruneTemporaryMedia(in: FileManager.default.temporaryDirectory, atLaunch: atLaunch,
                                board: .general, defaults: .standard)
        }
    }

    static func pruneTemporaryMedia(in root: URL, atLaunch: Bool, board: NSPasteboard, defaults: UserDefaults,
                                    now: Date = Date()) {
        // 只看序号和格式，不向其他应用索取剪贴板内容，也不会触发延迟生成 PNG。
        let count = board.changeCount
        guard let types = board.types else { return }
        let copied: String?
        if types.contains(.fileURL) {
            // 无法确定其他应用复制的是哪个文件，留到剪贴板变化后的下一次清理。
            guard let receipt = defaults.stringArray(forKey: copiedRecordingKey),
                  receipt.count == 2, receipt[0] == String(count) else { return }
            copied = receipt[1]
        } else { copied = nil }
        // 成功列出目录后再更新恢复名单。扫描期间新增的恢复记录不能被旧快照覆盖。
        let retained = defaults.stringArray(forKey: retainedClipsKey) ?? []
        func protected(_ files: [String]) -> [String] {
            var remaining = retained.filter { files.contains($0) }
            if remaining.count != retained.count {
                recoveryLock.lock(); defer { recoveryLock.unlock() }
                if defaults.stringArray(forKey: retainedClipsKey) == retained {
                    defaults.set(remaining, forKey: retainedClipsKey)
                }
            }
            if let copied { remaining.append(copied) }
            return remaining
        }
        func unchanged() -> Bool { board.changeCount == count }
        TemporaryMedia.recordings.prune(in: root, now: now, keeping: protected, canDelete: unchanged)
        if atLaunch {
            TemporaryMedia.clipboard.prune(in: root, now: now, canDelete: unchanged)
            TemporaryMedia.drag.prune(in: root, now: now, canDelete: unchanged)
        }
    }

    /// 用户按下 ⌘ 拖出时立即开始后台编码，不在鼠标事件内编码、扫描目录或等待磁盘。
    static func pinDragWriter(cgImage: CGImage, scaleFactor: CGFloat) -> NSPasteboardWriting {
        let dir = TemporaryMedia.drag.directory()
        let url = dir.appendingPathComponent("Peekly-Pin-\(UUID()).png")
        let file = DragFile(url: url)
        DispatchQueue.global(qos: .userInitiated).async {
            defer { file.finishWriting() }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                TemporaryMedia.drag.prune()
                guard let data = encodePNG(cgImage: cgImage, scaleFactor: scaleFactor) else { throw CocoaError(.fileWriteUnknown) }
                try data.write(to: url, options: .atomic)
            } catch {
                MSnipLog.error(.export, "Writing temporary PNG failed", error: error)
                DispatchQueue.main.async { NSSound.beep() }
            }
        }
        return file.writer()
    }

    /// 从剪贴板读取图片（用于桌面按 `⌘2` 触发剪贴板贴图）
    static func readImageFromClipboard() -> NSImage? {
        let pb = NSPasteboard.general
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = images.first, first.isValid {
            return first
        }
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let img = NSImage(data: data), img.isValid {
            return img
        }
        return nil
    }

    /// 解析免弹窗快存目录（优先使用已配置的保存目录，否则默认归档至 `~/Pictures/Peekly`）
    static func resolveQuickSaveDirectory(preferred: String?) -> URL {
        let fm = FileManager.default
        if let dir = preferred, !dir.isEmpty, fm.fileExists(atPath: dir) {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let pictures = fm.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures", isDirectory: true)
        let target = pictures.appendingPathComponent("Peekly", isDirectory: true)
        try? fm.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    /// 组装去重后的常用快捷保存目录（默认目录 + 桌面/下载/图片/文稿 + 最近选过的自定义目录）
    static func quickSaveFolders(preferred: String?, recent: [String]) -> [QuickSaveFolder] {
        let fm = FileManager.default
        var seen = Set<String>()
        var result: [QuickSaveFolder] = []

        func appendIfValid(title: String, url: URL, symbol: String, isDefault: Bool = false) {
            let std = url.standardizedFileURL.path
            guard !seen.contains(std) else { return }
            if !isDefault && !fm.fileExists(atPath: std) { return }
            seen.insert(std)
            result.append(QuickSaveFolder(title: title, path: std, symbol: symbol, isDefault: isDefault))
        }

        let defURL = resolveQuickSaveDirectory(preferred: preferred)
        appendIfValid(title: L("默认 · %@", defURL.lastPathComponent), url: defURL, symbol: "star.fill", isDefault: true)

        let stdSpecs: [(FileManager.SearchPathDirectory, String, String)] = [
            (.desktopDirectory, L("桌面"), "menubar.dock.rectangle"),
            (.downloadsDirectory, L("下载"), "arrow.down.circle"),
            (.picturesDirectory, L("图片"), "photo"),
            (.documentDirectory, L("文稿"), "doc")
        ]
        for (dir, label, sym) in stdSpecs {
            if let u = fm.urls(for: dir, in: .userDomainMask).first {
                appendIfValid(title: label, url: u, symbol: sym)
            }
        }
        var extraAdded = 0
        for p in recent where extraAdded < 3 {
            let u = URL(fileURLWithPath: p, isDirectory: true)
            let before = result.count
            appendIfValid(title: u.lastPathComponent, url: u, symbol: "folder")
            if result.count > before { extraAdded += 1 }
        }
        return result
    }

    enum QuickSaveDirectory: Sendable {
        case selected(String), preferred(String?)

        var url: URL {
            switch self {
            case .selected(let path): return URL(fileURLWithPath: path, isDirectory: true)
            case .preferred(let path): return resolveQuickSaveDirectory(preferred: path)
            }
        }
    }

    private static let imageSaveQueue = DispatchQueue(label: "MSnip.imageSave", qos: .userInitiated, autoreleaseFrequency: .workItem)

    /// 连续快存按用户操作顺序处理，同一时间只编码一张。只有保存结果交回主线程。
    static func quickSaveImage(
        cgImage: CGImage, scaleFactor: CGFloat, directory: QuickSaveDirectory,
        format: CaptureExportFormat, exportAt1x: Bool, filenameTemplate: String,
        completion: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let requestedAt = Date()
        imageSaveQueue.async {
            let url = writeQuickSave(cgImage: cgImage, scaleFactor: scaleFactor, dirURL: directory.url,
                                     format: format, exportAt1x: exportAt1x, filenameTemplate: filenameTemplate, date: requestedAt)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(url) } }
        }
    }

    // 大录屏跨卷复制不能挤占图片编码队列。正常退出前等待两条队列交付已确认的保存。
    static let mediaSaveQueue = DispatchQueue(label: "MSnip.mediaSave", qos: .userInitiated, autoreleaseFrequency: .workItem)

    static func flushPendingSaves() {
        imageSaveQueue.sync {}
        mediaSaveQueue.sync {}
    }

    private static func writeQuickSave(
        cgImage: CGImage, scaleFactor: CGFloat, dirURL: URL,
        format: CaptureExportFormat, exportAt1x: Bool, filenameTemplate: String, date: Date
    ) -> URL? {
        guard let result = CaptureImageExporter.encodeWithFallback(
            cgImage: cgImage, scaleFactor: scaleFactor, format: format, exportAt1x: exportAt1x
        ) else {
            MSnipLog.error(.export, "Image encoding failed format=\(format.rawValue) \(cgImage.width)×\(cgImage.height)")
            return nil
        }
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let fileName = SaveFilenameTemplate.render(
            template: filenameTemplate, date: date,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            fileExtension: result.actualFormat.fileExtension,
            appendMillisIfNoMillis: true
        )
        do {
            return try CaptureImageExporter.write(result.data, actualFormat: result.actualFormat, to: dirURL.appendingPathComponent(fileName))
        } catch {
            MSnipLog.error(.export, "Quick save (\(result.actualFormat.fileExtension)) failed", error: error)
            return nil
        }
    }

    /// 弹出原生保存对话框（支持切换任意目录、修改后缀格式 PNG/JPG/HEIC/AVIF/BMP/TIFF 或文件名），写盘成功后在主线程回传实际路径
    @MainActor
    static func savePNGInteractive(
        cgImage: CGImage,
        scaleFactor: CGFloat,
        initialDirectory: String?,
        format: CaptureExportFormat = .png,
        exportAt1x: Bool = false,
        filenameTemplate: String = SaveFilenameTemplate.defaultTemplate,
        onSaved: @escaping @MainActor @Sendable (URL) -> Void
    ) {
        let effectiveDefault = format.resolvedForCurrentOS
        let defaultName = SaveFilenameTemplate.render(
            template: filenameTemplate,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            fileExtension: effectiveDefault.fileExtension,
            appendMillisIfNoMillis: false
        )

        let panel = NSSavePanel()
        panel.title = L("保存截图")
        panel.nameFieldStringValue = defaultName
        let supported = CaptureExportFormat.supportedFormats
        panel.allowedContentTypes = [effectiveDefault.utType] + supported.filter { $0 != effectiveDefault }.map(\.utType)
        panel.canCreateDirectories = true
        panel.level = .modalPanel
        panel.directoryURL = resolveQuickSaveDirectory(preferred: initialDirectory)

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let requested = CaptureExportFormat.from(fileExtension: url.pathExtension) ?? effectiveDefault
        saveImage(cgImage, scaleFactor: scaleFactor, to: url, requested: requested, exportAt1x: exportAt1x, onSaved: onSaved)
    }

    static func saveImage(_ cgImage: CGImage, scaleFactor: CGFloat, to url: URL, requested: CaptureExportFormat,
                          exportAt1x: Bool, onSaved: @escaping @MainActor @Sendable (URL) -> Void) {
        imageSaveQueue.async {
            do {
                guard let result = CaptureImageExporter.encodeWithFallback(
                    cgImage: cgImage, scaleFactor: scaleFactor, format: requested, exportAt1x: exportAt1x
                ) else { throw CocoaError(.fileWriteUnknown) }
                let saved = try CaptureImageExporter.write(
                    result.data, actualFormat: result.actualFormat, to: url, confirmedFormat: requested
                )
                DispatchQueue.main.async { onSaved(saved) }
            } catch {
                MSnipLog.error(.export, "Save panel write failed", error: error)
                DispatchQueue.main.async {
                    let alert = NSAlert()
                    alert.messageText = L("保存图片失败")
                    alert.informativeText = error.localizedDescription
                    alert.alertStyle = .warning
                    alert.runModal()
                }
            }
        }
    }
}

// MARK: - 录屏媒体异步微缩略图加载器

/// 视频（MP4/MOV）与动图/静图异步离主线程首帧缩略图加载器（有界正/负缓存，零阻塞主线程，杜绝坏文件死循环）。
/// 按用途分两种尺寸：暂存架卡片用 224 像素并缓存（与图片卡片同尺寸，每张约 0.1–0.2 MB）；
/// 速览卡用 480 像素、只交给当前卡片不进缓存，卡片关闭即释放
@MainActor
enum MediaThumbnailLoader {
    enum Use {
        case shelfCard, quickCard
        var maxPixel: Int { self == .shelfCard ? 224 : 480 }
    }

    /// 与暂存架最多 16 项一致：卡片全部命中缓存，不会因淘汰反复重新加载
    private static let maxCached = 16
    private static let maxFailed = 32
    private static let retryCooldown: TimeInterval = 30.0

    /// 原地修改看时间和大小，原子替换还要区分同名同大小的新文件。
    private struct FileVersion: Hashable, Sendable {
        let path: String
        let modified: Date
        let size: UInt64
        let fileNumber: UInt64

        init?(_ url: URL) {
            path = url.path
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let date = attrs[.modificationDate] as? Date,
                  let bytes = attrs[.size] as? NSNumber,
                  let number = attrs[.systemFileNumber] as? NSNumber else { return nil }
            modified = date
            size = bytes.uint64Value
            fileNumber = number.uint64Value
        }
    }

    private struct Request: Hashable {
        let version: FileVersion
        let maxPixel: Int
    }

    private static var cache: [FileVersion: NSImage] = [:]
    private static var cacheOrder: [FileVersion] = []
    private static var failedAt: [FileVersion: TimeInterval] = [:]
    private static var inFlight: [Request: [@MainActor (NSImage?) -> Void]] = [:]

    static func loadThumbnail(
        for url: URL,
        use: Use,
        completion: @escaping @MainActor (NSImage?) -> Void
    ) {
        Task {
            // 暂存架可能引用网络卷，查询版本也放在后台。
            let fileURL = url.standardizedFileURL
            let version = await Task.detached(priority: .utility) { FileVersion(fileURL) }.value
            guard let version else { completion(nil); return }
            if use == .shelfCard, let hit = cache[version] { completion(hit); return }
            if let failTime = failedAt[version], ProcessInfo.processInfo.systemUptime - failTime < retryCooldown {
                completion(nil); return
            }
            let request = Request(version: version, maxPixel: use.maxPixel)
            if inFlight[request] != nil {
                inFlight[request]?.append(completion)
                return
            }
            inFlight[request] = [completion]
            let (frame, current) = await Task.detached(priority: .utility) {
                let frame = await extractFirstFrame(url: fileURL, maxPixelSize: request.maxPixel)
                return (frame.map { ImageTransform.detachedCopy($0) }, FileVersion(fileURL))
            }.value
            let callbacks = inFlight.removeValue(forKey: request) ?? []
            // 解码期间文件可能已被替换，旧任务不能污染新文件的缓存或失败冷却。
            guard current == version else { callbacks.forEach { $0(nil) }; return }
            let img = frame.map { NSImage(cgImage: $0, size: NSSize(width: CGFloat($0.width) * 0.5, height: CGFloat($0.height) * 0.5)) }
            if let img {
                failedAt.removeValue(forKey: version)
                if use == .shelfCard { store(img, forKey: version) }
            } else {
                recordFailure(forKey: version)
            }
            callbacks.forEach { $0(img) }
        }
    }

    private static func store(_ img: NSImage, forKey key: FileVersion) {
        cache[key] = img
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > maxCached {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    private static func recordFailure(forKey key: FileVersion) {
        failedAt[key] = ProcessInfo.processInfo.systemUptime
        if failedAt.count > maxFailed, let oldest = failedAt.min(by: { $0.value < $1.value })?.key {
            failedAt.removeValue(forKey: oldest)
        }
    }

    nonisolated private static func extractFirstFrame(url: URL, maxPixelSize: Int) async -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ["mp4", "mov", "m4v"].contains(ext) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            return try? await gen.image(at: .zero).image
        }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }
}
