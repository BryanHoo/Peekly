import Foundation
import MSnipCore

/// 审阅加固回归：外部触发安全降级、翻译配置逐字段/逐条容错与损坏备份、UTF-8 安全截断
func testReviewHardening() {
    let lines = ["Copy", "A\nB", "Copy", " Copy", "A\nB"]
    let batch = TranslationLineBatch(lines)
    check(batch?.lines == ["Copy", "A\nB", " Copy"], "独立翻译项按首次出现排序，保留段内换行和空白")
    check(batch?.restored(["复制", "甲\n乙", " 复制"]) == ["复制", "甲\n乙", "复制", " 复制", "甲\n乙"], "重复项应按原位置回填")
    check(batch?.restored(["复制"]) == ["复制", "A\nB", "复制", " Copy", "A\nB"], "服务端漏译尾项时保留相应原文")
    check(TranslationLineBatch(["é", "e\u{301}"]) == nil && TranslationLineBatch([]) == nil, "字节不同或没有重复项时不应改写请求")

    let plain = String(repeating: "页面 1 👩🏽‍💻\n", count: 512) + "结束"
    for reply in [plain, "\u{3000}\n" + plain + "\r\n", "", " \t\n"] {
        check(LLMProtocolHelpers.stripThinkingTags(reply) == reply.trimmingCharacters(in: .whitespacesAndNewlines),
              "不带思考标签的流式文本应只去除首尾空白")
    }
    check(LLMProtocolHelpers.stripThinkingTags("<THINK>忽略</THINK> 1 < 2") == "1 < 2", "混合大小写的思考标签与正文小于号须正确区分")

    // 1) URL Scheme / 命令行 / IPC 等外部渠道不得触发静默全屏截图（防止无权限进程借道屏幕录制权限）
    check(MSnipLaunchCommand.fullscreen.resolvedForExternalTrigger == .capture, "外部触发的全屏截图应降级为需用户确认的交互式截图")
    check(
        !MSnipLaunchCommand.allCases.contains { $0.resolvedForExternalTrigger == .fullscreen },
        "任何外部命令降级后都不应再是静默全屏截图"
    )
    for cmd in MSnipLaunchCommand.allCases where cmd != .fullscreen {
        check(cmd.resolvedForExternalTrigger == cmd, "非静默截屏类外部命令应保持原语义: \(cmd)")
    }
    check(
        MSnipLaunchCommand.parse(url: URL(string: "msnip://fullscreen")!)?.resolvedForExternalTrigger == .capture
            && MSnipLaunchCommand.parse(arguments: ["MSnip", "--fullscreen"])?.resolvedForExternalTrigger == .capture,
        "msnip://fullscreen 与 --fullscreen 解析后都应降级为交互式截图"
    )

    // 隐藏菜单栏图标后：只有手动冷启动且无其他命令时直接打开设置
    check(MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: .manual, menuBarIconVisible: false, launchCommand: nil), "图标隐藏时手动打开应进入设置")
    check(!MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: .manual, menuBarIconVisible: true, launchCommand: nil), "图标可见时手动打开不应弹出设置")
    check(!MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: .loginItem, menuBarIconVisible: false, launchCommand: nil), "登录自启不应弹出设置")
    check(!MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: .background, menuBarIconVisible: false, launchCommand: nil), "后台拉起不应弹出设置")
    check(!MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: .manual, menuBarIconVisible: false, launchCommand: .ocr), "带命令启动应执行命令而非打开设置")
    check(
        !MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: .manual, menuBarIconVisible: false, launchCommand: MSnipLaunchCommand.parse(arguments: ["MSnip", "--tray"])),
        "LaunchAgent 带 --tray 拉起时不应弹出设置"
    )

    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("msnip_review_\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    // 2) 旧版缺字段、降级遇到未知协议、个别字段类型异常：只跳过/回退出问题的部分，绝不清空其余密钥
    let tolerantURL = dir.appendingPathComponent("translation_providers.json")
    let keepID = UUID()
    let legacyJSON = """
    {
      "activeProfileID": "\(keepID.uuidString)",
      "targetLang": "en",
      "profiles": [
        {"id": "\(keepID.uuidString)", "name": "My DeepSeek", "kind": "openai_compatible",
         "endpoint": "https://api.deepseek.com", "apiKey": "sk-keep-me", "model": "deepseek-chat"},
        {"id": "\(UUID().uuidString)", "name": "Future", "kind": "future_protocol_v9", "apiKey": "sk-future"},
        {"id": "\(UUID().uuidString)", "name": "Odd", "kind": "baidu_fanyi", "isEnabled": "yes",
         "appIdOrSecretId": 12345, "apiKey": "baidu-secret", "fieldFromNewerVersion": true}
      ]
    }
    """
    try? Data(legacyJSON.utf8).write(to: tolerantURL)
    let tolerant = TranslationSettingsConfig.load(from: tolerantURL)
    check(tolerant.profiles.count == 2, "未知协议档案应单条跳过、其余保留，实际 \(tolerant.profiles.count) 条")
    if tolerant.profiles.count == 2 {
        let ds = tolerant.profiles[0], bd = tolerant.profiles[1]
        check(ds.id == keepID && ds.name == "My DeepSeek" && ds.apiKey == "sk-keep-me" && ds.systemPrompt.isEmpty,
              "缺少字段的旧版档案应完整保留 API Key 并以空串补齐缺省字段")
        check(bd.kind == .baidu && bd.apiKey == "baidu-secret" && bd.isEnabled && bd.appIdOrSecretId.isEmpty,
              "字段类型异常时应仅该字段回退默认，不影响同条档案的密钥")
    }
    check(tolerant.activeProfileID == keepID && tolerant.targetLang == .en, "顶层偏好应在档案容错后照常保留")
    let backupsAfterTolerant = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains("unreadable") }
    check(backupsAfterTolerant.isEmpty, "可解析的配置文件不应产生损坏备份")

    // 3) 完全无法解析的配置文件：重建默认前必须先 0600 备份原件
    let brokenURL = dir.appendingPathComponent("broken_providers.json")
    let brokenBytes = Data("{\"profiles\": [{\"apiKey\": \"sk-truncated".utf8)
    try? brokenBytes.write(to: brokenURL)
    let rebuilt = TranslationSettingsConfig.load(from: brokenURL)
    check(!rebuilt.profiles.isEmpty, "损坏配置应回退为可用的默认服务列表")
    let backupName = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).first { $0.hasPrefix("broken_providers.unreadable-") }
    check(backupName != nil, "损坏配置在重建前应留下 .unreadable 备份")
    if let backupName {
        let backupURL = dir.appendingPathComponent(backupName)
        let perms = (try? fm.attributesOfItem(atPath: backupURL.path)[.posixPermissions] as? NSNumber)?.int16Value ?? 0
        check((try? Data(contentsOf: backupURL)) == brokenBytes, "备份应逐字节保留原件以便找回密钥")
        check(perms == 0o600, "含密钥的备份文件权限必须为 0600，实际: \(String(perms, radix: 8))")
    }

    // 4) 错误响应按字节截断落在中文字符中间时不应整体丢失
    let zh = Data("参数错误".utf8) // 12 字节，每字 3 字节
    check(String(data: zh.prefix(7), encoding: .utf8) == nil, "前置条件：按字节截断中文时 String(data:) 会整体返回 nil")
    check(LLMProtocolHelpers.utf8Snippet(zh, maxBytes: 7) == "参数", "截断残缺尾字节后应保留完整的前序中文")
    check(LLMProtocolHelpers.utf8Snippet(zh, maxBytes: 100) == "参数错误", "未截断时应原样返回")
    check(LLMProtocolHelpers.utf8Snippet(Data(), maxBytes: 10).isEmpty, "空响应体应返回空串")

    check(TextTranslationPipeline.elapsedText(milliseconds: 0) == "0 ms", "即时完成的翻译保留零毫秒")
    check(TextTranslationPipeline.elapsedText(milliseconds: 999) == "999 ms", "未满一秒时保留毫秒")
    check(TextTranslationPipeline.elapsedText(milliseconds: 1000) == "1.00 s", "整秒保留两位小数")
    check(TextTranslationPipeline.elapsedText(milliseconds: 1465) == "1.47 s", "翻译耗时按百分之一秒四舍五入")
    check(TextTranslationPipeline.elapsedText(milliseconds: 1999) == "2.00 s", "耗时舍入正确进位")

    // 5) 多引擎并行对照排序：已选置顶按序排列、上下移动与拖拽排序边界保护
    let p1 = TranslationProviderProfile.makePreset(.appleNative)
    let p2 = TranslationProviderProfile.makePreset(.youdao)
    let p3 = TranslationProviderProfile.makePreset(.googleFree)
    let p4 = TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .deepseek)
    let allP = [p1, p2, p3, p4]
    let allIDs = allP.map(\.id)
    let ordered = CompareEngineSelection.orderedProfiles(allP, selectedIDs: [p4.id, p2.id])
    check(ordered.map(\.id) == [p4.id, p2.id, p1.id, p3.id], "已选并行服务应按当前顺序置顶，未选服务保持原序跟在下方")
    let movedUp = CompareEngineSelection.reorder(from: 2, to: 0, compareIDs: [p4.id, p2.id, p3.id], availableIDs: allIDs)
    check(movedUp == [p3.id, p4.id, p2.id], "拖拽或上移末尾项到首位应精确重排")
    let movedDown = CompareEngineSelection.reorder(from: 0, to: 1, compareIDs: movedUp, availableIDs: allIDs)
    check(movedDown == [p4.id, p3.id, p2.id], "下移首项一格应与次项互换")
    let unchanged = CompareEngineSelection.reorder(from: 0, to: 5, compareIDs: movedDown, availableIDs: allIDs)
    check(unchanged == movedDown, "越界目标索引应保持原序不变")
    let singleKeep = CompareEngineSelection.reorder(from: 0, to: 1, compareIDs: [p4.id], availableIDs: allIDs)
    check(singleKeep == [p4.id], "少于两项时不应改写顺序")
}
