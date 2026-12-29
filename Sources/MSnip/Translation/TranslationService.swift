import AppKit
import Foundation
import MSnipCore
import NaturalLanguage

/// 统一翻译调度中心：
/// 负责路由 macOS 原生免费离线模型、通用大模型流式接口及国内/国际主流云翻译，并支持主备引擎自动容灾回退与连通性测速。
@MainActor
final class TranslationService {
    static let shared = TranslationService()

    final class RunResult: Sendable {
        let translatedText: String
        let providerName: String
        let profileID: UUID?
        let usedFallback: Bool
        let elapsedMs: Int
        let skippedDefault: SkippedDefaultServiceNotice?

        init(
            translatedText: String,
            providerName: String,
            profileID: UUID?,
            usedFallback: Bool,
            elapsedMs: Int,
            skippedDefault: SkippedDefaultServiceNotice? = nil
        ) {
            self.translatedText = translatedText; self.providerName = providerName
            self.profileID = profileID; self.usedFallback = usedFallback; self.elapsedMs = elapsedMs
            self.skippedDefault = skippedDefault
        }
    }

    struct BatchRunResult: Sendable {
        let lines: [String]
        let providerName: String
        let profileID: UUID?
        let skippedDefault: SkippedDefaultServiceNotice?
    }

    private(set) var settings: TranslationSettingsConfig {
        didSet {
            // 关闭反译时同步清空各应用的语种，重新开启时从下一次成功翻译开始记录。
            if !settings.usesReverseLastSourceForReplace { reverseLanguageMemory = ReplaceReverseLanguageMemory() }
        }
    }
    private var reverseLanguageMemory = ReplaceReverseLanguageMemory()

    var onSettingsChanged: (() -> Void)?

    private init() {
        self.settings = TranslationSettingsConfig.load()
    }

    func reloadFromDisk() {
        self.settings = TranslationSettingsConfig.load()
        onSettingsChanged?()
    }

    @inline(never)
    @discardableResult
    func updateSettings(_ mutate: (inout TranslationSettingsConfig) -> Void) -> Bool {
        var next = settings
        mutate(&next)
        guard next != settings else { return true }
        guard next.save(previous: settings) else { return false }
        settings = next
        onSettingsChanged?()
        return true
    }

    enum ServiceError: LocalizedError {
        case llmRequiredForMode(TranslationTaskMode)
        case unavailableService(String)

        var errorDescription: String? {
            switch self {
            case .llmRequiredForMode(let mode):
                return L("「%@」模式需要大模型服务，点击右上角设置添加大模型或切回「翻译」", mode.title)
            case .unavailableService(let msg):
                return msg
            }
        }
    }

    @inline(never)
    var selectableProfiles: [TranslationProviderProfile] {
        settings.profiles.filter { $0.unreadyReason == nil }
    }

    @inline(never)
    var firstReadyLLMProfile: TranslationProviderProfile? {
        // 当前服务是大模型但没启用或没填好 Key 时，不能用它，改找下一个配好的大模型
        if let active = settings.resolvedActiveProfile, active.kind.isLLMProtocol, active.isEnabled, active.isConfiguredReady { return active }
        return settings.profiles.first { $0.isEnabled && $0.isConfiguredReady && $0.kind.isLLMProtocol }
    }

    /// 流式/整段文本翻译（供双栏对照窗与轻量文本翻译浮窗使用，主引擎报错时自动无缝切换备选引擎）
    func translateDocument(
        text: String,
        sourceOverride: TranslationSourceLang? = nil,
        targetOverride: TranslationTargetLang? = nil,
        mode: TranslationTaskMode = .translate,
        profileOverrideID: UUID? = nil,
        hostWindow: NSWindow? = nil,
        onStreamChunk: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> RunResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return RunResult(translatedText: "", providerName: "", profileID: nil, usedFallback: false, elapsedMs: 0)
        }

        let source = sourceOverride ?? .auto
        let target = targetOverride ?? settings.targetLang
        var (primary, skippedDefault) = try resolveReadyDispatch(preferredID: profileOverrideID)
        if mode.requiresLLM && !primary.kind.isLLMProtocol {
            if let llm = firstReadyLLMProfile {
                primary = llm
            } else {
                throw ServiceError.llmRequiredForMode(mode)
            }
        }
        let t0 = ProcessInfo.processInfo.systemUptime

        do {
            let out = try await runSingleDocument(
                text: trimmed,
                source: source,
                target: target,
                mode: mode,
                profile: primary,
                hostWindow: hostWindow,
                onStreamChunk: onStreamChunk
            )
            let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
            return RunResult(
                translatedText: out,
                providerName: primary.displayName,
                profileID: primary.id,
                usedFallback: false,
                elapsedMs: ms,
                skippedDefault: skippedDefault
            )
        } catch let primaryError {
            if Task.isCancelled || primaryError is CancellationError || (primaryError as? URLError)?.code == .cancelled {
                throw primaryError
            }
            MSnipLog.warning(.translation, "Translation provider kind=\(primary.kind.rawValue) failed", error: primaryError)
            if let fb = resolveReadyFallback(excluding: primary.id), (!mode.requiresLLM || fb.kind.isLLMProtocol) {
                do {
                    let out = try await runSingleDocument(
                        text: trimmed,
                        source: source,
                        target: target,
                        mode: mode,
                        profile: fb,
                        hostWindow: hostWindow,
                        onStreamChunk: onStreamChunk
                    )
                    let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                    MSnipLog.info(.translation, "Fallback provider kind=\(fb.kind.rawValue) succeeded in \(ms) ms")
                    return RunResult(
                        translatedText: out,
                        providerName: fb.displayName,
                        profileID: fb.id,
                        usedFallback: true,
                        elapsedMs: ms,
                        skippedDefault: skippedDefault
                    )
                } catch let fbError {
                    if Task.isCancelled || fbError is CancellationError || (fbError as? URLError)?.code == .cancelled {
                        throw fbError
                    }
                    MSnipLog.error(.translation, "Fallback provider kind=\(fb.kind.rawValue) also failed", error: fbError)
                    // 备选引擎也失败时保留主引擎的真实错误（如 401 密钥失效），避免被系统版本/语言包提示掩盖
                    throw primaryError
                }
            }
            throw primaryError
        }
    }

    /// 专供多引擎并行对照卡片调用：严格请求指定引擎本身、不做跨引擎回退，保留各引擎真实对比结果与耗时
    func translateExplicitProfile(
        text: String,
        sourceOverride: TranslationSourceLang? = nil,
        targetOverride: TranslationTargetLang? = nil,
        mode: TranslationTaskMode = .translate,
        profile: TranslationProviderProfile,
        hostWindow: NSWindow? = nil,
        onStreamChunk: (@MainActor @Sendable (String) -> Void)? = nil
    ) async throws -> RunResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return RunResult(translatedText: "", providerName: profile.displayName, profileID: profile.id, usedFallback: false, elapsedMs: 0)
        }
        if let issue = profile.configurationIssue {
            let unavail = TranslationDispatchResolution.unavailable(profile: profile, reason: issue, isExplicit: true)
            throw ServiceError.unavailableService(unavail.unavailableFullDescription)
        }
        if mode.requiresLLM && !profile.kind.isLLMProtocol {
            throw ServiceError.llmRequiredForMode(mode)
        }
        let source = sourceOverride ?? .auto
        let target = targetOverride ?? settings.targetLang
        let t0 = ProcessInfo.processInfo.systemUptime
        let out = try await runSingleDocument(
            text: trimmed,
            source: source,
            target: target,
            mode: mode,
            profile: profile,
            hostWindow: hostWindow,
            onStreamChunk: onStreamChunk
        )
        let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
        return RunResult(translatedText: out, providerName: profile.displayName, profileID: profile.id, usedFallback: false, elapsedMs: ms)
    }

    /// 多行对齐批量翻译（供截图页内原位覆盖翻译 `OverlayInPlaceTranslate` 使用；大模型引擎支持 `onPartial` 流式增量回填）
    func translateBatchLines(
        lines: [String],
        sourceOverride: TranslationSourceLang? = nil,
        targetOverride: TranslationTargetLang? = nil,
        hostWindow: NSWindow? = nil,
        onPartial: (@MainActor (LLMProtocolHelpers.PartialBatchParse) -> Void)? = nil
    ) async throws -> BatchRunResult {
        guard !lines.isEmpty else {
            return BatchRunResult(lines: [], providerName: "", profileID: nil, skippedDefault: nil)
        }
        let source = sourceOverride ?? .auto
        let target = targetOverride ?? settings.targetLang
        let (primary, skippedDefault) = try resolveReadyDispatch(preferredID: nil)
        do {
            let res = try await runBatch(lines: lines, source: source, target: target, profile: primary, hostWindow: hostWindow, onPartial: onPartial)
            return BatchRunResult(lines: res, providerName: primary.displayName, profileID: primary.id, skippedDefault: skippedDefault)
        } catch let primaryError {
            if Task.isCancelled || primaryError is CancellationError || (primaryError as? URLError)?.code == .cancelled {
                throw primaryError
            }
            MSnipLog.warning(.translation, "Batch translation provider kind=\(primary.kind.rawValue) failed", error: primaryError)
            if let fb = resolveReadyFallback(excluding: primary.id) {
                do {
                    let res = try await runBatch(lines: lines, source: source, target: target, profile: fb, hostWindow: hostWindow, onPartial: onPartial)
                    return BatchRunResult(lines: res, providerName: L("%@ (自动回退)", fb.displayName), profileID: fb.id, skippedDefault: skippedDefault)
                } catch let fbError {
                    if Task.isCancelled || fbError is CancellationError || (fbError as? URLError)?.code == .cancelled {
                        throw fbError
                    }
                    MSnipLog.error(.translation, "Batch fallback provider kind=\(fb.kind.rawValue) also failed", error: fbError)
                    throw primaryError
                }
            }
            throw primaryError
        }
    }

    private func resolveReadyFallback(excluding primaryID: UUID) -> TranslationProviderProfile? {
        guard let fbID = settings.fallbackProfileID, fbID != primaryID,
              let fb = settings.profiles.first(where: { $0.id == fbID && $0.isEnabled && $0.isConfiguredReady }) else { return nil }
        if fb.kind == .appleNative && !AppleNativeTranslator.isSupportedOnCurrentOS { return nil }
        return fb
    }

    /// 设置面板一键连通性与延迟测试
    func testConnectivity(
        profile: TranslationProviderProfile,
        hostWindow: NSWindow?
    ) async -> (ok: Bool, message: String) {
        let issue = profile.configurationIssue
        if let issue, issue != .needsVerification {
            let reason = TranslationDispatchResolution.unavailable(profile: profile, reason: issue, isExplicit: true)
            return (false, reason.unavailableHeadline)
        }
        if profile.kind.isLLMProtocol && LLMTranslator.customHeaders(profile.customHeadersJSON) == nil {
            return (false, L("请求头应为 JSON 对象，名称和值都要用双引号"))
        }
        let t0 = ProcessInfo.processInfo.systemUptime
        do {
            let sample = "Screenshot translation is ready."
            let out = try await runSingleDocument(
                text: sample,
                source: .en,
                target: .zhHans,
                profile: profile,
                hostWindow: hostWindow,
                onStreamChunk: nil
            )
            let translated = out.trimmingCharacters(in: .whitespacesAndNewlines)
            if profile.kind.isLLMProtocol && (translated.isEmpty || translated == sample) {
                throw LLMTranslator.LLMError.emptyResponse
            }
            let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
            return (true, L("%@ ms · 示例译文：%@", ms, out))
        } catch LLMTranslator.LLMError.httpError(_, let detail) where profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.requiresAPIKey(detail) {
            return (false, L("接口要求提供 API 密钥，请填写后重试"))
        } catch LLMTranslator.LLMError.httpError(let code, _) where code == 401 || code == 403 {
            return (false, L("接口拒绝访问（HTTP %@），请检查请求头和鉴权要求", code))
        } catch LLMTranslator.LLMError.httpError(404, _) {
            return (false, L("找不到接口或模型（HTTP 404），请检查地址和模型名称"))
        } catch LLMTranslator.LLMError.httpError(200, let message) {
            return (false, L("翻译接口返回错误：%@", message))
        } catch LLMTranslator.LLMError.httpError(let code, _) where (500...599).contains(code) {
            return (false, L("服务端出错（HTTP %@），请稍后重试", code))
        } catch URLError.timedOut {
            return (false, L("连接超时，请检查网络和接口地址"))
        } catch URLError.notConnectedToInternet, URLError.networkConnectionLost {
            return (false, L("网络连接已断开，请检查网络后重试"))
        } catch URLError.cannotFindHost, URLError.cannotConnectToHost, URLError.dnsLookupFailed {
            return (false, L("无法连接到服务，请检查接口地址"))
        } catch {
            return (false, L("✗ 测试失败：%@", error.localizedDescription))
        }
    }

    /// 401 和 403 也可能只是缺少自定义请求头，仅在接口明确说明缺少密钥时引导补填。
    private static func requiresAPIKey(_ detail: String) -> Bool {
        let message = detail.lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        return ["missing api key", "api key is required", "api key required", "didn't provide an api key",
                "缺少 api key", "缺少 api 密钥"].contains { message.contains($0) }
    }

    private func resolveReadyDispatch(preferredID: UUID?) throws -> (profile: TranslationProviderProfile, skippedDefault: SkippedDefaultServiceNotice?) {
        let resolution = settings.resolveDispatch(preferredID: preferredID)
        switch resolution {
        case .ready(let profile, let skipped):
            return (profile, skipped)
        case .unavailable:
            throw ServiceError.unavailableService(resolution.unavailableFullDescription)
        }
    }

    private func runSingleDocument(
        text: String,
        source: TranslationSourceLang,
        target: TranslationTargetLang,
        mode: TranslationTaskMode = .translate,
        profile: TranslationProviderProfile,
        hostWindow: NSWindow?,
        onStreamChunk: (@MainActor @Sendable (String) -> Void)?
    ) async throws -> String {
        switch profile.kind {
        case .appleNative:
            let paragraphs = text.components(separatedBy: "\n")
            let nonEmptyIdx = paragraphs.indices.filter { !paragraphs[$0].trimmingCharacters(in: .whitespaces).isEmpty }
            let inputs = nonEmptyIdx.map { paragraphs[$0] }
            let translated = try await AppleNativeTranslator.translateBatch(lines: inputs, source: source, target: target, hostWindow: hostWindow)
            var merged = paragraphs
            for (k, origIdx) in nonEmptyIdx.enumerated() where translated.indices.contains(k) {
                merged[origIdx] = translated[k]
            }
            let finalStr = merged.joined(separator: "\n")
            onStreamChunk?(finalStr)
            return finalStr
        case .openAICompatible, .openAIResponses, .anthropicCompatible, .geminiNative:
            return try await LLMTranslator.translateStream(
                text: text,
                source: source,
                target: target,
                mode: mode,
                profile: profile,
                onChunk: onStreamChunk.map { cb in
                    { @Sendable chunk in Task { @MainActor in cb(chunk) } }
                }
            )
        case .googleFree, .microsoft, .tencent, .baidu, .youdao, .caiyun, .niutrans, .deepl, .customWebhook:
            // 仅送出非空行并按原索引回填，彻底杜绝空行引发腾讯云报错或百度/有道/DeepLX 尾部残留未译原文
            let paragraphs = text.components(separatedBy: "\n")
            let nonEmptyIdx = paragraphs.indices.filter { !paragraphs[$0].trimmingCharacters(in: .whitespaces).isEmpty }
            guard !nonEmptyIdx.isEmpty else { onStreamChunk?(""); return "" }
            let inputs = nonEmptyIdx.map { paragraphs[$0] }
            let translated = try await CloudAPITranslator.translateLines(lines: inputs, source: source, target: target, profile: profile)
            var merged = paragraphs
            for (k, origIdx) in nonEmptyIdx.enumerated() where translated.indices.contains(k) {
                merged[origIdx] = translated[k]
            }
            let joined = merged.joined(separator: "\n")
            onStreamChunk?(joined)
            return joined
        }
    }

    private func runBatch(
        lines: [String],
        source: TranslationSourceLang,
        target: TranslationTargetLang,
        profile: TranslationProviderProfile,
        hostWindow: NSWindow?,
        onPartial: (@MainActor (LLMProtocolHelpers.PartialBatchParse) -> Void)?
    ) async throws -> [String] {
        switch profile.kind {
        case .appleNative:
            return try await AppleNativeTranslator.translateBatch(lines: lines, source: source, target: target, hostWindow: hostWindow)
        case .openAICompatible, .openAIResponses, .anthropicCompatible, .geminiNative:
            return try await LLMTranslator.translateBatchLines(
                lines: lines,
                source: source,
                target: target,
                profile: profile,
                onPartial: onPartial.map { cb in
                    { @Sendable parsed in Task { @MainActor in cb(parsed) } }
                }
            )
        case .googleFree, .microsoft, .tencent, .baidu, .youdao, .caiyun, .niutrans, .deepl, .customWebhook:
            return try await CloudAPITranslator.translateLines(lines: lines, source: source, target: target, profile: profile)
        }
    }

    static func appMemoryKey(for app: NSRunningApplication?) -> String? {
        guard let app, !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !TextTranslationPipeline.isSensitiveBundleID(app.bundleIdentifier) else { return nil }
        if let bid = app.bundleIdentifier, !bid.isEmpty { return bid }
        return app.bundleURL?.path
    }

    /// 检测一段文本的高置信度语言代码，供「按上次译文反译」记录与草稿语种比对复用
    static func detectReliableSourceLanguage(
        text: String,
        explicitSource: TranslationSourceLang = .auto
    ) -> String? {
        if let explicit = explicitSource.appleIdentifier { return explicit }
        let sample = String(text.prefix(600))
        // 短回复优先利用假名、谚文和汉字，不能把现有推断器的英文兜底当成可靠识别结果。
        let guess = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: sample).sourceApple
        if guess == "ja" || guess == "ko" { return guess }
        guard let threshold = ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: sample) else {
            return guess == "zh-Hans" ? guess : nil
        }
        let normalized = TranslationTargetLang.normalizedForLanguageDetection(sample)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(normalized.isEmpty ? sample : normalized)
        guard let dom = recognizer.dominantLanguage, dom != .undetermined,
              (recognizer.languageHypotheses(withMaximum: 1)[dom] ?? 0) >= threshold else {
            return nil
        }
        switch dom {
        case .simplifiedChinese:  return "zh-Hans"
        case .traditionalChinese: return "zh-Hant"
        default:                  return dom.rawValue
        }
    }

    func recordReadTranslation(
        appKey: String?,
        sourceText: String,
        explicitSource: TranslationSourceLang = .auto
    ) {
        guard settings.usesReverseLastSourceForReplace, let appKey, !appKey.isEmpty else { return }
        let code = Self.detectReliableSourceLanguage(text: sourceText, explicitSource: explicitSource)
        reverseLanguageMemory.record(appKey: appKey, detectedSourceCode: code)
    }

    func resolveReplaceTarget(
        appKey: String?,
        draftText: String
    ) -> (target: TranslationTargetLang, reversedFromMemory: Bool) {
        guard settings.usesReverseLastSourceForReplace else {
            return (settings.effectiveReplaceTargetLang, false)
        }
        let draftCode = Self.detectReliableSourceLanguage(text: draftText)
        return reverseLanguageMemory.resolveReplaceTarget(
            settings: settings,
            appKey: appKey,
            draftLangCode: draftCode
        )
    }
}
