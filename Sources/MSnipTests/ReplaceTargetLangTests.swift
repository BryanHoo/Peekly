import Foundation
import MSnipCore

func testReplaceTargetLang() {
    // 旧版配置没有 replaceTargetLang：解码为未设置，「翻译并原地替换」跟随默认目标语言
    let legacyJSON = Data("{\"targetLang\":\"ja\",\"profiles\":[]}".utf8)
    if let legacy = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: legacyJSON) {
        check(legacy.replaceTargetLang == nil && legacy.effectiveReplaceTargetLang == .ja,
              "旧版配置缺少原地替换目标语言时应跟随默认目标语言")
    } else {
        check(false, "缺少 replaceTargetLang 的旧版配置应可解码")
    }

    let split = TranslationSettingsConfig(targetLang: .zhHans, replaceTargetLang: .en)
    check(split.effectiveReplaceTargetLang == .en && split.targetLang == .zhHans,
          "单独设置原地替换目标语言后应使用它，默认目标语言不变")

    let custom = TranslationTargetLang.custom("粤语口语")
    let explicitCfg = TranslationSettingsConfig(targetLang: .zhHans, replaceTargetLang: custom)
    if let data = try? JSONEncoder().encode(explicitCfg),
       let back = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data) {
        check(back.replaceTargetLang == custom && back.effectiveReplaceTargetLang == custom,
              "原地替换目标语言（含自定义）应完整往返编解码")
    } else {
        check(false, "含原地替换目标语言的配置应可编解码")
    }

    let followCfg = TranslationSettingsConfig(targetLang: .ko)
    if let data = try? JSONEncoder().encode(followCfg), let text = String(data: data, encoding: .utf8),
       let back = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data) {
        check(!text.contains("replaceTargetLang"), "跟随默认目标语言时不应写出 replaceTargetLang 键")
        check(back.replaceTargetLang == nil && back.effectiveReplaceTargetLang == .ko,
              "跟随默认目标语言的配置往返后仍应跟随")
    } else {
        check(false, "跟随默认目标语言的配置应可编解码")
    }

    // 按上次译文反译：配置往返、永不透传哨兵值、语种归一化、短词过滤、同应用隔离、同语种保护、活跃续期与超时淘汰
    let revCfg = TranslationSettingsConfig(targetLang: .autoZhEn, replaceTargetLang: .reverseLastSource)
    check(revCfg.usesReverseLastSourceForReplace, "选中按上次译文反译时开关标志为真")
    check(revCfg.effectiveReplaceTargetLang == .autoZhEn && !revCfg.effectiveReplaceTargetLang.isReverseLastSource,
          "无记忆回退时 effectiveReplaceTargetLang 必须回退到 targetLang，绝不透传哨兵 rawValue")
    check(ReplaceReverseLanguageMemory.isSameLanguage(.zhHans, .zhHant), "简繁共用短句不应触发中文到中文的反译")
    if let data = try? JSONEncoder().encode(revCfg),
       let decoded = try? JSONDecoder().decode(TranslationSettingsConfig.self, from: data) {
        check(decoded.replaceTargetLang == .reverseLastSource && decoded.usesReverseLastSourceForReplace,
              "按上次译文反译往返编解码一致")
    } else {
        check(false, "按上次译文反译编解码失败")
    }

    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "ja") == .ja, "ja 归一化")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "en-US") == .en, "en-US 归一化为 en")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "zh-TW") == .zhHant, "zh-TW 归一化为 zh-Hant")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "zh-CN") == .zhHans, "zh-CN 归一化为 zh-Hans")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "fr-FR") == .fr, "fr-FR 归一化为 fr")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "auto") == nil, "auto 不应记入反译记忆")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "und") == nil, "und 不应记入反译记忆")
    check(ReplaceReverseLanguageMemory.normalizedTargetLang(from: "reverse_last_source") == nil, "哨兵值不应记入反译记忆")

    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "git") == nil, "极短 ASCII 词过滤不入 NL")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "PR") == nil, "极短缩写词过滤不入 NL")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "Bonjour") == 0.85, "足够长的纯 ASCII 文本走 0.85 门槛")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "café") == 0.80, "带重音拉丁词走 0.80 门槛")
    check(ReplaceReverseLanguageMemory.nlDetectionConfidenceThreshold(for: "нет") == 0.80, "西里尔短词走 0.80 门槛")

    check(ReplaceReverseLanguageMemory.defaultTTL == 30 * 60, "按上次译文反译默认有效期应为 30 分钟")
    var mem = ReplaceReverseLanguageMemory(ttl: 900)
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    mem.record(appKey: "com.tinyspeck.slackmacgap", detectedSourceCode: "ja", now: t0)

    // 关闭反译模式时忽略记忆
    let rOff = mem.resolveReplaceTarget(settings: split, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(60))
    check(rOff.target == .en && !rOff.reversedFromMemory, "未开启反译模式时始终按固定目标语言")

    // 同应用内写中文 → 反译成日语
    let rHit = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(60))
    check(rHit.target == .ja && rHit.reversedFromMemory, "同应用内刚译过日语，写中文应反译为日语")

    // 跨应用完全隔离
    let rOther = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tencent.xinWeChat", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(65))
    check(rOther.target == .autoZhEn && !rOther.reversedFromMemory, "切换到其他应用不应串台")

    // 草稿与记忆同语种时自动回退，避免日→日 / 中→中无效替换
    let rSame = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "ja", now: t0.addingTimeInterval(70))
    check(rSame.target == .autoZhEn && !rSame.reversedFromMemory, "草稿与记忆同语种时应平滑回退默认目标语言")

    // 活跃对话在 10 分钟后命中并续期，到 20 分钟仍有效；静置超过 15 分钟后过期
    let rKeepAlive = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(600))
    check(rKeepAlive.target == .ja && rKeepAlive.reversedFromMemory, "10 分钟内命中应成功并续期")
    let rExtended = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: nil, now: t0.addingTimeInterval(1200))
    check(rExtended.target == .ja && rExtended.reversedFromMemory, "续期后 20 分钟仍在活跃窗口内且草稿语种未知时允许反译")
    let rExpired = mem.resolveReplaceTarget(settings: revCfg, appKey: "com.tinyspeck.slackmacgap", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(1200 + 901))
    check(rExpired.target == .autoZhEn && !rExpired.reversedFromMemory, "静置超过 TTL 后应失效并回退默认")

    mem.record(appKey: "chat", detectedSourceCode: "en", now: t0)
    let rollback = mem.resolveReplaceTarget(settings: revCfg, appKey: "chat", draftLangCode: "ja", now: t0.addingTimeInterval(-1))
    check(!rollback.reversedFromMemory, "系统时间回拨后不应使用未来的记录")

    // 超过 maxApps 容量上限时淘汰最早记录
    var capMem = ReplaceReverseLanguageMemory(ttl: 900)
    for i in 0..<20 {
        capMem.record(appKey: "app.\(i)", detectedSourceCode: "fr", now: t0.addingTimeInterval(Double(i)))
    }
    let evicted = capMem.resolveReplaceTarget(settings: revCfg, appKey: "app.0", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(30))
    let kept = capMem.resolveReplaceTarget(settings: revCfg, appKey: "app.19", draftLangCode: "zh-Hans", now: t0.addingTimeInterval(30))
    check(!evicted.reversedFromMemory && kept.target == .fr && kept.reversedFromMemory, "超出应用上限时应淘汰最早记录并保留最新记录")
}
