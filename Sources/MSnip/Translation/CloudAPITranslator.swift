import CryptoKit
import Foundation
import MSnipCore

/// 国内外云翻译与免 Key 在线翻译（Google / 微软 Azure / 腾讯 TMT / 百度 / 有道 / 彩云 / 小牛 / DeepL / Webhook）统一适配器
/// 全部 9 路通道共用单条 async 执行管线（同步构包 → 单次 URLSession 请求 → 同步解析），避免 9 份重复异步协程状态机膨胀包体。
enum CloudAPITranslator {
    enum CloudError: LocalizedError {
        case badConfig(String)
        case apiError(String)

        var errorDescription: String? {
            switch self {
            case .badConfig(let m): return L("翻译接口配置有误：%@", m)
            case .apiError(let m):  return L("翻译接口返回错误：%@", m)
            }
        }
    }

    private struct PreparedRequest {
        let request: URLRequest
        let isOfficialDeepL: Bool
        let webhookPath: String
    }

    private static let browserUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Safari/537.36"

    static func translateLines(
        lines: [String],
        source: TranslationSourceLang = .auto,
        target: TranslationTargetLang,
        profile: TranslationProviderProfile
    ) async throws -> [String] {
        guard !lines.isEmpty else { return [] }
        // 自动互译仍按完整原文判定方向。整段翻译和自定义模板依赖上下文，保持原文顺序及重复次数。
        let resolved = target == .autoZhEn
            ? TranslationTargetLang.resolve(source: source, target: target, sampleText: lines.joined(separator: "\n")).concreteTarget
            : target
        let independent = profile.kind == .microsoft || profile.kind == .tencent || profile.kind == .caiyun
            || (profile.kind == .deepl && !profile.isLocalNoKeyEndpoint)
        let batch = independent ? TranslationLineBatch(lines) : nil
        let inputs = batch?.lines ?? lines
        let prep = try buildPreparedRequest(lines: inputs, source: source, target: resolved, profile: profile)
        let (data, resp) = try await CloudRequestHelper.session.data(for: prep.request)
        let result = try parseResponse(data: data, resp: resp, kind: profile.kind, prep: prep, expected: inputs)
        return batch?.restored(result) ?? result
    }

    // MARK: - 同步请求构造（零 async 状态机开销）

    private static func buildPreparedRequest(
        lines: [String],
        source: TranslationSourceLang,
        target: TranslationTargetLang,
        profile: TranslationProviderProfile
    ) throws -> PreparedRequest {
        let ep = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = profile.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let appId = profile.appIdOrSecretId.trimmingCharacters(in: .whitespacesAndNewlines)
        lazy var joined = lines.joined(separator: "\n")

        switch profile.kind {
        case .googleFree:
            let rawURL = ep.isEmpty ? "https://translate.google.com/translate_a/single" : ep
            guard let url = URL(string: rawURL) else { throw CloudError.badConfig(rawURL) }
            var req = CloudRequestHelper.makeFormPostRequest(
                url: url,
                pairs: [("q", joined), ("sl", source.googleCode), ("tl", target.googleCode),
                        ("dt", "t"), ("dj", "1"), ("ie", "UTF-8"), ("client", "gtx")],
                timeout: 20
            )
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(browserUA, forHTTPHeaderField: "User-Agent")
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .microsoft:
            guard !key.isEmpty else { throw CloudError.badConfig(L("请填写微软 Azure Translator 密钥")) }
            let base = ep.isEmpty ? "https://api.cognitive.microsofttranslator.com/translate" : ep
            let sep = base.contains("?") ? "&" : "?"
            let fromQ = source.microsoftCode.map { "&from=\(CloudRequestHelper.formEncode($0))" } ?? ""
            let fullURL = "\(base)\(sep)api-version=3.0&to=\(CloudRequestHelper.formEncode(target.microsoftCode))\(fromQ)"
            guard let url = URL(string: fullURL) else { throw CloudError.badConfig(base) }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
            let region = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !region.isEmpty { req.setValue(region, forHTTPHeaderField: "Ocp-Apim-Subscription-Region") }
            req.httpBody = try JSONSerialization.data(withJSONObject: lines.map { ["Text": $0] })
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .tencent:
            guard !appId.isEmpty, !key.isEmpty else { throw CloudError.badConfig(L("请填写腾讯云 SecretId 与 SecretKey")) }
            let customHost = URL(string: ep)?.host ?? ep
            let host = (!customHost.isEmpty && !customHost.contains("/")) ? customHost : "tmt.tencentcloudapi.com"
            let trimmedModel = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let req = try CloudRequestHelper.makeTencentTC3Request(
                host: host, service: "tmt", action: "TextTranslateBatch", version: "2018-03-21",
                region: trimmedModel.isEmpty ? "ap-guangzhou" : trimmedModel,
                secretID: appId, secretKey: key,
                payload: ["Source": source.tencentCode, "Target": target.tencentCode, "ProjectId": 0, "SourceTextList": lines],
                timeout: 20
            )
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .baidu:
            guard !appId.isEmpty, !key.isEmpty else { throw CloudError.badConfig(L("请填写百度翻译 AppID 与密钥")) }
            let salt = "\(Int.random(in: 100_000...999_999))"
            let sign = CloudRequestHelper.md5Hex(appId + joined + salt + key)
            let rawURL = ep.isEmpty ? "https://fanyi-api.baidu.com/api/trans/vip/translate" : ep
            guard let url = URL(string: rawURL) else { throw CloudError.badConfig(rawURL) }
            let req = CloudRequestHelper.makeFormPostRequest(
                url: url,
                pairs: [("q", joined), ("from", source.baiduCode), ("to", target.baiduCode), ("appid", appId), ("salt", salt), ("sign", sign)],
                timeout: 20
            )
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .youdao:
            guard !appId.isEmpty, !key.isEmpty else { throw CloudError.badConfig(L("请填写有道智云应用 ID 与应用密钥")) }
            let rawURL = ep.isEmpty ? "https://openapi.youdao.com/api" : ep
            guard let url = URL(string: rawURL) else { throw CloudError.badConfig(rawURL) }
            let req = CloudRequestHelper.makeYoudaoV3Request(
                url: url, appKey: appId, appSecret: key, signSource: joined,
                extraPairs: [("q", joined), ("from", source.youdaoCode), ("to", target.youdaoCode)],
                timeout: 20
            )
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .caiyun:
            guard !key.isEmpty else { throw CloudError.badConfig(L("请填写彩云小译 Token")) }
            let rawURL = ep.isEmpty ? "https://api.interpreter.caiyunai.com/v1/translator" : ep
            guard let url = URL(string: rawURL) else { throw CloudError.badConfig(rawURL) }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("token \(key)", forHTTPHeaderField: "x-authorization")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "source": lines, "trans_type": "\(source.caiyunCode)2\(target.caiyunCode)", "request_id": "msnip", "detect": true
            ])
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .niutrans:
            guard !key.isEmpty else { throw CloudError.badConfig(L("请填写小牛翻译 API Key")) }
            let rawURL = ep.isEmpty ? "https://api.niutrans.com/NiuTransServer/translation" : ep
            guard let url = URL(string: rawURL) else { throw CloudError.badConfig(rawURL) }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "from": source.niutransCode, "to": target.niutransCode, "apikey": key, "src_text": joined
            ])
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: "")

        case .deepl:
            let rawURL = ep.isEmpty ? (key.hasSuffix(":fx") ? "https://api-free.deepl.com/v2/translate" : "https://api.deepl.com/v2/translate") : ep
            guard let url = URL(string: rawURL) else { throw CloudError.badConfig(rawURL) }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let isOfficial = !profile.isLocalNoKeyEndpoint
            if isOfficial {
                req.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
                var body: [String: Any] = ["text": lines, "target_lang": target.deeplCode]
                if let srcCode = source.deeplSourceCode { body["source_lang"] = srcCode }
                req.httpBody = try JSONSerialization.data(withJSONObject: body)
            } else {
                if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
                let dlxTarget = target.deeplCode.hasPrefix("ZH") ? "ZH" : target.deeplCode
                req.httpBody = try JSONSerialization.data(withJSONObject: [
                    "text": joined, "source_lang": source.deeplXSourceCode, "target_lang": dlxTarget
                ])
            }
            return PreparedRequest(request: req, isOfficialDeepL: isOfficial, webhookPath: "")

        case .customWebhook:
            guard let url = URL(string: ep) else { throw CloudError.badConfig(profile.endpoint) }
            var req = URLRequest(url: url, timeoutInterval: 25)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            LLMTranslator.applyCustomHeaders(profile.customHeadersJSON, to: &req)
            let bodyStr = profile.customBodyTemplate
                .replacingOccurrences(of: "{{text}}", with: jsonEscape(joined))
                .replacingOccurrences(of: "{{to}}", with: target.tencentCode)
                .replacingOccurrences(of: "{{from}}", with: source.tencentCode)
            req.httpBody = bodyStr.data(using: .utf8)
            return PreparedRequest(request: req, isOfficialDeepL: false, webhookPath: profile.customResponsePath.trimmingCharacters(in: .whitespacesAndNewlines))

        default:
            throw CloudError.badConfig(profile.kind.displayName)
        }
    }

    // MARK: - 同步响应解析

    private static func parseResponse(
        data: Data,
        resp: URLResponse,
        kind: TranslationProviderKind,
        prep: PreparedRequest,
        expected: [String]
    ) throws -> [String] {
        if let http = resp as? HTTPURLResponse {
            if kind == .googleFree && (http.statusCode == 429 || http.url?.path.hasPrefix("/sorry/") == true) {
                throw CloudError.apiError(L("Google 翻译当前网络受限，可更换代理或切换其他引擎"))
            }
            if !(200...299).contains(http.statusCode) {
                throw CloudError.apiError("HTTP \(http.statusCode)")
            }
        }
        let json = try? JSONSerialization.jsonObject(with: data)
        let obj = json as? [String: Any]

        switch kind {
        case .googleFree:
            guard let sentences = obj?["sentences"] as? [[String: Any]] else { throw CloudError.apiError(L("Google 翻译响应解析失败")) }
            let joined = sentences.compactMap { $0["trans"] as? String }.joined()
            guard !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CloudError.apiError(L("未获取到 Google 翻译结果")) }
            return splitPreservingCount(joined, expected: expected)

        case .microsoft:
            guard let arr = json as? [[String: Any]] else { throw CloudError.apiError(L("微软翻译响应解析失败")) }
            let out = arr.compactMap { ($0["translations"] as? [[String: Any]])?.first?["text"] as? String }
            if out.count == expected.count { return out }
            guard !out.isEmpty else { throw CloudError.apiError(L("未获取到微软翻译结果")) }
            return splitPreservingCount(out.joined(separator: "\n"), expected: expected)

        case .tencent:
            guard let respObj = obj?["Response"] as? [String: Any] else { throw CloudError.apiError(L("响应解析失败")) }
            if let err = respObj["Error"] as? [String: Any], let msg = err["Message"] as? String { throw CloudError.apiError(msg) }
            if let list = respObj["TargetTextList"] as? [String], !list.isEmpty { return list }
            throw CloudError.apiError(L("未返回译文列表"))

        case .baidu:
            guard let obj else { throw CloudError.apiError(L("百度响应格式异常")) }
            if let errCode = obj["error_code"] as? String { throw CloudError.apiError("\(errCode): \((obj["error_msg"] as? String) ?? errCode)") }
            if let arr = obj["trans_result"] as? [[String: Any]] {
                let dsts = arr.compactMap { $0["dst"] as? String }
                if dsts.count == expected.count { return dsts }
                if !dsts.isEmpty { return splitPreservingCount(dsts.joined(separator: "\n"), expected: expected) }
            }
            throw CloudError.apiError(L("未获取到百度翻译结果"))

        case .youdao:
            guard let obj else { throw CloudError.apiError(L("有道响应解析失败")) }
            if let code = obj["errorCode"] as? String, code != "0" { throw CloudError.apiError("errorCode \(code)") }
            if let trans = obj["translation"] as? [String], !trans.isEmpty {
                return splitPreservingCount(trans.joined(separator: "\n"), expected: expected)
            }
            throw CloudError.apiError(L("有道未返回译文"))

        case .caiyun:
            guard let obj else { throw CloudError.apiError(L("彩云小译响应解析失败")) }
            if let list = obj["target"] as? [String], !list.isEmpty {
                return list.count == expected.count ? list : splitPreservingCount(list.joined(separator: "\n"), expected: expected)
            }
            if let msg = obj["message"] as? String, !msg.isEmpty { throw CloudError.apiError(msg) }
            throw CloudError.apiError(L("未获取到彩云小译结果"))

        case .niutrans:
            guard let obj else { throw CloudError.apiError(L("小牛翻译响应解析失败")) }
            if let tgt = obj["tgt_text"] as? String, !tgt.isEmpty { return splitPreservingCount(tgt, expected: expected) }
            if let msg = obj["error_msg"] as? String, !msg.isEmpty { throw CloudError.apiError(msg) }
            throw CloudError.apiError(L("未获取到小牛翻译结果"))

        case .deepl:
            if prep.isOfficialDeepL {
                if let arr = obj?["translations"] as? [[String: Any]] { return arr.compactMap { $0["text"] as? String } }
                throw CloudError.apiError(L("DeepL 响应无 translations 字段"))
            }
            if let txt = obj?["data"] as? String, !txt.isEmpty { return splitPreservingCount(txt, expected: expected) }
            throw CloudError.apiError(L("DeepLX 响应未包含 data 译文"))

        case .customWebhook:
            if let json {
                if let extracted = TranslationSettingsConfig.extractJSONPath(json, path: prep.webhookPath), !extracted.isEmpty {
                    return splitPreservingCount(extracted, expected: expected)
                }
                throw CloudError.apiError(L("未能按路径「%@」提取译文", prep.webhookPath))
            }
            if prep.webhookPath.isEmpty, let rawStr = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawStr.isEmpty {
                return splitPreservingCount(rawStr, expected: expected)
            }
            throw CloudError.apiError(L("响应非有效 JSON 或未能按路径「%@」提取译文", prep.webhookPath))

        default:
            throw CloudError.badConfig(kind.displayName)
        }
    }

    static func splitPreservingCount(_ text: String, expected: [String]) -> [String] {
        if expected.count <= 1 { return [text.trimmingCharacters(in: .whitespacesAndNewlines)] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let parts = normalized.components(separatedBy: "\n")
        if parts.count == expected.count { return parts }
        var out = expected
        for i in 0..<min(out.count, parts.count) { out[i] = parts[i] }
        return out
    }

    private static func jsonEscape(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let raw = String(data: data, encoding: .utf8), raw.count >= 4 else { return s }
        return String(raw.dropFirst(2).dropLast(2))
    }
}

/// 云端 OCR 与翻译共用的同步签名构包与 JSON 请求执行器（抽出 async 状态机以消除协程帧膨胀与重复签名码）
enum CloudRequestHelper {
    private static let formAllowed: CharacterSet = {
        var cs = CharacterSet.alphanumerics
        cs.insert(charactersIn: "-._~")
        return cs
    }()

    static func utf8Data(_ s: String) -> Data { s.data(using: .utf8) ?? Data() }
    static func formEncode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? s }
    static func formBody(_ pairs: [(String, String)]) -> String { pairs.map { "\($0.0)=\(formEncode($0.1))" }.joined(separator: "&") }
    static func md5Hex(_ s: String) -> String { Insecure.MD5.hash(data: utf8Data(s)).withUnsafeBytes { hexString(Data($0)) } }
    static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).withUnsafeBytes { hexString(Data($0)) } }
    static func hmacSHA256(key: Data, msg: Data) -> Data {
        HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: key)).withUnsafeBytes { Data($0) }
    }

    static func hexString(_ data: Data) -> String {
        let hex = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(data.count * 2)
        for b in data { out.append(hex[Int(b >> 4)]); out.append(hex[Int(b & 0x0F)]) }
        return String(decoding: out, as: UTF8.self)
    }

    static func makeFormPostRequest(url: URL, pairs: [(String, String)], timeout: TimeInterval) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = utf8Data(formBody(pairs))
        return req
    }

    static func makeTencentTC3Request(
        host: String, service: String, action: String, version: String, region: String,
        secretID: String, secretKey: String, payload: [String: Any], timeout: TimeInterval
    ) throws -> URLRequest {
        let ts = Int(Date().timeIntervalSince1970)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        let dateStr = fmt.string(from: Date(timeIntervalSince1970: TimeInterval(ts)))

        let payloadData = try JSONSerialization.data(withJSONObject: payload)
        let canonicalHeaders = "content-type:application/json; charset=utf-8\nhost:\(host)\n"
        let signedHeaders = "content-type;host"
        let canonicalReq = "POST\n/\n\n\(canonicalHeaders)\n\(signedHeaders)\n\(sha256Hex(payloadData))"
        let credScope = "\(dateStr)/\(service)/tc3_request"
        let stringToSign = "TC3-HMAC-SHA256\n\(ts)\n\(credScope)\n\(sha256Hex(utf8Data(canonicalReq)))"

        let kDate = hmacSHA256(key: utf8Data("TC3" + secretKey), msg: utf8Data(dateStr))
        let kService = hmacSHA256(key: kDate, msg: utf8Data(service))
        let kSigning = hmacSHA256(key: kService, msg: utf8Data("tc3_request"))
        let sig = hexString(hmacSHA256(key: kSigning, msg: utf8Data(stringToSign)))
        let auth = "TC3-HMAC-SHA256 Credential=\(secretID)/\(credScope), SignedHeaders=\(signedHeaders), Signature=\(sig)"

        var req = URLRequest(url: URL(string: "https://\(host)")!, timeoutInterval: timeout)
        req.httpMethod = "POST"; req.httpBody = payloadData
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(host, forHTTPHeaderField: "Host")
        req.setValue(action, forHTTPHeaderField: "X-TC-Action")
        req.setValue(version, forHTTPHeaderField: "X-TC-Version")
        req.setValue("\(ts)", forHTTPHeaderField: "X-TC-Timestamp")
        req.setValue(region, forHTTPHeaderField: "X-TC-Region")
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        return req
    }

    static func makeYoudaoV3Request(
        url: URL, appKey: String, appSecret: String, signSource: String,
        extraPairs: [(String, String)], timeout: TimeInterval
    ) -> URLRequest {
        let salt = UUID().uuidString, curtime = "\(Int(Date().timeIntervalSince1970))"
        // 签名 input 按 Unicode 码点截取与计数（与有道官方示例 `len(q)` / `q[0:10]` 一致）；
        // Swift `Character` 会把泰文/印地文组合音标、组合 emoji 合并为单个字素簇，导致长文本签名不一致
        let scalars = Array(signSource.unicodeScalars)
        let input = scalars.count <= 20
            ? signSource
            : (String(String.UnicodeScalarView(scalars.prefix(10))) + "\(scalars.count)" + String(String.UnicodeScalarView(scalars.suffix(10))))
        let sign = sha256Hex(utf8Data(appKey + input + salt + curtime + appSecret))
        var pairs = extraPairs
        pairs.append(contentsOf: [("appKey", appKey), ("salt", salt), ("sign", sign), ("signType", "v3"), ("curtime", curtime)])
        return makeFormPostRequest(url: url, pairs: pairs, timeout: timeout)
    }

    /// 零磁盘/零内存 URLCache、零 Cookie 持久化的共享临时会话，避免 `URLSession.shared` 常驻缓存响应体与凭据
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCredentialStorage = nil
        return URLSession(configuration: cfg)
    }()
}
