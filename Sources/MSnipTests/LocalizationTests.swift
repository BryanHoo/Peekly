import Foundation
import MSnipCore

/// 界面本地化：占位符格式化、界面语言解析与偏好读写、繁体运行时转换，以及源码 `L("…")` 键与英文译文表、繁体转换结果的一致性审计
func testLocalization() {
    // 1) 只认 %@ / %n$@ / %%，参数不足留空、其余 % 原样保留，绝不因占位符不符崩溃
    check(MSnipL10n.format("已复制 %@ 项", ["3"]) == "已复制 3 项", "顺序占位符应按参数替换")
    check(MSnipL10n.format("%2$@ of %1$@", ["a", "b"]) == "b of a", "位置占位符应允许译文调换参数顺序")
    check(MSnipL10n.format("%@ and %@", ["x"]) == "x and ", "参数不足时应留空而不是崩溃")
    check(MSnipL10n.format("100%% done %d", []) == "100% done %d", "%% 应转义为 %，其余格式符原样保留")
    check(MSnipL10n.format("缩放 100%", ["x"]) == "缩放 100%", "结尾孤立的 % 应原样保留")
    check(MSnipL10n.placeholderSignature("%@ / %@") == [1, 2] && MSnipL10n.placeholderSignature("%2$@ / %1$@") == [1, 2],
          "顺序与位置占位符应得到相同签名")
    check(MSnipL10n.placeholderSignature("100%% 无参数") == [], "无占位符的模板签名应为空")
    // (s) 按前面最近的数量取单复数
    check(MSnipL10n.format("✓ Redacted %@ item(s) of sensitive info", ["1"]) == "✓ Redacted 1 item of sensitive info", "数量为 1 时应去掉 (s)")
    check(MSnipL10n.format("✓ Redacted %@ item(s)", ["3"]) == "✓ Redacted 3 items" && MSnipL10n.format("✓ Redacted %@ item(s)", ["0"]) == "✓ Redacted 0 items",
          "数量不是 1 时应补成复数")
    check(MSnipL10n.format("%@ line(s) · %@ char(s)", ["1", "12"]) == "1 line · 12 chars", "每个 (s) 应各自按前面最近的参数取单复数")
    check(MSnipL10n.format("%@ conflict(s) or warning(s) · Scanned at %@", ["1", "10:30"]) == "1 conflict or warning · Scanned at 10:30",
          "同一段文字里的多个 (s) 共用前面那个数量，不受后面参数影响")
    check(MSnipL10n.format("%2$@ file(s) from %1$@", ["Finder", "1"]) == "1 file from Finder", "位置占位符也应按其参数取单复数")
    check(MSnipL10n.format("Pin(s) on %@", ["Desktop"]) == "Pin(s) on Desktop", "数量不是数字时应原样保留 (s)")
    check(MSnipL10n.format("Hid %@ pin(s)", ["1,200"]) == "Hid 1,200 pins", "带千分位的数量也应按复数处理")

    // 2) L()：命中译文表返回译文，缺译回落中文原文
    MSnipL10n.setOverrideTable(["复制": "Copy", "共 %@ 项": "%@ item(s)", "%@ 秒后截图": "Capture in %@ s",
                                "从 %@ 到 %@": "%2$@ ← %1$@"])
    check(L("复制") == "Copy", "命中译文表时应返回英文")
    check(L("粘贴") == "粘贴", "缺少译文时应回落中文原文")
    check(L("共 %@ 项", 5) == "5 items" && L("%@ 秒后截图", 3) == "Capture in 3 s", "插值文案应先查表再填参数")
    check(L("共 %@ 项", 1) == "1 item" && L("共 %@ 项", "007") == "007 items", "数字与字符串入口应保留原值，并按数量选单复数")
    check(L("从 %@ 到 %@", "甲", "乙") == "乙 ← 甲" && L("从 %@ 到 %@", "A", 7) == "7 ← A", "双字符串与混合类型入口都应遵循译文参数顺序")
    MSnipL10n.setOverrideTable(["Apple 离线翻译": "Apple Translation", "有道智云": "Youdao"])
    var legacy = TranslationProviderProfile.makePreset(.appleNative)
    legacy.name = "macOS 原生离线翻译（免费）"
    var custom = TranslationProviderProfile.makePreset(.youdao)
    custom.name = "我的有道"
    check(legacy.displayName == "Apple Translation", "旧版本保存的中文默认服务名在英文界面应显示译名")
    check(custom.displayName == "我的有道", "用户自定义的服务名应原样显示")

    MSnipL10n.setOverrideTable(["复制": "拷貝"], language: .traditionalChinese)
    check(MSnipL10n.language == .traditionalChinese && !MSnipL10n.usesEnglish, "繁体界面应按中文排版，不按英文留位")
    check(L("复制") == "拷貝", "命中繁体译文表时应返回译文")
    check(L("粘贴") == "粘貼", "缺少繁体译文时应把简体原文逐字转成繁体")
    check(L("共 %@ 项", 3) == "共 3 項", "缺译的插值文案转成繁体后仍应填入参数")
    check(legacy.displayName == "Apple 離線翻譯", "旧版本保存的中文默认服务名在繁体界面应显示繁体名")
    check(custom.displayName == "我的有道", "用户自定义的服务名在繁体界面也应原样显示")
    let japanese = TranslationLanguageCatalog.entry(for: "ja")
    check(japanese?.localizedName == "日語", "语种名在繁体界面应转成繁体字")
    check(japanese?.matches("日語") == true, "繁体界面按界面上显示的繁体语种名应能搜到该语种")

    // 词组规则：整条译文优先，其余从左到右取最长片段，规则没覆盖的部分逐字转繁体（同时校验空词组键不会死循环）
    MSnipL10n.setOverrideTable(["下载": "下載項目", "\t文件": "檔案"], phrases: ["": "BAD", "文件夹": "資料夾", "意大利": "義大利"], language: .traditionalChinese)
    check(L("下载") == "下載項目", "整条译文应优先于词组规则")
    check(L("打开文件夹") == "打開資料夾" && L("复制 %@ 个文件", 2) == "複製 2 個檔案", "应取最长的规则片段，其余部分逐字转成繁体")
    check(TranslationLanguageCatalog.entry(for: "it")?.localizedName == "義大利語", "语种名应与界面文案走同一套转换，用上词组规则")

    // 仓库里实际的繁体数据（合并后的单一 Localizable.strings：整条译文 + \t 前缀词组规则）应译出台湾用语
    let (rawZhHant, entries, phrases) = traditionalChineseTables()
    MSnipL10n.setOverrideTable(rawZhHant, language: .traditionalChinese)
    check(L("✓ 已复制 %@ 文件", 3) == "✓ 已複製 3 檔案", "词组规则应把「复制」「文件」译成「複製」「檔案」并保留占位符")
    check(L("专用 OCR 接口") == "專用 OCR API" && L("接口 URL") == "API URL", "「接口」应译成「API」，不能变成「介面」")
    check(L("下载") == "下載項目", "规则表达不了的键应取整条译文")
    check(L("关闭全部贴图（%@）", 2) == "關閉全部貼圖（2）" && L("Apple 离线翻译") == "Apple 離線翻譯", "规则没覆盖的键应逐字转成繁体")
    check(L("打开日志") == "開啟日誌", "新增的打开类文案应按规则译为開啟")
    // 新加的文案不重新生成也要能用：不是键的文字按规则加 ICU 转换，规则只把片段转成繁体，不删字也不换错词
    for (text, expected) in [("区别", "區別"), ("中文", "中文"), ("便捷", "便捷"), ("东南亚", "東南亞")] {
        check(MSnipL10n.lookup(text) == expected, "不是键的文字应正常转成繁体: \(text) → \(MSnipL10n.lookup(text))，应为 \(expected)")
    }
    check(TranslationLanguageCatalog.entry(for: "zh-Hans")?.localizedName == "簡體中文", "语种名套上实际词组规则也应正常转成繁体")
    check(!entries.isEmpty && !phrases.isEmpty, "单一繁体表应同时包含整条译文与词组规则")

    MSnipL10n.setOverrideTable(nil)
    check(legacy.displayName == "macOS 原生离线翻译（免费）", "中文界面应原样显示服务名")
    check(L("复制") == "复制", "单测进程主 Bundle 不含译文，恢复后应回落原文")
    check(japanese?.localizedName == "日语", "简体界面的语种名应原样显示")
    // 选简体中文时不能借用英文表（系统 Bundle 查表会回落到开发语言 en，曾导致切回中文仍显示英文）
    check(MSnipL10n.resolveLanguage(preferredLocalizations: ["zh-Hans"]) == .simplifiedChinese, "首选简体中文时应显示中文原文")
    check(MSnipL10n.resolveLanguage(preferredLocalizations: ["en"]) == .english
          && MSnipL10n.resolveLanguage(preferredLocalizations: ["EN"]) == .english
          && MSnipL10n.resolveLanguage(preferredLocalizations: ["en-GB", "zh-Hans"]) == .english
          && MSnipL10n.resolveLanguage(preferredLocalizations: ["eng"]) == .simplifiedChinese, "首选英文应识别大小写且不误判非 en 语言代码")
    check(["zh-Hant", "zh-Hant-TW", "zh-TW", "zh-HK", "zh_TW", "zh_Hant", "zh-tw", "zh-hant"].allSatisfy {
        MSnipL10n.resolveLanguage(preferredLocalizations: [$0]) == .traditionalChinese
    }, "首选繁体中文（含下划线、小写及港台地区写法）时应使用繁体界面")
    check(MSnipL10n.resolveLanguage(preferredLocalizations: ["zh-Hans-HK"]) == .simplifiedChinese, "明确带 Hans 的语言标签应识别为简体中文")
    check(MSnipL10n.resolveLanguage(preferredLocalizations: []) == .simplifiedChinese, "无首选本地化时回落中文原文")

    // 3) 界面语言偏好写入/清除本应用域的 AppleLanguages
    let suite = "com.bryanhoo.Peekly.l10n-test-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: suite) == .system, "未设置时应跟随系统")
    MSnipInterfaceLanguage.apply(.english, defaults: defaults, bundleID: suite)
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: suite) == .english, "应能切换为英文")
    check((defaults.persistentDomain(forName: suite)?["AppleLanguages"] as? [String]) == ["en"], "应写入 AppleLanguages = [en]")
    MSnipInterfaceLanguage.apply(.simplifiedChinese, defaults: defaults, bundleID: suite)
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: suite) == .simplifiedChinese, "应能切换为简体中文")
    MSnipInterfaceLanguage.apply(.traditionalChinese, defaults: defaults, bundleID: suite)
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: suite) == .traditionalChinese, "应能切换为繁体中文")
    check((defaults.persistentDomain(forName: suite)?["AppleLanguages"] as? [String]) == ["zh-Hant"], "应写入 AppleLanguages = [zh-Hant]")
    defaults.setPersistentDomain(["AppleLanguages": ["zh-TW"]], forName: suite)
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: suite) == .traditionalChinese, "AppleLanguages = [zh-TW] 应认作繁体中文")
    defaults.setPersistentDomain(["AppleLanguages": ["fr"]], forName: suite)
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: suite) == .system, "不支持的语言应视为跟随系统")
    MSnipInterfaceLanguage.apply(.system, defaults: defaults, bundleID: suite)
    check(defaults.persistentDomain(forName: suite)?["AppleLanguages"] == nil, "跟随系统时应移除应用级覆盖")
    check(MSnipInterfaceLanguage.english.nativeName == "English" && MSnipInterfaceLanguage.simplifiedChinese.nativeName == "简体中文"
          && MSnipInterfaceLanguage.traditionalChinese.nativeName == "繁體中文", "语言名应始终以该语言自身书写")

    // 4) Toast 语气判断同时认简体、繁体与英文措辞
    check(MessageTone.classify("保存图片失败") == .warning && MessageTone.classify("Failed to save the image") == .warning, "失败提示应为警告")
    check(MessageTone.classify("请先框选需要识别文字的区域") == .warning && MessageTone.classify("Select an area first") == .warning, "「请先」类提示应为警告")
    check(MessageTone.classify("当前桌面暂无贴图") == .warning, "暂无类提示应归类为警告")
    check(MessageTone.classify("选区内未检测到可识别文字或二维码") == .warning, "句中含「未检测」的提示应归类为警告")
    check(MessageTone.classify("读不到选中的文字") == .warning, "「读不到」提示应归类为警告")
    check(MessageTone.classify("No text or QR code found in the selection") == .warning, "英文「No …」提示应为警告")
    check(MessageTone.classify("已复制贴图图像") == .success && MessageTone.classify("Copied the pinned image") == .success, "完成类提示应为成功")
    check(MessageTone.classify("Extracting text offline…") == .neutral && MessageTone.classify("正在离线识字…") == .neutral, "进行中提示应为中性")
    check(MessageTone.classify("儲存圖片失敗") == .warning && MessageTone.classify("偵測到熱鍵衝突") == .warning, "繁体失败、冲突提示应为警告")
    check(MessageTone.classify("請先框選需要辨識文字的區域") == .warning && MessageTone.classify("目前桌面暫無釘選圖片") == .warning,
          "繁体「請先」「暫無」提示应为警告")
    check(MessageTone.classify("選取範圍內未偵測到可辨識的文字") == .warning && MessageTone.classify("讀不到選取的文字") == .warning
          && MessageTone.classify("未辨識到公式") == .warning, "繁体「未偵測」「讀不到」「未辨識」提示应为警告")
    check(MessageTone.classify("已複製釘選圖片") == .success && MessageTone.classify("正在離線辨識文字…") == .neutral, "繁体完成与进行中提示应分别为成功与中性")

    // 5) 源码键与英文译文表、繁体转换结果审计
    auditLocalizationTables()
    testLocalizationRewriting()
    testIndexedStrings()
}

private func testLocalizationRewriting() {
    let untouched = ##"""
    // L("注释")
    /* /* L("内层") */ L("外层") */
    func L(_ key: String) {}
    some.L("成员"); URL("URL"); let a = #"L("普通文字")"#
    """##
    let code = ##"""
    let a = "👨‍👩‍👦 \(L("第 %@ 行", L("内层")))"
    let b = #"原始字符串 \#(L("引号\"和\n换行"))"#
    let c = L("\u{5185}层")
    """##
    let converted = ##"""
    let a = "👨‍👩‍👦 \(L(5, L(0)))"
    let b = #"原始字符串 \#(L(2))"#
    let c = L(0)
    """##
    let scan = LocalizationScanner(untouched + "\n" + code)
    check(scan.literals.map(\.value) == ["第 %@ 行", "内层", "引号\"和\n换行", "内层"], "只识别实际调用，支持插值与转义")
    let ids = ["第 %@ 行": 5, "引号\"和\n换行": 2, "内层": 0]
    check(scan.replacingKeys(using: ids) == untouched + "\n" + converted, "编号替换不能改动注释、参数和其他文字")
    check(scan.replacingKeys(using: ["内层": 0]) == nil, "缺少编号时拒绝输出不完整源码")
    for source in [#"L(variable)"#, #"L("插值 \(n)")"#, "L(\"\"\"\n多行\n\"\"\")", ##"L(#"原始"#)"##] {
        let invalid = LocalizationScanner(source)
        check(!invalid.problems.isEmpty && invalid.replacingKeys(using: ids) == nil, "拒绝不能静态替换的键：\(source)")
    }
}

private func testIndexedStrings() {
    func decode(_ raw: Data, count: Int, expectedDigest: String? = nil) -> IndexedStrings? {
        guard let packed = try? (raw as NSData).compressed(using: .lzma) as Data else { return nil }
        return IndexedStrings(compressed: packed, digest: expectedDigest ?? IndexedStrings.digest(packed), count: count)
    }
    let raw = Data("第一行\n%@\0⚙️\0".utf8)
    guard let table = decode(raw, count: 2) else { check(false, "无法解压编号文案"); return }
    check(table[0] == "第一行\n%@" && table[1] == "⚙️", "偏移量必须按 UTF-8 字节计算")
    check(table[Int.min] == nil && table[2] == nil && table[Int.max] == nil, "无效编号不可越界")
    check(decode(raw, count: 1) == nil && decode(raw, count: 3) == nil, "拒绝条数不一致的文案表")
    if let packed = try? (raw as NSData).compressed(using: .lzma) as Data {
        let swapped = Data("⚙️\0第一行\n%@\0".utf8)
        check(decode(swapped, count: 2, expectedDigest: IndexedStrings.digest(packed)) == nil, "相同条数的错版文案表不能串位")
    }
    let invalid = Data([0x10, 0x11, 0x12])
    check(IndexedStrings(compressed: invalid, digest: IndexedStrings.digest(invalid), count: 1) == nil, "损坏的压缩数据须安全失败")
    for broken in [Data("无结尾".utf8), Data("\0开头".utf8), Data("a\0\0b\0".utf8), Data([0xff, 0])] {
        check(decode(broken, count: broken.filter { $0 == 0 }.count) == nil, "拒绝缺失分隔符、空条目和非法 UTF-8")
    }
}

private let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func auditLocalizationTables() {
    let (usedKeys, problems) = sourceLocalizationKeys()
    check(problems.isEmpty, "L() 只接受普通字符串字面量（不可插值、不可传变量）:\n  " + problems.prefix(20).joined(separator: "\n  "))
    auditEnglishTable(usedKeys: usedKeys)
    auditTraditionalChinese(usedKeys: usedKeys)
}

private let zhHantDir = repoRoot.appendingPathComponent("Resources/zh-Hant.lproj")

/// 繁体界面的单一译文表（\t 前缀键为词组规则，其余为整条译文，由 scripts/generate-zh-hant.swift 生成）
private func traditionalChineseTables() -> (raw: [String: String], entries: [String: String], phrases: [String: String]) {
    let url = zhHantDir.appendingPathComponent("Localizable.strings")
    let raw = MSnipL10n.loadTable(contentsOf: url)
    let split = raw.map(MSnipL10n.splitTraditionalTable)
    check(raw != nil && split?.phrases.isEmpty == false, "无法解析繁体单一译文表（.strings 语法错误？）: \(url.path)")
    return (raw ?? [:], split?.entries ?? [:], split?.phrases ?? [:])
}

/// 繁体没有全量译文表：整条译文只能含仍在使用的键；每个键经运行时转换后，
/// 占位符、换行 / 引号 / 反斜杠与提示语气都应与简体原文一致
private func auditTraditionalChinese(usedKeys: Set<String>) {
    let (raw, entries, _) = traditionalChineseTables()
    let unused = Set(entries.keys).subtracting(usedKeys).sorted()
    check(unused.isEmpty, "zh-Hant 整条译文中有 \(unused.count) 条键已不在源码中使用，请重新生成:\n  " + unused.prefix(30).joined(separator: "\n  "))

    MSnipL10n.setOverrideTable(raw, language: .traditionalChinese)
    defer { MSnipL10n.setOverrideTable(nil) }
    let escapes: (String) -> String = { $0.filter { "\n\"\\".contains($0) } }
    var badValues: [String] = []
    for key in usedKeys.sorted() {
        let value = MSnipL10n.lookup(key)
        let (source, target) = (MessageTone.classify(key), MessageTone.classify(value))
        if MSnipL10n.placeholderSignature(key) != MSnipL10n.placeholderSignature(value) {
            badValues.append("占位符不一致: \(key) → \(value)")
        } else if escapes(key) != escapes(value) {
            badValues.append("换行、引号或反斜杠不一致: \(key) → \(value)")
        } else if source != target {
            badValues.append("提示语气不一致（\(source) → \(target)）: \(key) → \(value)")
        }
    }
    check(badValues.isEmpty, "zh-Hant 转换结果有误（共 \(badValues.count) 条）:\n  " + badValues.prefix(30).joined(separator: "\n  "))
    checkCompressedTableLoading(source: zhHantDir.appendingPathComponent("Localizable.strings"), expected: raw)
}

private func sourceLocalizationKeys() -> (keys: Set<String>, problems: [String]) {
    var usedKeys = Set<String>()
    var problems: [String] = []
    let fm = FileManager.default
    for dir in ["Sources/MSnip", "Sources/MSnipCore"] {
        let base = repoRoot.appendingPathComponent(dir)
        let files = (fm.enumerator(at: base, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
        for file in files {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let scan = LocalizationScanner(source)
            usedKeys.formUnion(scan.literals.map(\.value))
            problems += scan.problems.map { "\(file.lastPathComponent): \($0)" }
        }
    }
    return (usedKeys, problems)
}

private func auditEnglishTable(usedKeys: Set<String>) {
    let tableURL = repoRoot.appendingPathComponent("Resources/en.lproj/Localizable.strings")
    guard let raw = NSDictionary(contentsOf: tableURL) as? [String: String] else {
        check(false, "无法解析 en 译文表（.strings 语法错误？）: \(tableURL.path)")
        return
    }
    check(!raw.isEmpty, "en 译文表不应为空")

    let missing = usedKeys.subtracting(raw.keys).sorted()
    check(missing.isEmpty, "以下 \(missing.count) 条界面文案缺少 en 译文（\(tableURL.lastPathComponent)）:\n  "
          + missing.prefix(30).joined(separator: "\n  "))
    let unused = Set(raw.keys).subtracting(usedKeys).sorted()
    check(unused.isEmpty, "en 译文表中有 \(unused.count) 条键已不在源码中使用，请删除:\n  " + unused.prefix(30).joined(separator: "\n  "))

    var badValues: [String] = []
    for (key, value) in raw {
        if value.trimmingCharacters(in: .whitespaces).isEmpty {
            badValues.append("译文为空: \(key)")
        } else if MSnipL10n.placeholderSignature(key) != MSnipL10n.placeholderSignature(value) {
            badValues.append("占位符不一致: \(key) → \(value)")
        } else if value.unicodeScalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            badValues.append("译文仍含中文: \(key) → \(value)")
        }
    }
    check(badValues.isEmpty, "en 译文有误（共 \(badValues.count) 条）:\n  " + badValues.sorted().prefix(30).joined(separator: "\n  "))

    checkCompressedTableLoading(source: tableURL, expected: raw)
}

/// 验证键值表的通用读法。繁体打包后仍使用此格式，英文的编号表另测。
private func checkCompressedTableLoading(source: URL, expected: [String: String]) {
    check(MSnipL10n.loadTable(contentsOf: source) == expected, "未压缩的 .strings 应原样解析")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-l10n-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let viaFoundation = dir.appendingPathComponent("foundation.strings.lzma")
    if let data = try? Data(contentsOf: source), let packed = try? (data as NSData).compressed(using: .lzma) {
        try? (packed as Data).write(to: viaFoundation)
    }
    check(MSnipL10n.loadTable(contentsOf: viaFoundation) == expected, "Foundation LZMA 压缩的译文表应原样读回")

    let tool = URL(fileURLWithPath: "/usr/bin/compression_tool")
    guard FileManager.default.isExecutableFile(atPath: tool.path) else { return }
    let viaTool = dir.appendingPathComponent("tool.strings.lzma")
    let process = Process()
    process.executableURL = tool
    process.arguments = ["-encode", "-a", "lzma", "-i", source.path, "-o", viaTool.path]
    try? process.run()
    process.waitUntilExit()
    check(process.terminationStatus == 0 && MSnipL10n.loadTable(contentsOf: viaTool) == expected,
          "bundle.sh 用 compression_tool 压缩的译文表应能原样读回")
    check(MSnipL10n.loadTable(contentsOf: dir.appendingPathComponent("missing.strings.lzma")) == nil, "文件不存在时应返回 nil")
}
