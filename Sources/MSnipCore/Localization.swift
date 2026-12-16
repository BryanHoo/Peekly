import Foundation
#if MSNIP_INDEXED_LOCALIZATION
import MachO
#endif

/// 界面文案本地化：源码以简体中文原文作键，`Resources/<语言>.lproj/Localizable.strings` 提供英文译文；
/// 繁体界面在运行时把简体原文转成台湾繁体（`zh-Hant.lproj/Localizable.strings` 中 `\t` 前缀的词组规则加 ICU「Hans-Hant」逐字转换，规则表达不了的键整条译出）。
/// 当前语言没有译文时回落中文原文。插值文案写成 `L("已复制 %@ 项", count)`，译文可用 `%1$@` 调整参数顺序。
public enum MSnipL10n {
    // 只有 bundle.sh 生成的源码副本使用整数。漏掉的字符串调用会在编译时被拦下。
    #if MSNIP_INDEXED_LOCALIZATION
    public typealias Key = Int
    #else
    public typealias Key = String
    #endif

    /// 繁体单一译文表中词组规则条目的键前缀（源码 `L()` 键均不以 `\t` 开头，与整条译文无冲突）
    public static let phraseKeyPrefix = "\t"

    /// 已解析的界面语言（不含「跟随系统」）
    public enum Language: Sendable, Equatable {
        case simplifiedChinese, traditionalChinese, english

        init?(identifier: String) {
            let parts = identifier.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
            switch parts.first {
            case "en": self = .english
            case "zh":
                let traditional = !parts.contains("hans")
                    && parts.dropFirst().contains { ["hant", "tw", "hk", "mo"].contains($0) }
                self = traditional ? .traditionalChinese : .simplifiedChinese
            default: return nil
            }
        }

        var tableLocalization: String? {
            switch self {
            case .simplifiedChinese:  return nil
            case .traditionalChinese: return "zh-Hant"
            case .english:            return "en"
            }
        }
    }

    private struct Catalog {
        let language: Language
        #if MSNIP_INDEXED_LOCALIZATION
        var english: IndexedStrings?
        #endif
        /// 开发构建的英文表包含全部键，繁体只含词组规则无法表达的整条译文。
        let table: [String: String]
        /// 繁体词组规则：简体片段 → 台湾繁体片段，由 `scripts/generate-zh-hant.swift` 按 L() 的键反推；
        /// 每条规则都是片段单独转换的结果，套在新加的键和语种名上也成立
        let phrases: [String: String]
        /// 规则片段的字符数，由长到短
        let phraseLengths: [Int]
        /// 键的繁体转换结果；换表时随 Catalog 一起换掉
        let converted = ConversionCache()

        init(language: Language, table: [String: String], phrases: [String: String] = [:]) {
            self.language = language
            if language == .traditionalChinese {
                let (entries, basePhrases) = MSnipL10n.splitTraditionalTable(table)
                var mergedPhrases = basePhrases
                for (k, v) in phrases where !k.isEmpty { mergedPhrases[k] = v }
                self.table = entries
                self.phrases = mergedPhrases
            } else {
                self.table = table
                self.phrases = phrases
            }
            var lengths: [Int] = []
            for k in self.phrases.keys {
                let n = k.count
                guard n > 0 else { continue }
                var idx = 0
                while idx < lengths.count && lengths[idx] > n { idx += 1 }
                if idx == lengths.count || lengths[idx] != n { lengths.insert(n, at: idx) }
            }
            phraseLengths = lengths
        }

        /// 从左到右在每个位置取最长的规则片段替换，规则没覆盖的连续部分交给 ICU 逐字转换
        func traditional(_ key: String) -> String {
            let chars = Array(key)
            var out = "", pending = "", i = 0
            scan: while i < chars.count {
                for length in phraseLengths where i + length <= chars.count {
                    if let to = phrases[String(chars[i..<i + length])] {
                        out += MSnipL10n.hanzi(pending) + to
                        pending = ""
                        i += length
                        continue scan
                    }
                }
                pending.append(chars[i])
                i += 1
            }
            return out + MSnipL10n.hanzi(pending)
        }

        func translate(_ key: String) -> String {
            if let translated = table[key] { return translated }
            guard language == .traditionalChinese else { return key }
            return converted.value(for: key, convert: traditional)
        }
    }

    private final class ConversionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var results: [String: String] = [:]

        func value(for text: String, convert: (String) -> String) -> String {
            lock.lock()
            let cached = results[text]
            lock.unlock()
            if let cached { return cached }
            let result = convert(text)
            lock.lock()
            results[text] = result
            lock.unlock()
            return result
        }
    }

    private static let lock = NSLock()
    private static var overrideCatalog: Catalog?

    /// 注入固定译文表、繁体词组规则及其语言（单测与调试截图用）；传 nil 恢复为读取主 Bundle 的译文表
    public static func setOverrideTable(_ table: [String: String]?, phrases: [String: String] = [:], language: Language = .english) {
        lock.lock()
        overrideCatalog = table.map { Catalog(language: language, table: $0, phrases: phrases) }
        lock.unlock()
    }

    private static var catalog: Catalog {
        lock.lock()
        let injected = overrideCatalog
        lock.unlock()
        return injected ?? bundleCatalog
    }

    /// 当前界面语言：注入了译文表时取注入的语言，否则看主 Bundle 选中的本地化（进程内固定，切换语言需重启）
    public static var language: Language { catalog.language }

    public static var usesEnglish: Bool { language == .english }

    /// 由系统按 Bundle 内的 lproj 与用户语言偏好选出的首选本地化决定界面语言；认不出时用简体中文原文
    public static func resolveLanguage(preferredLocalizations: [String]) -> Language {
        preferredLocalizations.first.flatMap(Language.init(identifier:)) ?? .simplifiedChinese
    }

    /// 拆分繁体单一译文表：`\t` 前缀键为词组规则，其余为整条译文
    public static func splitTraditionalTable(_ raw: [String: String]) -> (entries: [String: String], phrases: [String: String]) {
        var entries: [String: String] = [:], phrases: [String: String] = [:]
        for (k, v) in raw {
            if k.hasPrefix(phraseKeyPrefix) {
                let phrase = String(k.dropFirst(phraseKeyPrefix.count))
                if !phrase.isEmpty { phrases[phrase] = v }
            } else {
                entries[k] = v
            }
        }
        return (entries, phrases)
    }

    #if MSNIP_INDEXED_LOCALIZATION
    // 简中原文随主程序保留，英文表丢失或错配仍可使用。英文正常时无需解压原文。
    private static let originals: IndexedStrings? = {
        // 两种架构都是 64 位。由系统定位本镜像的只读节，核对长度后复制，不持有裸指针。
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        var size: UInt = 0
        guard let raw = getsectiondata(header, "__TEXT", "__msnip_l10n", &size),
              size == BundledLocalization.sourceSize else { return nil }
        return IndexedStrings(compressed: Data(bytes: raw, count: BundledLocalization.sourceSize),
                              digest: BundledLocalization.sourceDigest, count: BundledLocalization.count)
    }()
    #endif

    /// 不走 `Bundle.localizedString`：zh-Hans.lproj 没有 Localizable.strings 时，系统会回落到开发语言（en）的表，
    /// 导致选了简体中文仍显示英文。
    private static let bundleCatalog: Catalog = {
        let language = resolveLanguage(preferredLocalizations: Bundle.main.preferredLocalizations)
        #if MSNIP_INDEXED_LOCALIZATION
        // 原文无法读取时也尝试英文，避免单份资源损坏让整个界面不可用。
        if language == .english || originals == nil {
            if let url = Bundle.main.url(forResource: "Localizable.values", withExtension: "lzma", subdirectory: nil, localization: "en"),
               let data = try? Data(contentsOf: url),
               let values = IndexedStrings(compressed: data, digest: BundledLocalization.englishDigest, count: BundledLocalization.count) {
                var catalog = Catalog(language: .english, table: [:])
                catalog.english = values
                return catalog
            }
            return Catalog(language: .simplifiedChinese, table: [:])
        }
        #endif
        let table = language.tableLocalization.flatMap(bundleTable(localization:))
        // 单测进程的主 Bundle 没有 lproj，读不到对应表时回落简体中文原文
        if language != .simplifiedChinese && table == nil { return Catalog(language: .simplifiedChinese, table: [:]) }
        return Catalog(language: language, table: table ?? [:])
    }()

    /// 打包后的繁体词组与整条译文共用 Localizable.strings.lzma，开发构建读原始 .strings。
    private static func bundleTable(localization: String) -> [String: String]? {
        (Bundle.main.url(forResource: "Localizable.strings", withExtension: "lzma", subdirectory: nil, localization: localization)
            ?? Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: localization))
            .flatMap(loadTable(contentsOf:))
    }

    /// 读取 `.strings` 译文表。`bundle.sh` 打包时用 LZMA 把译文表压成 `.strings.lzma`，
    /// 这里按扩展名先解压（连同解析约 3 ms，进程内只做一次）；未压缩的 `.strings` 原样解析
    public static func loadTable(contentsOf url: URL) -> [String: String]? {
        guard var data = try? Data(contentsOf: url) else { return nil }
        if url.pathExtension == "lzma" {
            guard let raw = try? (data as NSData).decompressed(using: .lzma) as Data else { return nil }
            data = raw
        }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String]
    }

    public static func lookup(_ key: Key) -> String {
        let catalog = self.catalog
        #if MSNIP_INDEXED_LOCALIZATION
        if let english = catalog.english, let value = english[key] { return value }
        guard let text = originals?[key] else { return "⚠︎ Peekly #\(key)" }
        return catalog.translate(text)
        #else
        return catalog.translate(key)
        #endif
    }

    /// 中文文案按界面字形输出：繁体界面与 L() 的键走同一套转换，其余界面原样返回
    static func chineseForDisplay(_ text: String) -> String {
        let catalog = self.catalog
        return catalog.language == .traditionalChinese ? catalog.translate(text) : text
    }

    /// ICU「Hans-Hant」逐字简转繁（不改词汇）
    private static func hanzi(_ text: String) -> String {
        text.isEmpty ? text : text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
    }

    /// 只识别 `%@`、`%1$@`…`%9$@` 与 `%%`：参数一律先转成字符串，个数不足时留空，
    /// 不会像 `String(format:)` 那样因译文占位符与参数类型或个数不符而崩溃；其余 `%` 原样保留。
    /// 英文译文里的 `(s)` 按它前面最近一个参数（前面没有参数时用第一个）取单复数，见 `resolvePlural`。
    public static func format(_ template: String, _ args: [String]) -> String {
        guard template.contains("%") else { return template }
        var out = ""
        var sequential = 0
        var lastArg: String?
        for token in tokenize(template) {
            switch token {
            case .text(let s):
                out += s.contains("(s)") ? resolvePlural(String(s), count: lastArg ?? args.first) : String(s)
            case .next:
                lastArg = sequential < args.count ? args[sequential] : nil
                out += lastArg ?? ""
                sequential += 1
            case .position(let n):
                lastArg = n <= args.count ? args[n - 1] : nil
                out += lastArg ?? ""
            }
        }
        return out
    }

    /// `(s)` 单复数：数量是 1 时去掉，其他数字补成 s（「1 item」「0 items」「3 items」）；
    /// 参数不是数字时原样保留 `(s)`，不猜
    static func resolvePlural(_ text: String, count: String?) -> String {
        guard let raw = count?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ""),
              let value = Double(raw) else { return text }
        return text.replacingOccurrences(of: "(s)", with: value == 1 ? "" : "s")
    }

    /// 模板用到的参数序号（`%@ %@` 与 `%2$@ %1$@` 都是 [1, 2]），用于校验译文与原文的占位符一致
    public static func placeholderSignature(_ template: String) -> [Int] {
        var used: [Int] = []
        var sequential = 0
        for token in tokenize(template) {
            switch token {
            case .text: break
            case .next:
                sequential += 1
                if !used.contains(sequential) { used.append(sequential) }
            case .position(let n):
                if !used.contains(n) { used.append(n) }
            }
        }
        return used.compactSorted()
    }

    private enum Token { case text(Substring), next, position(Int) }

    private static func tokenize(_ template: String) -> [Token] {
        var tokens: [Token] = []
        var literalStart = template.startIndex
        var i = template.startIndex
        func flush(upTo end: String.Index) {
            if literalStart < end { tokens.append(.text(template[literalStart..<end])) }
        }
        while i < template.endIndex {
            guard template[i] == "%" else { i = template.index(after: i); continue }
            let rest = template[template.index(after: i)...]
            if rest.hasPrefix("@") {
                flush(upTo: i); tokens.append(.next)
                i = template.index(i, offsetBy: 2)
            } else if rest.hasPrefix("%") {
                flush(upTo: i); tokens.append(.text("%"))
                i = template.index(i, offsetBy: 2)
            } else if let d = rest.first?.wholeNumberValue, d >= 1, rest.dropFirst().hasPrefix("$@") {
                flush(upTo: i); tokens.append(.position(d))
                i = template.index(i, offsetBy: 4)
            } else {
                i = template.index(after: i)
                continue
            }
            literalStart = i
        }
        flush(upTo: template.endIndex)
        return tokens
    }
}

/// 界面语言偏好：写入本应用域的 `AppleLanguages`（与「系统设置 › 语言与地区 › App」同一机制），重启后生效
public enum MSnipInterfaceLanguage: String, CaseIterable, Sendable {
    case system, simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant", english = "en"

    /// 语言名称始终用该语言自身书写，任何界面语言下都认得出来
    public var nativeName: String {
        switch self {
        case .system:             return L("跟随系统")
        case .simplifiedChinese:  return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english:            return "English"
        }
    }

    public static func current(defaults: UserDefaults = .standard, bundleID: String? = Bundle.main.bundleIdentifier) -> MSnipInterfaceLanguage {
        guard let bundleID,
              let langs = defaults.persistentDomain(forName: bundleID)?["AppleLanguages"] as? [String],
              let first = langs.first else { return .system }
        switch MSnipL10n.Language(identifier: first) {
        case .simplifiedChinese:  return .simplifiedChinese
        case .traditionalChinese: return .traditionalChinese
        case .english:            return .english
        case nil:                 return .system
        }
    }

    public static func apply(_ language: MSnipInterfaceLanguage, defaults: UserDefaults = .standard, bundleID: String? = Bundle.main.bundleIdentifier) {
        guard let bundleID else { return }
        var domain = defaults.persistentDomain(forName: bundleID) ?? [:]
        if language == .system {
            domain.removeValue(forKey: "AppleLanguages")
        } else {
            domain["AppleLanguages"] = [language.rawValue]
        }
        defaults.setPersistentDomain(domain, forName: bundleID)
    }
}

/// 提示文案的语气（决定 Toast 图标与配色）：同时识别简体、繁体与英文措辞，界面语言切换后仍一致
public enum MessageTone: Sendable, Equatable {
    case warning, success, neutral

    private static let zhWarnPrefixes = ["⚠", "未识别", "未識別", "未辨識", "未能", "未找到", "请先", "請先"]
    private static let zhWarnWords = ["失败", "失敗", "冲突", "衝突", "未检测", "未檢測", "未偵測", "暂无", "暫無", "读不到", "讀不到"]
    /// 英文译文的对应措辞：失败类词、「… first」（请先…）、「No …」（未检测到 / 暂无…）
    private static let enWarnWords = ["failed", "couldn't", "could not", "cannot", "can't", "unable", "error", "denied",
                                      "timed out", "not found", "unavailable", "too short", " first", " has no "]

    public static func classify(_ message: String) -> MessageTone {
        let lower = message.lowercased()
        if zhWarnPrefixes.contains(where: { message.hasPrefix($0) }) || zhWarnWords.contains(where: { message.contains($0) })
            || message.hasPrefix("No ") || message.hasPrefix("Nothing ") || enWarnWords.contains(where: { lower.contains($0) }) {
            return .warning
        }
        // 成功：✓ 开头、中文含「已」，或英文以过去分词开头（Copied / Saved / Pinned …）
        let firstWord = message.split(separator: " ").first.map(String.init) ?? ""
        if message.hasPrefix("✓") || message.contains("已")
            || (firstWord.count > 3 && firstWord.hasSuffix("ed") && firstWord.first?.isUppercase == true) {
            return .success
        }
        return .neutral
    }
}

@inline(never)
public func L(_ key: MSnipL10n.Key) -> String {
    MSnipL10n.lookup(key)
}

// 常见的数字和字符串直接传值，把参数数组的构造留在函数内，减少各调用处重复的装箱代码。
@inline(never)
public func L(_ key: MSnipL10n.Key, _ value: String) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), [value])
}

@inline(never)
public func L(_ key: MSnipL10n.Key, _ value: Int) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), [String(value)])
}

@inline(never)
public func L(_ key: MSnipL10n.Key, _ first: String, _ second: String) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), [first, second])
}

@inline(never)
public func L(_ key: MSnipL10n.Key, _ args: CustomStringConvertible...) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), args.map { $0.description })
}
