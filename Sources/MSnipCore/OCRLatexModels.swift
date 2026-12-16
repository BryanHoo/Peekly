import Foundation

public extension Notification.Name {
    /// OCR 识字、LaTeX 公式或服务池配置变更后发出，通知已打开的双栏对照窗实时同步
    static let msnipOCRLatexConfigChanged = Notification.Name("top.xy.msnip.ocrLatexConfigChanged")
}

/// 文字识别 (OCR) 引擎类型：支持原生离线、视觉大模型、国内三大云 OCR 及统一自定义 HTTP 适配接口
public enum OCREngineKind: String, CaseIterable, Codable, Sendable {
    case appleVision = "apple_vision"
    case visionLLM = "vision_llm"
    case baiduOCR = "baidu_ocr"
    case tencentOCR = "tencent_ocr"
    case youdaoOCR = "youdao_ocr"
    case customHTTP = "custom_http"

    public var displayName: String {
        switch self {
        case .appleVision: return L("Apple 原生离线 Vision")
        case .visionLLM:   return L("视觉大模型（复用「模型与服务」）")
        case .baiduOCR:    return L("百度智能云 OCR")
        case .tencentOCR:  return L("腾讯云 OCR")
        case .youdaoOCR:   return L("有道智云 OCR")
        case .customHTTP:  return L("自定义 HTTP OCR")
        }
    }

    public var shortName: String {
        switch self {
        case .appleVision: return L("Apple 离线")
        case .visionLLM:   return L("AI 视觉")
        case .baiduOCR:    return L("百度 OCR")
        case .tencentOCR:  return L("腾讯 OCR")
        case .youdaoOCR:   return L("有道 OCR")
        case .customHTTP:  return L("自定义 OCR")
        }
    }
}

/// 文字识别 (OCR) 引擎偏好配置（持久化于 `Application Support/MSnip/ocr_config.json`，支持可选钥匙串加密）
public struct OCRRecognitionConfig: Codable, Equatable, Sendable {
    public var engineKind: OCREngineKind = .appleVision
    /// 视觉大模型接口 ID（为空时自动跟随「模型与服务」当前启用大模型）
    public var visionProfileID: UUID? = nil
    public var visionModelOverride: String = ""

    public var baiduAPIKey: String = ""
    public var baiduSecretKey: String = ""
    public var tencentSecretID: String = ""
    public var tencentSecretKey: String = ""
    public var tencentRegion: String = "ap-guangzhou"
    public var youdaoAppKey: String = ""
    public var youdaoAppSecret: String = ""

    public var customEndpoint: String = "http://127.0.0.1:1224/api/ocr"
    public var customHeadersJSON: String = "{\"Content-Type\": \"application/json\"}"
    public var customBodyTemplate: String = "{\"base64\": \"{{image_base64}}\"}"
    public var customResponsePath: String = "data.*.text"

    public init(
        engineKind: OCREngineKind = .appleVision,
        visionProfileID: UUID? = nil,
        visionModelOverride: String = ""
    ) {
        self.engineKind = engineKind
        self.visionProfileID = visionProfileID
        self.visionModelOverride = visionModelOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engineKind = (try? c.decodeIfPresent(OCREngineKind.self, forKey: .engineKind)) ?? .appleVision
        visionProfileID = try c.decodeIfPresent(UUID.self, forKey: .visionProfileID)
        visionModelOverride = try c.decodeIfPresent(String.self, forKey: .visionModelOverride) ?? ""
        baiduAPIKey = try c.decodeIfPresent(String.self, forKey: .baiduAPIKey) ?? ""
        baiduSecretKey = try c.decodeIfPresent(String.self, forKey: .baiduSecretKey) ?? ""
        tencentSecretID = try c.decodeIfPresent(String.self, forKey: .tencentSecretID) ?? ""
        tencentSecretKey = try c.decodeIfPresent(String.self, forKey: .tencentSecretKey) ?? ""
        tencentRegion = try c.decodeIfPresent(String.self, forKey: .tencentRegion) ?? "ap-guangzhou"
        youdaoAppKey = try c.decodeIfPresent(String.self, forKey: .youdaoAppKey) ?? ""
        youdaoAppSecret = try c.decodeIfPresent(String.self, forKey: .youdaoAppSecret) ?? ""
        customEndpoint = try c.decodeIfPresent(String.self, forKey: .customEndpoint) ?? "http://127.0.0.1:1224/api/ocr"
        customHeadersJSON = try c.decodeIfPresent(String.self, forKey: .customHeadersJSON) ?? "{\"Content-Type\": \"application/json\"}"
        customBodyTemplate = try c.decodeIfPresent(String.self, forKey: .customBodyTemplate) ?? "{\"base64\": \"{{image_base64}}\"}"
        customResponsePath = try c.decodeIfPresent(String.self, forKey: .customResponsePath) ?? "data.*.text"
    }

    private static var configURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Peekly", isDirectory: true).appendingPathComponent("ocr_config.json")
    }

    public static func load(from customURL: URL? = nil, secretStore: CredentialStoring? = nil) -> OCRRecognitionConfig {
        let url = customURL ?? configURL
        guard let data = try? Data(contentsOf: url),
              var cfg = try? JSONDecoder().decode(OCRRecognitionConfig.self, from: data) else {
            return OCRRecognitionConfig()
        }
        let shouldReadVault = (secretStore != nil) || (customURL == nil && TranslationSettingsConfig.cachedPreferKeychainFlag())
        if shouldReadVault, let vault = secretStore ?? (customURL == nil ? CredentialVault.shared : nil) {
            if cfg.baiduSecretKey.isEmpty, let s = vault.readSecret(account: "ocr.baidu.secret"), !s.isEmpty { cfg.baiduSecretKey = s }
            if cfg.tencentSecretKey.isEmpty, let s = vault.readSecret(account: "ocr.tencent.secret"), !s.isEmpty { cfg.tencentSecretKey = s }
            if cfg.youdaoAppSecret.isEmpty, let s = vault.readSecret(account: "ocr.youdao.secret"), !s.isEmpty { cfg.youdaoAppSecret = s }
        }
        return cfg
    }

    @discardableResult
    public func save(to customURL: URL? = nil, secretStore: CredentialStoring? = nil, useKeychain: Bool? = nil) -> Bool {
        let url = customURL ?? Self.configURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preferKeychain = useKeychain ?? (customURL == nil ? TranslationSettingsConfig.cachedPreferKeychainFlag() : false)
        let vault = secretStore ?? (customURL == nil && (preferKeychain || useKeychain != nil) ? CredentialVault.shared : nil)

        var diskCopy = self
        var credentials = CredentialFileWrite(vault: vault, useKeychain: preferKeychain)
        credentials.prepare(&diskCopy.baiduSecretKey, account: "ocr.baidu.secret")
        credentials.prepare(&diskCopy.tencentSecretKey, account: "ocr.tencent.secret")
        credentials.prepare(&diskCopy.youdaoAppSecret, account: "ocr.youdao.secret")

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try enc.encode(diskCopy).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
            credentials.didWriteFile()
            return true
        } catch {
            MSnipLog.error(.config, "Saving recognition config failed", error: error)
            return false
        }
    }

    /// 按优先顺序解析最终可用的多模态大模型配置：指定接口 → 当前活跃大模型 → 首个已就绪大模型
    public static func resolveVisionProfile(
        preferredID: UUID?,
        activeID: UUID?,
        profiles: [TranslationProviderProfile]
    ) -> TranslationProviderProfile? {
        let readyLLMs = profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol && $0.isConfiguredReady }
        if let pid = preferredID, let exact = readyLLMs.first(where: { $0.id == pid }) { return exact }
        if let aid = activeID, let active = readyLLMs.first(where: { $0.id == aid }) { return active }
        return readyLLMs.first
    }

    /// 通用自定义 HTTP OCR 响应文本提取器：支持点分路径与 `*` 数组通配符（如 `data.*.text`、`words_result.*.words`、`text`）
    public static func extractCustomOCRText(from data: Data, path: String) -> String? {
        let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = try? JSONSerialization.jsonObject(with: data) else {
            let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? nil : raw
        }
        let segments = cleanPath.isEmpty ? [] : cleanPath.split(separator: ".").map(String.init)
        let lines = collectPathStrings(from: root, segments: ArraySlice(segments))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func collectPathStrings(from node: Any, segments: ArraySlice<String>) -> [String] {
        guard let head = segments.first else {
            if let s = node as? String { return [s] }
            if let arr = node as? [String] { return arr }
            return []
        }
        let tail = segments.dropFirst()
        if head == "*", let arr = node as? [Any] {
            return arr.flatMap { collectPathStrings(from: $0, segments: tail) }
        }
        if let dict = node as? [String: Any], let next = dict[head] {
            return collectPathStrings(from: next, segments: tail)
        }
        if let arr = node as? [Any], let idx = Int(head), arr.indices.contains(idx) {
            return collectPathStrings(from: arr[idx], segments: tail)
        }
        return []
    }
}

// MARK: - LaTeX 公式识别配置与后处理

/// LaTeX 数学公式一键复制包裹格式
public enum LatexWrapFormat: String, CaseIterable, Codable, Sendable {
    case raw = "raw"
    case inlineDollar = "inline_dollar"
    case blockDollar = "block_dollar"
    case displayBrackets = "display_brackets"

    public var shortTitle: String {
        switch self {
        case .raw:             return L("纯 LaTeX")
        case .inlineDollar:    return L("$行内$")
        case .blockDollar:     return L("$$行间$$")
        case .displayBrackets: return L("\\[块级\\]")
        }
    }

    public func wrap(_ latex: String) -> String {
        let clean = LatexPostProcessor.stripFencesAndDelimiters(latex)
        guard !clean.isEmpty else { return "" }
        switch self {
        case .raw:
            return clean
        case .inlineDollar:
            return "$\(clean)$"
        case .blockDollar:
            return "$$\n\(clean)\n$$"
        case .displayBrackets:
            return "\\[\n\(clean)\n\\]"
        }
    }
}

/// LaTeX 公式识别引擎类型
public enum LatexEngineKind: String, CaseIterable, Codable, Sendable {
    case autoVisionLLM = "vision_llm"
    case simpleTex = "simpletex"
    case mathpix = "mathpix"
    case offlineBasic = "offline_basic"

    public var displayName: String {
        switch self {
        case .autoVisionLLM: return L("视觉大模型（复用「模型与服务」）")
        case .simpleTex:     return L("SimpleTex 专用公式识别")
        case .mathpix:       return L("Mathpix 学术公式识别")
        case .offlineBasic:  return L("离线基础转换")
        }
    }

    public var shortName: String {
        switch self {
        case .autoVisionLLM: return L("视觉大模型")
        case .simpleTex:     return "SimpleTex"
        case .mathpix:       return "Mathpix"
        case .offlineBasic:  return L("离线基础")
        }
    }
}

/// LaTeX 公式识别偏好配置（轻量 JSON 持久化在 `Application Support/MSnip/latex.json`）
public struct LatexRecognitionConfig: Codable, Equatable, Sendable {
    public var engineKind: LatexEngineKind = .autoVisionLLM
    public var preferredWrap: LatexWrapFormat = .blockDollar
    public var visionProfileID: UUID? = nil
    public var visionModelOverride: String = ""
    public var simpleTexToken: String = ""
    public var mathpixAppID: String = ""
    public var mathpixAppKey: String = ""

    public init() {}

    private static var configURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Peekly", isDirectory: true).appendingPathComponent("latex.json")
    }

    public static func load(from customURL: URL? = nil, secretStore: CredentialStoring? = nil) -> LatexRecognitionConfig {
        let url = customURL ?? configURL
        guard let data = try? Data(contentsOf: url),
              var cfg = try? JSONDecoder().decode(LatexRecognitionConfig.self, from: data) else {
            return LatexRecognitionConfig()
        }
        let shouldReadVault = (secretStore != nil) || (customURL == nil && TranslationSettingsConfig.cachedPreferKeychainFlag())
        if shouldReadVault, let vault = secretStore ?? (customURL == nil ? CredentialVault.shared : nil) {
            if cfg.simpleTexToken.isEmpty, let st = vault.readSecret(account: "latex.simpletex.token"), !st.isEmpty {
                cfg.simpleTexToken = st
            }
            if cfg.mathpixAppKey.isEmpty, let mk = vault.readSecret(account: "latex.mathpix.key"), !mk.isEmpty {
                cfg.mathpixAppKey = mk
            }
        }
        return cfg
    }

    @discardableResult
    public func save(to customURL: URL? = nil, secretStore: CredentialStoring? = nil, useKeychain: Bool? = nil) -> Bool {
        let url = customURL ?? Self.configURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preferKeychain = useKeychain ?? (customURL == nil ? TranslationSettingsConfig.cachedPreferKeychainFlag() : false)
        let vault = secretStore ?? (customURL == nil && (preferKeychain || useKeychain != nil) ? CredentialVault.shared : nil)

        var diskCopy = self
        var credentials = CredentialFileWrite(vault: vault, useKeychain: preferKeychain)
        credentials.prepare(&diskCopy.simpleTexToken, account: "latex.simpletex.token")
        credentials.prepare(&diskCopy.mathpixAppKey, account: "latex.mathpix.key")

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try enc.encode(diskCopy).write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
            credentials.didWriteFile()
            return true
        } catch {
            MSnipLog.error(.config, "Saving recognition config failed", error: error)
            return false
        }
    }
}

/// LaTeX 输出后处理器（清洗 Markdown 围栏/冗余定界符 + 离线 Unicode 数学符号转 LaTeX 兜底）
public enum LatexPostProcessor {
    /// 剥离模型可能附带的 ```latex 围栏与外层 $$ / $ / \[ \] / \( \) 定界符，防止二次包裹出错
    public static func stripFencesAndDelimiters(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let nl = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: nl)...])
            } else {
                s = s.replacingOccurrences(of: "```latex", with: "").replacingOccurrences(of: "```", with: "")
            }
            if let endFence = s.range(of: "```", options: .backwards) {
                s = String(s[..<endFence.lowerBound])
            }
            s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let pairs: [(String, String)] = [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")]
        for (open, close) in pairs {
            if s.hasPrefix(open), s.hasSuffix(close), s.count > open.count + close.count {
                s = String(s.dropFirst(open.count).dropLast(close.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return s
    }

    /// 离线基础启发式转换：将 Apple Vision 识别到的常见 Unicode 数学符号与上下标规整为标准 LaTeX
    public static func heuristicUnicodeToLatex(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let symbolMap: [(String, String)] = [
            ("∑", "\\sum "), ("∏", "\\prod "), ("∫", "\\int "), ("∮", "\\oint "),
            ("∞", "\\infty "), ("√", "\\sqrt "), ("∂", "\\partial "), ("∇", "\\nabla "),
            ("≤", " \\leq "), ("≥", " \\geq "), ("≠", " \\neq "), ("≈", " \\approx "),
            ("≡", " \\equiv "), ("±", " \\pm "), ("∓", " \\mp "), ("×", " \\times "),
            ("÷", " \\div "), ("·", " \\cdot "), ("→", " \\to "), ("←", " \\leftarrow "),
            ("⇒", " \\Rightarrow "), ("⇔", " \\Leftrightarrow "), ("∈", " \\in "),
            ("∉", " \\notin "), ("⊂", " \\subset "), ("⊆", " \\subseteq "),
            ("∪", " \\cup "), ("∩", " \\cap "), ("∀", "\\forall "), ("∃", "\\exists "),
            ("°", "^\\circ "),
            ("α", "\\alpha "), ("β", "\\beta "), ("γ", "\\gamma "), ("δ", "\\delta "),
            ("ε", "\\epsilon "), ("ϵ", "\\varepsilon "), ("ζ", "\\zeta "), ("η", "\\eta "),
            ("θ", "\\theta "), ("λ", "\\lambda "), ("μ", "\\mu "), ("π", "\\pi "),
            ("ρ", "\\rho "), ("σ", "\\sigma "), ("τ", "\\tau "), ("φ", "\\phi "),
            ("ϕ", "\\varphi "), ("ψ", "\\psi "), ("ω", "\\omega "),
            ("Γ", "\\Gamma "), ("Δ", "\\Delta "), ("Θ", "\\Theta "), ("Λ", "\\Lambda "),
            ("Π", "\\Pi "), ("Σ", "\\Sigma "), ("Φ", "\\Phi "), ("Ψ", "\\Psi "), ("Ω", "\\Omega ")
        ]
        func mapPair(_ c: Character, table: String) -> Character? {
            var it = table.makeIterator()
            while let k = it.next(), let v = it.next() { if k == c { return v } }
            return nil
        }
        let supTable = "⁰0¹1²2³3⁴4⁵5⁶6⁷7⁸8⁹9⁺+⁻-ⁿn"
        let subTable = "₀0₁1₂2₃3₄4₅5₆6₇7₈8₉9₊+₋-"

        // 先折叠连续 Unicode 上标 / 下标为 ^{...} / _{...}
        var out = ""
        let chars = Array(trimmed)
        var i = 0
        while i < chars.count {
            if mapPair(chars[i], table: supTable) != nil {
                var run = ""
                while i < chars.count, let m = mapPair(chars[i], table: supTable) { run.append(m); i += 1 }
                out += (run.count == 1) ? "^\(run)" : "^{\(run)}"
            } else if mapPair(chars[i], table: subTable) != nil {
                var run = ""
                while i < chars.count, let m = mapPair(chars[i], table: subTable) { run.append(m); i += 1 }
                out += (run.count == 1) ? "_\(run)" : "_{\(run)}"
            } else {
                out.append(chars[i])
                i += 1
            }
        }

        for (src, dst) in symbolMap {
            out = out.replacingOccurrences(of: src, with: dst)
        }
        while out.contains("  ") {
            out = out.replacingOccurrences(of: "  ", with: " ")
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
