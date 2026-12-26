import CoreGraphics
import Foundation
import MSnipCore

func testTranslationConfigAndModels() {
    // 1) 自动中英双向语种识别
    let enPair = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: "Click here to configure API providers.")
    check(enPair.sourceApple == "en" && enPair.concreteTarget == .zhHans, "英文原文在自动互译模式下应译为简体中文")

    let zhPair = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: "点击此处配置大模型与云端翻译接口")
    check(zhPair.sourceApple == "zh-Hans" && zhPair.concreteTarget == .en, "中文原文在自动互译模式下应自动互译为英文")

    let jaPair = TranslationTargetLang.resolve(target: .autoZhEn, sampleText: "スクリーンショットのテキストを翻訳します")
    check(jaPair.sourceApple == "ja" && jaPair.concreteTarget == .zhHans, "日文假名原文应识别为 ja 并译为简体中文")

    check(
        TranslationTargetLang.normalizedForLanguageDetection("g `CollageQuickLook`") == "g Collage Quick Look",
        "驼峰代码标识符与反引号应拆分为自然英文单词供语种识别"
    )
    check(
        TranslationTargetLang.normalizedForLanguageDetection("HTTPRequest_handler") == "HTTP Request handler",
        "连续大写缩写与下划线应正确拆分"
    )
    check(
        TranslationTargetLang.isASCIIOnlyLatinText("g `CollageQuickLook`")
            && !TranslationTargetLang.isASCIIOnlyLatinText("Bonjour, ça va ?")
            && !TranslationTargetLang.isASCIIOnlyLatinText("中文测试"),
        "纯 ASCII 拉丁文本判定应区分含重音欧语与中文"
    )

    // 2) OpenAI 兼容端点智能补全
    check(
        TranslationSettingsConfig.resolveChatCompletionsURL("https://api.deepseek.com")?.absoluteString
            == "https://api.deepseek.com/v1/chat/completions",
        "裸域名应自动补全 /v1/chat/completions"
    )
    check(
        TranslationSettingsConfig.resolveChatCompletionsURL("https://open.bigmodel.cn/api/paas/v4/")?.absoluteString
            == "https://open.bigmodel.cn/api/paas/v4/chat/completions",
        "带 /v4/ 的智谱地址应直接补全 /chat/completions"
    )

    // 3) 自定义 JSON 点分路径提取
    let mockJSON: [String: Any] = ["data": ["translations": [["text": "你好世界"]]]]
    check(
        TranslationSettingsConfig.extractJSONPath(mockJSON, path: "data.translations.0.text") == "你好世界",
        "点分 JSON 路径应支持嵌套字典与数组下标提取"
    )

    // 4) 0600 仅本人可读写权限持久化校验
    let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("msnip_trans_test_\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: tmpURL) }

    var cfg = TranslationSettingsConfig()
    check(cfg.profiles.count == 2
          && cfg.profiles.map(\.kind) == [.appleNative, .googleFree]
          && cfg.resolvedActiveProfile?.kind == .appleNative,
          "新用户开箱应默认预置 Apple 离线翻译与 Google 免 Key 翻译，且默认主引擎保持免费的 macOS 原生离线翻译")
    cfg.targetLang = .en
    cfg.save(to: tmpURL)

    let loaded = TranslationSettingsConfig.load(from: tmpURL)
    check(loaded.targetLang == .en && loaded.profiles.count == cfg.profiles.count, "翻译配置文件读写往返应完整一致")
    let perms = (try? FileManager.default.attributesOfItem(atPath: tmpURL.path)[.posixPermissions] as? NSNumber)?.int16Value ?? 0
    check(perms == 0o600, "翻译密钥配置文件权限必须严格为 0600，实际: \(String(perms, radix: 8))")

    // 5) 钥匙串加密隔离存储：开启后本地 JSON 自动脱敏清空 API Key，加载时透明回填，关闭时无损迁回
    let vault = MemoryCredentialStore()
    var secureCfg = TranslationSettingsConfig(profiles: [
        TranslationProviderProfile.makePreset(.appleNative),
        TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .zhipuFree)
    ])
    secureCfg.preferKeychainStorage = true
    secureCfg.profiles[1].apiKey = "sk-secret-zhipu-999"
    secureCfg.save(to: tmpURL, secretStore: vault)

    let rawDiskText = (try? String(contentsOf: tmpURL, encoding: .utf8)) ?? ""
    check(!rawDiskText.contains("sk-secret-zhipu-999"), "开启钥匙串存储后磁盘 JSON 中绝不应残留明文 API Key")

    let hydrated = TranslationSettingsConfig.load(from: tmpURL, secretStore: vault)
    check(hydrated.preferKeychainStorage && hydrated.profiles[1].apiKey == "sk-secret-zhipu-999", "加载配置时应从凭据仓透明回填 API Key")

    var migratedBack = hydrated
    migratedBack.preferKeychainStorage = false
    migratedBack.save(to: tmpURL, secretStore: vault)
    let acct = "translation.profile.\(migratedBack.profiles[1].id.uuidString)"
    check(vault.readSecret(account: acct) == nil, "关闭钥匙串存储后应清理凭据仓中的旧密钥条目")
    let reloadedPlain = TranslationSettingsConfig.load(from: tmpURL, secretStore: vault)
    check(reloadedPlain.profiles[1].apiKey == "sk-secret-zhipu-999", "关闭钥匙串存储后应无损恢复为 0600 本地配置存储")

    // 6) LaTeX 配置钥匙串脱敏及旧版缺省字段向后兼容
    let latexURL = FileManager.default.temporaryDirectory.appendingPathComponent("msnip_latex_test_\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: latexURL) }
    var latexCfg = LatexRecognitionConfig()
    latexCfg.simpleTexToken = "uat-token-888"
    latexCfg.save(to: latexURL, secretStore: vault, useKeychain: true)
    let latexRaw = (try? String(contentsOf: latexURL, encoding: .utf8)) ?? ""
    let latexLoaded = LatexRecognitionConfig.load(from: latexURL, secretStore: vault)
    check(!latexRaw.contains("uat-token-888") && latexLoaded.simpleTexToken == "uat-token-888", "LaTeX Token 开启钥匙串后应落盘脱敏并加载回填")

    // 用普通文件充当父目录，制造确定性的原子写入失败。迁出时所有域仍能从旧仓中读取。
    let invalidURL = tmpURL.appendingPathComponent("invalid.json")
    secureCfg.save(to: tmpURL, secretStore: vault)
    var ocrConfig = OCRRecognitionConfig()
    ocrConfig.baiduSecretKey = "fixture-ocr"
    vault.writeSecret(ocrConfig.baiduSecretKey, account: "ocr.baidu.secret")
    check(!migratedBack.save(to: invalidURL, secretStore: vault) && vault.readSecret(account: acct) == secureCfg.profiles[1].apiKey,
          "翻译设置写入失败时必须保留原凭据")
    check(!ocrConfig.save(to: invalidURL, secretStore: vault, useKeychain: false) && vault.readSecret(account: "ocr.baidu.secret") == ocrConfig.baiduSecretKey,
          "识字设置写入失败时必须保留原凭据")
    check(!latexCfg.save(to: invalidURL, secretStore: vault, useKeychain: false) && vault.readSecret(account: "latex.simpletex.token") == latexCfg.simpleTexToken,
          "公式设置写入失败时必须保留原凭据")

    // 7) Google 翻译级百种语种目录、搜索匹配与自由自定义目标语言测试
    check(TranslationLanguageCatalog.commonEntries.count == 16
          && TranslationLanguageCatalog.commonEntries.allSatisfy { TranslationLanguageCatalog.entry(for: $0.code) == $0 },
          "16 项高频常用语种快表应与 entry(for:) 完全一致且无需加载 96 种扩展语种 Locale")
    check(TranslationLanguageCatalog.allEntries.count >= 110
          && Array(TranslationLanguageCatalog.allEntries.prefix(16)) == TranslationLanguageCatalog.commonEntries,
          "内置世界语种目录应不少于 110 种且前 16 项与高频快表一致，实际: \(TranslationLanguageCatalog.allEntries.count)")
    check("a\nb\r\n\nc".splitLines() == ["a", "b", "c"] && " foo  bar\tbaz ".wordList == ["foo", "bar", "baz"],
          "共享字符串切分与词表展开辅助应精确一致")
    let esHits = TranslationLanguageCatalog.allEntries.filter { $0.matches("西班牙") }
    check(esHits.contains(where: { $0.code == "es" }), "中文关键字搜索应命中 es 西班牙语")
    check(TranslationTargetLang.language("es").baiduCode == "spa" && TranslationTargetLang.language("vi").baiduCode == "vie", "百度不规则语种代码映射应准确")

    let customStyle = TranslationTargetLang.custom("地道粤语口语")
    check(customStyle.isCustom && customStyle.promptLanguageName == "地道粤语口语" && customStyle.baiduCode == "yue", "自定义目标应保留原始大模型提示词并智能推断云 API 回退语种码")
    let customCfg = TranslationSettingsConfig(targetLang: customStyle)
    customCfg.save(to: tmpURL)
    let reloadedCustom = TranslationSettingsConfig.load(from: tmpURL)
    check(reloadedCustom.targetLang == customStyle && reloadedCustom.targetLang.displayName == "自定义：地道粤语口语", "自定义目标语言 JSON 读写往返应完全一致")

    // 8) 兼容协议 URL 自动补全、Anthropic /v1 去重、局域网免 Key、思考标签剥离与 /models 解析
    check(
        LLMProtocolHelpers.resolveOpenAIModelsURL("https://api.deepseek.com/v1/chat/completions")?.absoluteString
            == "https://api.deepseek.com/v1/models",
        "完整 chat/completions 地址应自动推导对应的 /v1/models 地址"
    )
    check(
        LLMProtocolHelpers.resolveAnthropicMessagesURL("https://proxy.example.com/v1")?.absoluteString
            == "https://proxy.example.com/v1/messages",
        "Anthropic 兼容地址以 /v1 结尾时绝不应重复拼接 /v1/v1/messages"
    )
    check(
        LLMProtocolHelpers.isLocalOrPrivateEndpoint("http://192.168.1.88:8000/v1")
            && LLMProtocolHelpers.isLocalOrPrivateEndpoint("http://10.0.0.12:11434/v1")
            && LLMProtocolHelpers.isLocalOrPrivateEndpoint("http://macstudio.local:8080/v1")
            && !LLMProtocolHelpers.isLocalOrPrivateEndpoint("https://api.deepseek.com/v1"),
        "局域网私有 IP 与 .local 地址应判定为本地免 Key 兼容端点，公网域名仍需 API Key"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("<think>step 1\nstep 2</think>\n你好世界") == "你好世界",
        "应自动剥离思考类模型内联输出的 <think>...</think> 标签"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("<think>正在推理尚未闭合") == "",
        "流式传输未闭合 <think> 前缀时应暂不暴露推理草稿"
    )
    let openAIModelsJSON = Data("{\"data\":[{\"id\":\"deepseek-reasoner\"},{\"id\":\"deepseek-chat\"}]}".utf8)
    let parsedOpenAI = LLMProtocolHelpers.parseModelIDs(from: openAIModelsJSON, kind: .openAICompatible)
    check(parsedOpenAI == ["deepseek-chat", "deepseek-reasoner"], "OpenAI /v1/models JSON 应解析并排序模型列表")
    let geminiModelsJSON = Data("{\"models\":[{\"name\":\"models/gemini-2.0-flash\"}]}".utf8)
    let parsedGemini = LLMProtocolHelpers.parseModelIDs(from: geminiModelsJSON, kind: .geminiNative)
    check(parsedGemini == ["gemini-2.0-flash"], "Gemini 模型列表应自动去除 models/ 前缀")
    check(
        LLMQuickPreset.deepseek.providerKind == .openAICompatible
            && LLMQuickPreset.claude.providerKind == .anthropicCompatible
            && LLMQuickPreset.gemini.providerKind == .geminiNative
            && LLMQuickPreset.allCases.count >= 20,
        "统一 LLM 官网预设应覆盖 20+ 主流国内外厂商并准确映射到 OpenAI / Anthropic / Gemini 协议"
    )
    check(
        LLMQuickPreset.match(endpoint: "https://api.hunyuan.cloud.tencent.com/v1") == .hunyuan
            && LLMQuickPreset.match(endpoint: "https://api.groq.com/openai/v1") == .groq
            && LLMQuickPreset.match(endpoint: "https://qianfan.baidubce.com/v2") == .qianfan
            && LLMQuickPreset.match(endpoint: "http://127.0.0.1:1234/v1") == .lmStudioLocal,
        "根据官网端点地址应准确反查对应的官方预设与密钥控制台链接"
    )

    // 长截图原生广色域 ICC 透传验证（Display P3 帧经拼接导出后仍保持 Display P3，不强制降级为 sRGB）
    if let p3 = CGColorSpace(name: CGColorSpace.displayP3),
       let ctx = CGContext(data: nil, width: 64, height: 96, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.setFillColor(CGColor(colorSpace: p3, components: [0.95, 0.2, 0.1, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 96))
        if let f1 = ctx.makeImage() {
            let p3Stitcher = BidirectionalScrollStitcher()
            _ = p3Stitcher.ingest(frame: f1)
            let finalP3 = p3Stitcher.renderFinalImage()
            check(
                finalP3?.colorSpace?.name == CGColorSpace.displayP3,
                "长截图拼接导出应保留源帧 Display P3 原生 ICC 色彩空间而非强制降级 sRGB"
            )
        }
    }

    // 三协议 SSE 增量块解析、非流式思考块过滤、批量编号行解包与剪贴板文本便签卡渲染回归单测
    check(
        LLMProtocolHelpers.parseOpenAISSEChunk("{\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}") == "你好"
            && LLMProtocolHelpers.parseAnthropicSSEChunk("{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"世界\"}}") == "世界"
            && LLMProtocolHelpers.parseGeminiSSEChunk("{\"candidates\":[{\"content\":{\"parts\":[{\"thought\":true,\"text\":\"reasoning\"},{\"text\":\"MSnip\"}]}}]}") == "MSnip",
        "OpenAI / Anthropic / Gemini 三协议 SSE 增量文本解析应准确提取并过滤思考块"
    )
    let anthropicThinkingJSON = Data("""
    {"content":[{"type":"thinking","thinking":"internal chain of thought"},{"type":"text","text":"截图翻译已准备就绪。"}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractAnthropicResponseText(from: anthropicThinkingJSON) == "截图翻译已准备就绪。",
        "Anthropic 非流式响应含前置 thinking 块时应跳过推理块并提取正文 text"
    )
    let geminiThinkingJSON = Data("""
    {"candidates":[{"content":{"parts":[{"thought":true,"text":"plan"},{"text":"截图翻译已就绪。"}]}}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractGeminiResponseText(from: geminiThinkingJSON) == "截图翻译已就绪。",
        "Gemini 非流式响应含 thought:true 分片时应跳过思考块并提取正文"
    )
    let openAIPartsJSON = Data("""
    {"choices":[{"message":{"content":[{"type":"reasoning","text":"think"},{"type":"text","text":"测试通过"}]}}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractOpenAIResponseText(from: openAIPartsJSON) == "测试通过",
        "OpenAI 非流式响应兼容分段内容数组并跳过 reasoning 块"
    )
    check(
        LLMProtocolHelpers.resolveGeminiGenerateURL(endpoint: "https://proxy.example.com", model: "gemini-2.5-flash", stream: false)?.absoluteString
            == "https://proxy.example.com/v1beta/models/gemini-2.5-flash:generateContent"
            && LLMProtocolHelpers.resolveGeminiGenerateURL(endpoint: "https://proxy.example.com/v1beta", model: "models/gemini-2.5-pro", stream: true)?.absoluteString
                == "https://proxy.example.com/v1beta/models/gemini-2.5-pro:streamGenerateContent?alt=sse"
            && LLMProtocolHelpers.resolveGeminiModelsURL(endpoint: "https://proxy.example.com")?.absoluteString
                == "https://proxy.example.com/v1beta/models",
        "Gemini 裸域名中转站应自动补全 /v1beta 且不重复拼接已有版本段与 models/ 前缀"
    )
    check(
        LLMProtocolHelpers.modelRequiresDefaultTemperature("gpt-5-mini")
            && LLMProtocolHelpers.modelRequiresDefaultTemperature("openai/o4-mini")
            && LLMProtocolHelpers.modelRequiresDefaultTemperature("kimi-k2.5")
            && !LLMProtocolHelpers.modelRequiresDefaultTemperature("gpt-4o-mini")
            && !LLMProtocolHelpers.modelRequiresDefaultTemperature("deepseek-chat"),
        "固定温度推理模型应自动省略 temperature 参数，常规模型保持低温度精确翻译"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("先分析句子结构\n</think>\n截图翻译已就绪。") == "截图翻译已就绪。"
            && LLMProtocolHelpers.stripThinkingTags("<thought>plan</thought>你好") == "你好"
            && LLMProtocolHelpers.extractErrorMessage(from: Data("{\"error\":{\"message\":\"quota exceeded\"}}".utf8)) == "quota exceeded",
        "应兼容省略起始标签的孤立 </think>、<thought> 及 JSON 包装错误信息提取"
    )
    // OpenAI Responses API (/v1/responses) 端点补全、SSE 增量与非流式推理块跳过回归单测
    check(
        LLMProtocolHelpers.resolveOpenAIResponsesURL("https://proxy.example.com")?.absoluteString == "https://proxy.example.com/v1/responses"
            && LLMProtocolHelpers.resolveOpenAIResponsesURL("https://proxy.example.com/v1/chat/completions")?.absoluteString == "https://proxy.example.com/v1/responses"
            && LLMProtocolHelpers.resolveOpenAIModelsURL("https://proxy.example.com/v1/responses")?.absoluteString == "https://proxy.example.com/v1/models",
        "OpenAI Responses 协议应智能补全 /v1/responses、互转 /chat/completions 并反推 /v1/models"
    )
    let respPayload = Data("""
    {"output":[{"type":"reasoning","summary":[{"text":"think"}]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"截图翻译完成"}]}]}
    """.utf8)
    check(
        LLMProtocolHelpers.extractOpenAIResponsesText(from: respPayload) == "截图翻译完成"
            && LLMProtocolHelpers.parseOpenAIResponsesSSEChunk("{\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}") == "你好"
            && LLMProtocolHelpers.parseOpenAIResponsesSSEChunk("{\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"plan\"}") == nil,
        "OpenAI Responses 非流式与 SSE 应跳过 reasoning 项并准确提取 output_text"
    )
    let unpacked = LLMProtocolHelpers.unpackNumberedLines("⟦2⟧ 第二行\n⟦1⟧ 第一行", original: ["Line 1", "Line 2"])
    check(unpacked == ["第一行", "第二行"], "批量多行译文解包应按 ⟦N⟧ 编号严格还原顺序")

    // 流式原位翻译增量解包：单段流式、多段逐块落位、跳过半截编号、段内换行保留、无编号不臆测
    let pSingle = LLMProtocolHelpers.unpackPartialNumberedLines("你好，流式原位翻译", count: 1)
    check(pSingle.slots == ["你好，流式原位翻译"] && pSingle.readyCount == 1, "单段原位翻译流式解包应直接返回当前全文")
    let pIncomplete = LLMProtocolHelpers.unpackPartialNumberedLines("⟦1⟧ 第一段完成\n⟦2", count: 3)
    check(pIncomplete.slots == ["第一段完成", nil, nil] && pIncomplete.readyCount == 1 && pIncomplete.completedCount == 1,
          "末尾半截编号 ⟦2 应被安全忽略并标记前一段已收尾，不污染原图")
    let pMid = LLMProtocolHelpers.unpackPartialNumberedLines("⟦1⟧ 第一行\n第一段续行\n⟦2⟧ 第二段进行中⟦", count: 3)
    check(pMid.slots == ["第一行\n第一段续行", "第二段进行中", nil] && pMid.readyCount == 2 && pMid.completedCount == 1,
          "多段流式解包应保留段内换行、剥离末尾残缺 ⟦ 标记，并将未开始段保持 nil")
    let pUnmarked = LLMProtocolHelpers.unpackPartialNumberedLines("模型忘了带编号的输出", count: 2)
    check(pUnmarked.readyCount == 0 && pUnmarked.slots == [nil, nil], "多段流式遇到无编号文本时不应提前错位落图")
    let finalFallback = LLMProtocolHelpers.unpackNumberedLines("第一行\n第二行", original: ["A", "B"])
    check(finalFallback == ["第一行", "第二行"], "流结束后无编号输出应由最终兜底逐行回填")
    // 模型在末尾追加说明：单行原文不接续行，不能把说明并进最后一段画到截图上
    let chatter = LLMProtocolHelpers.unpackNumberedLines("⟦1⟧ 设置\n⟦2⟧ 保存\n\n注：以上为界面翻译", original: ["Settings", "Save"])
    check(chatter == ["设置", "保存"], "末尾说明不应并进最后一段，实际: \(chatter)")
    // 多行原文照常保留续行，但最多到原文行数，多出来的说明同样丢弃
    let multi = LLMProtocolHelpers.unpackPartialNumberedLines(
        "⟦1⟧ 第一行\n第二行\n多出的说明\n⟦2⟧ 好", count: 2, sources: ["Line one\nLine two", "OK"])
    check(multi.slots == ["第一行\n第二行", "好"], "多行原文应保留续行且不超过原文行数，实际: \(multi.slots)")

    // Anthropic 中转站 SSE 兼容加固与正文中间字面 <think> 防误删
    check(
        LLMProtocolHelpers.parseAnthropicSSEChunk("{\"type\":\"content_block_delta\",\"delta\":{\"text\":\"你好\"}}") == "你好"
            && LLMProtocolHelpers.parseAnthropicSSEChunk("{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"text\":\"思考\"}}") == nil
            && LLMProtocolHelpers.parseAnthropicSSEChunk("{\"type\":\"content_block_start\",\"content_block\":{\"type\":\"text\",\"text\":\"首段\"}}") == "首段"
            && LLMProtocolHelpers.parseAnthropicSSEChunk("{\"choices\":[{\"delta\":{\"content\":\"兼容\"}}]}") == "兼容",
        "Anthropic SSE 解析应兼容缺失 delta.type、content_block_start 首段及混发 OpenAI 分片，同时跳过 thinking_delta"
    )
    check(
        LLMProtocolHelpers.stripThinkingTags("<think>正在思考") == ""
            && LLMProtocolHelpers.stripThinkingTags("自动剥离 <think> 思考过程，不截断后续") == "自动剥离 <think> 思考过程，不截断后续",
        "未闭合 <think> 仅在回复开头隐藏，正文中的字面 <think> 不应截断后续译文"
    )
    check(
        LLMProtocolHelpers.extractErrorMessage(from: Data("{\"code\":500,\"msg\":\"quota exceeded\"}".utf8)) == "quota exceeded"
            && LLMProtocolHelpers.extractErrorMessage(from: Data("{\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\"}}".utf8)) == "overloaded_error",
        "中转站错误体提取应支持顶层 msg 与仅有 error.type 的错误格式"
    )

    // 四协议关闭思考参数补丁校验（普通非思考模型不发多余字段，思考模型按协议精确关闭）
    let anthPatch = LLMProtocolHelpers.disableThinkingBodyPatch(kind: .anthropicCompatible, model: "deepseek-flash")
    check((anthPatch["thinking"] as? [String: String])?["type"] == "disabled", "Anthropic 协议应下发 thinking.type=disabled")
    let gemFlash = LLMProtocolHelpers.disableThinkingBodyPatch(kind: .geminiNative, model: "gemini-2.5-flash")
    check(((gemFlash["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Int])?["thinkingBudget"] == 0,
          "Gemini 2.5 Flash 应下发 thinkingBudget=0")
    check(LLMProtocolHelpers.disableThinkingBodyPatch(kind: .geminiNative, model: "gemini-1.5-flash-003").isEmpty,
          "带数字后缀的 Gemini 1.5 Flash 不是思考模型，不应下发思考参数")
    check(LLMProtocolHelpers.isThinkingParamRejection("Unrecognized request argument supplied: reasoning_effort")
          && LLMProtocolHelpers.isThinkingParamRejection("Invalid JSON payload received. Unknown name \"thinkingConfig\"")
          && !LLMProtocolHelpers.isThinkingParamRejection("Invalid image: too large")
          && !LLMProtocolHelpers.isThinkingParamRejection("Unknown model: foo"),
          "只有点名思考参数的 400 才算服务端不支持关闭思考")
    check(LLMProtocolHelpers.disableThinkingBodyPatch(kind: .geminiNative, model: "gemini-2.5-pro").isEmpty,
          "Gemini Pro 不应下发不支持的 thinkingBudget=0")
    let respGPT5 = LLMProtocolHelpers.disableThinkingBodyPatch(kind: .openAIResponses, model: "gpt-5-mini")
    check((respGPT5["reasoning"] as? [String: String])?["effort"] == "minimal", "OpenAI Responses gpt-5 应下发 reasoning.effort=minimal")
    check((LLMProtocolHelpers.disableThinkingBodyPatch(kind: .openAICompatible, model: "qwen3-32b")["reasoning_effort"] as? String) == "none",
          "OpenAI 兼容思考模型应下发 reasoning_effort=none")
    check(LLMProtocolHelpers.disableThinkingBodyPatch(kind: .openAICompatible, model: "gpt-4o-mini").isEmpty,
          "标准非思考模型 gpt-4o-mini 不应下发多余 reasoning_effort 字段")
    let trPrompt = TranslationTaskMode.translate.llmPrompts(text: "Why did it fail?", source: .auto, target: .zhHans, customSystemPrompt: "")
    check(trPrompt.system.contains("no reasoning") && trPrompt.system.contains("do not answer questions"),
          "默认翻译提示词应明确直译、不推理且不回答原文中的提问")

    check(
        TextPinCardRenderer.looksLikeCode("{\"status\": 200, \"ok\": true}")
            && !TextPinCardRenderer.looksLikeCode("这是一段普通的中文备忘便签"),
        "文本便签渲染器应准确区分代码片段与普通文本"
    )
    let noteImg = TextPinCardRenderer.render(text: "Hello MSnip\n第二行便签内容", scale: 2.0)
    check(noteImg != nil && (noteImg?.width ?? 0) >= 480 && (noteImg?.height ?? 0) >= 120, "剪贴板纯文本应生成清晰 Retina 便签贴图")

    // 9) 手动源语种解析、语种互换、文本预处理管线（合并断行 / 代码拆词 / 隐私过滤 / 历史环）与配置向后兼容
    let explicitJa = TranslationTargetLang.resolve(source: .ja, target: .autoZhEn, sampleText: "漢字")
    check(explicitJa.sourceApple == "ja" && explicitJa.concreteTarget == .zhHans, "手动指定日语源语种时纯汉字也应按日语译为简体中文")
    let explicitZh = TranslationTargetLang.resolve(source: .zhHans, target: .autoZhEn, sampleText: "API")
    check(explicitZh.sourceApple == "zh-Hans" && explicitZh.concreteTarget == .en, "手动指定中文源语种在自动互译下应译为英文")
    check(TranslationSourceLang.zhHans.deeplSourceCode == "ZH" && TranslationSourceLang.auto.deeplSourceCode == nil && TranslationSourceLang.ja.baiduCode == "jp",
          "源语种应正确映射到 DeepL / 百度等云服务源语种码")

    let swappedAuto = TranslationLanguageSwap.swap(source: .auto, target: .autoZhEn, sampleText: "Hello world")
    check(swappedAuto?.source == .zhHans && swappedAuto?.target == .en, "英文原文自动互译时一键互换应切为 中文 → 英文")
    let swappedExplicit = TranslationLanguageSwap.swap(source: .ja, target: .en, sampleText: "")
    check(swappedExplicit?.source == .en && swappedExplicit?.target == .ja, "显式语种互换应精确对调")
    check(TranslationLanguageSwap.swap(source: .auto, target: .custom("粤语口语"), sampleText: "hello") == nil, "自定义风格目标不支持直接互换")

    let unwrapped = TextTranslationPipeline.mergeLineBreaks("This is a broken\nline from a PDF.\n\nSecond para-\ngraph here.")
    check(unwrapped == "This is a broken line from a PDF.\n\nSecond paragraph here.", "合并断行应拼接硬换行与连字符断词，同时保留空行分段")
    check(TextTranslationPipeline.splitCodeIdentifiers("fetchUserProfile_v2\nHTTPRequest-handler") == "fetch User Profile v2\nHTTP Request handler",
          "代码拆词应逐行拆分驼峰、连续大写、下划线与连字符并保留换行")
    check(TextTranslationPipeline.extractSelectedSubstring(from: "Hello 世界 🌍", nsRange: NSRange(location: 6, length: 2)) == "世界"
          && TextTranslationPipeline.extractSelectedSubstring(from: "Hello", nsRange: NSRange(location: NSNotFound, length: 0)) == nil
          && TextTranslationPipeline.extractSelectedSubstring(from: "Hello", nsRange: NSRange(location: 3, length: 10)) == nil
          && TextTranslationPipeline.extractSelectedSubstring(from: "   \n\t ", nsRange: NSRange(location: 0, length: 4)) == nil,
          "自家窗口选区安全截取应正确处理中文选区、NSNotFound、越界与纯空白选区")
    check(TextTranslationPipeline.isSensitiveBundleID("com.1password.1password")
          && TextTranslationPipeline.isSensitiveBundleID("com.apple.Passwords")
          && !TextTranslationPipeline.isSensitiveBundleID("com.apple.Safari"),
          "隐私应用名单应识别密码管理器并放行普通浏览器")

    var histRing = TextTranslationHistoryRing(maxCount: 2)
    histRing.record(TextTranslationHistoryItem(sourceText: "one", translatedText: "一", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    histRing.record(TextTranslationHistoryItem(sourceText: "two", translatedText: "二", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    histRing.record(TextTranslationHistoryItem(sourceText: "one", translatedText: "一", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    check(histRing.items.count == 2 && histRing.items[0].sourceText == "one", "翻译历史环应去重上浮并严守上限")
    histRing.record(TextTranslationHistoryItem(sourceText: "three", translatedText: "三", sourceLang: .en, targetLang: .zhHans, providerName: "Apple"))
    check(histRing.items.count == 2 && histRing.items[0].sourceText == "three" && histRing.items[1].sourceText == "one", "翻译历史环超出容量时应淘汰最早条目")

    // 旧版配置文件不含 sourceLang / autoMergeLineBreaks 时宽松解码不丢配置
    let legacyJSON = Data("{\"targetLang\":\"ja\",\"autoCopyTranslation\":false,\"preferKeychainStorage\":false,\"profiles\":[]}".utf8)
    if let decodedLegacy = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: legacyJSON) {
        check(!decodedLegacy.autoMergeLineBreaks && decodedLegacy.targetLang == .ja,
              "旧版翻译配置缺少 sourceLang / autoMergeLineBreaks 字段时应平稳回落默认值")
    } else {
        check(false, "旧版翻译配置 JSON 应可向后兼容解码")
    }
    // 源语种只在翻译窗口里生效：旧配置里留下的全局 sourceLang 不再读取，也不会写回
    let pollutedJSON = Data("{\"sourceLang\":\"ja\",\"targetLang\":\"ja\",\"profiles\":[]}".utf8)
    if let polluted = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: pollutedJSON),
       let reencoded = try? JSONEncoder().encode(polluted), let text = String(data: reencoded, encoding: .utf8) {
        check(!text.contains("sourceLang") && polluted.targetLang == .ja, "全局配置不再保存源语种，截图翻译固定自动检测")
    } else {
        check(false, "含旧 sourceLang 字段的配置应可解码")
    }
    let newFieldsCfg = TranslationSettingsConfig(targetLang: .en, autoMergeLineBreaks: true)
    newFieldsCfg.save(to: tmpURL)
    let reloadedNewFields = TranslationSettingsConfig.load(from: tmpURL)
    check(reloadedNewFields.targetLang == .en && reloadedNewFields.autoMergeLineBreaks, "合并断行配置应完整往返持久化")

    // 拉取到的模型列表随配置保存：接口地址不变时可直接下拉选择，改了接口地址就不再给出旧列表；旧配置缺字段时为空
    var cachedProf = TranslationProviderProfile(name: "DeepSeek", kind: .openAICompatible, endpoint: "https://api.deepseek.com ")
    cachedProf.rememberFetchedModels(["deepseek-chat", "deepseek-reasoner"])
    check(cachedProf.cachedModelChoices == ["deepseek-chat", "deepseek-reasoner"], "拉取后可直接下拉选择缓存的模型")
    if let data = try? JSONEncoder().encode(cachedProf), let back = try? JSONDecoder().decode(TranslationProviderProfile.self, from: data) {
        check(back.cachedModelChoices == cachedProf.cachedModelChoices, "模型列表缓存应随配置持久化")
    } else { check(false, "带模型缓存的服务配置应可编解码") }
    cachedProf.endpoint = "https://api.openai.com"
    check(cachedProf.cachedModelChoices.isEmpty, "接口地址改了就不再给出旧的模型列表")
    let legacyProf = try? JSONDecoder().decode(TranslationProviderProfile.self, from: Data("{\"kind\":\"openai_compatible\",\"name\":\"X\"}".utf8))
    check(legacyProf?.fetchedModels.isEmpty == true && legacyProf?.cachedModelChoices.isEmpty == true, "旧配置缺模型缓存字段时为空")

    // 10) 第二期核心单测：任务模式提示词、系统词典查词判定与解析、按内容弹性高度规划、多引擎并行配置持久化
    check(!TranslationTaskMode.translate.requiresLLM && TranslationTaskMode.polish.requiresLLM
          && TranslationTaskMode.grammar.requiresLLM && TranslationTaskMode.explain.requiresLLM,
          "润色 / 纠错 / 解释模式应标记为需要大模型服务，翻译模式支持全部引擎")
    let polishPrompt = TranslationTaskMode.polish.llmPrompts(text: "We need fix bug fast.", source: .en, target: .en, customSystemPrompt: "")
    check(polishPrompt.system.contains("editor") && polishPrompt.user.contains("Polish"), "润色模式应生成独立的编辑润色提示词")
    let explainPrompt = TranslationTaskMode.explain.llmPrompts(text: "idempotent", source: .auto, target: .zhHans, customSystemPrompt: "")
    check(explainPrompt.user.contains("Explain") && explainPrompt.user.contains("Simplified Chinese"), "解释模式应指定目标语种并清晰要求解释")

    check(TextTranslationPipeline.isLikelyDictionaryQuery("serendipity")
          && TextTranslationPipeline.isLikelyDictionaryQuery("machine learning")
          && !TextTranslationPipeline.isLikelyDictionaryQuery("https://example.com")
          && !TextTranslationPipeline.isLikelyDictionaryQuery("a\nb")
          && !TextTranslationPipeline.isLikelyDictionaryQuery("let x = foo(1);"),
          "系统词典查词判定应仅匹配 1–3 词自然短语并排除 URL、多行和代码语句")

    let parsedPipe = TextTranslationPipeline.parseSystemDictionaryEntry("serendipity | ˌserənˈdipədē | noun happy chance.", fallbackQuery: "serendipity")
    check(parsedPipe?.headword == "serendipity" && parsedPipe?.phonetic == "/ˌserənˈdipədē/" && parsedPipe?.definition == "noun happy chance.",
          "应准确提取 Apple 词典竖线分隔的词头、音标与释义")
    let parsedSlash = TextTranslationPipeline.parseSystemDictionaryEntry("apple /ˈæpl/ n. 苹果", fallbackQuery: "apple")
    check(parsedSlash?.headword == "apple" && parsedSlash?.phonetic == "/ˈæpl/" && parsedSlash?.definition == "n. 苹果",
          "应准确提取斜杠格式的音标与释义")

    let compactPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: nil, resultContentHeights: [28]
    )
    let dictPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: 54, resultContentHeights: [28]
    )
    let paraPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 130, dictionaryContentHeight: nil, resultContentHeights: [190]
    )
    let parallelPlan = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 60, dictionaryContentHeight: nil, resultContentHeights: [90, 110]
    )
    check(compactPlan.windowHeight >= 240 && compactPlan.windowHeight < 270 && compactPlan.sourceCardHeight == 72,
          "短词无词典时原文与译文卡都只占一行高，窗口收到约 255pt")
    check(dictPlan.windowHeight > compactPlan.windowHeight && dictPlan.dictionaryCardHeight >= 66, "命中系统词典时窗口应自动顺滑增高并留足词典卡片高度")
    let shortParallel = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: 54, resultContentHeights: [24, 24, 24]
    )
    check(shortParallel.perResultCardHeights.allSatisfy { $0 <= 70 }
          && shortParallel.resultsAreaHeight >= shortParallel.perResultCardHeights.reduce(0, +) + 14,
          "三引擎都只有几个字时每张卡只占一行高，三张卡与词典一屏放下，不用滚动")
    check(paraPlan.windowHeight > compactPlan.windowHeight && paraPlan.windowHeight <= 580, "长段落应自动撑开窗口高度且不超过上限")
    check(parallelPlan.perResultCardHeights.count == 2 && parallelPlan.windowHeight > compactPlan.windowHeight, "多引擎并行时应为每张卡片分配清晰高度并撑开结果区")

    // 多引擎并行长译文：完整展开不截断（零嵌套内滚），折叠卡片收拢为 28pt 紧凑标题栏
    let longParallel = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 110, dictionaryContentHeight: nil, resultContentHeights: [260, 220, 190], maxWindowHeight: 660
    )
    check(longParallel.perResultCardHeights[0] == 302 && longParallel.perResultCardHeights[1] == 262 && longParallel.perResultCardHeights[2] == 232,
          "并行长译文卡片应按真实内容完整展开不设 168pt 截断，实际: \(longParallel.perResultCardHeights)")
    let collapsedParallel = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 110, dictionaryContentHeight: nil, resultContentHeights: [260, 220], collapsedResultIndices: [0], maxWindowHeight: 660
    )
    check(collapsedParallel.perResultCardHeights[0] == 28 && collapsedParallel.perResultCardHeights[1] == 262,
          "已折叠并行卡片应收拢为 28pt 紧凑标题栏、其余卡片保持完整展开，实际: \(collapsedParallel.perResultCardHeights)")
    let longSingle = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 110, dictionaryContentHeight: nil, resultContentHeights: [400], maxWindowHeight: 680
    )
    check(longSingle.perResultCardHeights == [442] && longSingle.resultsAreaHeight > 380 && longSingle.windowHeight == 680,
          "单引擎长译文应随窗口高度上限自然撑开不再硬截在 260pt，实际: \(longSingle)")

    let pA = TranslationProviderProfile.makePreset(.appleNative)
    let pB = TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .deepseek)
    let pC = TranslationProviderProfile.makePreset(.tencent)
    let pD = TranslationProviderProfile.makePreset(.youdao)
    let pE = TranslationProviderProfile.makePreset(.googleFree)
    let pF = TranslationProviderProfile.makePreset(.microsoft)
    let pG = TranslationProviderProfile.makePreset(.caiyun)
    let parallelCfg = TranslationSettingsConfig(compareProfileIDs: [pA.id, pB.id, pA.id], profiles: [pA, pB])
    parallelCfg.save(to: tmpURL)
    let reloadedPar = TranslationSettingsConfig.load(from: tmpURL)
    check(reloadedPar.resolvedCompareProfiles.map(\.id) == [pA.id, pB.id], "多引擎并行配置应自动去重并完整往返持久化")

    // 4–6 引擎短译文与长译文弹性高度自适应：一屏能放下 4–6 张紧凑短译文卡，不硬截在 400pt
    let sixShort = TextTranslateAutoHeightPlan.compute(
        chromeHeight: 96, sourceContentHeight: 24, dictionaryContentHeight: nil,
        resultContentHeights: [24, 24, 24, 24, 24, 24], cardGap: 5, maxWindowHeight: 820
    )
    check(sixShort.perResultCardHeights.count == 6
          && sixShort.perResultCardHeights.allSatisfy { $0 <= 64 }
          && sixShort.resultsAreaHeight >= sixShort.perResultCardHeights.reduce(0, +) + 25,
          "6 引擎短译文时每张紧凑卡应≤64pt 且 6 张卡一屏完整放下无需滚动，实际: \(sixShort)")

    // 多引擎对照勾选状态机：默认上限 6 个，单引擎默认回显 1/6、不可取消至 0、2→6 递增、满 6 拦截、退回 1 自动清空 compareIDs
    let avail = [pA.id, pB.id, pC.id, pD.id, pE.id, pF.id, pG.id]
    check(CompareEngineSelection.maxParallelCount == 6, "多引擎并行默认上限应提升至 6 个")
    check(
        CompareEngineSelection.effectiveSelected(compareIDs: [], activeSingleID: pB.id, availableIDs: avail) == [pB.id],
        "单引擎态打开对照清单时应默认勾选当前生效引擎（1/6）"
    )
    let stayOne = CompareEngineSelection.toggle(profileID: pB.id, compareIDs: [], activeSingleID: pB.id, availableIDs: avail)
    check(stayOne.activeSingleID == pB.id && stayOne.compareIDs.isEmpty, "仅剩 1 个已选引擎时点击自身不得取消到 0 个")
    let enterTwo = CompareEngineSelection.toggle(profileID: pA.id, compareIDs: [], activeSingleID: pB.id, availableIDs: avail)
    check(enterTwo.compareIDs == [pB.id, pA.id], "单引擎态再勾选第 2 个引擎应进入 2 引擎并行对照")
    let enterThree = CompareEngineSelection.toggle(profileID: pC.id, compareIDs: enterTwo.compareIDs, activeSingleID: enterTwo.activeSingleID, availableIDs: avail)
    let enterFour = CompareEngineSelection.toggle(profileID: pD.id, compareIDs: enterThree.compareIDs, activeSingleID: enterThree.activeSingleID, availableIDs: avail)
    let enterFive = CompareEngineSelection.toggle(profileID: pE.id, compareIDs: enterFour.compareIDs, activeSingleID: enterFour.activeSingleID, availableIDs: avail)
    let enterSix = CompareEngineSelection.toggle(profileID: pF.id, compareIDs: enterFive.compareIDs, activeSingleID: enterFive.activeSingleID, availableIDs: avail)
    check(enterSix.compareIDs == [pB.id, pA.id, pC.id, pD.id, pE.id, pF.id], "应支持连续勾选至 6 个引擎并行对照")
    let cappedSeventh = CompareEngineSelection.toggle(profileID: pG.id, compareIDs: enterSix.compareIDs, activeSingleID: enterSix.activeSingleID, availableIDs: avail)
    check(cappedSeventh.compareIDs == enterSix.compareIDs, "已满 6 个时再点第 7 个不得静默顶掉已有选择")
    let backToSingle = CompareEngineSelection.toggle(profileID: pB.id, compareIDs: enterTwo.compareIDs, activeSingleID: enterTwo.activeSingleID, availableIDs: avail)
    check(backToSingle.activeSingleID == pA.id && backToSingle.compareIDs.isEmpty, "从 2 引擎取消勾选剩余 1 个时应自动归一为单引擎态并切换主引擎")

    // 11) 鼠标划词悬浮译标：手势过滤、文本有效性校验与贴边坐标计算
    check(SelectionGestureFilter.shouldInspect(dragDistance: 24, durationSeconds: 0.25, clickCount: 1, hasDisqualifyingModifiers: false),
          "正常拖选应触发选区嗅探")
    check(!SelectionGestureFilter.shouldInspect(dragDistance: 2, durationSeconds: 0.1, clickCount: 1, hasDisqualifyingModifiers: false),
          "普通单击微小抖动不得误触发")
    check(SelectionGestureFilter.shouldInspect(dragDistance: 0, durationSeconds: 0.08, clickCount: 2, hasDisqualifyingModifiers: false),
          "双击选词应触发选区嗅探")
    check(!SelectionGestureFilter.shouldInspect(dragDistance: 40, durationSeconds: 0.2, clickCount: 1, hasDisqualifyingModifiers: true),
          "按住 ⌘/⌃/⌥ 拖拽不得触发划词译标")
    check(SelectionGestureFilter.isIgnoredChromeRole("AXScrollBar") && SelectionGestureFilter.isIgnoredChromeRole("AXButton")
          && !SelectionGestureFilter.isIgnoredChromeRole("AXStaticText"),
          "按钮与滚动条等界面控件角色应被排除，静态文本允许触发")
    check(SelectionGestureFilter.isValidBubbleSelection("Hello world")
          && SelectionGestureFilter.isValidBubbleSelection("划词翻译")
          && !SelectionGestureFilter.isValidBubbleSelection("   \n\t ")
          && !SelectionGestureFilter.isValidBubbleSelection("123456---")
          && !SelectionGestureFilter.isValidBubbleSelection(String(repeating: "a", count: 16_001)),
          "有效划词文本须包含文字且长度在 1–16000 字符之间")

    let field = "A😀中文B"
    check(SelectionGestureFilter.selectedSubstring(in: field, range: NSRange(location: 1, length: 4)) == "😀中文",
          "只暴露 AXValue 与选区的控件应按 UTF-16 取原文，不能把相邻文字带进译标")
    for range in [NSRange(location: 2, length: 1), NSRange(location: 1, length: 0),
                  NSRange(location: NSNotFound, length: 1), NSRange(location: 4, length: Int.max)] {
        check(SelectionGestureFilter.selectedSubstring(in: field, range: range) == nil, "无效或空 AX 选区不可当成文本")
    }

    let vf = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let normalBubble = SelectionBubblePlacement.frame(near: CGPoint(x: 500, y: 500), screenVisibleFrame: vf)
    check(normalBubble.minX == 508 && normalBubble.minY == 506 && normalBubble.width == 24 && normalBubble.height == 24,
          "正常位置应落在光标右上方且为 24×24")
    let topBubble = SelectionBubblePlacement.frame(near: CGPoint(x: 500, y: 885), screenVisibleFrame: vf)
    check(topBubble.maxY < 885 && topBubble.minY >= vf.minY + 8, "贴近屏幕顶边时悬浮译标应自动翻到光标下方")
    let rightBubble = SelectionBubblePlacement.frame(near: CGPoint(x: 1435, y: 500), screenVisibleFrame: vf)
    check(rightBubble.maxX <= vf.maxX - 8, "贴近屏幕右缘时悬浮译标应折回光标左侧并不越界")
    check(SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: "com.mitchellh.ghostty")
          && SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: "com.todesktop.230313mzl4w4u92")
          && !SelectionGestureFilter.allowsOptionSelectionDrag(forBundleID: "com.apple.Safari"),
          "终端与代码编辑器应允许 ⌥ 拖选（兼容 Claude Code / tmux 鼠标模式），浏览器仍阻止 ⌥ 拖选")
    check(SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: "com.mitchellh.ghostty")
          && SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: "com.electron.lark")
          && !SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: "com.apple.finder")
          && !SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: "com.figma.Desktop")
          && !SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: "com.1password.1password"),
          "悬浮译标无损兜底应放行终端与 Electron，排除访达、画布软件与密码管理器")

    // 11.5) 借剪贴板复制 / 粘贴时只在目标是文字元素时合成按键（#27：远程桌面会把合成的 ⌘C 转发成裸字符 c）
    let cursorID = "com.todesktop.230313mzl4w4u92"
    check(SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: cursorID)
          && SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: "com.netease.uuremote"),
          "悬浮译标兜底不再按远程软件名单排除，Cursor（包名含 todesk 子串）不能被误伤")
    check(SelectionGestureFilter.isTextElementRole("AXTextArea")
          && SelectionGestureFilter.isTextElementRole("AXTextField")
          && SelectionGestureFilter.isTextElementRole("AXStaticText")
          && !SelectionGestureFilter.isTextElementRole("AXGroup")
          && !SelectionGestureFilter.isTextElementRole("AXImage")
          && !SelectionGestureFilter.isTextElementRole("AXWebArea")
          && !SelectionGestureFilter.isTextElementRole(nil),
          "只有文本区、输入框与静态文字算文字元素；画布、图片、整页网页区域不算")
    check(SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.mitchellh.ghostty", targetRole: nil)
          && SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: cursorID, targetRole: "AXGroup")
          && SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.example.Reader", targetRole: "AXStaticText")
          && !SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.netease.uuremote", targetRole: "AXImage")
          && !SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.microsoft.rdc.macos", targetRole: "AXGroup")
          && !SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.google.Chrome", targetRole: "AXGroup")
          && !SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.example.Unknown", targetRole: nil),
          "终端 / 编辑器或文字元素才允许合成 ⌘C / ⌘V；远程画面、网页画布与读不到角色时不发")
    let plan = SelectionGestureFilter.clipboardCommandPlan
    check(plan(.enabled, false) == .menuPress
          && plan(.enabled, true) == .menuPressThenKey
          && plan(.disabled, true) == .skip
          && plan(.disabled, false) == .skip
          && plan(.unavailable, true) == .keyOnly
          && plan(.unavailable, false) == .skip,
          "菜单项置灰即放弃；能点菜单先点菜单；没有菜单项时只有允许合成按键才发")
    // 端到端场景：UU 远程没有「拷贝」菜单、鼠标下是图片 → 放弃；远程桌面有「拷贝」菜单 → 只点菜单不发按键；Ghostty 没有 ⌘C 菜单项 → 发按键
    check(plan(.unavailable, SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.netease.uuremote", targetRole: "AXImage")) == .skip
          && plan(.enabled, SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.microsoft.rdc.macos", targetRole: "AXGroup")) == .menuPress
          && plan(.unavailable, SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: "com.mitchellh.ghostty", targetRole: "AXTextArea")) == .keyOnly,
          "远程桌面里不合成按键，GPU 终端仍保留 ⌘C 兜底")

    let w0 = CGRect(x: 100, y: 100, width: 800, height: 600)
    check(!SelectionGestureFilter.didWindowGeometryChange(before: w0, after: CGRect(x: 101, y: 100, width: 800, height: 600))
          && SelectionGestureFilter.didWindowGeometryChange(before: w0, after: CGRect(x: 120, y: 100, width: 800, height: 600))
          && SelectionGestureFilter.didWindowGeometryChange(before: w0, after: CGRect(x: 100, y: 100, width: 840, height: 600)),
          "窗口移动或缩放判定应准确识别拖拽标题栏与拉动窗边")

    // 12) 新增翻译渠道（Google 免 Key / 微软 Azure / 彩云小译 / 小牛翻译）与扩展大模型预设
    let gProf = TranslationProviderProfile.makePreset(.googleFree)
    let msProf = TranslationProviderProfile.makePreset(.microsoft)
    var cyProf = TranslationProviderProfile.makePreset(.caiyun)
    var ntProf = TranslationProviderProfile.makePreset(.niutrans)
    check(gProf.isConfiguredReady && gProf.isLocalNoKeyEndpoint,
          "Google 翻译在未填密钥时应默认免 Key 就绪")
    check(!msProf.isConfiguredReady, "微软 Azure 翻译未填密钥前不应判定就绪")
    var msAzure = msProf; msAzure.apiKey = "azure-key"
    check(msAzure.isConfiguredReady && !msAzure.isLocalNoKeyEndpoint, "微软 Azure 翻译填入密钥后应判定就绪")
    check(!cyProf.isConfiguredReady && !ntProf.isConfiguredReady, "彩云小译与小牛翻译未填密钥前不应判定为就绪")
    cyProf.apiKey = "tok"; ntProf.apiKey = "key"
    check(cyProf.isConfiguredReady && ntProf.isConfiguredReady, "填入 Token/Key 后彩云与小牛应判定就绪")
    check(TranslationTargetLang.zhHans.googleCode == "zh-CN" && TranslationTargetLang.zhHant.googleCode == "zh-TW"
          && TranslationSourceLang.auto.googleCode == "auto"
          && TranslationTargetLang.zhHans.microsoftCode == "zh-Hans" && TranslationSourceLang.auto.microsoftCode == nil
          && TranslationTargetLang.zhHant.caiyunCode == "zh" && TranslationTargetLang.zhHant.niutransCode == "cht",
          "新增翻译渠道的语种代码映射应准确")
    check(LLMQuickPreset.allCases.count == 28
          && LLMQuickPreset.match(endpoint: "https://api-inference.modelscope.cn/v1") == .modelscope
          && LLMQuickPreset.match(endpoint: "https://api.cerebras.ai/v1") == .cerebras
          && LLMQuickPreset.match(endpoint: "https://api.together.xyz/v1") == .together
          && LLMQuickPreset.match(endpoint: "https://api.fireworks.ai/inference/v1") == .fireworks
          && LLMQuickPreset.match(endpoint: "https://models.inference.ai.azure.com") == .githubModels
          && LLMQuickPreset.match(endpoint: "https://integrate.api.nvidia.com/v1") == .nvidiaNIM
          && LLMQuickPreset.match(endpoint: "http://127.0.0.1:8080/v1") == .mlxLocal,
          "新增 7 家大模型与本机推理预设应可正确反查匹配")

    // 13) 翻译历史多引擎合并存储与按引擎精准取回
    var multiHist = TextTranslationHistoryRing(maxCount: 10)
    let id1 = UUID(), id2 = UUID()
    multiHist.record(TextTranslationHistoryItem(
        sourceText: "Hello world", translatedText: "你好世界",
        sourceLang: .auto, targetLang: .zhHans, mode: .translate,
        providerName: "Google 翻译", profileID: id1
    ))
    multiHist.record(TextTranslationHistoryItem(
        sourceText: "Hello world", translatedText: "世界你好",
        sourceLang: .auto, targetLang: .zhHans, mode: .translate,
        providerName: "DeepSeek", profileID: id2
    ))
    multiHist.record(TextTranslationHistoryItem(
        sourceText: "Hello world", translatedText: "Hello, world!",
        sourceLang: .auto, targetLang: .zhHans, mode: .polish,
        providerName: "DeepSeek", profileID: id2
    ))
    check(multiHist.items.count == 2, "同原文同语种同模式的多引擎结果应合并到同一历史条，不同模式应分别保留")
    if let transEntry = multiHist.items.first(where: { $0.mode == .translate }) {
        check(transEntry.results.count == 2
              && transEntry.result(forProfileID: id1)?.translatedText == "你好世界"
              && transEntry.result(forProfileID: id2)?.translatedText == "世界你好"
              && transEntry.translatedPreviewLine.contains("2"),
              "多引擎并行翻译历史应完整保留各引擎译文并支持按 profileID 精准回显")
    } else {
        check(false, "历史记录中应存在 translate 模式条目")
    }

    // 14) 默认翻译服务未就绪时的单服务/多服务统一校验与跳过原因说明 (#37)
    var bilibiliUnready = TranslationProviderProfile(
        name: "Bilibili 翻译",
        kind: .openAIResponses,
        isEnabled: true,
        endpoint: "https://api.openai.com/v1/responses",
        apiKey: ""
    )
    check(!bilibiliUnready.isConfiguredReady && bilibiliUnready.unreadyReason == .missingAPIKey,
          "公网 OpenAI Responses 接口留空 API Key 时应报告 .missingAPIKey")

    // 单服务场景：不再兜底返回未就绪的首项，直接给出原因并阻断请求
    let singleUnreadyCfg = TranslationSettingsConfig(
        activeProfileID: bilibiliUnready.id,
        profiles: [bilibiliUnready]
    )
    check(singleUnreadyCfg.resolvedActiveProfile == nil,
          "单服务未就绪时 resolvedActiveProfile 必须返回 nil，不得兜底返回缺 Key 的服务")
    let singleRes = singleUnreadyCfg.resolveDispatch()
    if case .unavailable(let prof, let reason, let isExplicit) = singleRes {
        check(prof?.id == bilibiliUnready.id && reason == .missingAPIKey && !isExplicit,
              "单服务未就绪应返回默认服务缺 API Key")
        check(singleRes.unavailableHeadline == "默认服务「Bilibili 翻译」缺少 API Key",
              "单服务未就绪标题应指明默认服务名与具体缺项，实际: \(singleRes.unavailableHeadline)")
    } else {
        check(false, "单服务未就绪时 resolveDispatch 应返回 .unavailable")
    }

    // 多服务场景：默认服务缺 Key 时自动改用首个就绪服务，并明确给出跳过原因与替代服务名
    var readyOpenAI = TranslationProviderProfile(
        name: "OpenAI",
        kind: .openAICompatible,
        isEnabled: true,
        endpoint: "https://api.openai.com/v1",
        apiKey: "sk-ready-123"
    )
    let multiCfg = TranslationSettingsConfig(
        activeProfileID: bilibiliUnready.id,
        profiles: [bilibiliUnready, readyOpenAI]
    )
    check(multiCfg.resolvedActiveProfile?.id == readyOpenAI.id,
          "多服务场景默认服务未就绪时应改用已就绪的 OpenAI")
    if case .ready(let chosen, let skipped) = multiCfg.resolveDispatch() {
        check(chosen.id == readyOpenAI.id
              && skipped?.defaultName == "Bilibili 翻译"
              && skipped?.reason == .missingAPIKey
              && skipped?.substituteName == "OpenAI"
              && skipped?.localizedMessage() == "默认服务「Bilibili 翻译」缺少 API Key，本次改用「OpenAI」",
              "多服务改用其他服务时应同时返回默认服务跳过原因与本次实际使用的服务")
    } else {
        check(false, "多服务含已就绪服务时 resolveDispatch 应返回 .ready")
    }

    // 显式指定未就绪服务：不静默改用其他服务，直接说明该服务缺项
    if case .unavailable(let prof, let reason, let isExplicit) = multiCfg.resolveDispatch(preferredID: bilibiliUnready.id) {
        check(prof?.id == bilibiliUnready.id && reason == .missingAPIKey && isExplicit,
              "显式选择未就绪服务时应直接返回该服务的缺项原因")
    } else {
        check(false, "显式选择未就绪服务不应静默切换其他服务")
    }

    // 默认服务被禁用、缺接口地址、缺 AppID/密钥、缺 Webhook 模板等分支核验
    bilibiliUnready.apiKey = "sk-filled"
    bilibiliUnready.isEnabled = false
    let disabledDefaultCfg = TranslationSettingsConfig(
        activeProfileID: bilibiliUnready.id,
        profiles: [bilibiliUnready, readyOpenAI]
    )
    if case .ready(_, let skipped) = disabledDefaultCfg.resolveDispatch() {
        check(skipped?.reason == .disabled && skipped?.shortReasonText == "默认服务「Bilibili 翻译」未启用",
              "默认服务被关闭时应明确说明「未启用」")
    } else {
        check(false, "默认服务被关闭且有其他就绪服务时应返回 .ready")
    }
    readyOpenAI.endpoint = "   "
    check(readyOpenAI.unreadyReason == .missingEndpoint, "空白接口地址应识别为 .missingEndpoint")
    var baiduProf = TranslationProviderProfile.makePreset(.baidu)
    baiduProf.isEnabled = true
    check(baiduProf.unreadyReason == .missingAppIDAndKey, "百度未填 AppID 和密钥时应识别为 .missingAppIDAndKey")
    baiduProf.apiKey = "sec"
    check(baiduProf.unreadyReason == .missingAppID, "百度仅填密钥未填 AppID 时应识别为 .missingAppID")
    var hookProf = TranslationProviderProfile.makePreset(.customWebhook)
    hookProf.isEnabled = true
    hookProf.customBodyTemplate = ""
    check(hookProf.unreadyReason == .missingBodyTemplate, "自定义接口缺少请求模板时应识别为 .missingBodyTemplate")

    // 系统朗读音色择优：解析 macOS 辅助功能交替数组 / 字典偏好 + 自动优先 Siri/神经网络/高质量音色
    let axArrayPref: [Any] = [
        "en", ["_type": "Speech.VoiceSelection", "voiceId": "com.apple.voice.premium.en-GB.Daniel"],
        "zh-Hans", ["_type": "Speech.VoiceSelection", "voiceId": "com.apple.siri.natural.zh-CN-D"]
    ]
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "en-US", from: axArrayPref) == "com.apple.voice.premium.en-GB.Daniel",
          "辅助功能交替数组中的 en 偏好应匹配 en-US")
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "zh-CN", from: axArrayPref) == "com.apple.siri.natural.zh-CN-D",
          "辅助功能中的 zh-Hans 偏好应匹配 zh-CN")
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "zh-TW", from: axArrayPref) == nil,
          "简体中文偏好不应串台匹配到繁体 zh-TW")
    check(SpeechVoiceSelector.preferredVoiceIdentifier(for: "ja-JP", from: ["ja-JP": "com.apple.voice.enhanced.ja-JP.Kyoko"]) == "com.apple.voice.enhanced.ja-JP.Kyoko",
          "字典格式的辅助功能偏好也应正常解析")

    let sampleVoices: [SpeechVoiceCandidate] = [
        .init(identifier: "com.apple.voice.super-compact.en-US.Samantha", language: "en-US", quality: 1),
        .init(identifier: "com.apple.eloquence.en-US.Eddy", language: "en-US", quality: 2),
        .init(identifier: "com.apple.speech.synthesis.voice.Fred", language: "en-US", quality: 3),
        .init(identifier: "com.apple.voice.novelty.en-US.Bells", language: "en-US", quality: 3, isNovelty: true),
        .init(identifier: "com.apple.siri.natural.en-US-G", language: "en-US", quality: 2),
        .init(identifier: "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium", language: "en-US", quality: 2),
        .init(identifier: "com.apple.voice.premium.en-GB.Daniel", language: "en-GB", quality: 3),
        .init(identifier: "com.apple.voice.compact.zh-CN.Tingting", language: "zh-CN", quality: 1),
        .init(identifier: "com.apple.siri.natural.Li-Mu", language: "zh-CN", quality: 2),
        .init(identifier: "com.apple.ttsbundle.gryphon-neural_Chenghan_zh-TW_premium", language: "zh-TW", quality: 2)
    ]
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "en-US", candidates: sampleVoices) == "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium",
          "未指定系统偏好时，en-US 应优先选同地区最高质量神经网络音色并跳过新奇/Eloquence/MacinTalk")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "en-US", candidates: sampleVoices, preferredID: "com.apple.voice.premium.en-GB.Daniel") == "com.apple.voice.premium.en-GB.Daniel",
          "用户在辅助功能中为英文指定英式音色时应优先尊重系统偏好")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "en-US", candidates: sampleVoices, preferredID: "com.apple.siri.natural.Li-Mu") == "com.apple.ttsbundle.gryphon-neural_Simone_en-US_premium",
          "跨语种不兼容偏好（中文音色读英文）应被安全忽略并回退到英文最优音色")
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "zh-CN", candidates: sampleVoices) == "com.apple.siri.natural.Li-Mu",
          "zh-CN 应优先选用同地区 Siri 自然音色而非紧凑机械音或台湾腔")
    let compactOnly: [SpeechVoiceCandidate] = [
        .init(identifier: "com.apple.voice.super-compact.zh-CN.Tingting", language: "zh-CN", quality: 1),
        .init(identifier: "com.apple.voice.compact.zh-CN.Tingting", language: "zh-CN", quality: 1)
    ]
    check(SpeechVoiceSelector.bestVoiceIdentifier(for: "zh-CN", candidates: compactOnly) == "com.apple.voice.compact.zh-CN.Tingting",
          "同为默认质量时应优先 compact 而非 super-compact")

    // 润色 / 纠错 / 解释模式下自动过滤非大模型并行引擎，翻译模式保持全部
    let mixedParallel = [
        TranslationProviderProfile.makePreset(.openAICompatible),
        TranslationProviderProfile.makePreset(.youdao),
        TranslationProviderProfile.makePreset(.googleFree)
    ]
    check(CompareEngineSelection.profilesForMode(mixedParallel, mode: .translate).count == 3,
          "翻译模式应保留全部并行引擎")
    for llmMode in TranslationTaskMode.allCases where llmMode.requiresLLM {
        let filtered = CompareEngineSelection.profilesForMode(mixedParallel, mode: llmMode)
        check(filtered.count == 1 && filtered[0].kind == .openAICompatible,
              "\(llmMode.rawValue) 模式应仅保留大模型服务并跳过非大模型服务")
    }
}
