import CoreGraphics
import Foundation

/// 单条离线 OCR 识别文本块（`box` 为 Vision 归一化左下角坐标系 `0..1`）
public struct OCRLineObservation: Equatable, Sendable {
    public let box: CGRect
    public let text: String

    public init(box: CGRect, text: String) {
        self.box = box
        self.text = text
    }
}

/// OCR 文本排版输出模式
public enum OCRLayoutMode: String, CaseIterable, Codable, Sendable {
    case preserveLines   // 保持原行与代码缩进（适合代码、表格、终端日志、短标签）
    case mergeParagraphs // 智能合并换行与多栏重排（适合中英文长段落、PDF/网页正文）
}

/// 纯算法 OCR 阅读顺序重排、双栏识别、代码缩进保留与中英文智能段落合并器（零外部依赖）
public enum OCRTextFormatter {
    /// 清理零宽不可见脏字符与多余首尾空白
    public static func sanitizeLine(_ raw: String) -> String {
        let filtered = String(raw.unicodeScalars.filter {
            let v = $0.value
            return !((v >= 0x200B && v <= 0x200D) || v == 0xFEFF)
        })
        return filtered.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 将乱序识别块按垂直重叠度聚类为视觉行，并按从上到下、同行从左到右排列
    public static func groupIntoVisualRows(_ items: [OCRLineObservation]) -> [[OCRLineObservation]] {
        groupCleanedRows(clean(items))
    }

    private static func clean(_ items: [OCRLineObservation]) -> [OCRLineObservation] {
        items.compactMap { item in
            let text = sanitizeLine(item.text)
            return text.isEmpty ? nil : OCRLineObservation(box: item.box, text: text)
        }
    }

    private static func groupCleanedRows(_ cleaned: [OCRLineObservation]) -> [[OCRLineObservation]] {
        // 容差只用于下方的行聚类。排序时用容差判等会破坏传递性，使同一批识别框因输入顺序不同而分成不同的行。
        let byTop = cleaned.compactSorted { a, b in
            a.box.midY == b.box.midY ? a.box.minX < b.box.minX : a.box.midY > b.box.midY
        }

        struct RowBucket {
            var items: [OCRLineObservation]
            var minY: CGFloat
            var maxY: CGFloat
            var midY: CGFloat { (minY + maxY) * 0.5 }
            var height: CGFloat { max(0.004, maxY - minY) }
        }

        var buckets: [RowBucket] = []
        for item in byTop {
            var bestIdx: Int?
            var bestScore: CGFloat = 0
            // 向后回看最近 3 行，防止多栏或轻微倾斜导致同行被拆散
            let startIdx = max(0, buckets.count - 3)
            for idx in startIdx..<buckets.count {
                let b = buckets[idx]
                let overlap = min(b.maxY, item.box.maxY) - max(b.minY, item.box.minY)
                let minH = max(0.004, min(b.height, item.box.height))
                let overlapRatio = overlap / minH
                let centerDelta = abs(b.midY - item.box.midY)
                if overlapRatio >= 0.42 || centerDelta <= minH * 0.40 {
                    let score = overlapRatio - centerDelta
                    if bestIdx == nil || score > bestScore {
                        bestIdx = idx
                        bestScore = score
                    }
                }
            }

            if let idx = bestIdx {
                buckets[idx].items.append(item)
                buckets[idx].minY = min(buckets[idx].minY, item.box.minY)
                buckets[idx].maxY = max(buckets[idx].maxY, item.box.maxY)
            } else {
                buckets.append(RowBucket(items: [item], minY: item.box.minY, maxY: item.box.maxY))
            }
        }

        buckets.compactSort { $0.midY > $1.midY }
        return buckets.map { b in b.items.compactSorted { $0.box.minX < $1.box.minX } }
    }

    public static func format(_ items: [OCRLineObservation], mode: OCRLayoutMode) -> String {
        let cleaned = clean(items)
        // 双栏版式检测：在智能合段模式下先左栏再右栏，彻底解决双栏论文/文档混行串读
        if mode == .mergeParagraphs, let split = detectTwoColumnSplit(cleaned) {
            let leftStr = formatSingleRegion(split.left, mode: mode)
            let rightStr = formatSingleRegion(split.right, mode: mode)
            return [leftStr, rightStr].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        return formatSingleRegion(cleaned, mode: mode)
    }

    private static func formatSingleRegion(_ items: [OCRLineObservation], mode: OCRLayoutMode) -> String {
        let rows = groupCleanedRows(items)
        guard !rows.isEmpty else { return "" }

        struct MergedRow {
            let minX: CGFloat
            let maxX: CGFloat
            let minY: CGFloat
            let maxY: CGFloat
            let text: String
            var height: CGFloat { max(0.005, maxY - minY) }
        }

        let visualRows: [MergedRow] = rows.map { segs in
            var lineText = ""
            for (idx, seg) in segs.enumerated() {
                if idx == 0 {
                    lineText = seg.text
                } else {
                    let gapX = seg.box.minX - segs[idx - 1].box.maxX
                    let sep = gapX > seg.box.height * 1.45 ? "    " : smartInlineJoiner(left: lineText, right: seg.text)
                    lineText += sep + seg.text
                }
            }
            let minX = segs.map(\.box.minX).min() ?? 0
            let maxX = segs.map(\.box.maxX).max() ?? 1
            let minY = segs.map(\.box.minY).min() ?? 0
            let maxY = segs.map(\.box.maxY).max() ?? 0
            return MergedRow(minX: minX, maxX: maxX, minY: minY, maxY: maxY, text: lineText)
        }

        if mode == .preserveLines {
            return formatPreservedLinesWithIndentation(visualRows.map { ($0.minX, $0.height, $0.text) })
        }

        let rightEdgeRef = visualRows.map(\.maxX).max() ?? 1.0
        let leftEdgeRef = visualRows.map(\.minX).min() ?? 0.0
        let spanW = max(0.1, rightEdgeRef - leftEdgeRef)

        var paragraphs: [String] = [visualRows[0].text]
        for i in 1..<visualRows.count {
            let prev = visualRows[i - 1]
            let curr = visualRows[i]
            let verticalGap = prev.minY - curr.maxY
            let avgH = (prev.height + curr.height) * 0.5

            let largeVerticalGap = verticalGap > avgH * 0.85
            let prevShortTail = (rightEdgeRef - prev.maxX) > spanW * 0.22
            let indented = (curr.minX - leftEdgeRef) > spanW * 0.06

            if largeVerticalGap || isListOrHeadingPrefix(curr.text) || (prevShortTail && (indented || endsWithSentenceStop(prev.text))) {
                paragraphs.append(curr.text)
            } else {
                appendJoinedLine(curr.text, to: &paragraphs[paragraphs.count - 1])
            }
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// 保持原行时按左边界偏移量还原代码/列表层级缩进（小偏差归零，明显阶梯缩进补齐空格）
    private static func formatPreservedLinesWithIndentation(_ rows: [(minX: CGFloat, height: CGFloat, text: String)]) -> String {
        guard rows.count >= 2 else { return rows.first?.text ?? "" }
        let sortedH = rows.map(\.height).compactSorted()
        let medH = max(0.008, sortedH[sortedH.count / 2])
        let baseLeft = rows.map(\.minX).min() ?? 0
        let charUnit = medH * 0.52

        // 仅当存在明显阶梯缩进且不是普通居中排版时才补空格
        let indentedCount = rows.filter { ($0.minX - baseLeft) > charUnit * 1.6 }.count
        guard indentedCount > 0, indentedCount < rows.count else {
            return rows.map(\.text).joined(separator: "\n")
        }

        return rows.map { r in
            let delta = r.minX - baseLeft
            guard delta > charUnit * 1.35 else { return r.text }
            let spaces = min(24, max(2, Int((delta / charUnit).rounded())))
            return String(repeating: " ", count: spaces) + r.text
        }.joined(separator: "\n")
    }

    /// 检测是否存在清晰双栏中缝（左右各至少 3 个文本块，且几乎无横跨中缝的宽行）
    private static func detectTwoColumnSplit(_ items: [OCRLineObservation]) -> (left: [OCRLineObservation], right: [OCRLineObservation])? {
        guard items.count >= 6 else { return nil }
        for probe in stride(from: CGFloat(0.38), through: 0.62, by: 0.04) {
            let gutterMin = probe - 0.018
            let gutterMax = probe + 0.018
            // 横跨栏缝的块会漏排，完全落在缝内的窄字会被左右各收一次。两种情况都改试下一条缝。
            guard items.allSatisfy({ ($0.box.maxX <= gutterMax) != ($0.box.minX >= gutterMin) }) else { continue }
            let left = items.filter { $0.box.maxX <= gutterMax }
            let right = items.filter { $0.box.minX >= gutterMin }
            guard left.count >= 3, right.count >= 3 else { continue }
            let leftTop = left.map(\.box.maxY).max() ?? 0
            let leftBot = left.map(\.box.minY).min() ?? 1
            let rightTop = right.map(\.box.maxY).max() ?? 0
            let rightBot = right.map(\.box.minY).min() ?? 1
            let vertOverlap = min(leftTop, rightTop) - max(leftBot, rightBot)
            if vertOverlap > 0.18 {
                return (left, right)
            }
        }
        return nil
    }

    /// 对纯文本多行识别结果（如 VisionKit transcript）执行中英文智能合段
    public static func mergeTranscriptLines(_ transcript: String) -> String {
        // CRLF 是一个换行。清洗和测宽只做一次，空行仍作为段落边界。
        let lines = transcript.splitLines(omittingEmpty: false).map { sanitizeLine(String($0)) }
        let widths = lines.map(visualWidth)
        let maxVisLen = max(12, widths.max() ?? 0)
        var paragraphs: [String] = []
        var previousWidth = 0
        for (line, width) in zip(lines, widths) {
            defer { previousWidth = width }
            guard !line.isEmpty else { continue }
            let afterShortSentence = previousWidth * 100 < maxVisLen * 80 && endsWithSentenceStop(paragraphs.last ?? "")
            if previousWidth == 0 || isListOrHeadingPrefix(line) || afterShortSentence {
                paragraphs.append(line)
            } else {
                appendJoinedLine(line, to: &paragraphs[paragraphs.count - 1])
            }
        }
        return paragraphs.joined(separator: "\n\n")
    }

    /// 原位翻译、视觉行和纯文本共用断词规则。原地追加，避免每行都复制此前的整段。
    fileprivate static func appendJoinedLine(_ line: String, to text: inout String) {
        if text.hasSuffix("-") && !text.hasSuffix("--"),
           let first = line.unicodeScalars.first, CharacterSet.lowercaseLetters.contains(first) {
            text.removeLast()
        } else {
            text += smartInlineJoiner(left: text, right: line)
        }
        text += line
    }

    private static func visualWidth(_ s: String) -> Int {
        s.unicodeScalars.reduce(0) { $0 + (isCJKOrFullwidth($1) ? 2 : 1) }
    }

    /// 中日韩字符及括号/斜杠/尾标点处无缝拼接，拉丁词与数字之间自动补单个空格
    public static func smartInlineJoiner(left: String, right: String) -> String {
        guard let lScalar = left.unicodeScalars.last,
              let rScalar = right.unicodeScalars.first else { return "" }
        if isCJKOrFullwidth(lScalar) || isCJKOrFullwidth(rScalar) { return "" }
        let noSpaceAfter = "([{/\\@#“‘"
        let noSpaceBefore = ")]},.;:!?%”’"
        if let lc = left.last, noSpaceAfter.contains(lc) { return "" }
        if let rc = right.first, noSpaceBefore.contains(rc) { return "" }
        return " "
    }

    private static func isCJKOrFullwidth(_ s: UnicodeScalar) -> Bool {
        let v = s.value
        return (0x2E80...0x9FFF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x3000...0x303F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
    }

    private static func endsWithSentenceStop(_ s: String) -> Bool {
        guard let last = s.last else { return false }
        return "。！？；：.!?;:".contains(last)
    }

    private static func isListOrHeadingPrefix(_ s: String) -> Bool {
        let prefixes = ["- ", "* ", "• ", "· ", "# ", "## ", "1.", "2.", "3.", "4.", "①", "②", "③"]
        return prefixes.contains(where: { s.hasPrefix($0) })
    }
}

// MARK: - OCR 段落智能重组与合并

/// 聚合后的原位翻译段落块（`box` 为 Vision 归一化左下角坐标系 `0..1`）
public struct OCRParagraphBlock: Equatable, Sendable {
    public let box: CGRect
    public let text: String
    public let lineCount: Int
    public let avgLineHeight: CGFloat

    public init(box: CGRect, text: String, lineCount: Int, avgLineHeight: CGFloat) {
        self.box = box
        self.text = text
        self.lineCount = lineCount
        self.avgLineHeight = avgLineHeight
    }
}

/// 纯算法段落聚类器：将垂直紧邻、同栏左对齐且字号相近的视觉行合并为自然段落，
/// 同时把同行大间距（按钮/表格多列）切分为独立单元，大幅提升原位翻译上下文连贯性与排版美观度。
public enum OCRParagraphGrouper {
    public static func group(_ observations: [OCRLineObservation]) -> [OCRParagraphBlock] {
        let visualRows = OCRTextFormatter.groupIntoVisualRows(observations)
        guard !visualRows.isEmpty else { return [] }

        // 1) 同行大间距（如表格列、左右导航按钮）拆分为独立行段，同行普通词距正常合并
        struct SegLine {
            let box: CGRect
            let text: String
        }
        var lines: [SegLine] = []
        for row in visualRows {
            var curBox: CGRect?
            var curText = ""
            for obs in row {
                let t = obs.text
                if let prev = curBox {
                    let gapX = obs.box.minX - prev.maxX
                    let refH = max(0.008, min(prev.height, obs.box.height))
                    if gapX > max(0.06, refH * 2.4) {
                        lines.append(SegLine(box: prev, text: curText))
                        curBox = obs.box
                        curText = t
                    } else {
                        curBox = prev.union(obs.box)
                        curText += OCRTextFormatter.smartInlineJoiner(left: curText, right: t) + t
                    }
                } else {
                    curBox = obs.box
                    curText = t
                }
            }
            if let b = curBox, !curText.isEmpty {
                lines.append(SegLine(box: b, text: curText))
            }
        }
        guard !lines.isEmpty else { return [] }

        // 2) 自顶向下合并属于同一自然段的连续行（支持多栏独立成段）
        struct Builder {
            var box: CGRect
            var text: String
            var lineCount: Int
            var heightSum: CGFloat
            var lastBox: CGRect
            var avgH: CGFloat { heightSum / CGFloat(max(1, lineCount)) }
        }
        var blocks: [Builder] = []
        for line in lines {
            var matchIdx: Int?
            for idx in stride(from: blocks.count - 1, through: max(0, blocks.count - 6), by: -1) {
                let b = blocks[idx]
                let avgH = (b.avgH + line.box.height) * 0.5
                let vGap = b.lastBox.minY - line.box.maxY
                guard vGap >= -avgH * 0.25 && vGap <= avgH * 0.85 else { continue }

                let hRatio = max(b.avgH, line.box.height) / max(0.002, min(b.avgH, line.box.height))
                guard hRatio <= 1.38 else { continue }

                // 水平区间重叠且左边界基本对齐（同时校验首行与上一行，防止跨栏或不同缩进层级误合）
                let hOverlap = min(b.box.maxX, line.box.maxX) - max(b.box.minX, line.box.minX)
                guard hOverlap > min(b.box.width, line.box.width) * 0.32 else { continue }
                // 阈值沿用 0.045 / 2.2 倍行高：中文段首空两格时第二行比首行左移约两个字宽，收得更紧会把首行切成单独一段
                let maxLeftDrift = max(0.045, avgH * 2.2)
                guard abs(b.box.minX - line.box.minX) <= maxLeftDrift,
                      abs(b.lastBox.minX - line.box.minX) <= maxLeftDrift else { continue }

                // 列表/编号/标题前缀或上行短尾句号换段
                if isListPrefix(line.text) { continue }
                if b.lastBox.width < b.box.width * 0.72 && endsWithStop(b.text) { continue }

                // 合并后包围盒不得跨越并覆盖已存在的其他独立段落块
                let candidateBox = b.box.union(line.box)
                let overlapsOther = blocks.indices.contains { j in
                    guard j != idx else { return false }
                    let inter = candidateBox.intersection(blocks[j].box)
                    return !inter.isNull && inter.width > 0.002 && inter.height > 0.002
                }
                if overlapsOther { continue }

                matchIdx = idx
                break
            }

            if let idx = matchIdx {
                OCRTextFormatter.appendJoinedLine(line.text, to: &blocks[idx].text)
                blocks[idx].box = blocks[idx].box.union(line.box)
                blocks[idx].lastBox = line.box
                blocks[idx].lineCount += 1
                blocks[idx].heightSum += line.box.height
            } else {
                blocks.append(Builder(
                    box: line.box, text: line.text, lineCount: 1,
                    heightSum: line.box.height, lastBox: line.box
                ))
            }
        }

        return blocks.map {
            OCRParagraphBlock(box: $0.box, text: $0.text, lineCount: $0.lineCount, avgLineHeight: $0.avgH)
        }
    }

    private static func endsWithStop(_ s: String) -> Bool {
        guard let last = s.last else { return false }
        return "。！？.!?;；".contains(last)
    }

    private static func isListPrefix(_ s: String) -> Bool {
        let prefixes = ["- ", "* ", "> ", "•", "·", "◦", "▪", "▸", "‣", "✓", "✗", "# ", "## ", "### ", "①", "②", "③", "④", "⑤"]
        if prefixes.contains(where: { s.hasPrefix($0) }) { return true }
        // 识别所有编号列表项（如 `1.` / `4.` / `12)` / `3、`）及 `#31` 类工单/条目头
        var i = s.startIndex
        if i < s.endIndex, s[i] == "#" {
            let next = s.index(after: i)
            if next < s.endIndex, s[next].isASCII, s[next].isNumber { return true }
        }
        var digits = 0
        while i < s.endIndex, digits < 3, s[i].isASCII, s[i].isNumber {
            digits += 1
            i = s.index(after: i)
        }
        if digits > 0, i < s.endIndex, ".、)）".contains(s[i]) { return true }
        return false
    }
}

// MARK: - OCR 表格重建与 Markdown/TSV 导出

/// OCR 表格结构还原结果（支持 Markdown 表格与 Excel/Numbers 通用 TSV）
public struct OCRTableResult: Equatable, Sendable {
    public let rows: [[String]]
    public let columnCount: Int
    public let markdown: String
    public let tsv: String

    public init(rows: [[String]], columnCount: Int, markdown: String, tsv: String) {
        self.rows = rows
        self.columnCount = columnCount
        self.markdown = markdown
        self.tsv = tsv
    }
}

/// 纯算法 OCR 表格探测器：基于边界框列槽聚类将多列文本块还原为 Markdown / TSV 表格
public enum OCRTableFormatter {
    public static func extractTable(from observations: [OCRLineObservation], imageSize: CGSize = CGSize(width: 1000, height: 1000)) -> OCRTableResult? {
        guard let layout = OCRTableLayout(observations: observations, imageSize: imageSize) else { return nil }
        let rows = layout.rows
        return OCRTableResult(rows: rows, columnCount: rows[0].count, markdown: buildMarkdown(rows: rows), tsv: buildTSV(rows: rows))
    }

    private static func buildMarkdown(rows: [[String]]) -> String {
        guard let header = rows.first else { return "" }
        func escapeCell(_ s: String) -> String {
            s.replacingOccurrences(of: "|", with: "\\|")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
        }
        var lines: [String] = []
        lines.append("| " + header.map(escapeCell).joined(separator: " | ") + " |")
        lines.append("| " + header.map { _ in "---" }.joined(separator: " | ") + " |")
        for row in rows.dropFirst() {
            lines.append("| " + row.map(escapeCell).joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    private static func buildTSV(rows: [[String]]) -> String {
        rows.map { row in
            row.map {
                $0.replacingOccurrences(of: "\t", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespaces)
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }
}

// MARK: - 敏感隐私字段离线探测

/// 离线敏感隐私文本类型（供一键智能打码精确识别子串范围）
public enum SensitiveMatchKind: String, Equatable, Sendable {
    case apiKey
    case email
    case phone
    case idCard
    case ipv4
    case bankCard
}

public struct SensitiveTextMatch: Equatable, Sendable {
    public let kind: SensitiveMatchKind
    public let range: Range<String.Index>
    public let matchedText: String

    public init(kind: SensitiveMatchKind, range: Range<String.Index>, matchedText: String) {
        self.kind = kind
        self.range = range
        self.matchedText = matchedText
    }
}

/// 纯 Swift 离线隐私敏感字段规则探测器（零外部依赖）：
/// 识别 API Key / JWT / 邮箱 / 手机号 / 18 位身份证 / IPv4 / 银行卡号，并合并重叠子串范围供 Vision 精确定位局部选框。
public enum SensitiveTextDetector {
    private struct Rule {
        let kind: SensitiveMatchKind
        let regex: NSRegularExpression
    }

    private static let rules: [Rule] = {
        let specs: [(SensitiveMatchKind, String)] = [
            // API Key / Secret Token / JWT
            (.apiKey, #"(?i)\b(?:sk-(?:proj-|ant-|live-|test-)?[A-Za-z0-9_-]{14,}|gh[pousr]_[A-Za-z0-9]{18,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{28,}|xox[baprs]-[0-9A-Za-z-]{10,}|Bearer\s+[A-Za-z0-9._-]{16,}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,})"#),
            // 电子邮箱（识字偶尔在 @ 两侧多出空格，或认成全角 ＠）
            // 用户名内部的任一起点都只能到达同一个 @，失败后无需逐字符重试。
            // \G 保留上一匹配末尾这个合法起点，防止两个邮箱粘连时漏掉第二个。
            (.email, #"(?:\G|(?<![A-Za-z0-9._%+-]))([A-Za-z0-9._%+-]+)\s?[@＠]\s?[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}"#),
            // @ 被认成 0 / O / Q / © / ® 的常见邮箱：只认后面跟着常见邮箱域名的，网址不会被误判
            (.email, #"(?<![A-Za-z0-9._%+-])([A-Za-z0-9._%+-]{2,}?)\s?[0OQ©®]\s?(?i:gmail|googlemail|outlook|hotmail|yahoo|icloud|qq|foxmail|163|126|yeah|sina|sohu|aliyun|protonmail|proton)\s?\.\s?(?i:com|cn|net|me)(?:\.cn)?\b"#),
            // 18 位中国大陆居民身份证号
            (.idCard, #"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?!\d)"#),
            // 16~19 位银行卡号（支持 4 位空格/连字符分隔）
            (.bankCard, #"(?<!\d)(?:\d{4}[\s-]?){3}\d{4,7}(?!\d)"#),
            // 11 位中国大陆手机号（支持 3-4-4 空格或连字符分隔）
            (.phone, #"(?<!\d)(?:\+?86[\s-]?)?1[3-9]\d[\s-]?\d{4}[\s-]?\d{4}(?!\d)"#),
            // IPv4 地址（排除本地环回 127.0.0.1 与 0.0.0.0）
            (.ipv4, #"(?<![\d.])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?![\d.])"#)
        ]
        return specs.compactMap { kind, pattern in
            (try? NSRegularExpression(pattern: pattern)).map { Rule(kind: kind, regex: $0) }
        }
    }()

    /// 在单行文本中扫描全部敏感子串（自动去重与合并重叠区间，按从左到右排序）
    public static func detect(in text: String) -> [SensitiveTextMatch] {
        guard text.count >= 6 else { return [] }
        let nsRange = NSRange(text.startIndex..<text.endIndex, in: text)
        var rawMatches: [SensitiveTextMatch] = []

        for rule in rules {
            for hit in rule.regex.matches(in: text, options: [], range: nsRange) {
                guard let swiftRange = Range(hit.range, in: text) else { continue }
                let sub = String(text[swiftRange])
                if rule.kind == .ipv4, (sub == "127.0.0.1" || sub == "0.0.0.0") { continue }
                if rule.kind == .bankCard {
                    let digits = sub.filter(\.isNumber)
                    if digits.count < 16 || digits.count > 19 { continue }
                }
                rawMatches.append(SensitiveTextMatch(kind: rule.kind, range: swiftRange, matchedText: sub))
            }
        }
        guard !rawMatches.isEmpty else { return [] }
        rawMatches.compactSort { a, b in
            if a.range.lowerBound != b.range.lowerBound { return a.range.lowerBound < b.range.lowerBound }
            return a.range.upperBound > b.range.upperBound
        }

        // 合并重叠区间，优先保留先匹配到的高优先级类型（如 18 位身份证不被误拆成手机号）
        var merged: [SensitiveTextMatch] = []
        for m in rawMatches {
            if let last = merged.last, m.range.lowerBound < last.range.upperBound {
                if m.range.upperBound > last.range.upperBound {
                    let combined = last.range.lowerBound..<m.range.upperBound
                    merged[merged.count - 1] = SensitiveTextMatch(
                        kind: last.kind, range: combined, matchedText: String(text[combined])
                    )
                }
            } else {
                merged.append(m)
            }
        }
        return merged
    }

    /// 邮箱的用户名部分（@ 之前；@ 被认错时取常见域名前去掉那个误认字符的部分）。可用来在别处认出同一个邮箱：
    /// 同一张图里同一个邮箱出现多次时，只要有一处认对，其余被认错的也能一并遮住
    public static func secretCores(of matches: [SensitiveTextMatch]) -> [String] {
        var cores: [String] = []
        for m in matches where m.kind == .email {
            let text = m.matchedText as NSString
            // 两条邮箱规则的第 1 组都是用户名
            for rule in rules where rule.kind == .email {
                guard let hit = rule.regex.firstMatch(in: m.matchedText, range: NSRange(location: 0, length: text.length)),
                      hit.range(at: 1).location != NSNotFound else { continue }
                let core = text.substring(with: hit.range(at: 1))
                // 太短或是 info、support 这类常见词时容易误伤别处的普通文字
                if core.count >= 5, core.rangeOfCharacter(from: .decimalDigits) != nil || core.count >= 8,
                   !cores.contains(where: { $0.caseInsensitiveCompare(core) == .orderedSame }) {
                    cores.append(core)
                }
                break
            }
        }
        return cores
    }

    /// 在一行文字里找出同一个邮箱的其他写法：以用户名开头、后面像邮箱的词（含点号与至少两个字母的后缀），
    /// 或用户名本身单独成词（只认带数字的）。已命中的范围不重复返回
    public static func echoes(of cores: [String], in text: String, excluding hits: [SensitiveTextMatch]) -> [Range<String.Index>] {
        echoMatcher(for: cores)(text, hits)
    }

    /// 同一张图的所有行共用用户名规则，避免每行重新编译。闭包随本次打码释放，不跨截图缓存敏感信息。
    package static func echoMatcher(for cores: [String]) -> (String, [SensitiveTextMatch]) -> [Range<String.Index>] {
        let word = "[A-Za-z0-9._%+@＠©®-]"
        let patterns = cores.compactMap { core in
            let domain = "\(word)*\\.[A-Za-z]{2,}\(word)*"
            let tail = core.rangeOfCharacter(from: .decimalDigits) != nil ? "(?:\(domain))?" : domain
            return try? NSRegularExpression(
                pattern: "(?<!\(word))\(NSRegularExpression.escapedPattern(for: core))\(tail)(?!\(word))", options: .caseInsensitive
            )
        }
        return { text, hits in
            var found: [Range<String.Index>] = []
            for regex in patterns {
                for hit in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                    guard let token = Range(hit.range, in: text),
                          !hits.contains(where: { $0.range.overlaps(token) }), !found.contains(where: { $0.overlaps(token) }) else { continue }
                    found.append(token)
                }
            }
            return found
        }
    }

    /// 合并同一处敏感信息的多个框（多遍识别各给出一个略有出入的框）：重叠超过较小框的四成就并成一个
    public static func mergeBoxes(_ boxes: [CGRect]) -> [CGRect] {
        var merged: [CGRect] = []
        for box in boxes {
            var current = box
            var changed = true
            while changed {
                changed = false
                for (i, other) in merged.enumerated() {
                    let inter = current.intersection(other)
                    let smaller = min(current.width * current.height, other.width * other.height)
                    if !inter.isNull, smaller > 0, inter.width * inter.height >= smaller * 0.4 {
                        current = current.union(other)
                        merged.remove(at: i)
                        changed = true
                        break
                    }
                }
            }
            merged.append(current)
        }
        return merged
    }
}
