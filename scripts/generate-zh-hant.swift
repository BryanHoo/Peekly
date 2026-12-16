#!/usr/bin/env swift
// 生成繁体中文（台湾用语）界面的运行时转换数据：
//   1. 对 en 表的每个键（简体原文）按 scripts/zh-hant-terms.tsv 与 OpenCC s2twp 算出目标译文（只在内存中，规则见用语表开头）；
//   2. 由目标译文反推「简体片段 → 繁体片段」词组规则（键加 `\t` 前缀），与规则表达不了的整条译文合并写入单个
//      Resources/zh-Hant.lproj/Localizable.strings（单文件减少磁盘块与签名开销）：
//      每条规则都等于这个片段单独转换的结果，所以对任何文字都安全：新加的键不重新生成时按 ICU 加这些规则转换，
//      重新生成后新键的台湾用语才齐全；
//   3. 用与 MSnipL10n 相同的算法（整条译文优先，否则从左到右取最长规则片段，其余交给 ICU「Hans-Hant」）
//      转换全部键，与目标译文逐字比对，有任何一条不同即失败。
// 用法：swift scripts/generate-zh-hant.swift（需安装 OpenCC 并确保 opencc 可从 PATH 调用）；重复运行结果逐字节相同。
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("❌ \(message)\n".utf8))
    exit(1)
}

let root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let enURL = root.appendingPathComponent("Resources/en.lproj/Localizable.strings")
let termsURL = root.appendingPathComponent("scripts/zh-hant-terms.tsv")
let outDir = root.appendingPathComponent("Resources/zh-Hant.lproj")

let entryPattern = try! Regex(#"^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$"#)
let escapedBody = try! Regex(#"^(?:[^"\\]|\\.)*$"#)
let placeholder = try! Regex(#"%(?:\d+\$@|@|%)?"#)
let escape = try! Regex(#"\\."#)

func signature(_ text: String, _ pattern: Regex<AnyRegexOutput>) -> [Substring] {
    text.matches(of: pattern).map { text[$0.range] }
}

guard let enText = try? String(contentsOf: enURL, encoding: .utf8) else { fail("读不到 \(enURL.path)") }
var keys: [String] = []
for (i, line) in enText.components(separatedBy: "\n").enumerated() where line.hasPrefix("\"") {
    guard let m = line.wholeMatch(of: entryPattern), let key = m.output[1].substring else {
        fail("en 表第 \(i + 1) 行不是单行条目：\(line)")
    }
    keys.append(String(key))
}

struct Phrase { let from: String, to: String, line: Int; var hits = 0 }
var sources: [Phrase] = [], phrases: [Phrase] = []
var overrides: [String: (value: String, line: Int)] = [:]
guard let termsText = try? String(contentsOf: termsURL, encoding: .utf8) else { fail("读不到 \(termsURL.path)") }
for (i, raw) in termsText.components(separatedBy: "\n").enumerated() where !raw.isEmpty && !raw.hasPrefix("#") {
    let cols = raw.components(separatedBy: "\t")
    guard cols.count == 3, !cols[1].isEmpty else { fail("用语表第 \(i + 1) 行应为「类型<TAB>原文<TAB>替换」：\(raw)") }
    switch cols[0] {
    case "source": sources.append(Phrase(from: cols[1], to: cols[2], line: i + 1))
    case "phrase": phrases.append(Phrase(from: cols[1], to: cols[2], line: i + 1))
    case "entry":
        guard keys.contains(cols[1]) else { fail("用语表第 \(i + 1) 行覆盖的键已不在 en 表：\(cols[1])") }
        guard overrides[cols[1]] == nil else { fail("用语表第 \(i + 1) 行重复覆盖：\(cols[1])") }
        overrides[cols[1]] = (cols[2], i + 1)
    default: fail("用语表第 \(i + 1) 行类型只能是 source、phrase 或 entry：\(raw)")
    }
}

func apply(_ rules: inout [Phrase], to text: String) -> String {
    var text = text
    for r in rules.indices where text.contains(rules[r].from) {
        text = text.replacingOccurrences(of: rules[r].from, with: rules[r].to)
        rules[r].hits += 1
    }
    return text
}

let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
guard let opencc = pathDirs.map({ "\($0)/opencc" }).first(where: FileManager.default.isExecutableFile(atPath:)) else {
    fail("PATH 中找不到 opencc，请先安装 OpenCC")
}

/// 一次调用 OpenCC s2twp 逐行转换（输入是 .strings 转义写法，行内没有换行）
func s2twp(_ lines: [String]) -> [String] {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-zh-hant-\(getpid())")
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let tmpIn = tmp.appendingPathComponent("in.txt"), tmpOut = tmp.appendingPathComponent("out.txt")
    try! (lines.joined(separator: "\n") + "\n").write(to: tmpIn, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: opencc)
    process.arguments = ["-c", "s2twp", "-i", tmpIn.path, "-o", tmpOut.path]
    do { try process.run() } catch { fail("OpenCC 启动失败：\(error)") }
    process.waitUntilExit()
    guard process.terminationStatus == 0, let converted = try? String(contentsOf: tmpOut, encoding: .utf8) else {
        fail("OpenCC 转换失败（退出码 \(process.terminationStatus)）")
    }
    var out = converted.components(separatedBy: "\n")
    if out.last == "" { out.removeLast() }
    guard out.count == lines.count else { fail("OpenCC 输出 \(out.count) 行，输入有 \(lines.count) 行") }
    return out
}

var values = s2twp(keys.map { apply(&sources, to: $0) })

for i in values.indices {
    values[i] = apply(&phrases, to: values[i])
    if let o = overrides[keys[i]] {
        guard o.value != values[i] else { fail("用语表第 \(o.line) 行的整条覆盖与词组替换结果相同，可删掉：\(keys[i])") }
        values[i] = o.value
    }
    let key = keys[i], value = values[i]
    guard value.wholeMatch(of: escapedBody) != nil else { fail("译文含未转义的引号或反斜杠：\(key) → \(value)") }
    guard signature(value, placeholder) == signature(key, placeholder) else { fail("占位符与键不一致：\(key) → \(value)") }
    guard signature(value, escape) == signature(key, escape) else { fail("转义字符与键不一致：\(key) → \(value)") }
    guard value.prefix(while: \.isWhitespace) == key.prefix(while: \.isWhitespace),
          value.reversed().prefix(while: \.isWhitespace).count == key.reversed().prefix(while: \.isWhitespace).count
    else { fail("首尾空格与键不一致：\"\(key)\" → \"\(value)\"") }
    // OpenCC s2twp 把「界面」和「接口」都转成「介面」
    guard value.components(separatedBy: "介面").count <= key.components(separatedBy: "界面").count else { fail("「接口」被转成了「介面」，请加 source 规则：\(key) → \(value)") }
}
if let dead = (sources + phrases).first(where: { $0.hits == 0 }) {
    fail("用语表第 \(dead.line) 行的词组「\(dead.from)」没有命中任何条目，请删掉")
}

// 键与译文按 .strings 语法还原转义（\n、\"、\\），下面的规则与运行时一样作用在还原后的文字上
func parseStrings(_ text: String) -> [String: String]? {
    (try? PropertyListSerialization.propertyList(from: Data(text.utf8), format: nil)) as? [String: String]
}

func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\t", with: "\\t")
}
guard let golden = parseStrings(keys.indices.map { "\"\(keys[$0])\" = \"\(values[$0])\";" }.joined(separator: "\n")),
      let enParsed = parseStrings(enText), Set(golden.keys) == Set(enParsed.keys)
else { fail("目标译文无法解析或键与 en 表不一致") }

// MARK: - 反推词组规则

let hansHant = StringTransform("Hans-Hant")
func icu(_ text: String) -> String { text.isEmpty ? text : text.applyingTransform(hansHant, reverse: false) ?? text }

/// 一个键与目标译文的逐字对齐（取 ICU 转换结果与目标译文的最长公共子序列）：
/// start[p] 是原文第 p 个字在译文中的起点（插入的字归右边的字，start[n] = 译文字数）；
/// wrong[p] 表示第 p 个字对应的译文不是它的 ICU 转换结果
struct Alignment {
    let source: [Character], target: [Character], start: [Int], wrong: [Bool]
    func span(_ s: Int, _ e: Int) -> String { String(target[start[s]..<start[e]]) }
}

func align(_ key: String, _ goal: String) -> Alignment {
    let source = Array(key), converted = Array(icu(key)), target = Array(goal)
    guard converted.count == source.count else { fail("ICU 改变了键的字数，无法逐字对齐：\(key)") }
    let n = source.count, m = target.count
    var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
    for i in stride(from: n - 1, through: 0, by: -1) {
        for j in stride(from: m - 1, through: 0, by: -1) {
            lcs[i][j] = converted[i] == target[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
        }
    }
    var start = Array(repeating: -1, count: n + 1), i = 0, j = 0
    start[0] = 0
    while i < n || j < m {
        if i < n, j < m, converted[i] == target[j] { i += 1; j += 1 }
        else if j < m, i == n || lcs[i][j + 1] >= lcs[i + 1][j] { j += 1 }
        else { i += 1 }
        if start[i] < 0 { start[i] = j }
    }
    start[n] = m
    let wrong = (0..<n).map { Array(target[start[$0]..<start[$0 + 1]]) != [converted[$0]] }
    return Alignment(source: source, target: target, start: start, wrong: wrong)
}

let sortedKeys = golden.keys.sorted()
let alignments = sortedKeys.map { align($0, golden[$0]!) }
var keysWithChar: [Character: [Int]] = [:]
for (n, a) in alignments.enumerated() {
    for c in Set(a.source) { keysWithChar[c, default: []].append(n) }
}

/// 候选规则片段（含 ICU 转错的字、至多 16 字）单独走一遍目标译文管线（source 规则 → OpenCC → phrase 规则）得到的参考译文。
/// 规则只取参考译文：只在原键里成立的对齐碎片（「中文」→「取文」、「别」→ 空）套到新文案上会删字或换错词
let maxRuleLength = 16
var fragmentSet = Set<String>()
for a in alignments {
    for s in a.source.indices {
        for e in s + 1...min(a.source.count, s + maxRuleLength) where a.wrong[s..<e].contains(true) {
            fragmentSet.insert(String(a.source[s..<e]))
        }
    }
}
let fragments = fragmentSet.sorted()
var (fragmentSources, fragmentPhrases) = (sources, phrases)  // 片段不计入用语表的命中次数
let fragmentValues = s2twp(fragments.map { apply(&fragmentSources, to: escaped($0)) }).map { apply(&fragmentPhrases, to: $0) }
guard let reference = parseStrings(zip(fragments, fragmentValues).map { "\"\(escaped($0))\" = \"\($1)\";" }.joined(separator: "\n")) else {
    fail("候选片段的参考译文无法解析")
}

/// 片段在原文中从左到右、互不重叠的出现位置
func occurrences(of needle: [Character], in hay: [Character]) -> [Int] {
    var found: [Int] = [], s = 0
    while s + needle.count <= hay.count {
        if hay[s..<s + needle.count].elementsEqual(needle) { found.append(s); s += needle.count } else { s += 1 }
    }
    return found
}

/// 片段在全部键中出现时，对应译文恰好是 to 的次数与不是的次数
var scores: [String: (hit: Int, miss: Int)] = [:]
func score(_ from: [Character], _ to: String) -> (hit: Int, miss: Int) {
    let cacheKey = String(from) + "\u{1}" + to
    if let cached = scores[cacheKey] { return cached }
    var result = (hit: 0, miss: 0)
    for n in keysWithChar[from[0]] ?? [] {
        for s in occurrences(of: from, in: alignments[n].source) {
            if alignments[n].span(s, s + from.count) == to { result.hit += 1 } else { result.miss += 1 }
        }
    }
    scores[cacheKey] = result
    return result
}

/// 首轮允许少数例外（命中至少是例外的两倍），例外由修补轮的更长规则或整条译文兜住；修补轮只接受处处命中的规则
func consistent(_ from: [Character], _ to: String, tolerant: Bool) -> Bool {
    let (hit, miss) = score(from, to)
    return miss == 0 || (tolerant && hit >= 2 * miss)
}

/// 在键上找覆盖 [lo, hi) 的最短规则窗口（译文须等于片段的参考译文）：总宽度从小到大，同宽度时先向右扩；fixedStart 固定窗口起点
func window(_ a: Alignment, _ lo: Int, _ hi: Int, minStart: Int = 0, fixedStart: Int? = nil, minEnd: Int = 0,
            tolerant: Bool = false) -> (from: String, to: String)? {
    for width in 0...10 {
        for left in 0...width {
            if fixedStart != nil && left > 0 { break }
            let s = fixedStart ?? (lo - left), e = hi + (width - left)
            guard s >= minStart, e <= a.source.count, e > s, e >= minEnd else { continue }
            let from = Array(a.source[s..<e]), to = a.span(s, e)
            if reference[String(from)] == to, consistent(from, to, tolerant: tolerant) { return (String(from), to) }
        }
    }
    return nil
}

var rules: [String: String] = [:]
var ruleLengths: [Int] = []
func refreshRuleLengths() { ruleLengths = Set(rules.keys.map(\.count)).sorted(by: >) }

/// 与 MSnipL10n 相同的切分：从左到右在每个位置取最长的规则片段，没有规则的位置单字成块
func tiles(_ chars: [Character]) -> [(start: Int, end: Int, rule: String?)] {
    var out: [(start: Int, end: Int, rule: String?)] = [], i = 0
    scan: while i < chars.count {
        for length in ruleLengths where i + length <= chars.count {
            let from = String(chars[i..<i + length])
            if rules[from] != nil { out.append((i, i + length, from)); i += length; continue scan }
        }
        out.append((i, i + 1, nil))
        i += 1
    }
    return out
}

/// 与 MSnipL10n 相同的转换：规则片段换成规则译文，其余连续部分交给 ICU
func convert(_ key: String) -> String {
    let chars = Array(key)
    var out = "", pending = ""
    for t in tiles(chars) {
        if let from = t.rule { out += icu(pending) + rules[from]!; pending = "" } else { pending.append(chars[t.start]) }
    }
    return out + icu(pending)
}

// 首轮：每段 ICU 转错的连续字各取一条最短的宽松规则
for a in alignments {
    var p = 0
    while p < a.source.count {
        guard a.wrong[p] else { p += 1; continue }
        var q = p
        while q < a.source.count, a.wrong[q] { q += 1 }
        if let rule = window(a, p, q, tolerant: true) { rules[rule.from] = rule.to }
        p = q
    }
}
refreshRuleLengths()

// 修补轮：在仍转错的键上，从第一处错的位置（或紧挨着的上一条规则）起加一条更长的严格规则，让最长匹配先选中它
for _ in 1...12 {
    let failing = sortedKeys.indices.filter { convert(sortedKeys[$0]) != golden[sortedKeys[$0]]! }
    if failing.isEmpty { break }
    for n in failing {
        let a = alignments[n], ts = tiles(a.source)
        guard let idx = ts.firstIndex(where: { t in t.rule.map { rules[$0]! != a.span(t.start, t.end) } ?? a.wrong[t.start] }) else { continue }
        let t = ts[idx]
        if t.rule != nil {
            if let rule = window(a, t.start, t.end, fixedStart: t.start, minEnd: t.end + 1) { rules[rule.from] = rule.to }
            continue
        }
        var q = t.start
        while q < a.source.count, a.wrong[q] { q += 1 }
        let previous = idx > 0 && ts[idx - 1].rule != nil ? ts[idx - 1] : nil
        let s = previous?.start ?? t.start
        if let rule = window(a, s, q, fixedStart: s, minEnd: previous.map { $0.end + 1 } ?? q) ?? window(a, t.start, q, minStart: t.start) {
            rules[rule.from] = rule.to
        }
    }
    refreshRuleLengths()
}

// 规则仍表达不了的键整条译出；再删掉一处都没用上的规则（删掉不改变任何键的切分）
var entries: [String: String] = [:]
for key in sortedKeys where convert(key) != golden[key]! { entries[key] = golden[key]! }
var usedRules = Set<String>()
for key in sortedKeys where entries[key] == nil {
    for t in tiles(Array(key)) { if let from = t.rule { usedRules.insert(from) } }
}
rules = rules.filter { usedRules.contains($0.key) }
refreshRuleLengths()

let mismatches = sortedKeys.filter { (entries[$0] ?? convert($0)) != golden[$0]! }
guard mismatches.isEmpty else {
    fail("运行时转换与目标译文不一致（\(mismatches.count) 条）：\n  " + mismatches.prefix(10).map { "\($0) → \(entries[$0] ?? convert($0))，应为 \(golden[$0]!)" }.joined(separator: "\n  "))
}

// MARK: - 写出

func write(_ table: [String: String], header: [String], to name: String) {
    let url = outDir.appendingPathComponent(name)
    let lines = table.keys.sorted().map { "\"\(escaped($0))\" = \"\(escaped(table[$0]!))\";" }
    let text = (header + [""] + lines).joined(separator: "\n") + "\n"
    guard parseStrings(text) == table else { fail("\(name) 读回后与生成结果不一致") }
    try! FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    try! text.write(to: url, atomically: true, encoding: .utf8)
}

var combined = entries
for (k, v) in rules { combined["\t" + k] = v }
write(combined, header: [
    "/* MSnip 繁體中文（台灣）介面的執行時轉換資料：\\t 前綴鍵為詞組規則（簡體片段 → 台灣繁體片段），其餘為詞組規則表達不了的整條譯文。 */",
    "/* 由 scripts/generate-zh-hant.swift 生成，請改 scripts/zh-hant-terms.tsv 後重新生成，不要直接編輯。 */",
], to: "Localizable.strings")
try? FileManager.default.removeItem(at: outDir.appendingPathComponent("Phrases.strings"))
print("✓ 已生成 \(outDir.path)/Localizable.strings（整条译文 \(entries.count) 条 + 词组规则 \(rules.count) 条），"
      + "\(golden.count) 个键逐字一致（用语表：转换前规则 \(sources.count) 条、词组规则 \(phrases.count) 条、整条覆盖 \(overrides.count) 条）")
