import Foundation

/// 应用版本号（`1.2.0`、`v1.2`）：逐段按数字比较，缺的段视为 0（`1.2` 与 `1.2.0` 相等）。
/// 只接受纯数字段，`1.2.0-beta` 这类预发布写法解析失败，因此不会触发更新提醒。
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let components: [Int]

    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespaces))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var comps: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(part) else { return nil }
            comps.append(n)
        }
        components = comps
    }

    public var description: String { components.map(String.init).joined(separator: ".") }

    private func padded(to count: Int) -> [Int] { components + Array(repeating: 0, count: max(0, count - components.count)) }

    public static func == (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(to: n) == b.padded(to: n)
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let n = max(a.components.count, b.components.count)
        return a.padded(to: n).lexicographicallyPrecedes(b.padded(to: n))
    }
}

/// 对应当前芯片架构的正式安装包资产（带 GitHub 官方 SHA-256 校验摘要）
public final class ReleaseAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let sha256: String
    public let size: Int64

    public init(name: String, downloadURL: URL, sha256: String, size: Int64) {
        self.name = name; self.downloadURL = downloadURL; self.sha256 = sha256; self.size = size
    }

    public static func == (lhs: ReleaseAsset, rhs: ReleaseAsset) -> Bool {
        lhs.name == rhs.name && lhs.downloadURL == rhs.downloadURL && lhs.sha256 == rhs.sha256 && lhs.size == rhs.size
    }
}

/// GitHub 上的一个正式发布版本
public final class ReleaseInfo: Equatable, Sendable {
    public let version: AppVersion
    public let pageURL: URL
    public let asset: ReleaseAsset?
    /// 清洗提炼后的简明更新内容摘要（去除 Markdown 语法与末尾下载模板段，供悬停气泡展示）
    public let releaseNotes: String?

    public init(version: AppVersion, pageURL: URL, asset: ReleaseAsset? = nil, releaseNotes: String? = nil) {
        self.version = version; self.pageURL = pageURL; self.asset = asset; self.releaseNotes = releaseNotes
    }

    public static func == (lhs: ReleaseInfo, rhs: ReleaseInfo) -> Bool {
        lhs.version == rhs.version && lhs.pageURL == rhs.pageURL && lhs.asset == rhs.asset && lhs.releaseNotes == rhs.releaseNotes
    }
}

/// 检查更新与应用内自更新的纯校验逻辑（零网络与全局状态，100% 可单测）
public enum UpdateCheck {
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/BryanHoo/Peekly/releases/latest")!
    public static let repositoryPage = URL(string: "https://github.com/BryanHoo/Peekly")!
    public static let releasesPage = URL(string: "https://github.com/BryanHoo/Peekly/releases/latest")!
    public static let checkInterval: TimeInterval = 24 * 3600
    /// 展开状态栏菜单时静默复核最新版本的冷却间隔（复用 ETag，无更新返回 304 不占限额）
    public static let menuRefreshInterval: TimeInterval = 10 * 60
    /// 点击「更新」真正开始下载前的缓存新鲜期：超过此时长先核对一次 `releases/latest`，避免连续发版后误装旧版本
    public static let preInstallFreshnessWindow: TimeInterval = 30

    #if arch(arm64)
    public static let currentArch = "arm64"
    #else
    public static let currentArch = "x86_64"
    #endif

    /// 解析 `releases/latest` 的 JSON；草稿、预发布或版本号不规范时返回 nil。
    /// 发布页与安装包下载地址均严格限定在本仓库 github.com https 路径下，安装包必须携带合法 64 位 SHA-256 摘要。
    public static func parseLatestRelease(_ data: Data, arch: String = currentArch) -> ReleaseInfo? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = obj["tag_name"] as? String,
              let version = AppVersion(tag),
              obj["draft"] as? Bool != true,
              obj["prerelease"] as? Bool != true else { return nil }
        var page = releasesPage
        if let raw = obj["html_url"] as? String, let url = URL(string: raw), isTrustedReleasePage(url) { page = url }

        let expectedName = "Peekly-v\(version.description)-macOS-\(arch).zip"
        var matchedAsset: ReleaseAsset?
        if let assets = obj["assets"] as? [[String: Any]] {
            for item in assets {
                guard let name = item["name"] as? String, name == expectedName,
                      let rawURL = item["browser_download_url"] as? String,
                      let url = URL(string: rawURL), isTrustedAssetURL(url),
                      let rawDigest = item["digest"] as? String,
                      let sha = parseSHA256Digest(rawDigest) else { continue }
                let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                matchedAsset = ReleaseAsset(name: name, downloadURL: url, sha256: sha, size: max(0, size))
                break
            }
        }
        let notes = summarizeReleaseNotes(obj["body"] as? String)
        return ReleaseInfo(version: version, pageURL: page, asset: matchedAsset, releaseNotes: notes)
    }

    /// 清洗 GitHub Release Markdown 正文为适合悬停 Tips 卡片的多行要点摘要：
    /// 去掉 HTML 注释、常见下载/校验模板段落、Markdown 标记（`#`/`**`/反引号/链接），优先提取列表条目并限制总行与字数。
    public static func summarizeReleaseNotes(
        _ raw: String?,
        maxLines: Int = 5,
        maxLineChars: Int = 66,
        maxTotalChars: Int = 340
    ) -> String? {
        guard let raw else { return nil }
        let normalized = stripHTMLComments(raw)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var bullets: [String] = []
        var fallbackLines: [String] = []
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || isHorizontalRule(trimmed) { continue }
            if trimmed.hasPrefix("#") {
                let heading = cleanInlineMarkdown(String(trimmed.drop(while: { $0 == "#" || $0 == " " })))
                if isBoilerplateSection(heading) { break }
                if !heading.isEmpty { fallbackLines.append(heading) }
                continue
            }
            if isBoilerplateSection(cleanInlineMarkdown(trimmed)) { break }
            if let item = extractBulletBody(trimmed) {
                let clean = cleanInlineMarkdown(String(item))
                if !clean.isEmpty { bullets.append(clean) }
            } else {
                let clean = cleanInlineMarkdown(trimmed)
                if !clean.isEmpty { fallbackLines.append(clean) }
            }
        }

        let source = !bullets.isEmpty ? bullets : fallbackLines
        guard !source.isEmpty else { return nil }

        var out: [String] = []
        var total = 0
        var omitted = false
        for item in source {
            if out.count >= maxLines { omitted = true; break }
            let clipped = clipLine(item, limit: maxLineChars)
            let formatted = "· \(clipped)"
            if !out.isEmpty, total + 1 + formatted.count > maxTotalChars {
                omitted = true
                break
            }
            out.append(formatted)
            total += (out.count == 1 ? 0 : 1) + formatted.count
        }
        guard !out.isEmpty else { return nil }
        if omitted, !out[out.count - 1].hasSuffix("…") {
            out[out.count - 1] += " …"
        }
        return out.joined(separator: "\n")
    }

    private static func stripHTMLComments(_ text: String) -> String {
        var result = text
        while let start = result.range(of: "<!--"), let end = result.range(of: "-->", range: start.upperBound..<result.endIndex) {
            result.removeSubrange(start.lowerBound..<end.upperBound)
        }
        return result
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        return stripped.count >= 3 && (stripped.allSatisfy { $0 == "-" } || stripped.allSatisfy { $0 == "*" } || stripped.allSatisfy { $0 == "_" })
    }

    private static func isBoilerplateSection(_ text: String) -> Bool {
        let low = text.lowercased()
        let markers = ["下载说明", "安装说明", "download", "installation", "full changelog", "checksum", "sha256", "sha-256"]
        return markers.contains { low.contains($0) }
    }

    private static func extractBulletBody(_ line: String) -> Substring? {
        for prefix in ["- ", "* ", "+ ", "• ", "· "] where line.hasPrefix(prefix) {
            return line.dropFirst(prefix.count)
        }
        return nil
    }

    private static func cleanInlineMarkdown(_ input: String) -> String {
        var s = input
        // [text](url) -> text
        while let open = s.firstIndex(of: "["),
              let mid = s[open...].range(of: "]("),
              let close = s[mid.upperBound...].firstIndex(of: ")") {
            let label = String(s[s.index(after: open)..<mid.lowerBound])
            s.replaceSubrange(open...close, with: label)
        }
        for token in ["**", "__", "`", "~~"] {
            s = s.replacingOccurrences(of: token, with: "")
        }
        if s.hasPrefix("> ") { s = String(s.dropFirst(2)) }
        return s.splitWhitespace().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clipLine(_ line: String, limit: Int) -> String {
        guard line.count > limit, limit > 4 else { return line }
        let prefix = String(line.prefix(limit - 1))
        let minBreak = Int(Double(limit) * 0.65)
        if let idx = prefix.lastIndex(where: { ch in
            ch == "。" || ch == "；" || ch == "，" || ch == ";" || ch == "," || ch == " "
        }),
           prefix.distance(from: prefix.startIndex, to: idx) >= minBreak {
            let head = String(prefix[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty { return head + "…" }
        }
        return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    public static func isTrustedReleasePage(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix("/BryanHoo/Peekly/releases/")
    }

    public static func isTrustedAssetURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "github.com"
            && url.path.hasPrefix("/BryanHoo/Peekly/releases/download/")
            && url.path.hasSuffix(".zip")
    }

    /// 解析 GitHub API 的 `"sha256:<64位十六进制>"` 摘要（严格校验长度与十六进制字符）
    public static func parseSHA256Digest(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "sha256:"
        guard trimmed.lowercased().hasPrefix(prefix) else { return nil }
        let hex = String(trimmed.dropFirst(prefix.count)).lowercased()
        guard hex.count == 64, hex.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) else { return nil }
        return hex
    }

    /// 判断当前应用包路径是否适合原地原子替换（排除开发构建、App Translocation 沙盒隔离路径及只读挂载卷）
    public static func isSelfReplaceable(bundlePath: String) -> Bool {
        guard bundlePath.hasSuffix(".app"),
              !bundlePath.contains("/AppTranslocation/"),
              !bundlePath.hasPrefix("/Volumes/") else { return false }
        return true
    }

    /// 从 `codesign -dv` 输出中提取 `TeamIdentifier=`；临时签名/本地证书返回 `not set` 时返回 nil
    public static func parseTeamIdentifier(codesignOutput: String) -> String? {
        for line in codesignOutput.splitLines() {
            guard line.hasPrefix("TeamIdentifier=") else { continue }
            let val = line.dropFirst("TeamIdentifier=".count).trimmingCharacters(in: .whitespaces)
            return (!val.isEmpty && val != "not set") ? val : nil
        }
        return nil
    }

    /// 判断 `codesign -dv` 输出是否为临时 ad-hoc 签名（仅此场景下替换后需清理旧 CDHash 残留的失效 TCC 项）
    public static func isAdHocSigned(codesignOutput: String) -> Bool {
        codesignOutput.splitLines().contains {
            $0.trimmingCharacters(in: .whitespaces) == "Signature=adhoc"
        }
    }

    /// 若 `codesign -dvvv` 输出确认为临时 ad-hoc 签名，提取其唯一 `CDHash`（证书签名或提取失败一律返回 nil）
    public static func parseAdHocCDHash(codesignOutput: String) -> String? {
        guard isAdHocSigned(codesignOutput: codesignOutput) else { return nil }
        for line in codesignOutput.splitLines() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("CDHash=") else { continue }
            let hash = trimmed.dropFirst("CDHash=".count).trimmingCharacters(in: .whitespaces).lowercased()
            if hash.count >= 20, hash.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") }) {
                return hash
            }
        }
        return nil
    }

    /// 校验解压出的可执行文件 Mach-O 头是否包含目标架构（防止错包替换）
    public static func matchesMachOArchitecture(headerData: Data, arch: String = currentArch) -> Bool {
        guard headerData.count >= 8 else { return false }
        let b = headerData.startIndex
        let magic = UInt32(headerData[b])
            | (UInt32(headerData[b + 1]) << 8)
            | (UInt32(headerData[b + 2]) << 16)
            | (UInt32(headerData[b + 3]) << 24)
        let cputype = UInt32(headerData[b + 4])
            | (UInt32(headerData[b + 5]) << 8)
            | (UInt32(headerData[b + 6]) << 16)
            | (UInt32(headerData[b + 7]) << 24)
        guard magic == 0xFEED_FACF else { return false } // MH_MAGIC_64 (little-endian)
        let expectedCPU: UInt32 = (arch == "arm64") ? 0x0100_000C : 0x0100_0007
        return cputype == expectedCPU
    }

    /// 距上次成功检查满 `interval`（默认 24 小时）才再查；从没查过，或系统时间被往回调过（上次时间在未来）时立即检查
    public static func isDue(lastCheck: Date?, now: Date, interval: TimeInterval = checkInterval) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        return elapsed >= interval || elapsed < 0
    }

    /// 只有比当前版本新的正式版才提醒；当前版本号读不出来（开发构建）时一律不提醒
    public static func isNewer(_ release: ReleaseInfo, than current: String?) -> Bool {
        guard let current, let installed = AppVersion(current) else { return false }
        return release.version > installed
    }

    /// 忽略只影响启动弹窗，菜单和设置仍允许手动安装。沿用版本比较规则，v1.2 与 1.2.0 视为同一版。
    public static func shouldPrompt(_ release: ReleaseInfo, ignoring ignoredVersion: String?) -> Bool {
        release.version != ignoredVersion.flatMap(AppVersion.init)
    }
}
