import CryptoKit
import Foundation

/// 单个翻译服务实例配置档案（可同时配置多个大模型与云翻译实例并一键切换）
public struct TranslationProviderProfile: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID { didSet { if id != oldValue { keylessVerification = nil } } }
    public var name: String
    public var kind: TranslationProviderKind { didSet { if kind != oldValue { keylessVerification = nil } } }
    public var isEnabled: Bool
    public var endpoint: String { didSet { if endpoint != oldValue { keylessVerification = nil } } }
    public var apiKey: String { didSet { if apiKey != oldValue { keylessVerification = nil } } }
    public var appIdOrSecretId: String { didSet { if appIdOrSecretId != oldValue { keylessVerification = nil } } }
    public var model: String { didSet { if model != oldValue { keylessVerification = nil } } }
    public var systemPrompt: String
    public var customHeadersJSON: String { didSet { if customHeadersJSON != oldValue { keylessVerification = nil } } }
    public var customBodyTemplate: String
    public var customResponsePath: String
    /// 上次从 `/v1/models` 拉到的模型 ID 及当时的接口地址：设置里点下拉直接选，不用每次重新拉取；接口地址改了就不再显示
    public var fetchedModels: [String]
    public var fetchedModelsEndpoint: String

    // 只保存试译时的配置摘要，读取文件时也要核对。钥匙串读取失败只属于本次加载。
    private var keylessVerification: Data?
    fileprivate var keyReadFailed = false

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, isEnabled, endpoint, apiKey, appIdOrSecretId, model, systemPrompt
        case customHeadersJSON, customBodyTemplate, customResponsePath, fetchedModels, fetchedModelsEndpoint
        case keylessVerification
    }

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
        if let saved = try? c.decode(Data.self, forKey: .keylessVerification),
           apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, saved == keylessDigest {
            keylessVerification = saved
        }
    }

    private var keylessDigest: Data? {
        let fields = [id.uuidString, kind.rawValue, endpoint, model, customHeadersJSON, appIdOrSecretId]
        guard let data = try? JSONEncoder().encode(fields) else { return nil }
        return Data(SHA256.hash(data: data))
    }

    private var validLLMEndpoint: Bool {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host else { return false }
        return !host.isEmpty
    }

    /// 已知官方服务沿用密钥校验。本地服务沿用现有免密钥规则，不需要额外试译。
    public var supportsKeylessTest: Bool {
        guard kind.isLLMProtocol, validLLMEndpoint, !isLocalNoKeyEndpoint else { return false }
        guard let preset = LLMQuickPreset.match(endpoint: endpoint) else { return true }
        return preset.group == .local
    }

    /// 仅在用户要求试译并拿到有效译文后调用。拉取模型或单纯编辑配置不能确认免密钥访问。
    package mutating func confirmKeylessTranslation() {
        guard configurationIssue == .needsVerification else { return }
        keylessVerification = keylessDigest
    }

    /// 必填鉴权或接口参数缺项（不检查 `isEnabled`；配置完备时返回 `nil`）
    public var configurationIssue: TranslationProfileUnreadyReason? {
        let ep = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let appId = appIdOrSecretId.trimmingCharacters(in: .whitespacesAndNewlines)
        if kind.isLLMProtocol {
            if keyReadFailed && key.isEmpty { return .keychainUnavailable }
            if !ep.isEmpty && !validLLMEndpoint { return .invalidEndpoint }
            if key.isEmpty && supportsKeylessTest { return keylessVerification == nil ? .needsVerification : nil }
        }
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
    case invalidEndpoint
    case missingAPIKey
    case needsVerification
    case keychainUnavailable
    case missingAppID
    case missingAppIDAndKey
    case missingBodyTemplate

    public var localizedReason: String {
        switch self {
        case .disabled:            return L("未启用")
        case .missingEndpoint:     return L("缺少接口地址")
        case .invalidEndpoint:     return L("接口地址无效，请填写完整的 HTTP 或 HTTPS 地址")
        case .missingAPIKey:       return L("缺少 API Key")
        case .needsVerification:   return L("尚未验证，请在「模型与服务」中测试并启用")
        case .keychainUnavailable: return L("无法从钥匙串读取密钥，请检查访问权限")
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

    /// 反译只是一种选择策略，未命中语种记录时使用默认目标语言。
    public var usesReverseLastSourceForReplace: Bool { replaceTargetLang == .reverseLastSource }
    public var effectiveReplaceTargetLang: TranslationTargetLang {
        guard let lang = replaceTargetLang, !lang.isReverseLastSource else { return targetLang }
        return lang
    }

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

    /// 只在准备提交的副本上标记。输入后又删掉或保存失败，都不能把读不到的旧密钥当成主动留空。
    package mutating func acceptReplacementKeys() {
        for i in profiles.indices where profiles[i].keyReadFailed && !profiles[i].apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            profiles[i].keyReadFailed = false
        }
    }

    public static let storageURL = PeeklyIdentity.supportDirectory.appendingPathComponent("translation_providers.json")
    private static let keychainPreferenceKey = "Peekly.preferKeychainStorage"

    /// 首次读取时从本地 JSON 缓存钥匙串开关，避免访问钥匙串。
    public static func cachedPreferKeychainFlag() -> Bool {
        let key = keychainPreferenceKey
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
        if customURL == nil { UserDefaults.standard.set(decoded.preferKeychainStorage, forKey: Self.keychainPreferenceKey) }
        if decoded.preferKeychainStorage, let vault {
            for i in decoded.profiles.indices where decoded.profiles[i].apiKey.isEmpty {
                do {
                    if let key = try vault.checkedSecret(account: keychainAccount(for: decoded.profiles[i].id)) {
                        decoded.profiles[i].apiKey = key
                    }
                } catch {
                    decoded.profiles[i].keyReadFailed = true
                }
            }
        }
        return decoded
    }

    @discardableResult
    public func save(to customURL: URL? = nil, secretStore: CredentialStoring? = nil,
                     previous: Self? = nil) -> Bool {
        let leaving = !preferKeychainStorage && (previous?.preferKeychainStorage == true || secretStore != nil)
        let vault = secretStore ?? (customURL == nil && (preferKeychainStorage || leaving) ? CredentialVault.shared : nil)
        var credentials = CredentialFileWrite(vault: vault, useKeychain: preferKeychainStorage, migratingOut: leaving)
        var diskCopy = self
        for i in diskCopy.profiles.indices {
            let id = diskCopy.profiles[i].id
            let prior = previous?.profiles.first { $0.id == id }
            credentials.prepare(&diskCopy.profiles[i].apiKey, account: Self.keychainAccount(for: id), previous: prior?.apiKey)
        }
        if let previous, previous.preferKeychainStorage {
            for old in previous.profiles where !profiles.contains(where: { $0.id == old.id }) {
                credentials.remove(Self.keychainAccount(for: old.id))
            }
        }
        guard credentials.save(diskCopy, to: customURL ?? Self.storageURL) else { return false }
        if customURL == nil { UserDefaults.standard.set(preferKeychainStorage, forKey: Self.keychainPreferenceKey) }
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
