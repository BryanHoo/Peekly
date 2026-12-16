import AppKit
import Foundation
import ImageIO
import MSnipCore
import Quartz
import UniformTypeIdentifiers

/// 拼图窗口的看大图：交给系统「快速查看」（和访达里按空格一样：缩放、全屏、方向键翻页、用「预览」打开）。
/// 快速查看只能显示文件，所以先在后台把图片写成临时 PNG（按 Retina 倍率写入 DPI，在「预览」里显示为实际大小）；
/// 面板关闭或拼图窗口关闭时立即删除，不在磁盘上留下截图。面板由拼图窗口接管（见文件末尾的 `CollageStudioWindow` 扩展）
@MainActor
final class CollageQuickLook: NSObject, @preconcurrency QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    struct Entry {
        let title: String
        let cgImage: CGImage
        let scaleFactor: CGFloat
    }

    private(set) var urls: [URL] = []
    private(set) var startIndex = 0
    private var folder: URL?
    private var writeSeq: UInt64 = 0
    nonisolated(unsafe) private var panelResizeObserver: NSObjectProtocol?
    private var recenterDeadline: TimeInterval = 0

    deinit {
        if let obs = panelResizeObserver { NotificationCenter.default.removeObserver(obs) }
    }

    static var rootFolder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("PeeklyQuickLook", isDirectory: true) }
    var hasItems: Bool { !urls.isEmpty }

    /// 写好临时文件后打开快速查看；面板已打开时直接换成这组图片
    func show(_ entries: [Entry], startIndex: Int) {
        guard !entries.isEmpty else { return }
        writeSeq &+= 1
        let seq = writeSeq
        removeFiles()
        // 上次异常退出可能留下的临时图片一并清掉
        try? FileManager.default.removeItem(at: Self.rootFolder)
        let folder = Self.rootFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let names = Self.fileNames(for: entries.map(\.title))
        let images = entries.map(\.cgImage), scales = entries.map(\.scaleFactor)
        Task { @MainActor [weak self] in
            let written = await Task.detached(priority: .userInitiated) { () -> [URL] in
                guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return [] }
                var out: [URL] = []
                for i in images.indices {
                    let url = folder.appendingPathComponent(names[i])
                    if Self.writePNG(images[i], scale: scales[i], to: url) { out.append(url) }
                }
                return out
            }.value
            guard let self, seq == self.writeSeq else { try? FileManager.default.removeItem(at: folder); return }
            guard written.count == images.count else {
                try? FileManager.default.removeItem(at: folder)
                ToastHUD.show(message: L("无法打开快速查看"))
                return
            }
            self.folder = folder; self.urls = written
            self.startIndex = min(max(0, startIndex), written.count - 1)
            guard let panel = QLPreviewPanel.shared() else { return }
            if panel.isVisible, panel.dataSource === self {
                panel.reloadData(); panel.currentPreviewItemIndex = self.startIndex
            } else {
                panel.makeKeyAndOrderFront(nil)
                self.centerPanelOnOpen(panel)
            }
        }
    }

    private func centerPanelOnOpen(_ panel: QLPreviewPanel) {
        MSnipUITheme.centerOnActiveScreen(panel)
        recenterDeadline = ProcessInfo.processInfo.systemUptime + 0.45
        if let obs = panelResizeObserver { NotificationCenter.default.removeObserver(obs); panelResizeObserver = nil }
        panelResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: panel, queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let self, let panel, panel.isVisible,
                      NSEvent.pressedMouseButtons == 0,
                      ProcessInfo.processInfo.systemUptime <= self.recenterDeadline else { return }
                MSnipUITheme.centerOnActiveScreen(panel)
            }
        }
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, panel.isVisible, NSEvent.pressedMouseButtons == 0,
                  ProcessInfo.processInfo.systemUptime <= self.recenterDeadline else { return }
            MSnipUITheme.centerOnActiveScreen(panel)
        }
    }

    /// 拼图窗口关闭时调用：收起面板并删除临时文件
    func close() {
        writeSeq &+= 1
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.dataSource === self, panel.isVisible {
            panel.orderOut(nil)
        }
        removeFiles()
    }

    func removeFiles() {
        if let obs = panelResizeObserver { NotificationCenter.default.removeObserver(obs); panelResizeObserver = nil }
        urls = []
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    // MARK: 面板数据

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { urls.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        urls.indices.contains(index) ? urls[index] as NSURL : nil
    }

    // MARK: 临时文件

    /// 面板标题就是文件名：多张时带上序号（因此不会重名），去掉文件名里不能用的字符
    nonisolated static func fileNames(for titles: [String]) -> [String] {
        titles.enumerated().map { i, raw in
            let clean = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let name = clean.isEmpty ? "Peekly" : clean
            return (titles.count > 1 ? "\(i + 1) · \(name)" : name) + ".png"
        }
    }

    nonisolated static func writePNG(_ image: CGImage, scale: CGFloat, to url: URL) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        let dpi = 72.0 * Double(max(1, scale))
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }
}

/// 拼图窗口接管系统快速查看面板（系统沿响应链寻找控制者）：有待显示的图片时接管，面板结束时删除临时文件
extension CollageStudioWindow {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        quickLook?.hasItems == true
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        guard let quickLook else { return }
        panel.dataSource = quickLook
        panel.delegate = quickLook
        panel.currentPreviewItemIndex = quickLook.startIndex
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
        quickLook?.removeFiles()
    }
}
