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

    let original = dir.appendingPathComponent("Report.png")
    let requested = dir.appendingPathComponent("Report.jpg")
    try Data([3]).write(to: original)
    let saved = try CaptureImageExporter.writeInteractive(data: Data([4]), to: requested, requested: .jpeg, actual: .png)
    check(saved.lastPathComponent == "Report-2.png" && (try? Data(contentsOf: original)) == Data([3]), "格式回退不得覆盖同名文件")
    check((try? Data(contentsOf: saved)) == Data([4]), "回退后应该保存新文件")
    let confirmed = try CaptureImageExporter.writeInteractive(data: Data([5]), to: original, requested: .png, actual: .png)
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

    let before = try InputReplacementSnapshot.makeFromRange(fullText: "abc", range: NSRange(location: 1, length: 0)).get()
    let selected = try InputReplacementSnapshot.makeFromRange(fullText: "abc", range: NSRange(location: 0, length: 3)).get()
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: selected, afterSelectAll: true) == nil, "主动全选后允许替换")
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: before, afterSelectAll: true) == .selectionChanged, "全选未生效时禁止粘贴")
}
