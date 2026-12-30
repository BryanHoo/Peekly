import CoreGraphics
import Foundation
import ImageIO
import MSnipCore

func testColorSamplingAndRoundedBake() {
    // 1) 验证 PixPin 四种取色格式转换与循环顺序
    let c = RGBAColor(51, 136, 255)
    check(c.formatted(as: .hex) == "#3388FF", "HEX 格式应为 #3388FF，实际: \(c.formatted(as: .hex))")
    check(c.formatted(as: .rgb) == "rgb(51, 136, 255)", "RGB 格式应为 rgb(51, 136, 255)")
    check(c.formatted(as: .hsl) == "hsl(215, 100%, 60%)", "HSL 格式应为 hsl(215, 100%, 60%)，实际: \(c.formatted(as: .hsl))")
    check(c.formatted(as: .hsv) == "hsv(215, 80%, 100%)", "HSV 格式应为 hsv(215, 80%, 100%)，实际: \(c.formatted(as: .hsv))")
    check(ColorCopyFormat.hex.next == .rgb && ColorCopyFormat.hsv.next == .hex, "Shift 色值格式循环顺序应闭环")

    // 2) 验证剪贴板色值文本解析与色彩贴图卡渲染
    check(RGBAColor.parseColorString(" #3388ff ") == c, "应支持大小写 #RRGGBB 解析")
    check(RGBAColor.parseColorString("#38F") == c, "应支持简写 #RGB 解析")
    check(RGBAColor.parseColorString("rgb(51, 136, 255)") == c, "应支持 rgb(r, g, b) 解析")
    check(RGBAColor.parseColorString("not-a-color") == nil, "非法文本应返回 nil")

    let card = RGBAColor.renderColorPinCard(c, scale: 2.0)
    check(card != nil && card!.width == 448 && card!.height == 184, "2x 色彩贴图卡尺寸应为 448×184")

    // 3) 验证圆角截图烘焙（四角像素透明、中心像素不透明）
    let w = 100, h = 80
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let sampler = PixelSampler(cgImage: ctx.makeImage()!)

    let rounded = AnnotationRenderer.bakeExportImage(
        sampler: sampler,
        selection: CGRect(x: 0, y: 0, width: 50, height: 40),
        imageScale: 2.0,
        annotations: [],
        cornerRadiusPt: 12
    )
    check(rounded != nil, "圆角截图应成功烘焙导出")
    if let img = rounded, let data = img.dataProvider?.data, let ptr = CFDataGetBytePtr(data) {
        let bpr = img.bytesPerRow
        let cornerAlpha = ptr[0 * bpr + 0 * 4 + 3]
        let centerAlpha = ptr[40 * bpr + 50 * 4 + 3]
        check(cornerAlpha == 0, "圆角裁切后的极角像素 (0,0) 必须完全透明 (alpha=0)，实际: \(cornerAlpha)")
        check(centerAlpha == 255, "圆角截图中心像素必须保持完全不透明 (alpha=255)，实际: \(centerAlpha)")
    }

    // 4) 验证原色域（如 Display P3）直出与带标注导出均 100% 保留原始色彩空间不降级 sRGB
    if let p3 = CGColorSpace(name: CGColorSpace.displayP3),
       let p3Ctx = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: p3, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        p3Ctx.setFillColor(CGColor(colorSpace: p3, components: [0.95, 0.15, 0.2, 1.0])!)
        p3Ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        if let p3Img = p3Ctx.makeImage() {
            let p3Sampler = PixelSampler(cgImage: p3Img)
            let cleanOut = AnnotationRenderer.bakeExportImage(sampler: p3Sampler, selection: CGRect(x: 0, y: 0, width: 20, height: 20), imageScale: 1.0, annotations: [])
            check(cleanOut?.colorSpace?.name == CGColorSpace.displayP3, "无标注直出必须 100% 保留原生 Display P3 色彩空间")
            let roundedOut = AnnotationRenderer.bakeExportImage(sampler: p3Sampler, selection: CGRect(x: 0, y: 0, width: 20, height: 20), imageScale: 1.0, annotations: [], cornerRadiusPt: 4)
            check(roundedOut?.colorSpace?.name == CGColorSpace.displayP3, "带圆角/标注导出也必须保留原生 Display P3 色彩空间")
        }
    }
}

func testPixelCaliperMeasurement() {
    // 构造 120×80 白色画布，在中间 (30..<90, 20..<52) 绘制深色矩形块，验证精确 1px 四向测距
    let w = 120, h = 80
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    // 注意 CGContext 原点在左下角，先清白再翻转到左上角坐标系绘制
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1))
    ctx.fill(CGRect(x: 30, y: 20, width: 60, height: 32))
    let sampler = PixelSampler(cgImage: ctx.makeImage()!)

    // 1) 光标落在深色按钮内部 (50, 35) -> 应精确量出 60×32 px
    let inside = PixelCaliper.measure(atX: 50, y: 35, in: sampler)
    check(inside != nil, "按钮内像素卡尺测距应返回有效结果")
    if let r = inside {
        check(r.widthPx == 60 && r.heightPx == 32, "按钮内部卡尺应测得 60×32 px，实际: \(r.widthPx)×\(r.heightPx)")
        check(r.leftPx == 30 && r.rightPx == 89 && r.topPx == 20 && r.bottomPx == 51, "按钮四边坐标应精确对齐")
        check(r.hitLeft && r.hitRight && r.hitTop && r.hitBottom, "按钮四边应全部命中真实色差边界")
    }

    // 2) 光标落在左侧空白间距 (15, 35) -> 水平 0..<30 (30px)，垂直穿透整高 80px
    let gap = PixelCaliper.measure(atX: 15, y: 35, in: sampler)
    check(gap != nil && gap!.widthPx == 30 && gap!.heightPx == 80, "左侧空白间距应测得 30×80 px")
    check(gap != nil && !gap!.hitLeft && gap!.hitRight, "左侧贴屏边缘不应标记 hitLeft，右侧撞按钮应标记 hitRight")
}

func testShortcutPresetsOverridesAndCanvasSwap() {
    // 0) 设置页按分组列出全局热键：每个动作恰好出现一次，且列在自己所属的组里
    let grouped = GlobalHotKeyActionGroup.allCases.flatMap(\.actions)
    check(grouped.count == GlobalHotKeyAction.allCases.count && Set(grouped) == Set(GlobalHotKeyAction.allCases),
          "全局热键分组应不重不漏地覆盖全部动作")
    check(GlobalHotKeyActionGroup.allCases.allSatisfy { g in g.actions.allSatisfy { $0.group == g } },
          "分组里的动作的 group 应指回该分组")
    // 1) 默认预设 optASD 必须采用零冲突左手双键（⌥+字母），严禁抢占 ⌘1 / ⌘⇧P
    let defPreset = HotKeyPreset.optASD
    check(defPreset.defaultCombo(for: .capture)?.displayString == "⌥A", "默认截图热键应为左手双键 ⌥A")
    check(defPreset.defaultCombo(for: .pin)?.displayString == "⌥T", "默认贴图热键应为左手双键 ⌥T")
    check(defPreset.defaultCombo(for: .fullScreenCapture)?.displayString == "⌥S", "默认截取全屏热键应为左手双键 ⌥S")
    check(defPreset.defaultCombo(for: .translate)?.displayString == "⌥D", "默认翻译热键应为左手双键 ⌥D")
    check(defPreset.defaultCombo(for: .ocr)?.displayString == "⌥E", "默认识字热键应为左手双键 ⌥E")
    check(defPreset.defaultCombo(for: .record)?.displayString == "⌥R", "默认录屏热键应为左手双键 ⌥R")
    check(defPreset.defaultCombo(for: .latex) == nil, "低频公式热键默认留空不占全局键位")
    check(defPreset.defaultCombo(for: .delayedCapture)?.displayString == "⌥W", "默认延时截图热键应为左手双键 ⌥W")
    check(defPreset.defaultCombo(for: .longShot)?.displayString == "⌥F", "默认长截图热键应为左手双键 ⌥F")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .fullScreenCapture)?.displayString == "⌃3", "数字双键截取全屏预设应为 ⌃3")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .translate)?.displayString == "⌃5", "数字双键截图翻译预设应为 ⌃5")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .ocr)?.displayString == "⌃6", "数字双键识字预设应为 ⌃6")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .record)?.displayString == "⌃7", "数字双键录屏预设应为 ⌃7")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .delayedCapture)?.displayString == "⌃8", "数字双键延时截图预设应为 ⌃8")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .longShot)?.displayString == "⌃9", "数字双键长截图预设应为 ⌃9")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .fullScreenCapture)?.displayString == "F3", "F 键截取全屏预设应为 F3")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .translate)?.displayString == "F5", "F 键截图翻译预设应为 F5")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .ocr)?.displayString == "F6", "F 键识字预设应为 F6")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .record)?.displayString == "F7", "F 键录屏预设应为 F7")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .delayedCapture)?.displayString == "F8", "F 键延时截图预设应为 F8")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .longShot)?.displayString == "F9", "F 键长截图预设应为 F9")
    check(HotKeyPreset.ctrlCmd.defaultCombo(for: .fullScreenCapture)?.displayString == "⌃⌘S", "经典三键截取全屏预设应为 ⌃⌘S")
    check(HotKeyPreset.ctrlCmd.defaultCombo(for: .ocr)?.displayString == "⌃⌘E", "经典三键识字预设应为 ⌃⌘E")
    check(HotKeyPreset.ctrlCmd.defaultCombo(for: .delayedCapture)?.displayString == "⌃⌘W", "经典三键延时截图预设应为 ⌃⌘W")
    check(HotKeyPreset.ctrlCmd.defaultCombo(for: .longShot)?.displayString == "⌃⌘G", "经典三键长截图预设应避开系统 ⌃⌘F，设为 ⌃⌘G")
    check(GlobalHotKeyAction.allCases.firstIndex(of: .textTranslate) == 3
          && GlobalHotKeyAction.allCases.firstIndex(of: .ocr) == 5
          && GlobalHotKeyAction.allCases.firstIndex(of: .longShot) == 8,
          "全局热键顺序中文本翻译应排第 4 位、快捷识字第 6 位、滚动长截图第 9 位")
    for preset in HotKeyPreset.allCases {
        let bound = GlobalHotKeyAction.allCases.compactMap { preset.defaultCombo(for: $0) }
        check(Set(bound).count == bound.count, "预设 \(preset.rawValue) 内部默认热键不得重复")
    }
    check(GlobalHotKeyAction.allCases.contains(.delayedCapture) && GlobalHotKeyAction.allCases.contains(.fullScreenCapture) && GlobalHotKeyAction.allCases.contains(.textTranslate), "全局热键列表应包含延时截图、截取当前全屏与文本翻译")
    // 5d92889：四套预设分别升级，冲突只禁用尚未配置的新动作，重复升级不改变用户设置。
    let additions: [GlobalHotKeyAction] = [.textTranslate, .translateReplace]
    for preset in HotKeyPreset.allCases {
        func migrate(_ input: [String: HotKeyBindingOverride]) -> [String: HotKeyBindingOverride] {
            HotKeyBindingOverride.disablingClashingNewDefaults(input, preset: preset, newActions: additions)
        }
        check(migrate([:]).isEmpty, "无冲突时沿用预设 \(preset)")
        for action in additions {
            let custom = HotKeyBindingOverride.custom(preset.defaultCombo(for: action)!)
            let old = [GlobalHotKeyAction.latex.rawValue: custom]
            let result = migrate(old)
            check(result == [GlobalHotKeyAction.latex.rawValue: custom, action.rawValue: .disabled] && migrate(result) == result,
                  "升级不能抢占旧快捷键 \(preset) \(action)")
            var chosen = old
            chosen[action.rawValue] = custom
            check(migrate(chosen) == chosen, "显式选择不能被改写 \(preset) \(action)")
        }
    }
    check(HotKeyPreset.optASD.defaultCombo(for: .textTranslate)?.displayString == "⌥X"
          && HotKeyPreset.ctrl123.defaultCombo(for: .textTranslate)?.displayString == "⌃4"
          && HotKeyPreset.fnKeys.defaultCombo(for: .textTranslate)?.displayString == "F4"
          && HotKeyPreset.ctrlCmd.defaultCombo(for: .textTranslate)?.displayString == "⌃⌘X",
          "文本翻译全局热键在四套预设中应映射到无冲突默认组合键")
    check(HotKeyPreset.optASD.defaultCombo(for: .translateReplace)?.displayString == "⌥⇧X"
          && HotKeyPreset.ctrl123.defaultCombo(for: .translateReplace)?.displayString == "⌃⇧4"
          && HotKeyPreset.fnKeys.defaultCombo(for: .translateReplace)?.displayString == "⇧F4"
          && HotKeyPreset.ctrlCmd.defaultCombo(for: .translateReplace)?.displayString == "⌃⌘Z",
          "翻译并原地替换热键在双键/单键预设中与文本翻译同键位加 ⇧，经典三键预设保持三键 ⌃⌘Z")
    check(MSnipLaunchCommand.parse(url: URL(string: "msnip://text-translate")!) == .textTranslate
          && MSnipLaunchCommand.parse(arguments: ["MSnip", "--lookup"]) == .textTranslate
          && MSnipLaunchCommand.parse(url: URL(string: "msnip://translate-replace")!) == .translateReplace
          && MSnipLaunchCommand.parse(arguments: ["MSnip", "--translate-replace"]) == .translateReplace
          && MSnipLaunchCommand.parse(arguments: ["MSnip", "--replace"]) == .translateReplace,
          "URL Scheme 与命令行参数应支持触发文本翻译与翻译并原地替换")
    check(DelayedCaptureSettings.clampedSeconds(0) == 1 && DelayedCaptureSettings.clampedSeconds(99) == 60, "延时秒数应钳位在 1–60 秒")
    check(DelayedCaptureSettings.parseSeconds("8秒") == 8 && DelayedCaptureSettings.parseSeconds("15s") == 15, "应支持解析带单位的自定义延时秒数")
    check(DelayedCaptureSettings.parseSeconds("abc", fallback: 5) == 5, "非法延时文本应回退为当前秒数")
    if let enc = try? JSONEncoder().encode(FullScreenCaptureAction.copyAndSave),
       let dec = try? JSONDecoder().decode(FullScreenCaptureAction.self, from: enc) {
        check(dec == .copyAndSave, "全屏截图默认动作应可正常 Codable 往返")
    } else {
        check(false, "全屏截图默认动作 Codable 编码失败")
    }

    // 2) 数字双键预设 ctrl123 与历史旧版配置名兼容解码
    check(HotKeyPreset.ctrl123.defaultCombo(for: .capture)?.displayString == "⌃1", "数字双键预设应为 ⌃1")
    check(HotKeyPreset.ctrl123.defaultCombo(for: .pin)?.displayString == "⌃2", "数字双键贴图预设应为 ⌃2")
    let legacyOpt123 = try? JSONDecoder().decode(HotKeyPreset.self, from: Data("\"opt123\"".utf8))
    check(legacyOpt123 == .ctrl123, "旧版 opt123 配置解码时应平滑迁移至 ⌃1/⌃2 数字双键 ctrl123")
    check(HotKeyPreset.fnKeys.defaultCombo(for: .pin)?.displayString == "F2", "F 键预设应按 F1/F2 顺序排列")
    let legacyDecoded = try? JSONDecoder().decode(HotKeyPreset.self, from: Data("\"cmd12\"".utf8))
    check(legacyDecoded == .optASD, "旧版抢占浏览器的 cmd12 配置解码时应平滑迁移至推荐双键 optASD")

    // 3) 画布内 25 项单键重绑定与冲突自动互换（保证全表无重复键位）
    var customMap: [String: String] = [:]
    let swapped = CanvasAction.bind(key: "a", to: .ocr, in: &customMap)
    check(swapped == .arrow, "将识字 T 改为已占用的 A 时应与箭头自动互换")
    check((customMap[CanvasAction.ocr.rawValue] ?? "t") == "a", "识字应更新为 a")
    check((customMap[CanvasAction.arrow.rawValue] ?? "a") == "t", "原箭头应互换为 t")
    let allResolved = Set(CanvasAction.allCases.map { customMap[$0.rawValue] ?? $0.defaultKey })
    check(allResolved.count == CanvasAction.allCases.count, "自动互换后 26 项画布动作单键必须保持两两不冲突双射")
    check(CanvasAction.watermark.defaultKey == "j", "快捷水印画布默认单键应为 J")

    // 4) 全局热键冲突检测引擎（MSnip 内部 / macOS 系统 / Carbon 独占 / 运行中第三方软件 / 通用快捷键 / 推荐零冲突键）
    let optA = KeyCombo(keyCode: 0, carbonModifiers: 2048)       // ⌥A
    let optT = KeyCombo(keyCode: 17, carbonModifiers: 2048)      // ⌥T
    let cmdSpace = KeyCombo(keyCode: 49, carbonModifiers: 256)   // ⌘␣
    let ctrlCmdA = KeyCombo(keyCode: 0, carbonModifiers: 4352)   // ⌃⌘A
    let cmdC = KeyCombo(keyCode: 8, carbonModifiers: 256)        // ⌘C

    let ownBindings: [GlobalHotKeyAction: KeyCombo] = [.capture: optA, .pin: optT]
    let sysEntries = [OccupiedHotKeyEntry(combo: cmdSpace, owner: "macOS", feature: "聚焦搜索 (Spotlight)", category: .system)]
    let wechatRunning = HotKeyConflictCatalog.runningAppEntries(for: ["com.tencent.xinWeChat"])
    let noAppsRunning = HotKeyConflictCatalog.runningAppEntries(for: ["com.apple.Finder"])

    let internalHits = HotKeyConflictCatalog.evaluate(
        combo: optT, excluding: .capture, ownBindings: ownBindings,
        systemEntries: sysEntries, runningAppEntries: noAppsRunning, carbonExclusiveOccupied: false
    )
    check(internalHits.first?.owner == "Peekly" && internalHits.first?.severity == .blocking, "应拦截 MSnip 内部重复按键")

    let sysHits = HotKeyConflictCatalog.evaluate(
        combo: cmdSpace, excluding: .capture, ownBindings: ownBindings,
        systemEntries: sysEntries, runningAppEntries: noAppsRunning, carbonExclusiveOccupied: true
    )
    check(sysHits.first?.owner == "macOS" && sysHits.first?.requiresDoublePressConfirm == true, "应检出 macOS Spotlight 系统热键冲突")

    let wechatHits = HotKeyConflictCatalog.evaluate(
        combo: ctrlCmdA, excluding: .capture, ownBindings: ownBindings,
        systemEntries: sysEntries, runningAppEntries: wechatRunning, carbonExclusiveOccupied: false
    )
    check(wechatHits.first?.owner == "微信" && wechatHits.first?.severity == .warning, "微信运行时应预警 ⌃⌘A 冲突")

    let cleanWhenClosed = HotKeyConflictCatalog.evaluate(
        combo: ctrlCmdA, excluding: .capture, ownBindings: ownBindings,
        systemEntries: sysEntries, runningAppEntries: noAppsRunning, carbonExclusiveOccupied: false
    )
    check(cleanWhenClosed.isEmpty, "微信未运行时 ⌃⌘A 不应误报冲突")

    let copyHits = HotKeyConflictCatalog.evaluate(
        combo: cmdC, excluding: .capture, ownBindings: ownBindings,
        systemEntries: sysEntries, runningAppEntries: noAppsRunning, carbonExclusiveOccupied: false
    )
    check(copyHits.first?.shortBadge == "拦截复制" && copyHits.first?.requiresDoublePressConfirm == true, "⌘C 应提示会拦截通用复制快捷键")

    let suggested = HotKeyConflictCatalog.suggestConflictFreeCombo(
        for: .capture, ownBindings: ownBindings, occupied: [optA, optT, KeyCombo(keyCode: 1, carbonModifiers: 2048)]
    )
    check(suggested != nil && suggested != optA && suggested != optT, "推荐算法应避开全部已占与内部绑定键位")

    // 5) PixPin 真实 Bundle ID 与 KeyboardShortcuts / Raycast 配置解析测试
    let pixpinEntries = HotKeyConflictCatalog.runningAppEntries(for: ["com.depthpicture.PixPin"])
    check(pixpinEntries.contains { $0.owner == "PixPin" && $0.combo.displayString == "⌥1" }, "应精准识别真实运行中的 PixPin (com.depthpicture.PixPin)")
    let parsedKS = HotKeyConflictProfiles.parseKeyboardShortcutsJSON("{\"carbonKeyCode\":1,\"carbonModifiers\":2048}")
    check(parsedKS?.displayString == "⌥S", "应精确解析 KeyboardShortcuts 标准 JSON 热键")
    let parsedRaycast = HotKeyConflictProfiles.parseRaycastHotkeyString("Option-49")
    check(parsedRaycast?.displayString == "⌥␣", "应精确解析 Raycast 全局热键配置字符串")

    // 6) Easydict (Magnet/KeyHolder) 与 MASShortcut 真实配置解析 + 按应用抑制默认表回填 + 忽略/核销
    let magnetD = Data("{\"key\":\"d\",\"modifiers\":2048,\"doubledModifiers\":false}".utf8)
    check(HotKeyConflictProfiles.parseMagnetKeyComboData(magnetD)?.displayString == "⌥D", "应精确解析 Magnet KeyCombo JSON (Easydict 划词热键)")
    let magnetLegacy = Data("{\"keyCode\":1,\"modifiers\":2560,\"doubledModifiers\":false}".utf8)
    check(HotKeyConflictProfiles.parseMagnetKeyComboData(magnetLegacy)?.displayString == "⌥⇧S", "应兼容解析旧版 Magnet keyCode JSON")
    let magnetDouble = Data("{\"key\":\"a\",\"modifiers\":2048,\"doubledModifiers\":true}".utf8)
    check(HotKeyConflictProfiles.parseMagnetKeyComboData(magnetDouble) == nil, "双击修饰键不应误判为普通全局组合键")
    check(HotKeyConflictProfiles.parseMagnetKeyComboData(Data("null".utf8)) == nil, "清空后的 null 配置应返回 nil")
    check(HotKeyConflictProfiles.easydictGlobalShortcutFeature(for: "EZSelectionShortcutKey_keyHolder") != nil
          && HotKeyConflictProfiles.easydictGlobalShortcutFeature(for: "EZCopyShortcutKey_keyHolder") == nil,
          "Easydict 仅应纳入 12 个全局热键并排除应用内局部快捷键")

    let masPlistObj: [String: Any] = [
        "$archiver": "NSKeyedArchiver",
        "$version": 100000,
        "$objects": [
            "$null",
            ["KeyCode": 2, "ModifierFlags": (1 << 19)], // Option + D
            ["$classname": "MASShortcut"]
        ]
    ]
    let masData = try! PropertyListSerialization.data(fromPropertyList: masPlistObj, format: .binary, options: 0)
    check(HotKeyConflictProfiles.parseMASShortcutArchiveData(masData)?.displayString == "⌥D", "应安全解析 MASShortcut 二进制归档热键")

    let easydictVerified = HotKeyConflictCatalog.runningAppEntries(
        for: ["com.izual.Easydict"],
        excludingBundleIDs: ["com.izual.Easydict"]
    )
    check(easydictVerified.isEmpty, "已读到 Easydict 真实偏好域时，取消全部热键后不应回填静态默认表")
    check(HotKeyConflictProfiles.isAlwaysLiveVerifiedBundleID("com.izual.Easydict")
          && HotKeyConflictProfiles.isAlwaysLiveVerifiedBundleID("com.raycast.macos"),
          "Easydict 与 Raycast 偏好域可读时应标记为配置权威来源")

    let dismissedWeChat = HotKeyConflictCatalog.runningAppEntries(
        for: ["com.tencent.xinWeChat"],
        dismissedKeys: [HotKeyConflictCatalog.defaultEntryKey(owner: "微信", combo: ctrlCmdA)]
    )
    check(dismissedWeChat.isEmpty, "已手动忽略或实测核销的默认参考条目应被过滤")
    check(wechatHits.first?.isDefaultGuess == true, "静态默认表命中应标记 isDefaultGuess=true")
    let ignoredDefaults = HotKeyConflictCatalog.evaluate(
        combo: ctrlCmdA, excluding: .capture, ownBindings: ownBindings,
        systemEntries: sysEntries, runningAppEntries: wechatRunning,
        carbonExclusiveOccupied: false, ignoreDefaultGuesses: true
    )
    check(ignoredDefaults.isEmpty, "实测归属穿透校验时应忽略静态默认猜测")
}

func testVisualDetectorRoundedLowContrastAndBoundaryFilter() {
    // 1) Retina @2x 下：浅灰底 (#F5F7FA) + 18pt 大圆角纯白卡片 (60, 40, 280, 180) + 卡片内多行文字条纹干扰
    let scale: CGFloat = 2.0
    let lw = 400, lh = 260
    let pw = Int(CGFloat(lw) * scale), ph = Int(CGFloat(lh) * scale)
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(ph))
    ctx.scaleBy(x: scale, y: -scale)

    ctx.setFillColor(CGColor(srgbRed: 245.0 / 255.0, green: 247.0 / 255.0, blue: 250.0 / 255.0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: lw, height: lh))

    let card = CGRect(x: 60, y: 40, width: 280, height: 180)
    let roundedPath = CGPath(roundedRect: card, cornerWidth: 18, cornerHeight: 18, transform: nil)
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
    ctx.addPath(roundedPath); ctx.fillPath()

    // 在卡片内部画 5 行文字横条（验证不会被旧的 4 条候选上限提前截断而漏掉外层大卡片）
    ctx.setFillColor(CGColor(srgbRed: 0.25, green: 0.28, blue: 0.34, alpha: 1))
    for i in 0..<5 {
        ctx.fill(CGRect(x: 84, y: 66 + i * 24, width: 190, height: 6))
    }

    let sampler = PixelSampler(cgImage: ctx.makeImage()!)
    let winBounds = CGRect(x: 0, y: 0, width: lw, height: lh)

    let hits = VisualDetector.detectVisualRects(at: CGPoint(x: 190, y: 130), within: winBounds, sampler: sampler, scale: scale)
    check(
        hits.contains(where: { abs($0.minX - card.minX) <= 3 && abs($0.minY - card.minY) <= 3 && abs($0.width - card.width) <= 6 && abs($0.height - card.height) <= 6 }),
        "应穿透多行文字并精准识别 @2x 低对比度 18pt 大圆角白卡，实际得到: \(hits)"
    )

    // 2) 验证 hasVisualBoundary：真实白卡返回 true，无边缘透明 AXGroup 包装盒返回 false
    check(
        VisualDetector.hasVisualBoundary(card, within: winBounds, sampler: sampler, scale: scale),
        "真实大圆角白卡应通过视觉边界验证"
    )
    let invisibleDiv = CGRect(x: 20, y: 15, width: 350, height: 220)
    check(
        !VisualDetector.hasVisualBoundary(invisibleDiv, within: winBounds, sampler: sampler, scale: scale),
        "无视觉边界的透明 AXGroup 容器应被过滤"
    )

    // 3) 贴靠 3 条窗口外框的隐形 AXScrollArea（仅顶边在窗口内且无任何真实分割线）绝不能靠 3 条窗口边白嫖通过
    let invisibleScrollArea = CGRect(x: 0, y: 24, width: CGFloat(lw), height: CGFloat(lh - 24))
    check(
        !VisualDetector.hasVisualBoundary(invisibleScrollArea, within: winBounds, sampler: sampler, scale: scale),
        "贴靠左/右/底三边但顶边完全隐形的 AXScrollArea 必须被过滤"
    )

    // 4) AX 坐标比真实绘制边框外扩 1pt 时仍应通过视觉边界校验
    let slightlyLooseAXCard = card.insetBy(dx: -1, dy: -1)
    check(
        VisualDetector.hasVisualBoundary(slightlyLooseAXCard, within: winBounds, sampler: sampler, scale: scale),
        "带 1pt 取整外扩误差的真实卡片 AX 框仍应通过视觉边界校验"
    )

    // 5) 终端/编辑器多行文本噪声场景：无边框代码行 + 真实左侧边栏，应识别真实边栏且绝不把文本行拼成幽灵横框
    let termW = 480, termH = 300
    let tCtx = CGContext(
        data: nil, width: termW, height: termH, bitsPerComponent: 8, bytesPerRow: termW * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    tCtx.translateBy(x: 0, y: CGFloat(termH))
    tCtx.scaleBy(x: 1, y: -1)
    tCtx.setFillColor(CGColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 1))
    tCtx.fill(CGRect(x: 0, y: 0, width: termW, height: termH))
    // 真实左侧边栏 (0..130) + 1pt 竖向分割线
    tCtx.setFillColor(CGColor(srgbRed: 0.16, green: 0.18, blue: 0.22, alpha: 1))
    tCtx.fill(CGRect(x: 0, y: 0, width: 130, height: termH))
    tCtx.setFillColor(CGColor(srgbRed: 0.30, green: 0.33, blue: 0.40, alpha: 1))
    tCtx.fill(CGRect(x: 130, y: 0, width: 1, height: termH))
    // 右侧代码区绘制多行模拟带空格的终端代码文字（断续字形块）
    tCtx.setFillColor(CGColor(srgbRed: 0.80, green: 0.84, blue: 0.90, alpha: 1))
    for row in 0..<8 {
        let y = 36 + row * 28
        for col in 0..<9 {
            tCtx.fill(CGRect(x: 152 + col * 34, y: y, width: 22, height: 8))
        }
    }
    let termSampler = PixelSampler(cgImage: tCtx.makeImage()!)
    let termWin = CGRect(x: 0, y: 0, width: termW, height: termH)
    let sidebarRect = CGRect(x: 0, y: 0, width: 130, height: termH)
    check(
        VisualDetector.hasVisualBoundary(sidebarRect, within: termWin, sampler: termSampler, scale: 1.0),
        "带真实竖向分割线的左侧边栏应通过视觉边界校验"
    )
    let fakeCornerRect = CGRect(x: 0, y: 0, width: 130, height: 150)
    check(
        !VisualDetector.hasVisualBoundary(fakeCornerRect, within: termWin, sampler: termSampler, scale: 1.0),
        "仅 1 条内边可见而底边隐形的贴角容器必须被过滤"
    )
    let textAreaHits = VisualDetector.detectVisualRects(at: CGPoint(x: 280, y: 124), within: termWin, sampler: termSampler, scale: 1.0)
    let hasPhantomTextSlice = textAreaHits.contains { $0.height < 90 && $0.width > 120 }
    check(!hasPhantomTextSlice, "终端/编辑器多行代码文字绝不应误拼出幽灵横框，实际得到: \(textAreaHits)")
    let hasEditorPane = textAreaHits.contains { abs($0.minX - 130) <= 3 && abs($0.width - 350) <= 6 && abs($0.height - 300) <= 6 }
    check(hasEditorPane, "在带边栏的编辑器主区域内应精准识别出右侧主内容分栏，实际得到: \(textAreaHits)")
}

func testInputReplacementCore() {
    // 1) 标准 AX Range：选中部分 vs 光标留空整框替换 vs 占位符过滤 vs UTF-16 Emoji 代理对
    let selRes = InputReplacementSnapshot.makeFromRange(fullText: "Hello 🌍 世界", range: NSRange(location: 9, length: 2), characterCount: 11)
    if case .success(let snap) = selRes {
        check(snap.sourceText == "世界" && !snap.replacesWholeInput && snap.captureKind == .axRange && snap.utf16Range == NSRange(location: 9, length: 2),
              "AX Range 应按 UTF-16 坐标精准截取选区并标记非整框替换")
    } else {
        check(false, "有效 AX Range 选区应构造成功")
    }

    let wholeRes = InputReplacementSnapshot.makeFromRange(fullText: "发送给同事的草稿", range: NSRange(location: 4, length: 0), characterCount: 8)
    if case .success(let snap) = wholeRes {
        check(snap.sourceText == "发送给同事的草稿" && snap.replacesWholeInput,
              "选区长度为 0 时应自动转为整框替换")
    } else {
        check(false, "光标停留在非空输入框内应构造整框替换快照")
    }

    check(InputReplacementSnapshot.makeFromRange(fullText: "Search...", range: NSRange(location: 0, length: 0), characterCount: nil, placeholder: "Search...") == .failure(.emptyContent),
          "伪装成 AXValue 的占位符文本在无字符计数时应过滤为空内容")
    check(InputReplacementSnapshot.makeFromRange(fullText: "abc", range: NSRange(location: 0, length: 0), characterCount: 0) == .failure(.emptyContent),
          "AXNumberOfCharacters 为 0 时应判定为空输入")
    check(InputReplacementSnapshot.makeFromRange(fullText: "abc", range: NSRange(location: 2, length: 5), characterCount: 3) == .failure(.unreadable),
          "越界 UTF-16 选区范围应返回 unreadable")
    let tooLong = String(repeating: "a", count: InputReplacementSnapshot.maxCharacterCount + 1)
    check(InputReplacementSnapshot.makeFromRange(fullText: tooLong, range: NSRange(location: 0, length: 0)) == .failure(.textTooLong(InputReplacementSnapshot.maxCharacterCount)),
          "超过单次字数上限时应返回 textTooLong 保护")

    // 2) Chromium/WebKit TextMarkers 通道与剪贴板兜底通道
    let markerSel = InputReplacementSnapshot.makeFromMarkers(documentText: "第一句 第二句", selectedText: "第二句")
    if case .success(let snap) = markerSel {
        check(snap.sourceText == "第二句" && !snap.replacesWholeInput && snap.captureKind == .axTextMarkers,
              "TextMarkers 有选区时应仅替换选中文字")
    } else {
        check(false, "TextMarkers 选区快照应构造成功")
    }
    let markerWhole = InputReplacementSnapshot.makeFromMarkers(documentText: "整段网页富文本", selectedText: nil, placeholder: "请输入")
    if case .success(let snap) = markerWhole {
        check(snap.sourceText == "整段网页富文本" && snap.replacesWholeInput,
              "TextMarkers 无选区时应回退整框替换")
    } else {
        check(false, "TextMarkers 整框快照应构造成功")
    }
    check(InputReplacementSnapshot.makeFromMarkers(documentText: "请输入", selectedText: nil, placeholder: "请输入") == .failure(.emptyContent),
          "TextMarkers 占位符应被过滤为空内容")
    check(InputReplacementSnapshot.makeFromClipboard(text: "   \n ", replacesWholeInput: false) == .failure(.emptyContent),
          "纯空白剪贴板兜底文本应返回 emptyContent")

    // 3) 写回前不变性校验（防止异步等待期间打字或改动选区导致误覆盖）
    let before = InputReplacementSnapshot(fullText: "你好世界", sourceText: "世界", utf16Range: NSRange(location: 2, length: 2), replacesWholeInput: false, captureKind: .axRange)
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: before) == nil, "文本与选区未变化时应放行写回")
    let edited = InputReplacementSnapshot(fullText: "你好世界！", sourceText: "世界", utf16Range: NSRange(location: 2, length: 2), replacesWholeInput: false, captureKind: .axRange)
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: edited) == .contentChanged, "原文变化时应阻止写回并返回 contentChanged")
    let moved = InputReplacementSnapshot(fullText: "你好世界", sourceText: "你好", utf16Range: NSRange(location: 0, length: 2), replacesWholeInput: false, captureKind: .axRange)
    check(InputReplacementSnapshot.validateUnchanged(before: before, after: moved) == .selectionChanged, "选区移动时应阻止写回并返回 selectionChanged")
    let clipSnap = InputReplacementSnapshot(fullText: "hello", sourceText: "hello", utf16Range: nil, replacesWholeInput: true, captureKind: .clipboardFallback)
    check(InputReplacementSnapshot.validateUnchanged(before: clipSnap, after: edited) == nil, "剪贴板兜底快照应跳过 AX 原文比对")

    // 4) 角色可编辑性与密码框保护
    check(InputReplacementSnapshot.isEditableRole(role: "AXTextField", subrole: nil, isValueSettable: true, isAXEditable: nil),
          "可写 AXTextField 应判定为可编辑")
    check(!InputReplacementSnapshot.isEditableRole(role: "AXTextField", subrole: nil, isValueSettable: false, isAXEditable: nil),
          "不可写静态标签 AXTextField 应判定为只读")
    check(InputReplacementSnapshot.isEditableRole(role: "AXGroup", subrole: nil, isValueSettable: false, isAXEditable: true),
          "浏览器 contenteditable AXGroup(AXEditable=true) 应判定为可编辑")
    check(!InputReplacementSnapshot.isEditableRole(role: "AXGroup", subrole: nil, isValueSettable: false, isAXEditable: false),
          "普通只读网页 AXGroup 应拒绝原地替换")
    check(!InputReplacementSnapshot.isEditableRole(role: "AXStaticText", subrole: nil, isValueSettable: false, isAXEditable: nil),
          "只读正文 AXStaticText 应拒绝原地替换")
    check(!InputReplacementSnapshot.isEditableRole(role: "AXTextField", subrole: "AXSecureTextField", isValueSettable: true, isAXEditable: true),
          "密码框 subrole 即使可写也必须被安全拦截")
    check(InputReplacementSnapshot.isProtectedRole(role: "AXSecureTextField", subrole: nil),
          "密码框 role 必须命中受保护判定")
    check(InputReplacementFailure.translationFailed("secret").logTag == "translationFailed",
          "失败日志标签不应泄露具体错误正文")
}

func testCaptureColorSpaceNormalizationAndSampling() {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    // 每行两个 BGRA 像素，行尾另有 4 字节填充。越界取色仍应读到对应的角点。
    let padded = CGImage(
        width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 12, space: srgb,
        bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
        provider: CGDataProvider(data: Data([3, 2, 1, 255, 6, 5, 4, 255, 0, 0, 0, 0,
                                             9, 8, 7, 255, 12, 11, 10, 255, 0, 0, 0, 0]) as CFData)!,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
    let pixels = PixelSampler(cgImage: padded)
    check(pixels.sampleRGB(px: .min, py: .min) == (1, 2, 3), "负坐标应夹紧到左上角并按 BGRA 取色")
    check(pixels.sampleRGB(px: .max, py: .max) == (10, 11, 12), "右下角取色应跳过行尾填充")

    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let deviceRGB = CGColorSpaceCreateDeviceRGB()
    let bt2020SRGB = CGColorSpace(name: CGColorSpace.itur_2020_sRGBGamma)!
    let adobeRGB = CGColorSpace(name: CGColorSpace.adobeRGB1998)!

    // 模拟 MacBook 内置 Color LCD：name == nil 但三原色与白点等价 Display P3（gamma 2.2）
    var wp: [CGFloat] = [0.9504559271, 1.0, 1.0890577508]
    var p3Gamma: [CGFloat] = [2.2, 2.2, 2.2]
    var p3Mat: [CGFloat] = [
        0.4865709486, 0.2289745641, 0.0,
        0.2656676932, 0.6917385218, 0.0451133819,
        0.1982172852, 0.0792869141, 1.0439443689
    ]
    let namelessP3 = CGColorSpace(calibratedRGBWhitePoint: &wp, blackPoint: nil, gamma: &p3Gamma, matrix: &p3Mat)!
    check(namelessP3.name == nil, "测试夹具 namelessP3 应模拟无名显示器配置文件")

    // 模拟 gamma 偏离的自定义显示器 ICC（gamma 1.8，即使原色接近 P3 也不应误判为标准 Display P3）
    var customGamma: [CGFloat] = [1.8, 1.8, 1.8]
    var srgbMat: [CGFloat] = [
        0.4124564, 0.2126729, 0.0193339,
        0.3575761, 0.7151522, 0.1191920,
        0.1804375, 0.0721750, 0.9503041
    ]
    let customICC = CGColorSpace(calibratedRGBWhitePoint: &wp, blackPoint: nil, gamma: &customGamma, matrix: &srgbMat)!
    let oddGammaP3 = CGColorSpace(calibratedRGBWhitePoint: &wp, blackPoint: nil, gamma: &customGamma, matrix: &p3Mat)!

    // 1) 色度学 P3 判定与抓屏目标色域分流
    check(CaptureColorSpace.isDisplayP3Equivalent(p3), "标准 Display P3 应判定为等价 P3")
    check(CaptureColorSpace.isDisplayP3Equivalent(namelessP3), "无名 Color LCD 等价 P3 配置文件应识别为等价 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(srgb), "sRGB 不应误判为 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(deviceRGB), "DeviceRGB 不应误判为 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(bt2020SRGB), "外接 HDR BT.2020 不应误判为 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(adobeRGB), "AdobeRGB 不应误判为 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(customICC), "自定义 gamma 1.8 显示器 ICC 不应误判为 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(oddGammaP3), "gamma 异常偏离的 P3 配置文件不应误判为标准 Display P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(CGColorSpaceCreateDeviceGray()), "灰度色域不应误判为 P3")
    check(!CaptureColorSpace.isDisplayP3Equivalent(nil), "nil 色域不应误判为 P3")

    check(CFEqual(CaptureColorSpace.preferredCaptureColorSpaceName(for: p3), CGColorSpace.displayP3), "P3 屏应请求 displayP3")
    check(CFEqual(CaptureColorSpace.preferredCaptureColorSpaceName(for: namelessP3), CGColorSpace.displayP3), "无名 P3 屏应请求 displayP3")
    check(CFEqual(CaptureColorSpace.preferredCaptureColorSpaceName(for: p3, forceSRGB: true), CGColorSpace.sRGB), "forceSRGB 开启时 P3 屏也应请求 sRGB")
    check(CFEqual(CaptureColorSpace.preferredCaptureColorSpaceName(for: bt2020SRGB), CGColorSpace.sRGB), "BT.2020 屏应请求 sRGB 杜绝偏色")
    check(CFEqual(CaptureColorSpace.preferredCaptureColorSpaceName(for: customICC), CGColorSpace.sRGB), "自定义外接屏 ICC 应请求 sRGB")
    check(CFEqual(CaptureColorSpace.preferredCaptureColorSpaceName(for: nil), CGColorSpace.sRGB), "缺失屏幕色域时应兜底请求 sRGB")

    // 2) 复现 #77：BT.2020 (sRGB Gamma) 像素 (84, 128, 65) 经归一化应精确还原为 GitHub 绿 sRGB (34, 133, 53) 且 PNG 正确带 sRGB 标记
    func makeSolidImage(space: CGColorSpace, rawBytes: (UInt8, UInt8, UInt8)) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: 16 * 16 * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = rawBytes.0; bytes[i + 1] = rawBytes.1; bytes[i + 2] = rawBytes.2; bytes[i + 3] = 255
        }
        let prov = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16 * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: prov, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    let bt2020Img = makeSolidImage(space: bt2020SRGB, rawBytes: (84, 128, 65))
    let fixedBT2020 = CaptureColorSpace.normalizedCapturedImage(bt2020Img)
    check(fixedBT2020.colorSpace?.name == CGColorSpace.sRGB, "BT.2020 抓图归一化后应转为标准 sRGB")
    let fixedPx = PixelSampler(cgImage: fixedBT2020).sampleRGB(px: 8, py: 8)
    check(abs(fixedPx.0 - 34) <= 1 && abs(fixedPx.1 - 133) <= 1 && abs(fixedPx.2 - 53) <= 1,
          "BT.2020 (84,128,65) 归一化到 sRGB 后应还原为 (34,133,53)，实际: \(fixedPx)")
    if let png = CaptureImageExporter.encode(cgImage: fixedBT2020, scaleFactor: 2.0, format: .png),
       let src = CGImageSourceCreateWithData(png as CFData, nil),
       let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        check(decoded.colorSpace?.name == CGColorSpace.sRGB, "归一化后的 PNG 解码色域应为标准 sRGB")
    } else {
        check(false, "归一化后的图像应能正常编码为 PNG")
    }

    // 3) 自定义 gamma 1.8 ICC 必须真正转换像素值（而非只改色域标签）；sRGB / Display P3 / 无名 P3 / DeviceRGB 应零拷贝透传
    let customImg = makeSolidImage(space: customICC, rawBytes: (128, 64, 32))
    let convertedCustom = CaptureColorSpace.normalizedCapturedImage(customImg)
    check(convertedCustom.colorSpace?.name == CGColorSpace.sRGB, "自定义 ICC 抓图应归一化到 sRGB")
    let convPx = PixelSampler(cgImage: convertedCustom).sampleRGB(px: 8, py: 8)
    check(abs(convPx.0 - 128) >= 10, "自定义 gamma 1.8 ICC 必须真实转换像素值而非仅改标签，实际 R=\(convPx.0)")

    let srgbImg = makeSolidImage(space: srgb, rawBytes: (34, 133, 53))
    check(CaptureColorSpace.normalizedCapturedImage(srgbImg) === srgbImg, "标准 sRGB 抓图应零拷贝直接透传")

    let p3Img = makeSolidImage(space: p3, rawBytes: (66, 131, 63))
    check(CaptureColorSpace.normalizedCapturedImage(p3Img) === p3Img, "标准 Display P3 抓图应默认零拷贝保留广色域")
    let forcedP3 = CaptureColorSpace.normalizedCapturedImage(p3Img, forceSRGB: true)
    check(forcedP3.colorSpace?.name == CGColorSpace.sRGB, "forceSRGB 开启时 Display P3 应转为 sRGB")

    let namelessP3Img = makeSolidImage(space: namelessP3, rawBytes: (66, 131, 63))
    check(CaptureColorSpace.normalizedCapturedImage(namelessP3Img) === namelessP3Img, "无名 P3 屏抓图应默认零拷贝保留")

    let devImg = makeSolidImage(space: deviceRGB, rawBytes: (80, 120, 60))
    check(CaptureColorSpace.normalizedCapturedImage(devImg) === devImg, "DeviceRGB 不得盲猜源色域做二次转换")

    // 3b) 16-bit 高 bit BT.2020 抓图在回退路径上也应归一化为 8-bit sRGB，避免 HDR 宽色域直接漏出
    var words = [UInt16](repeating: 65535, count: 8 * 8 * 4)
    for i in stride(from: 0, to: words.count, by: 4) {
        words[i] = UInt16(84) * 257; words[i + 1] = UInt16(128) * 257; words[i + 2] = UInt16(65) * 257; words[i + 3] = 65535
    }
    let prov16 = CGDataProvider(data: words.withUnsafeBytes { Data($0) } as CFData)!
    let bt16 = CGImage(
        width: 8, height: 8, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: 8 * 8,
        space: bt2020SRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
        provider: prov16, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )!
    let fixedBT16 = CaptureColorSpace.normalizedCapturedImage(bt16)
    let fixed16Px = PixelSampler(cgImage: fixedBT16).sampleRGB(px: 4, py: 4)
    check(fixedBT16.bitsPerComponent == 8 && fixedBT16.colorSpace?.name == CGColorSpace.sRGB
          && abs(fixed16Px.0 - 34) <= 1 && abs(fixed16Px.1 - 133) <= 1 && abs(fixed16Px.2 - 53) <= 1,
          "16-bit BT.2020 抓图应归一化为 8-bit sRGB (34,133,53)，实际: bpc=\(fixedBT16.bitsPerComponent) px=\(fixed16Px)")

    // 4) 放大镜取色：Display P3 / BT.2020 底图经 sampleSRGB 必须输出准确的标准 sRGB 色值，同时 sampleRGB 保持原始像素供马赛克/放大片使用
    let p3Sampler = PixelSampler(cgImage: p3Img)
    let rawP3 = p3Sampler.sampleRGB(px: 8, py: 8)
    let pickedP3 = p3Sampler.sampleSRGB(px: 8, py: 8)
    check(rawP3 == (66, 131, 63), "sampleRGB 应保持底图原色域原始字节 (66,131,63)")
    check(abs(Int(pickedP3.r) - 34) <= 1 && abs(Int(pickedP3.g) - 133) <= 1 && abs(Int(pickedP3.b) - 53) <= 1,
          "Display P3 屏吸管 sampleSRGB 应换算为标准 sRGB (34,133,53)，实际: \(pickedP3.formatted(as: .rgb))")

    let btSampler = PixelSampler(cgImage: bt2020Img)
    let pickedBT = btSampler.sampleSRGB(px: 8, py: 8)
    check(abs(Int(pickedBT.r) - 34) <= 1 && abs(Int(pickedBT.g) - 133) <= 1 && abs(Int(pickedBT.b) - 53) <= 1,
          "BT.2020 底图 sampleSRGB 应换算为标准 sRGB (34,133,53)，实际: \(pickedBT.formatted(as: .rgb))")

    let srgbPicked = PixelSampler(cgImage: srgbImg).sampleSRGB(px: 8, py: 8)
    check(srgbPicked == RGBAColor(34, 133, 53), "sRGB 底图 sampleSRGB 应逐值精确返回原色")

    // 5) 诊断标签安全无反射
    check(CaptureColorSpace.diagnosticTag(for: srgb) == (CGColorSpace.sRGB as String), "sRGB 诊断标签应返回标准名")
    check(CaptureColorSpace.diagnosticTag(for: deviceRGB) == "kCGColorSpaceDeviceRGB", "DeviceRGB 诊断标签应明确标识")
    check(CaptureColorSpace.diagnosticTag(for: namelessP3) == "custom-P3", "无名 P3 诊断标签应标识为 custom-P3")
    check(CaptureColorSpace.diagnosticTag(for: customICC) == "custom-RGB", "自定义 ICC 诊断标签应标识为 custom-RGB")
    check(CaptureColorSpace.diagnosticTag(for: nil) == "none", "nil 色域诊断标签应为 none")
}
