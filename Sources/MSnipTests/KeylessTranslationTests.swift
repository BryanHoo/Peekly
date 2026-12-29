import Foundation
import MSnipCore

func testKeylessTranslation() {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("providers.json")
    let local = TranslationProviderProfile.makePreset(.appleNative)
    let headers = #"{"User-Agent":"fixture-agent","X-Token":"fixture-value"}"#
    let vault = MemoryCredentialStore()
    for kind in TranslationProviderKind.llmProtocolCases {
        var p = TranslationProviderProfile(name: "自定义", kind: kind, endpoint: "https://translator.example/v1",
                                           model: "test", customHeadersJSON: headers)
        let before = TranslationSettingsConfig(profiles: [p, local])
        check(p.configurationIssue == .needsVerification && !p.isConfiguredReady && before.resolvedActiveProfile == local,
              "自定义接口留空密钥时，验证前不能用于默认翻译")
        if case .unavailable(_, .needsVerification, true) = before.resolveDispatch(preferredID: p.id) {} else {
            check(false, "明确指定未验证的接口不能分发请求")
        }
        check(OCRRecognitionConfig.resolveVisionProfile(preferredID: p.id, activeID: p.id, profiles: [p]) == nil,
              "未验证的接口不能接收识字图片")
        p.rememberFetchedModels(["test"])
        check(!p.isConfiguredReady, "拉取模型不能代替试译")
        p.confirmKeylessTranslation()
        check(p.isConfiguredReady && TranslationSettingsConfig(profiles: [p, local]).resolvedActiveProfile == p,
              "通过试译后可使用该接口")
        p.name = "改名"
        p.rememberFetchedModels(["test", "another"])
        check(p.isConfiguredReady, "改显示名或刷新模型列表不应丢失验证")
        for change in [
            { (x: inout TranslationProviderProfile) in x.id = UUID() },
            { $0.endpoint += "/other" },
            { $0.kind = kind == .openAICompatible ? .openAIResponses : .openAICompatible },
            { $0.model += "-other" },
            { $0.customHeadersJSON = "{}" },
            { $0.appIdOrSecretId = "other" },
            { $0.apiKey = "temporary"; $0.apiKey = "" }
        ] as [(inout TranslationProviderProfile) -> Void] {
            var changed = p
            change(&changed)
            check(changed.configurationIssue == .needsVerification, "切换服务、请求参数或鉴权方式后应重新验证")
        }
        for useKeychain in [false, true] {
            let cfg = TranslationSettingsConfig(preferKeychainStorage: useKeychain, profiles: [p, local])
            check(cfg.save(to: url, secretStore: vault), "保存试译结果")
            let loaded = TranslationSettingsConfig.load(from: url, secretStore: vault)
            check(loaded == cfg && loaded.resolvedActiveProfile == p && loaded.profiles.first?.apiKey == "",
                  "重启后免密钥接口仍可用，且不会填充占位密钥")
        }
        do {
            let bytes = try JSONEncoder().encode(p)
            check(String(decoding: bytes, as: UTF8.self).components(separatedBy: "fixture-value").count == 2,
                  "验证记录不能重复存储请求头")
            var fields = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
            fields["endpoint"] = "https://other.example/v1"
            let modified = try JSONDecoder().decode(TranslationProviderProfile.self, from: JSONSerialization.data(withJSONObject: fields))
            check(modified.configurationIssue == .needsVerification, "修改配置文件后不能沿用别的接口的验证结果")
        } catch { check(false, "验证记录往返失败 \(error)") }
    }
    for preset in LLMQuickPreset.allCases where preset.group == .domestic || preset.group == .international {
        var official = TranslationProviderProfile(name: "服务", kind: preset.providerKind, endpoint: preset.baseURL)
        official.confirmKeylessTranslation()
        check(official.configurationIssue == .missingAPIKey && !official.supportsKeylessTest, "官方预设仍要求密钥")
    }
    for ep in ["http://192.168.1.3/v1", "http://[::1]:11434/v1", "http://studio:11434/v1", "https://desktop.local/v1"] {
        let lan = TranslationProviderProfile(name: "LAN", kind: .openAICompatible, endpoint: ep)
        check(lan.isConfiguredReady && !lan.supportsKeylessTest, "原本免密钥的本地服务无需试译")
    }
    for ep in ["https://relay.example:11434", "https://api.openai.com.example/v1", "https://relay.example/api.openai.com",
               "https://10.0.0.1.example/v1", "https://relay.example/path?port=:11434", "https://minimax-proxy.example"] {
        let remote = TranslationProviderProfile(name: "Relay", kind: .openAICompatible, endpoint: ep)
        check(remote.configurationIssue == .needsVerification && LLMQuickPreset.match(endpoint: ep) == nil,
              "中转站不能仅凭端口、路径或部分域名认作本地或官方服务")
    }
    for ep in ["https://", "not a url", "file:///tmp/v1"] {
        let malformed = TranslationProviderProfile(name: "无效地址", kind: .openAICompatible, endpoint: ep)
        check(malformed.configurationIssue == .invalidEndpoint && !malformed.supportsKeylessTest,
              "无效的接口地址不应误报缺少密钥")
    }
    check(!TranslationProviderProfile.makePreset(.microsoft).supportsKeylessTest, "传统翻译服务不参与免密钥试译")
}
