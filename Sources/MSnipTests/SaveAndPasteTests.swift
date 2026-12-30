import AppKit
import MSnipCore

func testSaveAndPasteSafety() throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    let id = UUID()
    let shot = dir.appendingPathComponent("shot-\(id).png")
    let thumb = dir.appendingPathComponent("thumb-\(id).png")
    let unrelated = dir.appendingPathComponent("shot-not-mine.png")
    let folder = dir.appendingPathComponent("shot-\(UUID()).png")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let index = dir.appendingPathComponent("index.json")
    for url in [shot, thumb, unrelated, index] { try Data([1]).write(to: url) }
    let disabled = CaptureHistoryRing(directoryURL: dir, maxCount: 0)
    disabled.flushPendingWrites()
    check([shot, thumb, index].allSatisfy { !fm.fileExists(atPath: $0.path) }, "索引损坏时关闭历史也应清除缓存")
    check([folder, unrelated].allSatisfy { fm.fileExists(atPath: $0.path) }, "不能删除同名目录或其他文件")

    let ring = CaptureHistoryRing(directoryURL: dir)
    try Data([2]).write(to: thumb)
    ring.clearAll()
    ring.flushPendingWrites()
    check(!fm.fileExists(atPath: thumb.path), "清空历史应清除未登记的缩略图")
    try Data([2]).write(to: shot)
    CaptureHistoryRing(directoryURL: dir).flushPendingWrites()
    check(!fm.fileExists(atPath: shot.path), "重启清理未登记的孤立截图")

    let image = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                          space: ColorSpaces.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    // 用普通文件阻止创建历史目录，避免测试依赖当前进程的文件权限。
    let blocked = CaptureHistoryRing(directoryURL: unrelated, maxCount: 1)
    let missing = blocked.record(cgImage: image, scaleFactor: 1)!
    blocked.flushPendingWrites()
    check(blocked.entries.isEmpty && blocked.menuThumbnail(for: missing) == nil, "原图写入失败应撤回历史和图标")
    check(blocked.fileURL(for: missing) == nil, "写入失败应结束拖拽等待")
    try fm.removeItem(at: unrelated)
    let old = blocked.record(cgImage: image, scaleFactor: 1)!
    blocked.flushPendingWrites()
    let blockedIndex = unrelated.appendingPathComponent("index.json")
    try fm.removeItem(at: blockedIndex)
    try fm.createDirectory(at: blockedIndex, withIntermediateDirectories: false)
    let rejected = blocked.record(cgImage: image, scaleFactor: 1)!
    blocked.flushPendingWrites()
    check(blocked.entries == [old] && blocked.loadCGImage(for: old) != nil, "索引写入失败不能淘汰上一张有效截图")
    check(blocked.fileURL(for: rejected) == nil && blocked.shelfThumbnail(for: rejected) == nil, "索引失败应回收孤立文件")
    try fm.removeItem(at: blockedIndex)
    let next = blocked.record(cgImage: image, scaleFactor: 1)!
    blocked.flushPendingWrites()
    let reopened = CaptureHistoryRing(directoryURL: unrelated, maxCount: 1)
    reopened.flushPendingWrites()
    check(reopened.entries == [next] && blocked.fileURL(for: old) == nil, "写入恢复后应正常轮换并可重启读取")

    // 同时发起写盘和粘贴，验证 PNG、逻辑 DPI 及换图后仍在排队的历史文件。
    let shared = ClipboardImageBacking(cgImage: image, scaleFactor: 2)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    ClipboardImagePromise.write(backing: shared, to: board)
    let stored = ring.record(cgImage: image, scaleFactor: 2, clipboard: shared)!
    let pasted = board.data(forType: .png)
    ring.flushPendingWrites()
    let fileData = try Data(contentsOf: dir.appendingPathComponent(stored.fileName))
    check(pasted == fileData, "历史与剪贴板应交付同一张原图")
    let other = image.cropping(to: CGRect(x: 0, y: 0, width: 4, height: 4))!
    let pending = ClipboardImageBacking(cgImage: other, scaleFactor: 2)
    let different = ring.record(cgImage: image, scaleFactor: 2, clipboard: pending)!
    let scaled = ring.record(cgImage: other, scaleFactor: 1, clipboard: pending)!
    ring.flushPendingWrites()
    check(ring.loadCGImage(for: different)?.width == image.width, "不能把旧剪贴板图片写入新历史")
    let scaledData = try Data(contentsOf: dir.appendingPathComponent(scaled.fileName))
    check(abs((NSBitmapImageRep(data: scaledData)?.size.width ?? 0) - 4) < 0.1, "相同原图使用不同 DPI 时必须独立编码")
    let replaced = ring.record(cgImage: other, scaleFactor: 2, clipboard: pending)!
    pending.releaseAll()
    ring.flushPendingWrites()
    check(ring.loadCGImage(for: replaced)?.width == other.width, "复制下一张图不得中断上一张图的历史写入")

    // 文件就绪前即可声明拖拽类型。释放生产者后，拖拽项仍须能兑现有效 URL。
    let dragURL = dir.appendingPathComponent("drag.png")
    let writer = try autoreleasepool {
        let file = DragFile(url: dragURL)
        let writer = file.writer()
        check(writer.types.contains(.fileURL), "拖动开始时应立即声明标准文件 URL")
        try Data([7]).write(to: dragURL)
        file.finishWriting()
        return writer
    }
    check(writer.data(forType: .fileURL) == dragURL.dataRepresentation, "拖拽项应在写完后交付原文件")
    let failed = DragFile(url: dir.appendingPathComponent("missing.png"))
    failed.finishWriting()
    check(failed.writer().data(forType: .fileURL) == nil, "写入失败不能交付空路径")

    let clip = dir.appendingPathComponent("temp.mp4"), target = dir.appendingPathComponent("saved.mp4")
    try Data([8]).write(to: clip)
    try Data([9]).write(to: target)
    do {
        try MediaClipExporter.saveRecording(from: clip, to: target, allowReplacement: false)
        check(false, "录屏快存不能覆盖同名文件")
    } catch CocoaError.fileWriteFileExists {}
    check((try? Data(contentsOf: target)) == Data([9]) && (try? Data(contentsOf: clip)) == Data([8]), "失败后保留原文件和临时录屏")
    let files = try fm.contentsOfDirectory(atPath: dir.path)
    check(!files.contains { $0.hasPrefix(".peekly-saving-") }, "交付失败后回收隐藏副本")
    try MediaClipExporter.saveRecording(from: clip, to: target, allowReplacement: true)
    check((try? Data(contentsOf: target)) == Data([8]) && !fm.fileExists(atPath: clip.path), "确认覆盖后交付并回收临时录屏")

    let original = dir.appendingPathComponent("Report.png")
    let requested = dir.appendingPathComponent("Report.jpg")
    try Data([3]).write(to: original)
    let saved = try CaptureImageExporter.write(Data([4]), actualFormat: .png, to: requested, confirmedFormat: .jpeg)
    check(saved.lastPathComponent == "Report-2.png" && (try? Data(contentsOf: original)) == Data([3]), "格式回退不得覆盖同名文件")
    check((try? Data(contentsOf: saved)) == Data([4]), "回退后应该保存新文件")
    let confirmed = try CaptureImageExporter.write(Data([5]), actualFormat: .png, to: original, confirmedFormat: .png)
    check(confirmed == original && (try? Data(contentsOf: original)) == Data([5]), "保留用户确认的原路径覆盖行为")

    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    let type = NSPasteboard.PasteboardType("test.binary")
    let large = Data(repeating: 3, count: 17 * 1024 * 1024)
    pb.clearContents()
    pb.setData(large, forType: type)
    check(TranslationPasteboard(pb, owned: false) == nil && pb.data(forType: type) == large, "大剪贴板必须原样保留")
    pb.clearContents()
    pb.setString("原内容", forType: .string)
    let first = TranslationPasteboard(pb, owned: false)!
    let count = first.writeTranslation("译文")!
    check(first.restore(ifUnchangedSince: count) && pb.string(forType: .string) == "原内容", "粘贴后应恢复原内容")
    let second = TranslationPasteboard(pb, owned: false)!
    let written = second.writeTranslation("译文")!
    pb.clearContents()
    pb.setString("新内容", forType: .string)
    check(!second.restore(ifUnchangedSince: written) && pb.string(forType: .string) == "新内容", "用户后复制的内容优先")
    check(first.writeTranslation("译文") == nil && pb.string(forType: .string) == "新内容", "准备期间的用户复制也应保留")

    let source = NSPasteboard.PasteboardType("org.nspasteboard.source")
    let hidden = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    let beforeCopy = pb.changeCount
    pb.clearContents()
    pb.setString("选区", forType: .string)
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app")?.text == "选区", "允许一次未标注来源的普通复制")
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app", terminalReleaseCount: beforeCopy)?.text == "选区",
          "允许终端在松手后写入未标明来源的纯文本")
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app", terminalReleaseCount: pb.changeCount) == nil,
          "松手前写入的无来源内容不能当作终端选区")
    pb.setString("app", forType: source)
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "other") == nil, "不能认领其他应用的写入")
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app", terminalReleaseCount: pb.changeCount)?.text == "选区",
          "终端标明来源的纯文本可用于划词")
    pb.setData(Data(), forType: .rtf)
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app", terminalReleaseCount: beforeCopy) == nil,
          "含富文本的复制不能当作终端自动复制")
    pb.setString("file:///test", forType: .fileURL)
    let file = TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app")
    check(file?.count == pb.changeCount && file?.text == nil, "文件路径不作为选区，但仍需归还剪贴板")
    pb.setData(Data(), forType: hidden)
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app") == nil
          && TranslationPasteboard(pb, owned: false) == nil, "隐藏剪贴板不能取词或借用")
    pb.clearContents()
    pb.setString("更新的内容", forType: .string)
    check(TranslationPasteboard.readCopy(on: pb, after: beforeCopy, from: "app") == nil, "多次写入时不能认领最后一次复制")

    let before = try InputReplacementSnapshot.makeFromRange(fullText: "abc", range: NSRange(location: 1, length: 0)).get()
    let selected = try InputReplacementSnapshot.makeFromRange(fullText: "abc", range: NSRange(location: 0, length: 3)).get()
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: selected, afterSelectAll: true) == nil, "主动全选后允许替换")
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: before, afterSelectAll: true) == .selectionChanged, "全选未生效时禁止粘贴")
}
