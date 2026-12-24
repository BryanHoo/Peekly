import Foundation

/// 「按上次译文反译」按应用隔离的近期原文语种记忆：
/// - 仅记录同一应用内最近一次「读向翻译」（划词/文本翻译、截图翻译）识别到的高置信度原文语种；
/// - 在有效期内触发「翻译并原地替换」且待替换草稿语种与记忆语种不同时，自动按记忆语种反译并续期；
/// - 跨应用、超时、无记录或与草稿同语种时，平滑回退默认目标语言。
package struct ReplaceReverseLanguageMemory: Sendable {
    private struct Entry: Sendable {
        let lang: TranslationTargetLang
        let recordedAt: Date
    }

    package static let defaultTTL: TimeInterval = 30 * 60
    private static let maxApps = 16

    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval

    package init(ttl: TimeInterval = Self.defaultTTL) {
        self.ttl = ttl
    }

    /// 归一化任意语种标识（如 `ja`、`zh-Hans`、`zh-TW`、`en-US`、`fr`）为标准目标语种
    package static func normalizedTargetLang(from code: String?) -> TranslationTargetLang? {
        guard let raw = code?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower == "auto" || lower == "auto_zh_en" || lower == "reverse_last_source" || lower == "und" { return nil }
        if lower == "zh-hant" || lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" || lower.hasPrefix("zh-hant") {
            return .zhHant
        }
        if lower == "zh" || lower == "zh-hans" || lower == "zh-cn" || lower == "zh-sg" || lower.hasPrefix("zh-hans") {
            return .zhHans
        }
        if let hit = TranslationLanguageCatalog.entry(for: raw) { return .language(hit.code) }
        if let sep = raw.firstIndex(where: { $0 == "-" || $0 == "_" }) {
            if let hit = TranslationLanguageCatalog.entry(for: String(raw[..<sep])) { return .language(hit.code) }
        }
        return nil
    }

    /// 判断文本是否值得交由 `NLLanguageRecognizer` 做高置信度判定（过滤 `git`/`PR`/`ok` 等短词噪音）
    package static func nlDetectionConfidenceThreshold(for text: String) -> Double? {
        var ascii = 0, nonASCII = 0
        for s in text.unicodeScalars.prefix(600) {
            let v = s.value
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v) {
                ascii += 1
            } else if v >= 128 && CharacterSet.letters.contains(s) {
                nonASCII += 1
            }
        }
        if nonASCII >= 3 || (nonASCII >= 1 && ascii + nonASCII >= 4) { return 0.80 }
        if ascii >= 7 { return 0.85 }
        return nil
    }

    package static func isSameLanguage(_ a: TranslationTargetLang, _ b: TranslationTargetLang) -> Bool {
        // “你好”等简繁共用的短句可能被系统识别为任一字形，仅在判断是否需要反译时合并。
        if (a == .zhHans || a == .zhHant) && (b == .zhHans || b == .zhHant) { return true }
        let ca = a.rawValue.lowercased(), cb = b.rawValue.lowercased()
        return ca == cb || a.appleIdentifier.lowercased() == b.appleIdentifier.lowercased()
    }

    package mutating func record(appKey: String?, detectedSourceCode: String?, now: Date = Date()) {
        guard let key = appKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let lang = Self.normalizedTargetLang(from: detectedSourceCode) else { return }
        entries[key] = Entry(lang: lang, recordedAt: now)
        prune(now: now)
    }

    package mutating func resolveReplaceTarget(
        settings: TranslationSettingsConfig,
        appKey: String?,
        draftLangCode: String?,
        now: Date = Date()
    ) -> (target: TranslationTargetLang, reversedFromMemory: Bool) {
        let fallback = settings.effectiveReplaceTargetLang
        guard settings.usesReverseLastSourceForReplace,
              let key = appKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let entry = entries[key] else {
            return (fallback, false)
        }
        if !(0...ttl).contains(now.timeIntervalSince(entry.recordedAt)) {
            entries.removeValue(forKey: key)
            return (fallback, false)
        }
        if let draftLang = Self.normalizedTargetLang(from: draftLangCode),
           Self.isSameLanguage(draftLang, entry.lang) {
            return (fallback, false)
        }
        entries[key] = Entry(lang: entry.lang, recordedAt: now)
        return (entry.lang, true)
    }

    private mutating func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.recordedAt) <= ttl }
        while entries.count > Self.maxApps,
              let oldest = entries.min(by: { $0.value.recordedAt < $1.value.recordedAt })?.key {
            entries.removeValue(forKey: oldest)
        }
    }
}
