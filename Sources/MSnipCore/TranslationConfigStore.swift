import Foundation
import Security

/// 单个翻译服务实例配置档案（可同时配置多个大模型与云翻译实例并一键切换）
public struct TranslationProviderProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: TranslationProviderKind
    public var isEnabled: Bool
    public var endpoint: String
    public var apiKey: String
    public var appIdOrSecretId: String
    public var model: String
    public var systemPrompt: String
    public var customHeadersJSON: String
    public var customBodyTemplate: String
    public var customResponsePath: String
    /// 上次从 `/v1/models` 拉到的模型 ID 及当时的接口地址：设置里点下拉直接选，不用每次重新拉取；接口地址改了就不再显示
    public var fetchedModels: [String]
    public var fetchedModelsEndpoint: String

    public init(
        id: UUID = UUID(),
        name: String,
        kind: TranslationProviderKind,
        isEnabled: Bool = true,
        endpoint: String = "",
        apiKey: String = "",
        appIdOrSecretId: String = "",
        model: String = "",
        systemPrompt: String = "",
        customHeadersJSON: String = "",
        customBodyTemplate: String = "",
        customResponsePath: String = "",
        fetchedModels: [String] = [],
        fetchedModelsEndpoint: String = ""
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isEnabled = isEnabled
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.appIdOrSecretId = appIdOrSecretId
        self.model = model
        self.systemPrompt = systemPrompt
        self.customHeadersJSON = customHeadersJSON
        self.customBodyTemplate = customBodyTemplate
        self.customResponsePath = customResponsePath
        self.fetchedModels = fetchedModels
        self.fetchedModelsEndpoint = fetchedModelsEndpoint
    }

    /// 可直接下拉选择的已拉取模型（接口地址与拉取时一致才给出）
    public var cachedModelChoices: [String] {
        endpoint.trimmingCharacters(in: .whitespacesAndNewlines) == fetchedModelsEndpoint ? fetchedModels : []
    }

    /// 记下这次拉到的模型列表与当前接口地址
    public mutating func rememberFetchedModels(_ models: [String]) {
        fetchedModels = models
        fetchedModelsEndpoint = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 逐字段宽松解码：新版本追加字段、旧版本缺字段或个别字段类型异常都不会让整份配置（含 API Key）解码失败；
    /// 仅 `kind` 无法识别（如降级运行时遇到新协议）才抛错，由上层按条跳过该档案。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(TranslationProviderKind.self, forKey: .kind)
        let text: (CodingKeys) -> String = { key in (try? c.decodeIfPresent(String.self, forKey: key)) ?? "" }
        let rawName = text(.name).trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        self.name = rawName.isEmpty ? Self.makePreset(kind).name : rawName
        self.kind = kind
        self.isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
        self.endpoint = text(.endpoint)
        self.apiKey = text(.apiKey)
        self.appIdOrSecretId = text(.appIdOrSecretId)
        self.model = text(.model)
        self.systemPrompt = text(.systemPrompt)
        self.customHeadersJSON = text(.customHeadersJSON)
        self.customBodyTemplate = text(.customBodyTemplate)
        self.customResponsePath = text(.customResponsePath)
        self.fetchedModels = (try? c.decodeIfPresent([String].self, forKey: .fetchedModels)) ?? []
        self.fetchedModelsEndpoint = text(.fetchedModelsEndpoint)
    }

    /// 必填鉴权或接口参数缺项（不检查 `isEnabled`；配置完备时返回 `nil`）
    public var configurationIssue: TranslationProfileUnreadyReason? {
        let ep = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let appId = appIdOrSecretId.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .appleNative, .googleFree:
            return nil
        case .openAICompatible, .openAIResponses:
            if ep.isEmpty { return .missingEndpoint }
            return (isLocalNoKeyEndpoint || !key.isEmpty) ? nil : .missingAPIKey
        case .anthropicCompatible:
            return (isLocalNoKeyEndpoint || !key.isEmpty) ? nil : .missingAPIKey
        case .geminiNative, .microsoft, .caiyun, .niutrans:
            return key.isEmpty ? .missingAPIKey : nil
        case .tencent, .baidu, .youdao:
            if appId.isEmpty && key.isEmpty { return .missingAppIDAndKey }
            if appId.isEmpty { return .missingAppID }
            return key.isEmpty ? .missingAPIKey : nil
        case .deepl:
            if ep.isEmpty || ep.lowercased().contains("deepl.com") {
                return key.isEmpty ? .missingAPIKey : nil
            }
            return nil // 自建 DeepLX 免 Key
        case .customWebhook:
            if ep.isEmpty { return .missingEndpoint }
            let tpl = customBodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            return tpl.isEmpty ? .missingBodyTemplate : nil
        }
    }

    /// 检查必填鉴权参数是否完备（原生离线、本地 Ollama 及自建 DeepLX 免 Key 即可就绪）
    public var isConfiguredReady: Bool {
        configurationIssue == nil
    }

    /// 服务当前无法直接用于默认调度的原因（未启用或缺少必填项；就绪时返回 `nil`）
    public var unreadyReason: TranslationProfileUnreadyReason? {
        isEnabled ? configurationIssue : .disabled
    }

    public static func makePreset(_ kind: TranslationProviderKind, llmPreset: LLMQuickPreset? = nil) -> TranslationProviderProfile {
        switch kind {
        case .appleNative:
            return TranslationProviderProfile(name: L("Apple 离线翻译"), kind: .appleNative, isEnabled: true)
        case .googleFree:
            return TranslationProviderProfile(
                name: L("Google 翻译"),
                kind: .googleFree,
                isEnabled: true,
                endpoint: "https://translate.google.com/translate_a/single"
            )
        case .microsoft:
            return TranslationProviderProfile(
                name: L("微软翻译"),
                kind: .microsoft,
                isEnabled: true,
                endpoint: "https://api.cognitive.microsofttranslator.com/translate"
            )
        case .openAICompatible:
            let p = llmPreset ?? .deepseek
            return TranslationProviderProfile(
                name: p.shortName,
                kind: .openAICompatible,
                isEnabled: true,
                endpoint: p.baseURL,
                model: p.defaultModel
            )
        case .openAIResponses:
            return TranslationProviderProfile(
                name: "OpenAI Responses",
                kind: .openAIResponses,
                isEnabled: true,
                endpoint: LLMQuickPreset.openai.baseURL,
                model: "gpt-5-mini"
            )
        case .anthropicCompatible:
            return TranslationProviderProfile(
                name: "Claude",
                kind: .anthropicCompatible,
                endpoint: LLMQuickPreset.claude.baseURL,
                model: LLMQuickPreset.claude.defaultModel
            )
        case .geminiNative:
            return TranslationProviderProfile(
                name: "Google Gemini",
                kind: .geminiNative,
                endpoint: LLMQuickPreset.gemini.baseURL,
                model: LLMQuickPreset.gemini.defaultModel
            )
        case .tencent:
            return TranslationProviderProfile(
                name: L("腾讯云翻译"),
                kind: .tencent,
                endpoint: "https://tmt.tencentcloudapi.com",
                model: "ap-guangzhou"
            )
        case .baidu:
            return TranslationProviderProfile(
                name: L("百度翻译"),
                kind: .baidu,
                endpoint: "https://fanyi-api.baidu.com/api/trans/vip/translate"
            )
        case .youdao:
            return TranslationProviderProfile(
                name: L("有道智云"),
                kind: .youdao,
                endpoint: "https://openapi.youdao.com/api"
            )
        case .caiyun:
            return TranslationProviderProfile(
                name: L("彩云小译"),
                kind: .caiyun,
                endpoint: "https://api.interpreter.caiyunai.com/v1/translator"
            )
        case .niutrans:
            return TranslationProviderProfile(
                name: L("小牛翻译"),
                kind: .niutrans,
                endpoint: "https://api.niutrans.com/NiuTransServer/translation"
            )
        case .deepl:
            return TranslationProviderProfile(
                name: "DeepL / DeepLX",
                kind: .deepl,
                endpoint: "https://api-free.deepl.com/v2/translate"
            )
        case .customWebhook:
            return TranslationProviderProfile(
                name: L("自定义接口"),
                kind: .customWebhook,
                endpoint: "http://127.0.0.1:1188/translate",
                customHeadersJSON: "{\"Content-Type\": \"application/json\"}",
                customBodyTemplate: "{\"text\": \"{{text}}\", \"source_lang\": \"auto\", \"target_lang\": \"{{to}}\"}",
                customResponsePath: "data"
            )
        }
    }
}

/// 翻译服务当前无法直接用于请求的原因（未启用或缺少必填鉴权/接口配置）
public enum TranslationProfileUnreadyReason: Equatable, Sendable {
    case disabled
    case missingEndpoint
    case missingAPIKey
    case missingAppID
    case missingAppIDAndKey
    case missingBodyTemplate

    public var localizedReason: String {
        switch self {
        case .disabled:            return L("未启用")
        case .missingEndpoint:     return L("缺少接口地址")
        case .missingAPIKey:       return L("缺少 API Key")
        case .missingAppID:        return L("缺少 App ID")
        case .missingAppIDAndKey:  return L("缺少 App ID 和密钥")
        case .missingBodyTemplate: return L("缺少请求模板")
        }
    }
}

/// 默认翻译服务未就绪而自动改用其他已就绪服务时的说明
public struct SkippedDefaultServiceNotice: Equatable, Sendable {
    public let defaultName: String
    public let reason: TranslationProfileUnreadyReason
    public let substituteName: String

    public init(defaultName: String, reason: TranslationProfileUnreadyReason, substituteName: String) {
        self.defaultName = defaultName
        self.reason = reason
        self.substituteName = substituteName
    }

    public func localizedMessage(using actualSubstituteName: String? = nil) -> String {
        L("默认服务「%@」%@，本次改用「%@」", defaultName, reason.localizedReason, actualSubstituteName ?? substituteName)
    }

    public var shortReasonText: String {
        L("默认服务「%@」%@", defaultName, reason.localizedReason)
    }
}

/// 翻译请求发起前的服务解析结果：保证单服务与多服务在默认服务未就绪时行为一致且原因透明
public enum TranslationDispatchResolution: Equatable, Sendable {
    case ready(profile: TranslationProviderProfile, skippedDefault: SkippedDefaultServiceNotice?)
    case unavailable(profile: TranslationProviderProfile?, reason: TranslationProfileUnreadyReason?, isExplicit: Bool)

    public var unavailableHeadline: String {
        switch self {
        case .ready:
            return ""
        case .unavailable(let profile, let reason, let isExplicit):
            if let profile, let reason {
                return isExplicit
                    ? L("翻译服务「%@」%@", profile.displayName, reason.localizedReason)
                    : L("默认服务「%@」%@", profile.displayName, reason.localizedReason)
            }
            return L("暂无可用翻译服务")
        }
    }

    public var unavailableGuidance: String {
        L("请在翻译设置中补全配置或启用其他服务")
    }

    public var unavailableFullDescription: String {
        let head = unavailableHeadline
        return head.isEmpty ? "" : "\(head)（\(unavailableGuidance)）"
    }
}

/// 翻译全局配置：默认采用 `0600` 仅当前用户可读本地存储（免无证书签名弹窗），亦支持开启系统钥匙串加密存储
public struct TranslationSettingsConfig: Codable, Equatable, Sendable {
    public var activeProfileID: UUID?
    public var fallbackProfileID: UUID?
    public var compareProfileIDs: [UUID]
    public var targetLang: TranslationTargetLang
    /// 「翻译并原地替换」单独使用的目标语言；nil 表示跟随 `targetLang`
    public var replaceTargetLang: TranslationTargetLang?
    public var autoMergeLineBreaks: Bool
    public var preferKeychainStorage: Bool
    public var profiles: [TranslationProviderProfile]

    public init(
        activeProfileID: UUID? = nil,
        fallbackProfileID: UUID? = nil,
        compareProfileIDs: [UUID] = [],
        targetLang: TranslationTargetLang = .autoZhEn,
        replaceTargetLang: TranslationTargetLang? = nil,
        autoMergeLineBreaks: Bool = false,
        preferKeychainStorage: Bool = false,
        profiles: [TranslationProviderProfile] = Self.defaultStarterProfiles()
    ) {
        self.profiles = profiles
        self.activeProfileID = activeProfileID ?? profiles.first?.id
        self.fallbackProfileID = fallbackProfileID ?? profiles.first(where: { $0.kind == .appleNative })?.id
        self.compareProfileIDs = compareProfileIDs
        self.targetLang = targetLang
        self.replaceTargetLang = replaceTargetLang
        self.autoMergeLineBreaks = autoMergeLineBreaks
        self.preferKeychainStorage = preferKeychainStorage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 档案逐条容错：单条无法识别（未知协议 / 字段损坏）只跳过该条，绝不连坐清空其余服务配置与密钥
        let list = (try? c.decodeIfPresent([SkippableDecodable<TranslationProviderProfile>].self, forKey: .profiles))
            .map { $0.compactMap(\.value) } ?? Self.defaultStarterProfiles()
        self.profiles = list
        self.activeProfileID = (try? c.decodeIfPresent(UUID.self, forKey: .activeProfileID)) ?? list.first?.id
        self.fallbackProfileID = (try? c.decodeIfPresent(UUID.self, forKey: .fallbackProfileID))
            ?? list.first(where: { $0.kind == .appleNative })?.id
        self.compareProfileIDs = (try? c.decodeIfPresent([UUID].self, forKey: .compareProfileIDs)) ?? []
        self.targetLang = (try? c.decodeIfPresent(TranslationTargetLang.self, forKey: .targetLang)) ?? .autoZhEn
        self.replaceTargetLang = (try? c.decodeIfPresent(TranslationTargetLang.self, forKey: .replaceTargetLang))
        self.autoMergeLineBreaks = (try? c.decodeIfPresent(Bool.self, forKey: .autoMergeLineBreaks)) ?? false
        self.preferKeychainStorage = (try? c.decodeIfPresent(Bool.self, forKey: .preferKeychainStorage)) ?? false
    }

    /// 「翻译并原地替换」实际使用的目标语言：未单独设置时跟随默认目标语言
    public var effectiveReplaceTargetLang: TranslationTargetLang { replaceTargetLang ?? targetLang }

    /// 解析当前启用且参与多引擎并行对照的服务列表（最多 `CompareEngineSelection.maxParallelCount` 个，保持勾选顺序并自动去重）
    public var resolvedCompareProfiles: [TranslationProviderProfile] {
        var seen: [UUID] = []
        var out: [TranslationProviderProfile] = []
        for id in compareProfileIDs where !seen.contains(id) {
            if let hit = profiles.first(where: { $0.id == id && $0.isEnabled }) {
                seen.append(id)
                out.append(hit)
                if out.count >= CompareEngineSelection.maxParallelCount { break }
            }
        }
        return out
    }

    public static func defaultStarterProfiles() -> [TranslationProviderProfile] {
        [
            TranslationProviderProfile.makePreset(.appleNative),
            TranslationProviderProfile.makePreset(.googleFree)
        ]
    }

    /// 解析本次翻译应使用的服务：
    /// - 默认服务已就绪时直接返回；
    /// - 默认服务未就绪（如缺 API Key 或未启用）时，若有其他就绪服务则改用并附带跳过原因，若无任何就绪服务则统一返回 `.unavailable`（不再在单服务场景兜底返回未就绪的首项）。
    public func resolveDispatch(preferredID: UUID? = nil) -> TranslationDispatchResolution {
        if let pid = preferredID, let explicit = profiles.first(where: { $0.id == pid }) {
            if let reason = explicit.unreadyReason {
                return .unavailable(profile: explicit, reason: reason, isExplicit: true)
            }
            return .ready(profile: explicit, skippedDefault: nil)
        }

        let configuredDefault = activeProfileID.flatMap { id in profiles.first(where: { $0.id == id }) } ?? profiles.first
        if let def = configuredDefault, def.unreadyReason == nil {
            return .ready(profile: def, skippedDefault: nil)
        }
        if let substitute = profiles.first(where: { $0.unreadyReason == nil }) {
            let notice: SkippedDefaultServiceNotice?
            if let def = configuredDefault, let reason = def.unreadyReason, def.id != substitute.id {
                notice = SkippedDefaultServiceNotice(
                    defaultName: def.displayName,
                    reason: reason,
                    substituteName: substitute.displayName
                )
            } else {
                notice = nil
            }
            return .ready(profile: substitute, skippedDefault: notice)
        }
        return .unavailable(profile: configuredDefault, reason: configuredDefault?.unreadyReason, isExplicit: false)
    }

    public var resolvedActiveProfile: TranslationProviderProfile? {
        switch resolveDispatch() {
        case .ready(let profile, _): return profile
        case .unavailable:           return nil
        }
    }

    public static var storageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("MSnip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("translation_providers.json")
    }

    /// 轻量读取是否启用钥匙串加密（首次升级尚未写入 UserDefaults 时按需回读本地 JSON 布尔位，零钥匙串 IPC）
    public static func cachedPreferKeychainFlag() -> Bool {
        let key = "MSnip.preferKeychainStorage"
        if UserDefaults.standard.object(forKey: key) != nil { return UserDefaults.standard.bool(forKey: key) }
        let prefer = (try? Data(contentsOf: storageURL))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .flatMap { $0["preferKeychainStorage"] as? Bool } ?? false
        UserDefaults.standard.set(prefer, forKey: key)
        return prefer
    }

    public static func load(from customURL: URL? = nil, secretStore: CredentialStoring? = nil) -> TranslationSettingsConfig {
        let url = customURL ?? storageURL
        let vault = secretStore ?? (customURL == nil ? CredentialVault.shared : nil)
        let rawData = try? Data(contentsOf: url)
        guard let data = rawData,
              var decoded = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data),
              !decoded.profiles.isEmpty else {
            // 文件存在却无法解析（损坏、截断或来自不兼容版本）：先 0600 备份原件再重建默认配置，绝不静默覆盖用户密钥
            if rawData != nil { backupUnreadableFile(at: url) }
            let initial = TranslationSettingsConfig()
            if customURL == nil { initial.save(secretStore: secretStore) }
            return initial
        }
        if customURL == nil { UserDefaults.standard.set(decoded.preferKeychainStorage, forKey: "MSnip.preferKeychainStorage") }
        if decoded.preferKeychainStorage, let vault {
            for i in decoded.profiles.indices where decoded.profiles[i].apiKey.isEmpty {
                if let s = vault.readSecret(account: keychainAccount(for: decoded.profiles[i].id)), !s.isEmpty { decoded.profiles[i].apiKey = s }
            }
        }
        return decoded
    }

    @discardableResult
    public func save(to customURL: URL? = nil, secretStore: CredentialStoring? = nil) -> Bool {
        let url = customURL ?? Self.storageURL
        let vault = secretStore ?? (customURL == nil ? CredentialVault.shared : nil)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var diskCopy = self
        var credentials = CredentialFileWrite(vault: vault, useKeychain: preferKeychainStorage)
        for i in diskCopy.profiles.indices {
            let account = Self.keychainAccount(for: diskCopy.profiles[i].id)
            credentials.prepare(&diskCopy.profiles[i].apiKey, account: account)
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(diskCopy).write(to: url, options: .atomic)
        } catch {
            MSnipLog.error(.config, "Saving translation providers failed", error: error)
            return false
        }
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
        credentials.didWriteFile()
        if customURL == nil { UserDefaults.standard.set(preferKeychainStorage, forKey: "MSnip.preferKeychainStorage") }
        return true
    }

    /// 将无法解析的配置原件另存为同目录 `<名称>.unreadable-<时间戳>.json`（保持 `0600`），供用户手动找回密钥
    private static func backupUnreadableFile(at url: URL) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingPathExtension().appendingPathExtension("unreadable-\(stamp).json")
        guard !fm.fileExists(atPath: backup.path) else { return }
        do {
            try fm.copyItem(at: url, to: backup)
        } catch {
            MSnipLog.error(.config, "\(url.lastPathComponent) unreadable and backup failed; resetting to defaults", error: error)
            return
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: backup.path)
        MSnipLog.warning(.config, "\(url.lastPathComponent) unreadable; backed up as \(backup.lastPathComponent) and reset to defaults")
    }

    private static func keychainAccount(for id: UUID) -> String { "translation.profile.\(id.uuidString)" }

    /// 删除指定服务配置对应的系统钥匙串孤儿条目
    public static func deleteKeychainSecret(for profileID: UUID, secretStore: CredentialStoring? = nil) {
        let vault = secretStore ?? CredentialVault.shared
        _ = vault.deleteSecret(account: keychainAccount(for: profileID))
    }

    /// 智能补全 OpenAI 兼容接口路径（兼容用户粘贴域名、`/v1` 或完整 `/chat/completions`）
    public static func resolveChatCompletionsURL(_ raw: String) -> URL? {
        LLMProtocolHelpers.resolveOpenAIChatURL(raw)
    }

    /// 按点分路径提取任意 JSON 响应字段（如 `data.translations.0.text` 或 `data`）
    public static func extractJSONPath(_ root: Any, path: String) -> String? {
        let clean = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            return (root as? String)
        }
        var current: Any = root
        for seg in clean.split(separator: ".").map(String.init) {
            if let dict = current as? [String: Any], let next = dict[seg] {
                current = next
            } else if let arr = current as? [Any], let idx = Int(seg), arr.indices.contains(idx) {
                current = arr[idx]
            } else {
                return nil
            }
        }
        if let s = current as? String { return s }
        if let arr = current as? [String] { return arr.joined(separator: "\n") }
        return nil
    }
}

/// 数组元素级容错解码包装：元素解码失败时记为 `nil` 而非让整个数组抛错
struct SkippableDecodable<Wrapped: Decodable>: Decodable {
    let value: Wrapped?

    init(from decoder: Decoder) throws {
        value = try? Wrapped(from: decoder)
    }
}

// MARK: - 0600 本地隔离与系统钥匙串凭据仓

/// 敏感凭据存储抽象（支持生产环境系统钥匙串 `Security.framework` 与单测内存隔离实现）
public protocol CredentialStoring: Sendable {
    func readSecret(account: String) -> String?
    @discardableResult func writeSecret(_ secret: String, account: String) -> Bool
    @discardableResult func deleteSecret(account: String) -> Bool
}

/// JSON 原子写入成功后才删除钥匙串旧值，避免迁出失败时丢掉唯一副本。
struct CredentialFileWrite {
    let vault: CredentialStoring?
    let useKeychain: Bool
    private var pendingDeletes: [String] = []

    init(vault: CredentialStoring?, useKeychain: Bool) {
        self.vault = vault
        self.useKeychain = useKeychain
    }

    mutating func prepare(_ secret: inout String, account: String) {
        guard let vault else { return }
        if useKeychain && !secret.isEmpty {
            if vault.writeSecret(secret, account: account) { secret = "" }
        } else {
            pendingDeletes.append(account)
        }
    }

    func didWriteFile() {
        for account in pendingDeletes { vault?.deleteSecret(account: account) }
    }
}

/// 基于 macOS 原生 `Security` 框架的钥匙串密钥存储
public struct KeychainCredentialStore: CredentialStoring {
    public let service: String

    public init(service: String = "top.xy.msnip.credentials") {
        self.service = service
    }

    public func readSecret(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    @discardableResult
    public func writeSecret(_ secret: String, account: String) -> Bool {
        guard !secret.isEmpty else {
            return deleteSecret(account: account)
        }
        guard let encoded = secret.data(using: .utf8) else { return false }
        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let attrsToUpdate: [CFString: Any] = [
            kSecValueData: encoded
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attrsToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData] = encoded
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    public func deleteSecret(account: String) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// 线程安全内存凭据仓（供无界面自动化单测验证密钥脱敏、回填与迁移逻辑，零系统弹窗）
public final class MemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func readSecret(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    public func writeSecret(_ secret: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if secret.isEmpty {
            storage.removeValue(forKey: account)
        } else {
            storage[account] = secret
        }
        return true
    }

    @discardableResult
    public func deleteSecret(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
        return true
    }
}

/// 凭据安全工具集：提供默认钥匙串实例与当前进程代码签名稳定性检测
public enum CredentialVault {
    public static let shared: CredentialStoring = KeychainCredentialStore()

    /// 检测当前运行二进制是否具备非 Ad-hoc 的固定代码签名身份（如 `MSnip Local Signer` 或 `Developer ID`）
    public static func hasStableCodeSignature() -> Bool {
        var codeRef: SecCode?
        guard SecCodeCopySelf([], &codeRef) == errSecSuccess, let code = codeRef else { return false }
        var staticCodeRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCodeRef) == errSecSuccess,
              let staticCode = staticCodeRef else { return false }
        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any],
              info[kSecCodeInfoIdentifier as String] != nil else { return false }
        // 非 Ad-hoc 签名（如本机固定证书或 Developer ID）必包含至少一张 X.509 签名证书链
        let certs = info[kSecCodeInfoCertificates as String] as? [Any] ?? []
        return !certs.isEmpty
    }
}
