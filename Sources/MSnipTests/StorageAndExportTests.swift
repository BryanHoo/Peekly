import CoreGraphics
import Foundation
import MSnipCore

func testPeeklyStorage() {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Peekly", isDirectory: true)
    check(TranslationSettingsConfig.storageURL == support.appendingPathComponent("translation_providers.json"),
          "翻译配置应保存在 Peekly 的应用支持目录")
    check(KeychainCredentialStore().service == "com.bryanhoo.Peekly.credentials", "密钥应使用 Peekly 独立的钥匙串服务")
}

/// 固定时钟，只在本次测试的临时目录里生成空白样本。
func testTemporaryMediaRetention() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func file(_ group: TemporaryMedia, _ name: String, _ age: TimeInterval) throws -> URL {
        let dir = group.directory(in: root)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data([1]).write(to: url)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }
    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
    do {
        let recent = try file(.recordings, "Peekly-1700000000000.mp4", 3 * 3600)
        let boundary = try file(.recordings, "Peekly-1700000000001.gif", 86400)
        let expired = try file(.recordings, "Peekly-1700000000002.mp4", 86401)
        let edit = try file(.recordings, "Peekly-edit-1700000000003.gif", 86401)
        let retained = try file(.recordings, "Peekly-1700000000004.gif", 90000)
        let saved = try file(.recordings, "Peekly-20261221-170151-010.mp4", 90000)
        let other = try file(.recordings, "Peekly-notes.txt", 90000)
        let spool = try file(.recordings, ".peekly-gifspool-\(UUID().uuidString).bin", 90000)
        let conversion = try file(.recordings, ".peekly-mp4togif-\(UUID().uuidString).bin", 90000)
        let directory = root.appendingPathComponent("PeeklyClips/Peekly-1700000000005.mp4")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-90000)], ofItemAtPath: directory.path)
        let link = root.appendingPathComponent("PeeklyClips/Peekly-1700000000006.mp4")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        TemporaryMedia.recordings.prune(in: root, now: now, canDelete: { false })
        check(exists(expired), "清理过程中剪贴板变化应中止删除")
        TemporaryMedia.recordings.prune(in: root, now: now, keeping: { _ in [retained.lastPathComponent] })
        check(exists(recent) && exists(boundary) && !exists(expired) && !exists(edit), "临时录屏及剪辑仅清理超过 24 小时的文件")
        check(!exists(spool) && !exists(conversion) && exists(retained), "遗留转码文件回收，受保护的录屏保留")
        check(exists(other) && exists(saved) && exists(directory) && exists(link), "保留非临时文件、目录和链接")
        let old = try file(.clipboard, "Peekly-20261221-171717-000.png", 7201)
        let current = try file(.clipboard, "Peekly-20261221-171717-001.png", 7200)
        let drag = try file(.drag, "Peekly-Pin-\(UUID().uuidString).png", 7201)
        let unrelated = try file(.drag, "Peekly-project.png", 7201)
        TemporaryMedia.clipboard.prune(in: root, now: now)
        check(!exists(old) && exists(current) && exists(drag), "剪贴板 PNG 保留两小时，其他目录不受影响")
        TemporaryMedia.drag.prune(in: root, now: now)
        check(!exists(drag) && exists(unrelated), "拖动的 PNG 仅回收 Peekly 生成的文件")
        let png = Data([4, 5, 6])
        guard let published = TemporaryMedia.writePNG(png, in: root)
        else { check(false, "无法生成测试用临时 PNG"); return }
        let later = Date(timeIntervalSinceNow: 7300)
        TemporaryMedia.clipboard.prune(in: root, now: later)
        check(!exists(published), "剪贴板实际生成的文件名必须符合清理规则")
        // 自定义文件名模板（含宽高、中文、重名防覆盖与 2 小时自动清理，保留同目录下非 PNG 文件）
        let fixedDate = Date(timeIntervalSince1970: 1_766_547_038.855)
        let customA = TemporaryMedia.writePNG(
            png, filenameTemplate: "截屏_{w}x{h}_{yyyy}", pixelWidth: 640, pixelHeight: 360, date: fixedDate, in: root
        )
        let customB = TemporaryMedia.writePNG(
            png, filenameTemplate: "截屏_{w}x{h}_{yyyy}", pixelWidth: 640, pixelHeight: 360, date: fixedDate, in: root
        )
        let keepTxt = try file(.clipboard, "keep.txt", 90000)
        check(customA?.lastPathComponent.hasPrefix("截屏_640x360_") == true && customA?.pathExtension == "png",
              "剪贴板临时 PNG 应复用自定义文件名模板与图片尺寸，实际: \(customA?.lastPathComponent ?? "nil")")
        check(customB != nil && customB != customA && customB?.lastPathComponent.hasSuffix("-2.png") == true,
              "同毫秒或同模板连贴不应覆盖前一份临时文件，实际: \(customB?.lastPathComponent ?? "nil")")
        TemporaryMedia.clipboard.prune(in: root, now: later)
        check(customA.map { !exists($0) } == true && customB.map { !exists($0) } == true && exists(keepTxt),
              "自定义命名的剪贴板临时 PNG 到期后应正常清理，同时保留非 PNG 文件")
        let external = try file(.drag, "Peekly-1700000000007.mp4", 90000)
        let redirected = root.appendingPathComponent("redirected", isDirectory: true)
        try fm.createDirectory(at: redirected, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: TemporaryMedia.recordings.directory(in: redirected), withDestinationURL: external.deletingLastPathComponent())
        TemporaryMedia.recordings.prune(in: redirected, now: now)
        check(exists(external), "临时目录本身被符号链接替换时不能清理目标目录")
    } catch { check(false, "临时文件清理测试准备失败") }
}

/// 受控返回读取不到、写入失败和清除失败。仅在本测试线程上操作。
private final class TestCredentialStore: CredentialStoring, @unchecked Sendable {
    var entries: [String: String] = [:]
    var readUnavailable = false
    var refusedWrite: String?
    var refuseDelete = false

    func readSecret(account: String) -> String? { try? checkedSecret(account: account) }
    func checkedSecret(account: String) throws -> String? {
        if readUnavailable { throw CocoaError(.fileReadNoPermission) }
        return entries[account]
    }
    func writeSecret(_ secret: String, account: String) -> Bool {
        guard refusedWrite != account else { return false }
        entries[account] = secret
        return true
    }
    func deleteSecret(account: String) -> Bool {
        guard !refuseDelete else { return false }
        entries[account] = nil
        return true
    }
}

func testStorageAndExportFailures() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = TestCredentialStore()
    let url = dir.appendingPathComponent("providers.json")
    let profile = TranslationProviderProfile.makePreset(.openAICompatible)
    let account = "translation.profile.\(profile.id.uuidString)"
    var cfg = TranslationSettingsConfig(preferKeychainStorage: true, profiles: [profile])
    cfg.profiles[0].apiKey = "fixture-key"
    vault.refusedWrite = account
    check(!cfg.save(to: url, secretStore: vault) && !FileManager.default.fileExists(atPath: url.path),
          "钥匙串拒绝写入时不能回落到明文 JSON")
    vault.refusedWrite = nil
    check(cfg.save(to: url, secretStore: vault), "密钥保存成功")
    let original = try? Data(contentsOf: url)
    vault.readUnavailable = true
    var changed = TranslationSettingsConfig.load(from: url, secretStore: vault)
    var unreadable = changed.profiles[0]
    unreadable.endpoint = "https://translation.example/v1"
    unreadable.apiKey = "not-saved"
    unreadable.apiKey = ""
    unreadable.confirmKeylessTranslation()
    check(unreadable.configurationIssue == .keychainUnavailable, "钥匙串拒绝读取时不能把空字段当成免密钥配置")
    var replaced = TranslationSettingsConfig(profiles: [unreadable])
    replaced.profiles[0].apiKey = "replacement"
    replaced.acceptReplacementKeys()
    replaced.profiles[0].apiKey = ""
    check(replaced.profiles[0].configurationIssue == .needsVerification, "换新密钥保存成功后可再主动清空")
    var leaving = changed
    leaving.preferKeychainStorage = false
    check(!leaving.save(to: url, secretStore: vault, previous: changed) && (try? Data(contentsOf: url)) == original,
          "凭据仓拒绝读取时不得关闭唯一的读取通道")
    vault.readUnavailable = false
    check(!leaving.save(to: url, secretStore: vault, previous: changed) && vault.entries[account] == "fixture-key",
          "加载空值后恢复授权也不能将空值当成主动清空")
    changed.autoMergeLineBreaks.toggle()
    check(changed.save(to: url, secretStore: vault) && vault.entries[account] == "fixture-key",
          "读取失败后保存无关字段不删除唯一密钥")
    check(TranslationSettingsConfig.load(from: url, secretStore: vault).profiles[0].apiKey == "fixture-key",
          "下次读取应能恢复密钥")
    cfg.profiles[0].apiKey = "updated-key"
    let saved = try? Data(contentsOf: url)
    // 009cb13、5281620：同时更新旧凭据和添加新凭据。任一项失败后，文件与整个仓都必须恢复原值。
    for i in 1...3 {
        var next = TranslationProviderProfile.makePreset(.openAICompatible)
        next.apiKey = "fixture-\(i)"
        cfg.profiles.append(next)
        for profile in cfg.profiles {
            vault.refusedWrite = "translation.profile.\(profile.id.uuidString)"
            check(saved != nil && !cfg.save(to: url, secretStore: vault) && vault.entries == [account: "fixture-key"]
                  && (try? Data(contentsOf: url)) == saved, "凭据部分写入失败须回滚 \(i) \(profile.id)")
        }
    }
    var ocr = OCRRecognitionConfig()
    ocr.baiduSecretKey = "ocr-fixture"
    let ocrURL = dir.appendingPathComponent("ocr.json")
    vault.refusedWrite = "ocr.baidu.secret"
    check(!ocr.save(to: ocrURL, secretStore: vault, useKeychain: true)
          && !FileManager.default.fileExists(atPath: ocrURL.path), "OCR 拒绝写入时不保存明文")
    var latex = LatexRecognitionConfig()
    latex.simpleTexToken = "latex-fixture"
    let latexURL = dir.appendingPathComponent("latex.json")
    vault.refusedWrite = "latex.simpletex.token"
    check(!latex.save(to: latexURL, secretStore: vault, useKeychain: true)
          && !FileManager.default.fileExists(atPath: latexURL.path), "公式拒绝写入时不保存明文")
    vault.refusedWrite = nil
    let restored = TranslationSettingsConfig.load(from: url, secretStore: vault)
    let renameBlocked = dir.appendingPathComponent("blocked-destination")
    try? FileManager.default.createDirectory(at: renameBlocked, withIntermediateDirectories: false)
    check(!cfg.save(to: renameBlocked, secretStore: vault, previous: restored) && vault.entries == [account: "fixture-key"],
          "发布配置文件失败应恢复已修改的旧值，并移除刚新建的密钥")
    var cleared = restored
    cleared.profiles[0].apiKey = ""
    vault.refuseDelete = true
    check(!cleared.save(to: url, secretStore: vault, previous: restored) && vault.entries[account] == "fixture-key"
          && (try? Data(contentsOf: url)) == saved, "拒绝清空密钥时需恢复原文件")
    vault.refuseDelete = false
    let bad = url.appendingPathComponent("not-a-directory")
    let reduced = TranslationSettingsConfig(preferKeychainStorage: true)
    check(!reduced.save(to: bad, secretStore: vault, previous: restored) && vault.entries[account] != nil,
          "移除服务时文件提交失败仍保留其密钥")
    check(cleared.save(to: url, secretStore: vault, previous: restored) && vault.entries[account] == nil,
          "只有确实清空的已有密钥才被删除")
    check(restored.save(to: url, secretStore: vault) && reduced.save(to: url, secretStore: vault, previous: restored)
          && vault.entries[account] == nil, "移除服务成功后清理对应的钥匙串条目")
    check(ocr.save(to: ocrURL, secretStore: vault, useKeychain: true)
          && latex.save(to: latexURL, secretStore: vault, useKeychain: true), "识字和公式成功迁入")
    vault.readUnavailable = true
    let missingOCR = OCRRecognitionConfig.load(from: ocrURL, secretStore: vault)
    let missingLatex = LatexRecognitionConfig.load(from: latexURL, secretStore: vault)
    vault.readUnavailable = false
    check(!missingOCR.save(to: ocrURL, secretStore: vault, useKeychain: false, previous: missingOCR)
          && !missingLatex.save(to: latexURL, secretStore: vault, useKeychain: false, previous: missingLatex),
          "之前未读出识字和公式凭据时不能误关闭钥匙串")
    check(missingOCR.save(to: ocrURL, secretStore: vault, useKeychain: true, previous: missingOCR)
          && missingLatex.save(to: latexURL, secretStore: vault, useKeychain: true, previous: missingLatex)
          && vault.entries["ocr.baidu.secret"] == ocr.baiduSecretKey
          && vault.entries["latex.simpletex.token"] == latex.simpleTexToken, "读取失败后保存识字和公式配置仍保留凭据")
    check(ocr.save(to: ocrURL, secretStore: vault, useKeychain: false, previous: ocr)
          && latex.save(to: latexURL, secretStore: vault, useKeychain: false, previous: latex)
          && OCRRecognitionConfig.load(from: ocrURL) == ocr && LatexRecognitionConfig.load(from: latexURL) == latex
          && vault.entries.isEmpty, "经用户关闭钥匙串后，重启应能独立从本地文件读取凭据")
    testSafeImageWrite(in: dir)
}

private func testSafeImageWrite(in directory: URL) {
    do {
        let requested = directory.appendingPathComponent("a.jpg")
        let sibling = directory.appendingPathComponent("a.png")
        let duplicate = directory.appendingPathComponent("a-2.png")
        let original = Data([42]), replacement = Data([18])
        try original.write(to: sibling)
        try original.write(to: duplicate)
        let saved = try CaptureImageExporter.write(replacement, actualFormat: .png, to: requested, confirmedFormat: .jpeg)
        check(saved.lastPathComponent == "a-3.png" && (try? Data(contentsOf: saved)) == replacement
              && (try? Data(contentsOf: sibling)) == original && (try? Data(contentsOf: duplicate)) == original,
              "回退的 PNG 不能覆盖用户没有选择的文件")
        let quick = try CaptureImageExporter.write(replacement, actualFormat: .png, to: sibling)
        check(quick.lastPathComponent == "a-4.png", "快存重名时递增序号")
        let confirmed = try CaptureImageExporter.write(replacement, actualFormat: .png, to: sibling, confirmedFormat: .png)
        check(confirmed == sibling && (try? Data(contentsOf: sibling)) == replacement, "确认过的同格式目标允许覆盖")
        let jpeg = directory.appendingPathComponent("image.JPEG")
        try original.write(to: jpeg)
        let late = try CaptureImageExporter.write(replacement, actualFormat: .jpeg, to: jpeg)
        check(late.lastPathComponent == "image-2.JPEG" && (try? Data(contentsOf: jpeg)) == original,
              "编码期间新出现的同名文件也应避让，并保留用户选用的扩展名")
    } catch { check(false, "图片写入失败：\(error)") }
}

func testTranslationCacheProvenance() {
    var cache = TranslationSessionCache()
    let a = UUID(), b = UUID()
    func lookup(_ id: UUID) -> String? {
        cache.lookup(source: "abc", sourceLang: .auto, targetLang: .ja, mode: .translate,
                     profileID: id, isParallel: true)?.text
    }
    func store(_ text: String, requested: UUID, actual: UUID) {
        cache.store(text: text, parallelBadge: "time", singleBadge: "provider",
                    source: "abc", sourceLang: .auto, targetLang: .ja, mode: .translate,
                    requestedID: requested, actualID: actual)
    }
    store("old", requested: a, actual: a)
    store("from B", requested: a, actual: b)
    check(lookup(a) == nil && lookup(b) == "from B", "回退只缓存到实际返回译文的引擎，重试后不能命中旧的主引擎结果")
    store("from A", requested: a, actual: a)
    check(lookup(a) == "from A" && lookup(b) == "from B", "主服务恢复后两个引擎独立命中")
    cache.removeAll()
    check(lookup(a) == nil, "清空会话不保留译文")
}
