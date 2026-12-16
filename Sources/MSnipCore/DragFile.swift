import AppKit

/// 拖动开始时先声明文件 URL，等接收方真正读取时才交付已写完的文件。
/// 仍使用标准 fileURL，兼容只接受本地文件的聊天应用和浏览器。
package final class DragFile: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let url: URL
    private let ready = DispatchGroup()

    package init(url: URL) {
        self.url = url
        ready.enter()
    }

    package func finishWriting() { ready.leave() }

    func resolvedURL() -> URL? {
        // 同步读取协议只需等这一张图，不能在此处等待整个历史或保存队列。
        ready.wait()
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    package func writer() -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.fileURL])
        return item
    }

    package func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        if let url = resolvedURL() { item.setData(url.dataRepresentation, forType: .fileURL) }
    }
}
