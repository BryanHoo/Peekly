import Foundation
import MSnipCore

/// 检查更新：版本号解析与比较、GitHub 发布信息解析（含不可信链接与预发布过滤）、检查间隔
func testUpdateCheck() {
    testIdentityMigration()
    // 1) 版本号：允许 v 前缀，缺的段补 0，逐段按数字而不是按字符串比较
    check(AppVersion("v1.2.0")?.description == "1.2.0" && AppVersion("1.2")?.components == [1, 2], "应解析 v 前缀与两段版本号")
    check(AppVersion("1.2") == AppVersion("1.2.0"), "1.2 与 1.2.0 应视为同一版本")
    check(AppVersion("1.10.0")! > AppVersion("1.9.9")!, "1.10.0 应比 1.9.9 新（按数字而非字符串比较）")
    check(AppVersion("2.0")! > AppVersion("1.99.99")! && AppVersion("1.1.1")! > AppVersion("1.1")!, "主版本与补丁号比较应正确")
    for bad in ["", "v", "1.x", "1.2.0-beta", "+1.0", "1..2", "1.2.3.4.5", "nightly"] {
        check(AppVersion(bad) == nil, "不规范的版本号应解析失败: '\(bad)'")
    }

    // 2) GitHub releases/latest 响应
    func json(_ obj: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: obj) }
    let ok = UpdateCheck.parseLatestRelease(json([
        "tag_name": "v1.2.0", "html_url": "https://github.com/BryanHoo/Peekly/releases/tag/v1.2.0",
        "draft": false, "prerelease": false
    ]))
    check(ok?.version == AppVersion("1.2.0") && ok?.pageURL.absoluteString == "https://github.com/BryanHoo/Peekly/releases/tag/v1.2.0",
          "正式版应解析出版本号与本仓库发布页")
    check(UpdateCheck.parseLatestRelease(json(["tag_name": "v1.3.0", "prerelease": true])) == nil, "预发布版不应提醒")
    check(UpdateCheck.parseLatestRelease(json(["tag_name": "v1.3.0", "draft": true])) == nil, "草稿不应提醒")
    check(UpdateCheck.parseLatestRelease(json(["tag_name": "nightly"])) == nil, "不规范的标签不应提醒")
    check(UpdateCheck.parseLatestRelease(Data("not json".utf8)) == nil && UpdateCheck.parseLatestRelease(json(["name": "x"])) == nil,
          "无法解析或缺少 tag_name 时应返回 nil")
    for untrusted in ["https://evil.example/BryanHoo/Peekly/releases/tag/v9", "http://github.com/BryanHoo/Peekly/releases/tag/v9",
                      "https://github.com/someone/Peekly/releases/tag/v9", "https://github.com/xy-tuoren/MSnip/releases/tag/v9", "javascript:alert(1)"] {
        let r = UpdateCheck.parseLatestRelease(json(["tag_name": "v9.0.0", "html_url": untrusted]))
        check(r?.pageURL == UpdateCheck.releasesPage, "不可信的发布页链接应改用固定的最新发布页: \(untrusted)")
    }

    // 3) 是否比当前版本新：开发构建（读不到版本号）一律不提醒
    let release = ReleaseInfo(version: AppVersion("1.2.0")!, pageURL: UpdateCheck.releasesPage)
    check(UpdateCheck.isNewer(release, than: "1.1.0") && !UpdateCheck.isNewer(release, than: "1.2"), "只有更新的版本才提醒")
    check(!UpdateCheck.isNewer(release, than: "1.3.0") && !UpdateCheck.isNewer(release, than: nil) && !UpdateCheck.isNewer(release, than: "dev"),
          "已是更新版本或开发构建时不应提醒")

    check(UpdateCheck.shouldPrompt(release, ignoring: nil), "未忽略或选择稍后提醒时，下次启动仍应提示")
    check(!UpdateCheck.shouldPrompt(release, ignoring: "v1.2"), "忽略后同一版本不再弹窗")
    check(UpdateCheck.shouldPrompt(release, ignoring: "1.1.9"), "发布下一版本后恢复提醒")

    // 4) 检查间隔：默认 24 小时、菜单展开 10 分钟冷却、点击更新前 30 秒新鲜期；从没查过或时间回拨时立即重查
    let now = Date()
    check(UpdateCheck.menuRefreshInterval == 10 * 60, "菜单展开刷新冷却间隔应为 10 分钟")
    check(UpdateCheck.preInstallFreshnessWindow == 30, "点击更新前缓存新鲜期应为 30 秒")
    check(UpdateCheck.isDue(lastCheck: nil, now: now), "从没检查过应立即检查")
    check(!UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-3600), now: now), "1 小时前刚查过不应再查")
    check(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-25 * 3600), now: now), "超过 24 小时应再查")
    check(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(3600), now: now), "上次检查时间在未来（时间回拨）应立即检查")
    check(UpdateCheck.isDue(lastCheck: nil, now: now, interval: UpdateCheck.menuRefreshInterval), "菜单刷新从未查过应立即检查")
    check(!UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-599), now: now, interval: UpdateCheck.menuRefreshInterval), "未满 10 分钟冷却不应再查")
    check(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-600), now: now, interval: UpdateCheck.menuRefreshInterval), "满 10 分钟冷却应再查")
    check(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(60), now: now, interval: UpdateCheck.menuRefreshInterval), "菜单刷新遇系统时间回拨应立即检查")
    check(!UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-29), now: now, interval: UpdateCheck.preInstallFreshnessWindow), "30 秒内缓存视为新鲜，无需二次核验")
    check(UpdateCheck.isDue(lastCheck: now.addingTimeInterval(-30), now: now, interval: UpdateCheck.preInstallFreshnessWindow), "满 30 秒缓存过期，安装前应重新核验")

    // 5) 安装包资产解析与安全边界（架构匹配、可信下载地址、64 位 SHA-256 摘要）
    let armSha = String(repeating: "a", count: 64)
    let x64Sha = String(repeating: "b", count: 64)
    let withAssets = json([
        "tag_name": "v1.2.0",
        "html_url": "https://github.com/BryanHoo/Peekly/releases/tag/v1.2.0",
        "assets": [
            [
                "name": "Peekly-v1.2.0-macOS-arm64.zip",
                "browser_download_url": "https://github.com/BryanHoo/Peekly/releases/download/v1.2.0/Peekly-v1.2.0-macOS-arm64.zip",
                "digest": "sha256:\(armSha.uppercased())",
                "size": 1_555_975
            ],
            [
                "name": "Peekly-v1.2.0-macOS-x86_64.zip",
                "browser_download_url": "https://github.com/BryanHoo/Peekly/releases/download/v1.2.0/Peekly-v1.2.0-macOS-x86_64.zip",
                "digest": "sha256:\(x64Sha)",
                "size": 1_844_198
            ]
        ]
    ])
    let parsedArm = UpdateCheck.parseLatestRelease(withAssets, arch: "arm64")
    check(parsedArm?.asset?.name == "Peekly-v1.2.0-macOS-arm64.zip" && parsedArm?.asset?.sha256 == armSha && parsedArm?.asset?.size == 1_555_975,
          "应按 arm64 匹配对应安装包并规范化小写 SHA-256")
    let parsedX64 = UpdateCheck.parseLatestRelease(withAssets, arch: "x86_64")
    check(parsedX64?.asset?.name == "Peekly-v1.2.0-macOS-x86_64.zip" && parsedX64?.asset?.sha256 == x64Sha,
          "应按 x86_64 匹配对应安装包")

    let badAssetHost = json([
        "tag_name": "v1.2.0",
        "assets": [[
            "name": "Peekly-v1.2.0-macOS-arm64.zip",
            "browser_download_url": "https://evil.example/Peekly-v1.2.0-macOS-arm64.zip",
            "digest": "sha256:\(armSha)"
        ]]
    ])
    check(UpdateCheck.parseLatestRelease(badAssetHost, arch: "arm64")?.asset == nil, "不可信主机的安装包下载链接必须被拒绝")

    let badDigest = json([
        "tag_name": "v1.2.0",
        "assets": [[
            "name": "Peekly-v1.2.0-macOS-arm64.zip",
            "browser_download_url": "https://github.com/BryanHoo/Peekly/releases/download/v1.2.0/Peekly-v1.2.0-macOS-arm64.zip",
            "digest": "sha256:short"
        ]]
    ])
    check(UpdateCheck.parseLatestRelease(badDigest, arch: "arm64")?.asset == nil, "缺少合法 64 位 SHA-256 摘要时必须拒绝自动安装")

    // 6) 原地替换路径校验、Team ID 解析与 Mach-O 架构魔数校验
    check(UpdateCheck.isSelfReplaceable(bundlePath: "/Applications/Peekly.app"), "/Applications/Peekly.app 应允许原地替换")
    check(UpdateCheck.isSelfReplaceable(bundlePath: "/Users/xy/Applications/Peekly.app"), "用户目录 Applications 应允许原地替换")
    check(!UpdateCheck.isSelfReplaceable(bundlePath: "/private/var/folders/xx/AppTranslocation/123/d/Peekly.app"), "App Translocation 路径应拒绝原地替换")
    check(!UpdateCheck.isSelfReplaceable(bundlePath: "/Volumes/Peekly/Peekly.app"), "挂载卷路径应拒绝原地替换")
    check(!UpdateCheck.isSelfReplaceable(bundlePath: "/Users/xy/code/MSnip/.build/debug/MSnip"), "非 .app 开发二进制应拒绝原地替换")

    check(UpdateCheck.parseTeamIdentifier(codesignOutput: "Format=app bundle\nTeamIdentifier=ABC1234567\n") == "ABC1234567", "应提取 Developer ID TeamIdentifier")
    check(UpdateCheck.parseTeamIdentifier(codesignOutput: "Signature=adhoc\nTeamIdentifier=not set\n") == nil, "ad-hoc / 本地签名 not set 应返回 nil")
    check(UpdateCheck.isAdHocSigned(codesignOutput: "Format=app bundle\nSignature=adhoc\nTeamIdentifier=not set\n"), "应识别 ad-hoc 签名")
    check(!UpdateCheck.isAdHocSigned(codesignOutput: "Authority=Developer ID Application: Foo\nTeamIdentifier=ABC1234567\n"), "Developer ID 不应判为 ad-hoc")
    check(!UpdateCheck.isAdHocSigned(codesignOutput: "Authority=MSnip Local Signer\nTeamIdentifier=not set\n"), "本地证书签名不应判为 ad-hoc")
    check(UpdateCheck.parseAdHocCDHash(codesignOutput: "CDHash=22d4a9bd47046e551ae99cc63e613ef60d6d7933\nSignature=adhoc\n") == "22d4a9bd47046e551ae99cc63e613ef60d6d7933", "应提取 ad-hoc 二进制 CDHash")
    check(UpdateCheck.parseAdHocCDHash(codesignOutput: "CDHash=22d4a9bd47046e551ae99cc63e613ef60d6d7933\nAuthority=MSnip Local Signer\n") == nil, "非 ad-hoc 签名不得返回需重置的 CDHash")

    let armHeader = Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01])
    let x64Header = Data([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01])
    check(UpdateCheck.matchesMachOArchitecture(headerData: armHeader, arch: "arm64"), "应识别 arm64 64 位 Mach-O 头")
    check(!UpdateCheck.matchesMachOArchitecture(headerData: x64Header, arch: "arm64"), "arm64 不应接受 x86_64 二进制")
    check(UpdateCheck.matchesMachOArchitecture(headerData: x64Header, arch: "x86_64"), "应识别 x86_64 64 位 Mach-O 头")
    check(!UpdateCheck.matchesMachOArchitecture(headerData: Data([0x00, 0x01]), arch: "arm64"), "截断数据应校验失败")

    // 7) GitHub Release 更新说明 Markdown 清洗与摘要提炼（供版本胶囊悬停气泡展示）
    let rawBody = """
    <!-- release comment -->
    ### ✨ 新功能
    - 新增 **鼠标划词悬浮译标**：支持 `24×24` 圆形微译标与 [设置入口](https://github.com/BryanHoo/Peekly)。
    - 重构双栏「识字与翻译」窗口，顶栏更清爽。

    ### 🛠 修复
    - 修复输入框失焦问题。
    - 优化长截图拼接性能。
    - 改进表格识别准确率。
    - 第六条会被省略。

    ### 下载说明
    - Apple 芯片：`Peekly-v1.1.1-macOS-arm64.zip`
    """
    let withBody = UpdateCheck.parseLatestRelease(json([
        "tag_name": "v1.1.1",
        "html_url": "https://github.com/BryanHoo/Peekly/releases/tag/v1.1.1",
        "body": rawBody
    ]))
    let notes = withBody?.releaseNotes ?? ""
    check(!notes.isEmpty, "应从 releases/latest 的 body 中提炼出更新摘要")
    check(!notes.contains("<!--") && !notes.contains("**") && !notes.contains("`") && !notes.contains("https://"),
          "更新摘要应去除 HTML 注释、Markdown 粗体/反引号与链接 URL")
    check(!notes.contains("下载说明") && !notes.contains("arm64.zip"), "更新摘要应在「下载说明」模板段之前截止")
    check(notes.contains("鼠标划词悬浮译标") && notes.contains("设置入口"), "更新摘要应保留正文与链接文案")
    let noteLines = notes.split(separator: "\n")
    check(noteLines.count == 5 && notes.hasSuffix("…"), "超过最大行数时应截断至 5 行并标出省略号")
    check(UpdateCheck.summarizeReleaseNotes("<!-- only comment -->\n### 下载说明\n- zip") == nil,
          "仅含注释与下载模板时应返回 nil")
    let plainNotes = UpdateCheck.summarizeReleaseNotes("修复启动偶发闪退与内存占用问题。")
    check(plainNotes == "· 修复启动偶发闪退与内存占用问题。", "无列表符号的纯文本更新说明也应提取为单条要点")

    // 8) 加固运行时麦克风权限声明文件完整性守门 (#40)
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let entitlementsURL = repoRoot.appendingPathComponent("Resources/MSnip.entitlements")
    if let entData = try? Data(contentsOf: entitlementsURL),
       let entDict = (try? PropertyListSerialization.propertyList(from: entData, format: nil)) as? [String: Any] {
        check(entDict["com.apple.security.device.audio-input"] as? Bool == true,
              "Resources/MSnip.entitlements 必须声明 com.apple.security.device.audio-input = true 以支持加固运行时下申请麦克风权限")
    } else {
        check(false, "Resources/MSnip.entitlements 必须存在且为合法的 PropertyList XML")
    }
}

private func testIdentityMigration() {
    let old = "peekly-tests-\(UUID()).old", new = "peekly-tests-\(UUID()).new"
    let defaults = UserDefaults.standard
    defer {
        defaults.removePersistentDomain(forName: old)
        defaults.removePersistentDomain(forName: new)
    }
    defaults.setPersistentDomain(["AppleLanguages": ["en"], "MSnip.SettingsWindow.pinned": true,
                                  "MSnipScreenCaptureTCCRecord": "legacy", "MSnipUpdateLatestPage": "legacy"], forName: old)
    defaults.setPersistentDomain(["MSnip.SettingsWindow.pinned": false], forName: new)
    PeeklyIdentity.migratePreferences(defaults, from: old, to: new)
    let migrated = defaults.persistentDomain(forName: new)!
    check(migrated["AppleLanguages"] as? [String] == ["en"], "迁移用户选择的语言")
    check(migrated["MSnip.SettingsWindow.pinned"] as? Bool == false, "保留新版已有设置")
    check(migrated["MSnipScreenCaptureTCCRecord"] == nil && migrated["MSnipUpdateLatestPage"] == nil, "不能沿用旧身份的授权与更新缓存")
    MSnipInterfaceLanguage.apply(.system, defaults: defaults, bundleID: new)
    PeeklyIdentity.migratePreferences(defaults, from: old, to: new)
    check(MSnipInterfaceLanguage.current(defaults: defaults, bundleID: new) == .system, "第二次启动不得恢复用户已重置的旧设置")
}
