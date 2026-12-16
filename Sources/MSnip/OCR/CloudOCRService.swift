import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MSnipCore
import UniformTypeIdentifiers

/// 统一多引擎 OCR 文字识别调度器：
/// 覆盖视觉大模型、百度智能云 OCR（高精度）、腾讯云 OCR（TC3 签名）、有道智云 OCR（V3 签名）与通用自定义 HTTP OCR 适配器。
enum CloudOCRService {
    enum OCRError: LocalizedError {
        case badConfig(String)
        case apiError(String)
        case emptyResult

        var errorDescription: String? {
            switch self {
            case .badConfig(let m): return m
            case .apiError(let m):  return L("OCR 接口返回错误：%@", m)
            case .emptyResult:      return L("未识别到有效文字")
            }
        }
    }

    private final class BaiduTokenBox: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: (token: String, expiresAt: Date)] = [:]

        func get(for key: String) -> String? {
            lock.withLock {
                guard let hit = cache[key], hit.expiresAt > Date().addingTimeInterval(120) else { return nil }
                return hit.token
            }
        }

        func set(_ token: String, ttl: TimeInterval, for key: String) {
            lock.withLock { cache[key] = (token, Date().addingTimeInterval(ttl)) }
        }

        func invalidate(for key: String) {
            lock.withLock { _ = cache.removeValue(forKey: key) }
        }
    }
    private static let baiduTokens = BaiduTokenBox()

    static func recognizeText(
        image: CGImage,
        engine: OCREngineKind,
        config: OCRRecognitionConfig,
        activeProfileID: UUID?,
        profiles: [TranslationProviderProfile]
    ) async throws -> VisionLLMOCROutcome {
        do {
            return try await performRecognizeText(
                image: image, engine: engine, config: config, activeProfileID: activeProfileID, profiles: profiles
            )
        } catch {
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                MSnipLog.warning(.ocr, "Cloud OCR engine=\(engine.rawValue) failed", error: error)
            }
            throw error
        }
    }

    private static func performRecognizeText(
        image: CGImage,
        engine: OCREngineKind,
        config: OCRRecognitionConfig,
        activeProfileID: UUID?,
        profiles: [TranslationProviderProfile]
    ) async throws -> VisionLLMOCROutcome {
        let t0 = CFAbsoluteTimeGetCurrent()
        if engine == .visionLLM {
            return try await VisionLLMOCRService.recognizeText(
                image: image, config: config, activeProfileID: activeProfileID, profiles: profiles
            )
        }
        if engine == .appleVision {
            throw OCRError.badConfig(L("Apple 离线 Vision 请走本地管线"))
        }

        var baiduToken: String?
        var baiduCacheKey = ""
        if engine == .baiduOCR {
            let ak = config.baiduAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let sk = config.baiduSecretKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ak.isEmpty, !sk.isEmpty else {
                throw OCRError.badConfig(L("请先在「设置 → 识字与翻译」填写百度 OCR API Key 与 Secret Key"))
            }
            baiduCacheKey = "\(ak):\(sk)"
            baiduToken = try await fetchBaiduAccessToken(apiKey: ak, secretKey: sk)
        }

        let req = try buildCloudOCRRequest(image: image, engine: engine, config: config, baiduToken: baiduToken)
        let (data, resp) = try await CloudRequestHelper.session.data(for: req)
        let (text, provider) = try parseCloudOCRResponse(
            data: data, resp: resp, engine: engine, config: config, baiduCacheKey: baiduCacheKey
        )
        return makeOutcome(text: text, provider: provider, t0: t0)
    }

    private static func buildCloudOCRRequest(
        image: CGImage,
        engine: OCREngineKind,
        config: OCRRecognitionConfig,
        baiduToken: String?
    ) throws -> URLRequest {
        switch engine {
        case .baiduOCR:
            guard let imgPayload = VisionLLMOCRService.encodeForUpload(image: image, maxLongSide: 2048, maxBytes: 2_600_000) else {
                throw OCRError.apiError(L("图片编码失败"))
            }
            return try buildBaiduOCRRequest(imgPayload: imgPayload, token: baiduToken ?? "")
        case .tencentOCR:
            return try buildTencentOCRRequest(image: image, secretID: config.tencentSecretID, secretKey: config.tencentSecretKey, region: config.tencentRegion)
        case .youdaoOCR:
            return try buildYoudaoOCRRequest(image: image, appKey: config.youdaoAppKey, appSecret: config.youdaoAppSecret)
        case .customHTTP:
            return try buildCustomHTTPOCRRequest(image: image, config: config)
        default:
            throw OCRError.badConfig(L("Apple 离线 Vision 请走本地管线"))
        }
    }

    private static func parseCloudOCRResponse(
        data: Data,
        resp: URLResponse,
        engine: OCREngineKind,
        config: OCRRecognitionConfig,
        baiduCacheKey: String
    ) throws -> (String, String) {
        if engine == .customHTTP {
            return (try parseCustomHTTPOCRResponse(data: data, resp: resp, path: config.customResponsePath), L("自定义 OCR"))
        }
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw OCRError.apiError("HTTP \(http.statusCode)")
        }
        let invalidMsg: String = switch engine {
        case .baiduOCR:   L("百度 OCR 响应解析失败")
        case .tencentOCR: L("腾讯 OCR 响应异常")
        default:          L("有道 OCR 响应异常")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OCRError.apiError(invalidMsg)
        }
        switch engine {
        case .baiduOCR:   return (try parseBaiduOCRResponse(obj, cacheKey: baiduCacheKey), L("百度 OCR"))
        case .tencentOCR: return (try parseTencentOCRResponse(obj), L("腾讯 OCR"))
        default:          return (try parseYoudaoOCRResponse(obj), L("有道 OCR"))
        }
    }

    private static func makeOutcome(text: String, provider: String, t0: CFAbsoluteTime) -> VisionLLMOCROutcome {
        let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()))
        return VisionLLMOCROutcome(text: text, providerName: provider, elapsedMs: ms)
    }

    // MARK: - 百度智能云 OCR (OAuth2 Token 自动缓存 + 高精度版 accurate_basic)

    private static func buildBaiduOCRRequest(imgPayload: EncodedUploadImage, token: String) throws -> URLRequest {
        guard let url = URL(string: "https://aip.baidubce.com/rest/2.0/ocr/v1/accurate_basic?access_token=\(CloudRequestHelper.formEncode(token))") else {
            throw OCRError.badConfig(L("百度 OCR 地址无效"))
        }
        return CloudRequestHelper.makeFormPostRequest(url: url, pairs: [("image", imgPayload.data.base64EncodedString())], timeout: 25)
    }

    private static func parseBaiduOCRResponse(_ obj: [String: Any], cacheKey: String) throws -> String {
        if let code = obj["error_code"] as? Int, code == 110 || code == 111 { baiduTokens.invalidate(for: cacheKey) }
        if let errMsg = obj["error_msg"] as? String { throw OCRError.apiError(errMsg) }
        guard let arr = obj["words_result"] as? [[String: Any]] else { throw OCRError.emptyResult }
        let lines = arr.compactMap { $0["words"] as? String }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { throw OCRError.emptyResult }
        return lines.joined(separator: "\n")
    }

    private static func fetchBaiduAccessToken(apiKey: String, secretKey: String) async throws -> String {
        let cacheKey = "\(apiKey):\(secretKey)"
        if let cached = baiduTokens.get(for: cacheKey) { return cached }

        let q = "grant_type=client_credentials&client_id=\(CloudRequestHelper.formEncode(apiKey))&client_secret=\(CloudRequestHelper.formEncode(secretKey))"
        guard let url = URL(string: "https://aip.baidubce.com/oauth/2.0/token?\(q)") else { throw OCRError.badConfig(L("百度鉴权地址无效")) }
        var req = URLRequest(url: url, timeoutInterval: 15); req.httpMethod = "POST"
        let (data, _) = try await CloudRequestHelper.session.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw OCRError.apiError(L("百度鉴权响应异常")) }
        if let tok = obj["access_token"] as? String, !tok.isEmpty {
            let ttl = (obj["expires_in"] as? TimeInterval) ?? 86400
            baiduTokens.set(tok, ttl: ttl, for: cacheKey)
            return tok
        }
        throw OCRError.apiError((obj["error_description"] as? String) ?? L("百度鉴权失败，请检查 API Key / Secret Key"))
    }

    // MARK: - 腾讯云 OCR (GeneralAccurateOCR · TC3-HMAC-SHA256)

    private static func parseTencentOCRResponse(_ root: [String: Any]) throws -> String {
        guard let resp = root["Response"] as? [String: Any] else { throw OCRError.apiError(L("腾讯 OCR 响应异常")) }
        if let err = resp["Error"] as? [String: Any], let msg = err["Message"] as? String { throw OCRError.apiError(msg) }
        let dets = (resp["TextDetections"] as? [[String: Any]]) ?? []
        let lines = dets.compactMap { $0["DetectedText"] as? String }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { throw OCRError.emptyResult }
        return lines.joined(separator: "\n")
    }

    private static func buildTencentOCRRequest(image: CGImage, secretID: String, secretKey: String, region: String) throws -> URLRequest {
        let sid = secretID.trimmingCharacters(in: .whitespacesAndNewlines)
        let skey = secretKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, !skey.isEmpty else { throw OCRError.badConfig(L("请先在「设置 → 识字与翻译」填写腾讯云 SecretId 与 SecretKey")) }
        guard let imgPayload = VisionLLMOCRService.encodeForUpload(image: image, maxLongSide: 2048, maxBytes: 3_500_000) else { throw OCRError.apiError(L("图片编码失败")) }
        let trimmedReg = region.trimmingCharacters(in: .whitespacesAndNewlines)
        return try CloudRequestHelper.makeTencentTC3Request(
            host: "ocr.tencentcloudapi.com", service: "ocr", action: "GeneralAccurateOCR", version: "2018-11-19",
            region: trimmedReg.isEmpty ? "ap-guangzhou" : trimmedReg,
            secretID: sid, secretKey: skey,
            payload: ["ImageBase64": imgPayload.data.base64EncodedString()],
            timeout: 25
        )
    }

    // MARK: - 有道智云 OCR (ocrapi · V3 SHA256 签名)

    private static func parseYoudaoOCRResponse(_ obj: [String: Any]) throws -> String {
        if let code = obj["errorCode"] as? String, code != "0" { throw OCRError.apiError("errorCode \(code)") }
        let regions = ((obj["Result"] as? [String: Any])?["regions"] as? [[String: Any]]) ?? []
        let lines = regions.flatMap { ($0["lines"] as? [[String: Any]]) ?? [] }.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { throw OCRError.emptyResult }
        return lines.joined(separator: "\n")
    }

    private static func buildYoudaoOCRRequest(image: CGImage, appKey: String, appSecret: String) throws -> URLRequest {
        let ak = appKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let sec = appSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ak.isEmpty, !sec.isEmpty else { throw OCRError.badConfig(L("请先在「设置 → 识字与翻译」填写有道智云应用 ID 与密钥")) }
        guard let imgPayload = VisionLLMOCRService.encodeForUpload(image: image, maxLongSide: 2048, maxBytes: 2_600_000) else { throw OCRError.apiError(L("图片编码失败")) }
        let b64 = imgPayload.data.base64EncodedString()
        return CloudRequestHelper.makeYoudaoV3Request(
            url: URL(string: "https://openapi.youdao.com/ocrapi")!,
            appKey: ak, appSecret: sec, signSource: b64,
            extraPairs: [("img", b64), ("langType", "auto"), ("detectType", "10012"), ("imageType", "1"), ("docType", "json")],
            timeout: 25
        )
    }

    // MARK: - 通用自定义 HTTP OCR 适配器（支持 PaddleOCR / RapidOCR / Umi-OCR / 阿里云 / 火山等任意接口）

    private static func parseCustomHTTPOCRResponse(data: Data, resp: URLResponse, path: String) throws -> String {
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let snippet = LLMProtocolHelpers.utf8Snippet(data, maxBytes: 240)
            let msg = LLMProtocolHelpers.extractErrorMessage(from: data) ?? (snippet.isEmpty ? "HTTP \(http.statusCode)" : snippet)
            throw OCRError.apiError("HTTP \(http.statusCode): \(msg)")
        }
        guard let text = OCRRecognitionConfig.extractCustomOCRText(from: data, path: path) else {
            throw OCRError.apiError(L("未能按路径「%@」提取到文字", path))
        }
        return text
    }

    private static func buildCustomHTTPOCRRequest(image: CGImage, config: OCRRecognitionConfig) throws -> URLRequest {
        let ep = config.customEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ep.isEmpty, let url = URL(string: ep) else { throw OCRError.badConfig(L("请先填写有效的自定义 OCR 接口 URL")) }
        guard let imgPayload = VisionLLMOCRService.encodeForUpload(image: image, maxLongSide: 2048, maxBytes: 2_800_000) else { throw OCRError.apiError(L("图片编码失败")) }
        let b64 = imgPayload.data.base64EncodedString()
        let tpl = config.customBodyTemplate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "{\"base64\": \"{{image_base64}}\"}"
            : config.customBodyTemplate
        let bodyStr = tpl
            .replacingOccurrences(of: "{{image_data_uri}}", with: "data:\(imgPayload.mimeType);base64,\(b64)")
            .replacingOccurrences(of: "{{image_base64}}", with: b64)
        var req = URLRequest(url: url, timeoutInterval: 30)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        LLMTranslator.applyCustomHeaders(config.customHeadersJSON, to: &req)
        req.httpBody = bodyStr.data(using: .utf8)
        return req
    }
}

// MARK: - 多模态大模型识字服务

/// 视觉大模型 OCR 识别结果
struct VisionLLMOCROutcome: Sendable {
    let text: String
    let providerName: String
    let elapsedMs: Int
}

/// 体积受控的上传图片载荷（优先清晰 PNG，超限时自动平滑降级高质量 JPEG，杜绝触发百度 4MB / Claude 5MB / 腾讯 7MB 限制）
struct EncodedUploadImage: Sendable {
    let data: Data
    let mimeType: String
    let fileExtension: String
}

/// 统一多模态视觉大模型调用层（OpenAI Chat / OpenAI Responses / Anthropic Messages / Gemini Native），
/// 同时服务于「AI 视觉增强识字 (OCR)」与「LaTeX 公式识别」，避免四协议请求与流式兜底代码重复。
enum VisionLLMOCRService {
    enum VisionError: LocalizedError {
        case imageEncodeFailed
        case missingProfile
        case invalidEndpoint(String)
        case httpError(Int, String)
        case emptyResult

        var errorDescription: String? {
            switch self {
            case .imageEncodeFailed:       return L("截图编码失败")
            case .missingProfile:          return L("尚未配置可用的 AI 大模型接口，请前往「设置 → 模型与服务」添加")
            case .invalidEndpoint(let ep): return L("无效的视觉大模型接口地址：%@", ep)
            case .httpError(let c, let m): return L("视觉模型请求失败 (HTTP %@)：%@", c, m)
            case .emptyResult:             return L("视觉大模型未返回可识别文本")
            }
        }
    }

    private static let ocrSystemPrompt = """
    You are a high-precision OCR engine. Transcribe ALL visible text in the image faithfully and verbatim.
    Rules:
    - Output ONLY the extracted text directly with no reasoning, explanations, commentary, or outer markdown fences.
    - Preserve original language, paragraph structure, code indentation, and punctuation accurately.
    - If the image contains a structured table, format it cleanly as a Markdown table.
    - If the image contains inline mathematical formulas, transcribe them cleanly in standard LaTeX.
    """

    @MainActor
    static func availableVisionLLMProfiles() -> [TranslationProviderProfile] {
        TranslationService.shared.settings.profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol }
    }

    static func recognizeText(
        image: CGImage,
        config: OCRRecognitionConfig,
        activeProfileID: UUID?,
        profiles: [TranslationProviderProfile]
    ) async throws -> VisionLLMOCROutcome {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let profile = OCRRecognitionConfig.resolveVisionProfile(
            preferredID: config.visionProfileID,
            activeID: activeProfileID,
            profiles: profiles
        ) else {
            throw VisionError.missingProfile
        }
        guard let payload = encodeForUpload(image: image, maxLongSide: 2048, maxBytes: 2_800_000) else {
            throw VisionError.imageEncodeFailed
        }
        let raw = try await callMultimodalVisionLLM(
            imageData: payload.data,
            mimeType: payload.mimeType,
            systemPrompt: ocrSystemPrompt,
            userPrompt: "Extract all visible text from this screenshot:",
            profile: profile,
            modelOverride: config.visionModelOverride,
            maxTokens: 4096,
            disableThinking: true
        )
        let cleaned = stripOuterFenceIfNeeded(raw)
        guard !cleaned.isEmpty else { throw VisionError.emptyResult }
        let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()))
        let modelTag = config.visionModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = modelTag.isEmpty ? profile.displayName : "\(profile.displayName) · \(modelTag)"
        return VisionLLMOCROutcome(text: cleaned, providerName: label, elapsedMs: ms)
    }

    /// 四协议通用多模态看图请求（兼容思考块过滤、关闭思考降级记忆、自定义请求头与 Codex 仅流式 Responses 代理自动重试）
    static func callMultimodalVisionLLM(
        imageData: Data,
        mimeType: String = "image/png",
        systemPrompt: String,
        userPrompt: String,
        profile: TranslationProviderProfile,
        modelOverride: String,
        maxTokens: Int,
        disableThinking: Bool = false
    ) async throws -> String {
        let resolvedModel = resolveVisionModelName(profile: profile, modelOverride: modelOverride)
        let thinkKey = LLMTranslator.thinkingRejectionCache.key(profile: profile, model: resolvedModel)
        let sendNoThink = disableThinking
            && !LLMTranslator.thinkingRejectionCache.isRejected(thinkKey)
            && !LLMProtocolHelpers.disableThinkingBodyPatch(kind: profile.kind, model: resolvedModel).isEmpty
        let req = try buildVisionRequest(
            imageData: imageData, mimeType: mimeType, systemPrompt: systemPrompt, userPrompt: userPrompt,
            profile: profile, modelOverride: modelOverride, maxTokens: maxTokens,
            stream: false, includeStore: true, disableThinking: sendNoThink
        )
        do {
            return try await performVisionRequest(req, kind: profile.kind)
        } catch let VisionError.httpError(code, msg) where code == 400 || code == 422 {
            let lower = msg.lowercased()
            let dropThink = sendNoThink && LLMProtocolHelpers.isThinkingParamRejection(msg)
            let useStream = profile.kind == .openAIResponses && lower.contains("stream")
            let dropStore = profile.kind == .openAIResponses && lower.contains("store")
            guard dropThink || useStream || dropStore else { throw VisionError.httpError(code, msg) }
            if dropThink { LLMTranslator.thinkingRejectionCache.markRejected(thinkKey) }
            let retryReq = try buildVisionRequest(
                imageData: imageData, mimeType: mimeType, systemPrompt: systemPrompt, userPrompt: userPrompt,
                profile: profile, modelOverride: modelOverride, maxTokens: maxTokens,
                stream: useStream, includeStore: !dropStore, disableThinking: sendNoThink && !dropThink
            )
            if useStream {
                return try await LLMTranslator.consumeSSEStream(request: retryReq, format: .openAIResponses, onChunk: nil)
            }
            return try await performVisionRequest(retryReq, kind: profile.kind)
        }
    }

    private static func resolveVisionModelName(profile: TranslationProviderProfile, modelOverride: String) -> String {
        let custom = modelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = custom.isEmpty ? profile.model.trimmingCharacters(in: .whitespacesAndNewlines) : custom
        if !raw.isEmpty { return raw }
        switch profile.kind {
        case .openAIResponses:     return "gpt-5-mini"
        case .anthropicCompatible: return "claude-3-5-sonnet-latest"
        case .geminiNative:        return "gemini-2.5-flash"
        default:                   return "gpt-4o-mini"
        }
    }

    private static func performVisionRequest(_ req: URLRequest, kind: TranslationProviderKind) async throws -> String {
        let (data, resp) = try await CloudRequestHelper.session.data(for: req)
        try validateHTTP(resp, data: data)
        let extracted: String? = switch kind {
        case .openAICompatible: LLMProtocolHelpers.extractOpenAIResponseText(from: data)
        case .openAIResponses: LLMProtocolHelpers.extractOpenAIResponsesText(from: data)
        case .anthropicCompatible: LLMProtocolHelpers.extractAnthropicResponseText(from: data)
        case .geminiNative: LLMProtocolHelpers.extractGeminiResponseText(from: data)
        default: nil
        }
        if let text = extracted { return text }
        if let err = LLMProtocolHelpers.extractErrorMessage(from: data) { throw VisionError.httpError(200, err) }
        throw VisionError.emptyResult
    }

    private static func buildVisionRequest(
        imageData: Data, mimeType: String, systemPrompt: String, userPrompt: String,
        profile: TranslationProviderProfile, modelOverride: String, maxTokens: Int,
        stream: Bool, includeStore: Bool, disableThinking: Bool
    ) throws -> URLRequest {
        let b64 = imageData.base64EncodedString()
        let useModel = resolveVisionModelName(profile: profile, modelOverride: modelOverride)
        let key = profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let url: URL?
        let authHeader: (String, String)?
        let extraHeader: (String, String)?
        var body: [String: Any]
        switch profile.kind {
        case .openAICompatible:
            url = LLMProtocolHelpers.resolveOpenAIChatURL(profile.endpoint)
            authHeader = key.isEmpty ? nil : ("Authorization", "Bearer \(key)")
            extraHeader = nil
            var b: [String: Any] = [
                "model": useModel,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": [
                        ["type": "text", "text": userPrompt],
                        ["type": "image_url", "image_url": ["url": "data:\(mimeType);base64,\(b64)"]]
                    ]]
                ]
            ]
            if !LLMProtocolHelpers.modelRequiresDefaultTemperature(useModel) { b["temperature"] = 0.1 }
            body = b
        case .openAIResponses:
            url = LLMProtocolHelpers.resolveOpenAIResponsesURL(profile.endpoint)
            authHeader = key.isEmpty ? nil : ("Authorization", "Bearer \(key)")
            extraHeader = nil
            var b: [String: Any] = [
                "model": useModel, "instructions": systemPrompt, "stream": stream,
                "input": [["type": "message", "role": "user", "content": [
                    ["type": "input_text", "text": userPrompt],
                    ["type": "input_image", "image_url": "data:\(mimeType);base64,\(b64)"]
                ]]]
            ]
            if includeStore { b["store"] = false }
            body = b
        case .anthropicCompatible:
            url = LLMProtocolHelpers.resolveAnthropicMessagesURL(profile.endpoint)
            authHeader = key.isEmpty ? nil : ("x-api-key", key)
            extraHeader = ("anthropic-version", "2023-06-01")
            body = [
                "model": useModel,
                "max_tokens": maxTokens, "system": systemPrompt,
                "messages": [["role": "user", "content": [
                    ["type": "image", "source": ["type": "base64", "media_type": mimeType, "data": b64]],
                    ["type": "text", "text": userPrompt]
                ]]]
            ]
        case .geminiNative:
            url = LLMProtocolHelpers.resolveGeminiGenerateURL(endpoint: profile.endpoint, model: useModel, stream: false)
            authHeader = key.isEmpty ? nil : ("x-goog-api-key", key)
            extraHeader = nil
            body = [
                "systemInstruction": ["parts": [["text": systemPrompt]]],
                "contents": [["role": "user", "parts": [
                    ["text": userPrompt],
                    ["inline_data": ["mime_type": mimeType, "data": b64]]
                ]]]
            ]
        default:
            throw VisionError.missingProfile
        }
        if disableThinking {
            for (k, v) in LLMProtocolHelpers.disableThinkingBodyPatch(kind: profile.kind, model: useModel) {
                body[k] = v
            }
        }

        guard let resolvedURL = url else { throw VisionError.invalidEndpoint(profile.endpoint) }
        var req = URLRequest(url: resolvedURL, timeoutInterval: 50)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let (h, v) = authHeader { req.setValue(v, forHTTPHeaderField: h) }
        if let (h, v) = extraHeader { req.setValue(v, forHTTPHeaderField: h) }
        LLMTranslator.applyCustomHeaders(profile.customHeadersJSON, to: &req)
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func encodeForUpload(image: CGImage, maxLongSide: Int, maxBytes: Int = 2_800_000) -> EncodedUploadImage? {
        let target: CGImage = {
            let longest = max(image.width, image.height)
            guard longest > maxLongSide, longest > 0 else { return image }
            let ratio = CGFloat(maxLongSide) / CGFloat(longest)
            let nw = max(1, Int((CGFloat(image.width) * ratio).rounded())), nh = max(1, Int((CGFloat(image.height) * ratio).rounded()))
            let cs = ColorSpaces.sRGB
            guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
            ctx.interpolationQuality = .high; ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
            return ctx.makeImage() ?? image
        }()
        func encode(_ type: UTType, quality: CGFloat? = nil) -> Data? {
            let out = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, type.identifier as CFString, 1, nil) else { return nil }
            let opts: CFDictionary? = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
            CGImageDestinationAddImage(dest, target, opts)
            return CGImageDestinationFinalize(dest) ? (out as Data) : nil
        }
        if let png = encode(.png), png.count <= maxBytes { return EncodedUploadImage(data: png, mimeType: "image/png", fileExtension: "png") }
        for q in [CGFloat(0.88), 0.76, 0.62] {
            if let jpg = encode(.jpeg, quality: q), jpg.count <= maxBytes { return EncodedUploadImage(data: jpg, mimeType: "image/jpeg", fileExtension: "jpg") }
        }
        guard let fallback = encode(.jpeg, quality: 0.55) else { return nil }
        return EncodedUploadImage(data: fallback, mimeType: "image/jpeg", fileExtension: "jpg")
    }

    private static func validateHTTP(_ resp: URLResponse, data: Data) throws {
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let txt = LLMProtocolHelpers.extractErrorMessage(from: data) ?? LLMProtocolHelpers.utf8Snippet(data, maxBytes: 300)
            throw VisionError.httpError(http.statusCode, txt)
        }
    }

    private static func stripOuterFenceIfNeeded(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```"), s.hasSuffix("```"), s.count > 6, let nl = s.firstIndex(of: "\n") {
            let inner = String(s[s.index(after: nl)..<s.index(s.endIndex, offsetBy: -3)]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { s = inner }
        }
        return s
    }
}

// MARK: - OCR 与公式引擎连通性探测

/// 设置页「识字与翻译」内 OCR / LaTeX 一键连通性探测服务：
/// 内存实时渲染极小纯矢量样本图（不依赖外部资源文件），直接验证当前已选 OCR 或公式引擎与凭据是否可用。
enum OCRLatexTestService {
    static func renderSampleImage(text: String) -> CGImage? {
        let w = 280, h = 80
        let cs = ColorSpaces.sRGB
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 28, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1)
        ]
        guard let attr = CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, attrs as CFDictionary) else { return nil }
        let line = CTLineCreateWithAttributedString(attr)
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let tw = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
        ctx.textPosition = CGPoint(x: max(12, (CGFloat(w) - tw) * 0.5), y: (CGFloat(h) - (asc - desc)) * 0.5)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }

    static func testOCR(
        config: OCRRecognitionConfig,
        activeProfileID: UUID?,
        profiles: [TranslationProviderProfile]
    ) async -> (ok: Bool, message: String) {
        guard let sample = renderSampleImage(text: "Peekly OCR 123") else { return (false, L("样本图生成失败")) }
        let t0 = CFAbsoluteTimeGetCurrent()
        if config.engineKind == .appleVision {
            let out = await VisionTextExtractor.recognizeTextOnlyOffMain(cgImage: sample)
            let ms = max(1, Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()))
            let preview = out.preservedText.replacingOccurrences(of: "\n", with: " ")
            return preview.isEmpty
                ? (false, L("✗ Apple Vision 未识别到样本文字"))
                : (true, L("✓ 离线就绪 (%@ms) · 识别：%@", ms, preview))
        }
        do {
            let out = try await CloudOCRService.recognizeText(
                image: sample, engine: config.engineKind, config: config, activeProfileID: activeProfileID, profiles: profiles
            )
            let preview = String(out.text.replacingOccurrences(of: "\n", with: " ").prefix(28))
            return (true, L("✓ 连通正常 (%@ms) · 识别：%@", out.elapsedMs, preview))
        } catch {
            return (false, "✗ \(error.localizedDescription)")
        }
    }

    static func testLatex(
        config: LatexRecognitionConfig,
        activeProfileID: UUID?,
        profiles: [TranslationProviderProfile]
    ) async -> (ok: Bool, message: String) {
        guard let sample = renderSampleImage(text: "x^2 + y^2 = 1") else { return (false, L("样本图生成失败")) }
        do {
            let out = try await LatexRecognitionService.recognize(
                image: sample, config: config, activeProfileID: activeProfileID, visionProfiles: profiles
            )
            if out.usedOfflineFallback && config.engineKind != .offlineBasic {
                return (false, L("✗ 凭据未就绪：%@", out.notice ?? L("已回退离线")))
            }
            let preview = String(out.rawLatex.replacingOccurrences(of: "\n", with: " ").prefix(28))
            return (true, L("✓ 连通正常 (%@ms) · %@", out.elapsedMs, preview))
        } catch {
            return (false, "✗ \(error.localizedDescription)")
        }
    }
}
