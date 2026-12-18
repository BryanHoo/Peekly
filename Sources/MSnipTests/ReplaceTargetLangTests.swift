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
}
