import Darwin
import Foundation

/// 只处理 Peekly 自己产生的临时文件。历史、手动暂存和保存目录不参加扫描。
package enum TemporaryMedia {
    case recordings, clipboard, drag

    package func directory(in root: URL = FileManager.default.temporaryDirectory) -> URL {
        let name: String = switch self {
        case .recordings: "PeeklyClips"
        case .clipboard: "PeeklyClipboard"
        case .drag: "PeeklyDrag"
        }
        return root.appendingPathComponent(name, isDirectory: true)
    }

    /// 终端和访达实际请求文件时才生成 PNG，复用复制时的文件名模板和时间。
    package static func writePNG(_ data: Data,
                                 filenameTemplate: String = SaveFilenameTemplate.defaultTemplate,
                                 pixelWidth: Int? = nil, pixelHeight: Int? = nil,
                                 date: Date = Date(),
                                 in root: URL = FileManager.default.temporaryDirectory) -> URL? {
        let dir = Self.clipboard.directory(in: root)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Self.clipboard.prune(in: root)
            let name = SaveFilenameTemplate.render(
                template: filenameTemplate, date: date, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                fileExtension: "png", appendMillisIfNoMillis: true
            )
            return try CaptureImageExporter.write(data, actualFormat: .png, to: dir.appendingPathComponent(name))
        } catch {
            MSnipLog.error(.export, "Writing temporary PNG failed", error: error)
            return nil
        }
    }

    // 录屏文件名使用毫秒时间戳。快存和另存使用有分隔符的日期，即便在同一目录也要保留；
    // 剪贴板专属临时目录支持用户自定义文件名模板，因此按普通 .png 过期回收（仍拒绝目录、符号链接与非 PNG 文件）。
    private var filePattern: String {
        switch self {
        case .recordings:
            return #"^(?:Peekly-(?:edit-)?[0-9]{13}\.(?:gif|mp4)|\.peekly-(?:gifspool|mp4togif)-[0-9A-Fa-f-]{36}\.bin)\z"#
        case .clipboard:
            return #"^[^/]+\.png\z"#
        case .drag:
            return #"^Peekly-Pin-[0-9A-Fa-f-]{36}\.png\z"#
        }
    }

    /// 在同一个目录描述符下检查和删除，拒绝符号链接。unlinkat 不会递归删除目录。
    package func prune(in root: URL = FileManager.default.temporaryDirectory, now: Date = Date(),
                       keeping: (([String]) -> [String])? = nil, canDelete: (() -> Bool)? = nil) {
        let path = directory(in: root).path
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        let protected = keeping?(names) ?? []
        let cutoff = Int(now.timeIntervalSince1970) - (self == .recordings ? 24 : 2) * 3600
        for name in names where !protected.contains(name) {
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_mtimespec.tv_sec < cutoff,
                  name.range(of: filePattern, options: .regularExpression) != nil else { continue }
            if canDelete?() == false { return }
            unlinkat(fd, name, 0)
        }
    }
}
