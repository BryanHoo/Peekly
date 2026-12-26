import CoreGraphics
import Foundation

/// 纯文本翻译预处理、隐私应用过滤与轻量内存历史环（零外部依赖，100% 可单测）
public enum TextTranslationPipeline {
    /// 卡片短耗时保留毫秒，满一秒按百分之一秒显示，先按 10 ms 取整避免浮点临界值舍入偏差。
    public static func elapsedText(milliseconds: Int) -> String {
        guard milliseconds >= 1_000 else { return "\(max(0, milliseconds)) ms" }
        return String(format: "%.2f s", (Double(milliseconds) / 10).rounded() / 100)
    }

    /// 智能合并 PDF / 终端复制带来的硬换行：单行文本原样清洗零宽字符，多行复用 `OCRTextFormatter.mergeTranscriptLines`
    public static func mergeLineBreaks(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.contains("\n") && !trimmed.contains("\r") {
            return OCRTextFormatter.sanitizeLine(trimmed)
        }
        return OCRTextFormatter.mergeTranscriptLines(trimmed)
    }

    /// 逐行拆分代码标识符（`camelCase` / `PascalCase` / `HTTPRequest` / `snake_case` / `kebab-case`），保留原有换行与标点结构
    public static func splitCodeIdentifiers(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized
            .components(separatedBy: "\n")
            .map(splitIdentifiersInLine)
            .joined(separator: "\n")
    }

    /// 判断文本是否包含适合一键合并的多行硬换行
    public static func hasMultipleLines(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("\n") || trimmed.contains("\r")
    }

    /// 密码管理器与凭据库前缀名单：划词 `⌘C` 兜底必须跳过，避免把敏感口令读入翻译框或写入剪贴板
    private static let sensitiveBundlePrefixes: [String] = """
    com.1password. com.agilebits.onepassword com.apple.passwords com.apple.keychainaccess \
    com.bitwarden. com.dashlane. org.keepassxc. com.lastpass. in.sinew.enpass com.enpass.
    """.wordList

    public static func isSensitiveBundleID(_ bundleID: String?) -> Bool {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return false }
        return sensitiveBundlePrefixes.contains { raw.hasPrefix($0) }
    }

    /// 判定输入是否适合顺手查询 macOS 系统内建词典（单行、1–3 个词、含字母且非 URL/路径/代码表达式）
    public static func isLikelyDictionaryQuery(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, s.count <= 40, !s.contains("\n"), !s.contains("\r") else { return false }
        let lower = s.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") || s.contains("@") || s.contains("/") || s.contains("\\") {
            return false
        }
        var hasLetter = false
        for sc in s.unicodeScalars {
            switch sc.value {
            case 0x22, 0x28, 0x29, 0x3B, 0x3C, 0x3D, 0x3E, 0x5B, 0x5D, 0x60, 0x7B, 0x7D:
                return false
            default:
                if CharacterSet.letters.contains(sc) { hasLetter = true }
            }
        }
        guard hasLetter else { return false }
        let words = s.splitWhitespace()
        return (1...3).contains(words.count)
    }

    /// 解析 `DCSCopyTextDefinition` 返回的原始词典纯文本为结构化词头、音标与简洁释义
    public static func parseSystemDictionaryEntry(_ raw: String, fallbackQuery: String) -> SystemDictionaryEntry? {
        let cleaned = raw
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }

        var headword = fallbackQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        var phonetic: String?
        var body = cleaned

        // 格式 1：Apple 牛津/美式词典常见 `word | ˈwərd | noun ...`
        if let firstPipe = cleaned.firstIndex(of: "|") {
            let afterFirst = cleaned.index(after: firstPipe)
            if let secondPipe = cleaned[afterFirst...].firstIndex(of: "|") {
                let hw = cleaned[..<firstPipe].trimmingCharacters(in: .whitespacesAndNewlines)
                let ph = cleaned[afterFirst..<secondPipe].trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = cleaned[cleaned.index(after: secondPipe)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !hw.isEmpty, hw.count <= 48, !rest.isEmpty {
                    headword = hw
                    if !ph.isEmpty, ph.count <= 48 { phonetic = "/\(ph)/" }
                    body = rest
                }
            }
        } else if let slashStart = cleaned.firstIndex(of: "/") {
            // 格式 2：斜杠音标 `word /wɜːd/ n. ...`
            let prefix = cleaned[..<slashStart].trimmingCharacters(in: .whitespacesAndNewlines)
            let afterStart = cleaned.index(after: slashStart)
            if !prefix.isEmpty, prefix.count <= 48,
               let slashEnd = cleaned[afterStart...].firstIndex(of: "/") {
                let ph = cleaned[afterStart..<slashEnd].trimmingCharacters(in: .whitespacesAndNewlines)
                let rest = cleaned[cleaned.index(after: slashEnd)...].trimmingCharacters(in: .whitespacesAndNewlines)
                if !ph.isEmpty, ph.count <= 48, !rest.isEmpty {
                    headword = prefix
                    phonetic = "/\(ph)/"
                    body = rest
                }
            }
        } else if body.lowercased().hasPrefix(headword.lowercased() + " ") {
            let dropped = body.dropFirst(headword.count).trimmingCharacters(in: .whitespacesAndNewlines)
            if !dropped.isEmpty { body = dropped }
        }

        // 压缩连续多余空白并限制超长百科词条体积，保持浮窗卡片清爽可读
        let compactBody = body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        guard !compactBody.isEmpty else { return nil }
        let finalDef = compactBody.count > 680 ? (String(compactBody.prefix(679)) + "…") : compactBody
        return SystemDictionaryEntry(headword: headword, phonetic: phonetic, definition: finalDef)
    }

    private static func splitIdentifiersInLine(_ line: String) -> String {
        let scalars = Array(line.unicodeScalars)
        guard !scalars.isEmpty else { return "" }
        var out = String.UnicodeScalarView()
        out.reserveCapacity(scalars.count + 8)

        func isLower(_ s: UnicodeScalar) -> Bool { (0x61...0x7A).contains(s.value) }
        func isUpper(_ s: UnicodeScalar) -> Bool { (0x41...0x5A).contains(s.value) }
        func isDigit(_ s: UnicodeScalar) -> Bool { (0x30...0x39).contains(s.value) }
        func isWordChar(_ s: UnicodeScalar) -> Bool { isLower(s) || isUpper(s) || isDigit(s) }

        var prevWasSpace = false
        for i in scalars.indices {
            let s = scalars[i]
            let prev: UnicodeScalar? = (i > 0) ? scalars[i - 1] : nil
            let next: UnicodeScalar? = (i + 1 < scalars.count) ? scalars[i + 1] : nil

            if s == "_" || (s == "-" && prev.map(isWordChar) == true && next.map(isWordChar) == true) {
                if !prevWasSpace && !out.isEmpty {
                    out.append(" ")
                    prevWasSpace = true
                }
                continue
            }

            if let p = prev, !prevWasSpace {
                let boundaryCamel = isUpper(s) && (isLower(p) || isDigit(p))
                let boundaryAcronym = isUpper(s) && isUpper(p) && next.map(isLower) == true
                if boundaryCamel || boundaryAcronym {
                    out.append(" ")
                }
            }
            out.append(s)
            prevWasSpace = s.properties.isWhitespace
        }
        return String(out)
    }

    /// 安全截取 `NSTextView` 的 `NSRange` 选区（校验 `NSNotFound` 与越界，过滤纯空白选区，避免 `NSRangeException`）
    public static func extractSelectedSubstring(from text: String, nsRange: NSRange) -> String? {
        guard nsRange.location != NSNotFound, nsRange.location >= 0, nsRange.length > 0 else { return nil }
        let ns = text as NSString
        guard nsRange.location <= ns.length, nsRange.length <= ns.length - nsRange.location else { return nil }
        let slice = ns.substring(with: nsRange)
        return slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : slice
    }
}

/// 单条历史记录中单个引擎的译文快照（支持多引擎并行对照完整回看）
public struct TextTranslationHistoryResult: Equatable, Sendable {
    public let profileID: UUID?
    public let providerName: String
    public let translatedText: String

    public init(profileID: UUID? = nil, providerName: String, translatedText: String) {
        self.profileID = profileID
        self.providerName = providerName
        self.translatedText = translatedText
    }
}

/// 单条内存翻译记录（不落盘，应用退出即清；同原文同语种下自动汇总所有并行引擎结果）
public struct TextTranslationHistoryItem: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let sourceText: String
    public let translatedText: String
    public let sourceLang: TranslationSourceLang
    public let targetLang: TranslationTargetLang
    public let mode: TranslationTaskMode
    public let providerName: String
    public let results: [TextTranslationHistoryResult]
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        sourceText: String,
        translatedText: String,
        sourceLang: TranslationSourceLang,
        targetLang: TranslationTargetLang,
        mode: TranslationTaskMode = .translate,
        providerName: String,
        profileID: UUID? = nil,
        results: [TextTranslationHistoryResult]? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.mode = mode
        self.providerName = providerName
        self.results = (results?.isEmpty == false)
            ? results!
            : [TextTranslationHistoryResult(profileID: profileID, providerName: providerName, translatedText: translatedText)]
        self.createdAt = createdAt
    }

    public var previewLine: String {
        Self.compactLine(sourceText, maxLength: 32)
    }

    public var translatedPreviewLine: String {
        let preview = Self.compactLine(translatedText, maxLength: 26)
        if results.count >= 2 {
            return "\(preview) · \(results.count)"
        }
        return preview
    }

    public func result(forProfileID id: UUID?, providerName name: String? = nil) -> TextTranslationHistoryResult? {
        if let id, let hit = results.first(where: { $0.profileID == id }) { return hit }
        if let name, !name.isEmpty, let hit = results.first(where: { $0.providerName == name }) { return hit }
        return nil
    }

    private static func compactLine(_ text: String, maxLength: Int) -> String {
        let single = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if single.count <= maxLength { return single }
        return String(single.prefix(max(1, maxLength - 1))) + "…"
    }
}

/// 有界内存翻译历史环（同原文同语种同模式去重上浮，并合并多个引擎的并行结果）
public struct TextTranslationHistoryRing: Sendable {
    public let maxCount: Int
    public private(set) var items: [TextTranslationHistoryItem] = []

    public init(maxCount: Int = 30) {
        self.maxCount = max(1, maxCount)
    }

    public mutating func record(_ item: TextTranslationHistoryItem) {
        let src = item.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let dst = item.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !dst.isEmpty else { return }

        var mergedResults = item.results
        if let existingIdx = items.firstIndex(where: {
            $0.sourceText == item.sourceText
                && $0.sourceLang == item.sourceLang
                && $0.targetLang == item.targetLang
                && $0.mode == item.mode
        }) {
            let old = items.remove(at: existingIdx)
            for prev in old.results {
                let exists = mergedResults.contains { cur in
                    if let pid0 = cur.profileID, let pid1 = prev.profileID { return pid0 == pid1 }
                    return cur.providerName == prev.providerName
                }
                if !exists { mergedResults.append(prev) }
            }
        }
        let merged = TextTranslationHistoryItem(
            id: item.id,
            sourceText: item.sourceText,
            translatedText: item.translatedText,
            sourceLang: item.sourceLang,
            targetLang: item.targetLang,
            mode: item.mode,
            providerName: item.providerName,
            results: mergedResults,
            createdAt: item.createdAt
        )
        items.insert(merged, at: 0)
        if items.count > maxCount {
            items.removeLast(items.count - maxCount)
        }
    }

    public mutating func clear() {
        items.removeAll()
    }
}

/// 解析后的 macOS 系统内建词典条目（零依赖、零联网、毫秒响应）
public struct SystemDictionaryEntry: Equatable, Sendable {
    public let headword: String
    public let phonetic: String?
    public let definition: String

    public init(headword: String, phonetic: String?, definition: String) {
        self.headword = headword
        self.phonetic = phonetic
        self.definition = definition
    }
}

/// 纯文本翻译浮窗按内容弹性计算高度结果（纯几何逻辑，100% 可单测）
public struct TextTranslateAutoHeightPlan: Equatable, Sendable {
    public let windowHeight: CGFloat
    public let sourceCardHeight: CGFloat
    public let dictionaryCardHeight: CGFloat
    public let resultsAreaHeight: CGFloat
    public let perResultCardHeights: [CGFloat]

    public static func compute(
        chromeHeight: CGFloat,
        sourceContentHeight: CGFloat,
        dictionaryContentHeight: CGFloat?,
        resultContentHeights: [CGFloat],
        collapsedResultIndices: [Int] = [],
        cardHeaderHeight: CGFloat = 24,
        cardGap: CGFloat = 7,
        minWindowHeight: CGFloat = 240,
        maxWindowHeight: CGFloat = 580
    ) -> TextTranslateAutoHeightPlan {
        let clampedMax = max(minWindowHeight, maxWindowHeight)
        let cardVerticalChrome = cardHeaderHeight + 18 // header + scroll margins + text inset

        // 1) 原文卡按内容定高：一行字约 66pt（留一点输入余量取 72），长段落撑开至 168pt 后在卡内滚动
        let desiredSrc = min(168, max(72, ceil(sourceContentHeight) + cardVerticalChrome))

        // 2) 可选词典卡高度（仅命中词典时按内容占 66...126pt）
        let desiredDict: CGFloat
        if let dH = dictionaryContentHeight {
            desiredDict = min(126, max(66, ceil(dH) + cardVerticalChrome))
        } else {
            desiredDict = 0
        }

        // 3) 译文卡片组按内容定高：
        //    - 单引擎与多引擎统一按真实文本高度自然撑开至窗口上限（不再硬截在 260pt），超出窗口上限再滚动；
        //    - 多引擎 4–6 个服务时收紧单行最小高度与原文占比；已折叠卡片收拢为紧凑标题栏（cardHeaderHeight + 4）
        let count = max(1, resultContentHeights.count)
        let isParallel = count > 1
        let isDenseParallel = count >= 4
        let perCardChrome = isDenseParallel ? (cardHeaderHeight + 16) : cardVerticalChrome
        let perCards: [CGFloat] = (0..<count).map { idx in
            if isParallel && collapsedResultIndices.contains(idx) {
                return cardHeaderHeight + 4
            }
            let textH = idx < resultContentHeights.count ? resultContentHeights[idx] : 40
            let minH: CGFloat = isDenseParallel ? 60 : (isParallel ? 66 : 80)
            return max(minH, ceil(textH) + perCardChrome)
        }
        let stackedResultsH = perCards.reduce(0, +) + CGFloat(max(0, count - 1)) * cardGap
        let gapCount = 1 + (desiredDict > 0 ? 1 : 0)
        let resultsBudget = max(400, clampedMax - chromeHeight - desiredSrc - desiredDict - CGFloat(gapCount) * cardGap)
        let desiredResultsArea = min(resultsBudget, stackedResultsH)

        let rawTotal = chromeHeight + desiredSrc + desiredDict + desiredResultsArea + CGFloat(gapCount) * cardGap
        let finalWinH = min(clampedMax, max(minWindowHeight, round(rawTotal)))

        // 按最终窗口高度分配剩余空间给译文区（避免底部留白或溢出）
        let availBody = max(140, finalWinH - chromeHeight - CGFloat(gapCount) * cardGap)
        let finalSrc: CGFloat
        let finalDict: CGFloat
        let finalRes: CGFloat
        if desiredSrc + desiredDict + desiredResultsArea <= availBody {
            finalSrc = desiredSrc
            finalDict = desiredDict
            finalRes = max(60, availBody - finalSrc - finalDict)
        } else {
            // 空间受限时优先保证词典与原文不挤压译文阅读区（4–6 引擎并行时原文占比更收敛）
            finalDict = desiredDict > 0 ? min(desiredDict, isDenseParallel ? 96 : 108) : 0
            let srcShare: CGFloat = isDenseParallel ? 0.28 : 0.36
            let srcMin: CGFloat = isDenseParallel ? 66 : 72
            finalSrc = min(desiredSrc, max(srcMin, round((availBody - finalDict) * srcShare)))
            finalRes = max(60, availBody - finalSrc - finalDict)
        }
        return TextTranslateAutoHeightPlan(
            windowHeight: finalWinH,
            sourceCardHeight: finalSrc,
            dictionaryCardHeight: finalDict,
            resultsAreaHeight: finalRes,
            perResultCardHeights: perCards
        )
    }
}

/// 多引擎并行对照勾选状态机（保证至少保留 1 个有效引擎、最多 `maxParallelCount` 个，退回单引擎时自动归一化清空 `compareIDs`）
public enum CompareEngineSelection {
    public static let maxParallelCount = 6

    /// 按当前任务模式筛选可参与并行的服务：润色/纠错/解释仅保留大模型服务，跳过不支持的非大模型服务以免渲染报错卡
    public static func profilesForMode(
        _ profiles: [TranslationProviderProfile],
        mode: TranslationTaskMode
    ) -> [TranslationProviderProfile] {
        mode.requiresLLM ? profiles.filter(\.kind.isLLMProtocol) : profiles
    }

    /// 将已勾选的并行服务按当前排序顺序置顶，其余未选服务跟在下方
    public static func orderedProfiles(
        _ profiles: [TranslationProviderProfile],
        selectedIDs: [UUID]
    ) -> [TranslationProviderProfile] {
        var out: [TranslationProviderProfile] = []
        var seen: [UUID] = []
        for id in selectedIDs where !seen.contains(id) {
            if let p = profiles.first(where: { $0.id == id }) {
                seen.append(id)
                out.append(p)
            }
        }
        for p in profiles where !seen.contains(p.id) { out.append(p) }
        return out
    }

    /// 调整已勾选服务的顺序，供拖动、键盘和旁白共用。
    public static func reorder(
        from sourceIndex: Int,
        to destinationIndex: Int,
        compareIDs: [UUID],
        availableIDs: [UUID]
    ) -> [UUID] {
        var valid: [UUID] = []
        for id in compareIDs where availableIDs.contains(id) && !valid.contains(id) {
            valid.append(id)
            if valid.count >= maxParallelCount { break }
        }
        guard valid.count >= 2,
              valid.indices.contains(sourceIndex),
              valid.indices.contains(destinationIndex),
              sourceIndex != destinationIndex else { return valid }
        let moved = valid.remove(at: sourceIndex)
        valid.insert(moved, at: destinationIndex)
        return valid
    }

    public static func effectiveSelected(
        compareIDs: [UUID],
        activeSingleID: UUID?,
        availableIDs: [UUID],
        maxCount: Int = maxParallelCount
    ) -> [UUID] {
        var validCompare: [UUID] = []
        for id in compareIDs where availableIDs.contains(id) && !validCompare.contains(id) {
            validCompare.append(id)
            if validCompare.count >= maxCount { break }
        }
        if validCompare.count >= 2 {
            return validCompare
        }
        if let single = activeSingleID, availableIDs.contains(single) {
            return [single]
        }
        if let first = validCompare.first { return [first] }
        return availableIDs.first.map { [$0] } ?? []
    }

    public static func toggle(
        profileID: UUID,
        compareIDs: [UUID],
        activeSingleID: UUID?,
        availableIDs: [UUID],
        maxCount: Int = maxParallelCount
    ) -> (activeSingleID: UUID?, compareIDs: [UUID]) {
        guard availableIDs.contains(profileID) else { return (activeSingleID, compareIDs) }
        var current = effectiveSelected(
            compareIDs: compareIDs,
            activeSingleID: activeSingleID,
            availableIDs: availableIDs,
            maxCount: maxCount
        )
        if let idx = current.firstIndex(of: profileID) {
            guard current.count > 1 else {
                return (current[0], [])
            }
            current.remove(at: idx)
        } else {
            guard current.count < maxCount else {
                return (activeSingleID ?? current.first, current.count >= 2 ? current : [])
            }
            current.append(profileID)
        }
        if current.count >= 2 {
            return (activeSingleID ?? current[0], current)
        }
        return (current.first, [])
    }
}

/// 鼠标划词悬浮译标的手势判定、有效文本过滤与屏幕贴边定位（纯逻辑，100% 可单测）
public enum SelectionGestureFilter {
    /// 常见非文本界面控件 AX 角色：点击或拖拽这些控件时绝不误触发悬浮译标
    private static let ignoredChromeRoles: Set<String> = """
    AXButton AXScrollBar AXValueIndicator AXSlider AXSplitter AXMenuBar AXMenuBarItem AXMenuItem \
    AXMenu AXPopUpButton AXToolbar AXTabGroup AXRadioButton AXCheckBox AXDisclosureTriangle \
    AXCloseButton AXMinimizeButton AXZoomButton AXFullScreenButton AXIncrementor AXColorWell AXDockItem
    """.wordSet

    /// 应用菜单里标准命令（「拷贝」`⌘C`、「粘贴」`⌘V`）的状态：可用、置灰（没有可复制的选区 / 此处不能粘贴）或找不到
    public enum MenuCommandAvailability: Equatable, Sendable {
        case enabled
        case disabled
        case unavailable
    }

    /// 读不到 AX 选区、要借剪贴板复制或粘贴时的执行方式
    public enum ClipboardCommandPlan: Equatable, Sendable {
        case skip
        /// 只点菜单项，不发任何按键
        case menuPress
        /// 先点菜单项，剪贴板没变化再合成按键
        case menuPressThenKey
        /// 找不到标准菜单项，直接合成按键
        case keyOnly
    }

    /// 文字类 AX 角色：鼠标或焦点落在这些元素上，说明目标在本机确实是能选中的文字
    private static let textElementRoles: Set<String> = "AXTextArea AXTextField AXStaticText".wordSet

    /// 不参与无损复制兜底的纯文件管理/画布/系统控制类应用（仍保留纯 AX 划词，杜绝拖文件或画布误触 `⌘C`）
    private static let clipboardFallbackExcludedBundleIDs: Set<String> = """
    com.apple.finder com.apple.systempreferences com.apple.dock com.apple.launchpad.launcher \
    com.apple.exposelauncher com.figma.desktop com.bohemiancoding.sketch3 com.adobe.photoshop \
    com.adobe.illustrator com.adobe.aftereffects com.adobe.premierepro com.apple.finalcut \
    com.apple.logic10 org.blenderfoundation.blender com.pixelmatorteam.pixelmator.x
    """.wordSet

    public static func isIgnoredChromeRole(_ role: String?) -> Bool {
        guard let role, !role.isEmpty else { return false }
        return ignoredChromeRoles.contains(role)
    }

    /// 终端与代码编辑器内置终端在运行 TUI（如 Claude Code / tmux / vim）时需按住 `⌥` 拖选，允许仅按 `⌥` 触发划词
    public static func allowsOptionSelectionDrag(forBundleID bundleID: String?) -> Bool {
        ClipboardTerminalAdapter.isTerminalBundleID(bundleID) || ClipboardTerminalAdapter.isEditorBundleID(bundleID)
    }

    /// 判定 AX 返回 `.unavailable` 时是否允许启用悬浮译标的剪贴板兜底（排除敏感应用、访达与画布类应用）
    public static func allowsClipboardBubbleFallback(forBundleID bundleID: String?) -> Bool {
        guard let raw = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return false }
        let lower = raw.lowercased()
        if TextTranslationPipeline.isSensitiveBundleID(lower) { return false }
        if clipboardFallbackExcludedBundleIDs.contains(lower) { return false }
        return true
    }

    public static func isTextElementRole(_ role: String?) -> Bool {
        guard let role else { return false }
        return textElementRoles.contains(role)
    }

    /// 能否向前台应用合成 `⌘C` / `⌘V`。合成按键只给字母键带上 ⌘ 标记、不真正按下 ⌘ 键，远程桌面、虚拟机与串流客户端
    /// 按物理修饰键转发，远端会收到裸字符 `c` / `v`（#27）。这些客户端显示的是远端画面的像素，本地没有文字元素，
    /// 所以只在目标是文字元素、或是已知终端 / 编辑器（GPU 终端不一定暴露文字元素）时才发，不依赖远程软件名单
    public static func allowsSyntheticCommandKey(bundleID: String?, targetRole: String?) -> Bool {
        if ClipboardTerminalAdapter.isTerminalBundleID(bundleID) || ClipboardTerminalAdapter.isEditorBundleID(bundleID) { return true }
        return isTextElementRole(targetRole)
    }

    /// 菜单项置灰说明没有选区或此处不能粘贴，直接放弃；能点菜单就先点菜单，不发按键；找不到菜单项时，只有允许合成按键才发
    public static func clipboardCommandPlan(menu: MenuCommandAvailability, allowsKeystroke: Bool) -> ClipboardCommandPlan {
        switch menu {
        case .disabled:    return .skip
        case .enabled:     return allowsKeystroke ? .menuPressThenKey : .menuPress
        case .unavailable: return allowsKeystroke ? .keyOnly : .skip
        }
    }

    /// 判定拖选期间前台窗口是否发生了移动或缩放（用于过滤拖标题栏 / 调窗边 / 拉分栏）
    public static func didWindowGeometryChange(before: CGRect?, after: CGRect?) -> Bool {
        guard let a = before, let b = after else { return false }
        return abs(a.minX - b.minX) > 2 || abs(a.minY - b.minY) > 2
            || abs(a.width - b.width) > 2 || abs(a.height - b.height) > 2
    }

    /// 判定一次左键抬起手势是否值得嗅探选区（拖选 ≥ 6pt 且时长合理，或双击/三击选词选段，且未按修饰键）
    public static func shouldInspect(
        dragDistance: CGFloat,
        durationSeconds: TimeInterval,
        clickCount: Int,
        hasDisqualifyingModifiers: Bool
    ) -> Bool {
        guard !hasDisqualifyingModifiers else { return false }
        if clickCount == 2 || clickCount == 3 {
            return durationSeconds >= 0 && durationSeconds <= 1.2
        }
        return dragDistance >= 6.0 && durationSeconds >= 0.03 && durationSeconds <= 20.0
    }

    /// AX 的普通文本选区以 UTF-16 计数，过期、越界或落在代理对中间的范围都应忽略。
    public static func selectedSubstring(in text: String, range: NSRange) -> String? {
        let value = text as NSString
        guard range.location >= 0, range.length > 0, range.location <= value.length,
              range.length <= value.length - range.location,
              !CFStringIsSurrogateLowCharacter(value.character(at: range.location)),
              !CFStringIsSurrogateHighCharacter(value.character(at: NSMaxRange(range) - 1)) else { return nil }
        return value.substring(with: range)
    }

    /// 过滤不值得弹出译标的选区（纯空白、纯数字/符号、超过 16000 字的大段文本）
    public static func isValidBubbleSelection(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, trimmed.count <= 16_000 else { return false }
        for sc in trimmed.unicodeScalars {
            if CharacterSet.letters.contains(sc) { return true }
        }
        return false
    }
}

/// 划词悬浮译标贴边坐标计算（AppKit 左下角坐标系，默认落在鼠标右上方避免遮挡下一行，贴顶时自动翻到下方）
public enum SelectionBubblePlacement {
    public static func frame(
        near cursor: CGPoint,
        screenVisibleFrame vf: CGRect,
        bubbleSize: CGSize = CGSize(width: 24, height: 24),
        margin: CGFloat = 8
    ) -> CGRect {
        let offsetX: CGFloat = 8
        let offsetYAbove: CGFloat = 6
        let offsetYBelow: CGFloat = 8
        var x = cursor.x + offsetX
        var y = cursor.y + offsetYAbove
        if y + bubbleSize.height > vf.maxY - margin {
            y = cursor.y - offsetYBelow - bubbleSize.height
        }
        if x + bubbleSize.width > vf.maxX - margin {
            x = cursor.x - offsetX - bubbleSize.width
        }
        x = min(max(vf.minX + margin, x), max(vf.minX + margin, vf.maxX - margin - bubbleSize.width))
        y = min(max(vf.minY + margin, y), max(vf.minY + margin, vf.maxY - margin - bubbleSize.height))
        return CGRect(x: round(x), y: round(y), width: bubbleSize.width, height: bubbleSize.height)
    }
}

/// 可用于语音择优的本机系统音色摘要（供 `SpeechVoiceSelector` 纯逻辑单测与筛选）
public struct SpeechVoiceCandidate: Equatable, Sendable {
    public let identifier: String
    public let language: String
    public let quality: Int
    public let isNovelty: Bool
    public let isPersonal: Bool

    public init(identifier: String, language: String, quality: Int, isNovelty: Bool = false, isPersonal: Bool = false) {
        self.identifier = identifier
        self.language = language
        self.quality = quality
        self.isNovelty = isNovelty
        self.isPersonal = isPersonal
    }
}

/// 系统原生朗读音色择优：优先跟随 macOS「辅助功能 › 朗读内容」用户自选音色，其次自动选本机最高质量 Siri / 神经网络 / 增强音色
public enum SpeechVoiceSelector {
    static func normalizeLang(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
    }

    static func primaryLang(_ raw: String) -> String {
        let norm = normalizeLang(raw)
        return norm.split(separator: "-").first.map(String.init) ?? norm
    }

    /// 针对目标 BCP-47 语种生成按精确度降序的偏好查询键（兼容 macOS `zh-Hans` / `zh-CN` / `en` 等多种写法）
    static func preferenceLookupKeys(for language: String) -> [String] {
        let norm = normalizeLang(language)
        guard !norm.isEmpty else { return [] }
        switch norm {
        case "zh-cn", "zh-sg", "zh-hans":
            return ["zh-cn", "zh-hans", "zh"]
        case "zh-tw", "zh-hant":
            return ["zh-tw", "zh-hant"]
        case "zh-hk", "zh-mo", "yue", "yue-hk":
            return ["zh-hk", "yue", "yue-hk", "zh-hant"]
        default:
            let primary = primaryLang(norm)
            return primary == norm ? [norm] : [norm, primary]
        }
    }

    /// 解析 `com.apple.Accessibility` 的 `SpokenContentDefaultVoiceSelectionsByLanguage`（交替数组或字典格式）
    public static func preferredVoiceIdentifier(for language: String, from rawPreference: Any?) -> String? {
        guard let rawPreference else { return nil }
        var byLang: [String: String] = [:]
        func extractID(_ value: Any) -> String? {
            if let s = value as? String {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : t
            }
            if let dict = value as? [String: Any] {
                for key in ["voiceId", "voiceIdentifier", "identifier"] {
                    if let s = dict[key] as? String {
                        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { return t }
                    }
                }
            }
            return nil
        }

        if let arr = rawPreference as? [Any] {
            var i = 0
            while i + 1 < arr.count {
                if let langKey = arr[i] as? String, let vid = extractID(arr[i + 1]) {
                    byLang[normalizeLang(langKey)] = vid
                }
                i += 2
            }
        } else if let dict = rawPreference as? [String: Any] {
            for (langKey, val) in dict {
                if let vid = extractID(val) {
                    byLang[normalizeLang(langKey)] = vid
                }
            }
        }

        for key in preferenceLookupKeys(for: language) {
            if let hit = byLang[key] { return hit }
        }
        return nil
    }

    /// 校验候选音色是否与目标语种的主语言兼容（允许 `en-GB` 用于 `en-US`，拒绝用中文音色读英文）
    public static func isLanguageCompatible(_ voiceLang: String, for targetLang: String) -> Bool {
        let vp = primaryLang(voiceLang), tp = primaryLang(targetLang)
        if vp == tp { return true }
        return (vp == "yue" && tp == "zh") || (vp == "zh" && tp == "yue")
    }

    /// 从本机已安装音色中为目标语种挑选最自然、最高质量的音色标识（排除新奇/个人/老式 Eloquence 与 MacinTalk 音色）
    public static func bestVoiceIdentifier(
        for language: String,
        candidates: [SpeechVoiceCandidate],
        preferredID: String? = nil
    ) -> String? {
        let target = normalizeLang(language)
        if let pref = preferredID?.trimmingCharacters(in: .whitespacesAndNewlines), !pref.isEmpty,
           let matched = candidates.first(where: { $0.identifier == pref && isLanguageCompatible($0.language, for: target) }) {
            return matched.identifier
        }

        var best: SpeechVoiceCandidate?
        var bestScore = Int.min
        for pass in 0...1 {
            for c in candidates where !c.isNovelty && !c.isPersonal {
                let id = c.identifier.lowercased()
                if id.hasPrefix("com.apple.eloquence.") || id.hasPrefix("com.apple.speech.synthesis.voice.") { continue }
                let match = (pass == 0) ? (normalizeLang(c.language) == target) : isLanguageCompatible(c.language, for: target)
                guard match else { continue }
                var sc = c.quality * 100
                if id.contains("siri.natural") || id.contains("siri.neural")
                    || id.contains("gryphon-neural") || id.contains(".siri.") { sc += 60 }
                if id.contains(".premium") || id.hasSuffix("_premium") { sc += 40 }
                else if id.contains(".enhanced") || id.hasSuffix("_enhanced") { sc += 20 }
                if id.contains(".super-compact") { sc -= 10 }
                if sc > bestScore { best = c; bestScore = sc }
            }
            if let hit = best { return hit.identifier }
        }
        return nil
    }
}
