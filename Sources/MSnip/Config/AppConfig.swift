import AppKit
import Foundation
import MSnipCore
import ServiceManagement
import UniformTypeIdentifiers

/// 应用持久化配置（存储于 ~/Library/Application Support/MSnip/config.json）
struct AppConfig: Codable {
    var hotKeyPreset: HotKeyPreset = .optASD
    var hotKeysEnabled: Bool = true
    var forcePriorityHotKeys: Bool = false
    var globalHotKeyOverrides: [String: HotKeyBindingOverride] = [:]
    var customCanvasKeys: [String: String] = [:]
    var defaultColorIndex: Int = 0
    var defaultLineWidth: CGFloat = 3.0
    var lastSaveDirectory: String?
    var recentSaveDirectories: [String] = []
    var colorCopyFormat: ColorCopyFormat = .hex
    var showShortcutTips: Bool = true
    var autoSnapWindowEnabled: Bool = true
    var autoSnapControlEnabled: Bool = true
    var showMenuBarIcon: Bool = true
    var preferredRecordingFormat: RecordingFormat = .gif
    var recordInteractionHUD: Bool = true
    var recordingOptions: RecordingOptions = RecordingOptions()
    var defaultTextCapsule: Bool = false
    var ocrAutoOpenDualPane: Bool = false
    var ocrPresentation: OCRDefaultPresentation = .auto
    var ocrAutoPolicy: OCRAutoOpenPolicy = .defaultPolicy
    var translateAutoOpenDualPane: Bool = false
    var selectionBubbleEnabled: Bool = true
    var textTranslateShowDictionary: Bool = true
    var textTranslatePlacement: TextTranslateWindowPlacement = .followCursor
    var exportImageFormat: CaptureExportFormat = .png
    var exportAt1xScale: Bool = false
    var appearanceMode: AppAppearanceMode = .dark
    var surfaceStyle: AppSurfaceStyle = .classic
    var terminalPasteAdaptEnabled: Bool = true
    var filenameTemplate: String = SaveFilenameTemplate.defaultTemplate
    var backdropAspectRatio: BackdropAspectRatio = .auto
    var backdropWatermark: String = ""
    var captureWatermark: CaptureWatermarkConfig = CaptureWatermarkConfig()
    var captureCornerRadiusRatio: CGFloat = 0
    var pinGlowStrength: CGFloat = 0.45
    var topShelfHoverEnabled: Bool = true
    var topShelfTriggerMode: TopShelfTriggerMode = .topEdgeHover
    var topShelfTriggerZone: TopShelfTriggerZone = .auto
    var showQuickAccessOverlay: Bool = true
    var quickAccessMode: QuickAccessDisplayMode = .saveAndCapture
    var toastDurationSeconds: Double = ToastDurationPolicy.defaultSeconds
    var captureHistoryLimit: Int = CaptureHistoryLimitPolicy.defaultLimit
    var collageOptions: CollageOptions = CollageOptions()

    private enum CodingKeys: String, CodingKey {
        case hotKeyPreset, hotKeysEnabled, forcePriorityHotKeys, globalHotKeyOverrides, customCanvasKeys
        case customCaptureCombo, customPinCombo, customOCRCombo
        case defaultColorIndex, defaultLineWidth, lastSaveDirectory, recentSaveDirectories
        case colorCopyFormat, showShortcutTips, autoSnapEnabled, autoSnapWindowEnabled, autoSnapControlEnabled
        case showMenuBarIcon, preferredRecordingFormat, recordInteractionHUD, recordingOptions, defaultTextCapsule
        case ocrAutoOpenDualPane, ocrPresentation, ocrPresentationRevision, ocrAutoPolicy, translateAutoOpenDualPane
        case selectionBubbleEnabled, textTranslateShowDictionary, textTranslatePlacement
        case exportImageFormat, exportAt1xScale, appearanceMode, surfaceStyle, terminalPasteAdaptEnabled
        case filenameTemplate, backdropAspectRatio, backdropWatermark, captureWatermark, captureCornerRadiusRatio
        case pinGlowStrength, topShelfHoverEnabled, topShelfTriggerMode, topShelfTriggerZone
        case showQuickAccessOverlay, quickAccessMode, toastDurationSeconds, captureHistoryLimit, collageOptions
    }

    init() {}

    @inline(never) private static func decodeBool(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, _ fallback: Bool) -> Bool {
        (try? c.decodeIfPresent(Bool.self, forKey: key)) ?? fallback
    }

    @inline(never) private static func decodeInt(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, _ fallback: Int) -> Int {
        (try? c.decodeIfPresent(Int.self, forKey: key)) ?? fallback
    }

    @inline(never) private static func decodeCGFloat(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, _ fallback: CGFloat) -> CGFloat {
        (try? c.decodeIfPresent(CGFloat.self, forKey: key)) ?? fallback
    }

    @inline(never) private static func decodeString(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys, _ fallback: String) -> String {
        (try? c.decodeIfPresent(String.self, forKey: key)) ?? fallback
    }

    @inline(never) private static func decodeVal<T: Decodable>(_ c: KeyedDecodingContainer<CodingKeys>, _ type: T.Type, _ key: CodingKeys) -> T? {
        try? c.decodeIfPresent(type, forKey: key)
    }

    @inline(never) private static func encodeVal<T: Encodable>(_ c: inout KeyedEncodingContainer<CodingKeys>, _ value: T, _ key: CodingKeys) throws {
        try c.encode(value, forKey: key)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 逐字段宽松解码：单个字段类型异常或出现本版本未知的枚举值（如降级运行）时仅该项回退默认，不再整份偏好重置
        hotKeyPreset = Self.decodeVal(c, HotKeyPreset.self, .hotKeyPreset) ?? .optASD
        hotKeysEnabled = Self.decodeBool(c, .hotKeysEnabled, true)
        forcePriorityHotKeys = Self.decodeBool(c, .forcePriorityHotKeys, false)
        var overrides = Self.decodeVal(c, [String: HotKeyBindingOverride].self, .globalHotKeyOverrides) ?? [:]
        if overrides[GlobalHotKeyAction.capture.rawValue] == nil, let cap = Self.decodeVal(c, KeyCombo.self, .customCaptureCombo) {
            overrides[GlobalHotKeyAction.capture.rawValue] = .custom(cap)
        }
        if overrides[GlobalHotKeyAction.pin.rawValue] == nil, let pin = Self.decodeVal(c, KeyCombo.self, .customPinCombo) {
            overrides[GlobalHotKeyAction.pin.rawValue] = .custom(pin)
        }
        if overrides[GlobalHotKeyAction.ocr.rawValue] == nil, let ocr = Self.decodeVal(c, KeyCombo.self, .customOCRCombo) {
            overrides[GlobalHotKeyAction.ocr.rawValue] = .custom(ocr)
        }
        globalHotKeyOverrides = HotKeyBindingOverride.disablingClashingNewDefaults(overrides, preset: hotKeyPreset, newActions: [.textTranslate, .translateReplace])
        customCanvasKeys = Self.decodeVal(c, [String: String].self, .customCanvasKeys) ?? [:]
        defaultColorIndex = Self.decodeInt(c, .defaultColorIndex, 0)
        defaultLineWidth = Self.decodeCGFloat(c, .defaultLineWidth, 3.0)
        lastSaveDirectory = Self.decodeVal(c, String.self, .lastSaveDirectory)
        recentSaveDirectories = Self.decodeVal(c, [String].self, .recentSaveDirectories) ?? []
        colorCopyFormat = Self.decodeVal(c, ColorCopyFormat.self, .colorCopyFormat) ?? .hex
        showShortcutTips = Self.decodeBool(c, .showShortcutTips, true)
        // 旧版只有一个总开关：升级后同时落到窗口与控件两项；旧值关闭时两项都保持关闭。
        let legacyAutoSnapEnabled = Self.decodeBool(c, .autoSnapEnabled, true)
        autoSnapWindowEnabled = Self.decodeBool(c, .autoSnapWindowEnabled, legacyAutoSnapEnabled)
        autoSnapControlEnabled = Self.decodeBool(c, .autoSnapControlEnabled, legacyAutoSnapEnabled)
        showMenuBarIcon = Self.decodeBool(c, .showMenuBarIcon, true)
        preferredRecordingFormat = Self.decodeVal(c, RecordingFormat.self, .preferredRecordingFormat) ?? .gif
        recordInteractionHUD = Self.decodeBool(c, .recordInteractionHUD, true)
        recordingOptions = Self.decodeVal(c, RecordingOptions.self, .recordingOptions) ?? RecordingOptions()
        defaultTextCapsule = Self.decodeBool(c, .defaultTextCapsule, false)
        let legacyDualOCR = Self.decodeBool(c, .ocrAutoOpenDualPane, false)
        // 已移除的「原位划词」(inPlace) 解码失败，与缺省一样回落到默认的静默直拷
        ocrPresentation = Self.decodeVal(c, OCRDefaultPresentation.self, .ocrPresentation) ?? (legacyDualOCR ? .dualPane : .auto)
        // 「静默直拷」只在 v1.0.10–v1.0.12 当过默认值，存着它的多半没手动选过：升级到「自动」。选了双栏的保持不变
        if Self.decodeInt(c, .ocrPresentationRevision, 0) < 2, ocrPresentation == .silentCopy { ocrPresentation = .auto }
        ocrAutoOpenDualPane = (ocrPresentation == .dualPane)
        ocrAutoPolicy = Self.decodeVal(c, OCRAutoOpenPolicy.self, .ocrAutoPolicy) ?? .defaultPolicy
        translateAutoOpenDualPane = Self.decodeBool(c, .translateAutoOpenDualPane, false)
        selectionBubbleEnabled = Self.decodeBool(c, .selectionBubbleEnabled, true)
        textTranslateShowDictionary = Self.decodeBool(c, .textTranslateShowDictionary, true)
        textTranslatePlacement = Self.decodeVal(c, TextTranslateWindowPlacement.self, .textTranslatePlacement) ?? .followCursor
        exportImageFormat = Self.decodeVal(c, CaptureExportFormat.self, .exportImageFormat) ?? .png
        exportAt1xScale = Self.decodeBool(c, .exportAt1xScale, false)
        appearanceMode = Self.decodeVal(c, AppAppearanceMode.self, .appearanceMode) ?? .dark
        surfaceStyle = Self.decodeVal(c, AppSurfaceStyle.self, .surfaceStyle) ?? .classic
        terminalPasteAdaptEnabled = Self.decodeBool(c, .terminalPasteAdaptEnabled, true)
        filenameTemplate = Self.decodeString(c, .filenameTemplate, SaveFilenameTemplate.defaultTemplate)
        backdropAspectRatio = Self.decodeVal(c, BackdropAspectRatio.self, .backdropAspectRatio) ?? .auto
        backdropWatermark = Self.decodeString(c, .backdropWatermark, "")
        let rawGlow = Self.decodeCGFloat(c, .pinGlowStrength, 0.45)
        pinGlowStrength = min(1.0, max(0.0, rawGlow))
        let rawCorner = Self.decodeCGFloat(c, .captureCornerRadiusRatio, 0)
        captureCornerRadiusRatio = (rawCorner.isFinite && rawCorner >= 0.005) ? min(1.0, rawCorner) : 0
        let legacyShelfHover = Self.decodeBool(c, .topShelfHoverEnabled, true)
        topShelfTriggerMode = Self.decodeVal(c, TopShelfTriggerMode.self, .topShelfTriggerMode)
            ?? (legacyShelfHover ? .topEdgeHover : .manualOnly)
        topShelfHoverEnabled = (topShelfTriggerMode != .manualOnly)
        topShelfTriggerZone = Self.decodeVal(c, TopShelfTriggerZone.self, .topShelfTriggerZone) ?? .auto
        let legacyQuickAccess = Self.decodeBool(c, .showQuickAccessOverlay, true)
        quickAccessMode = Self.decodeVal(c, QuickAccessDisplayMode.self, .quickAccessMode)
            ?? (legacyQuickAccess ? .saveAndCapture : .off)
        showQuickAccessOverlay = (quickAccessMode != .off)
        toastDurationSeconds = ToastDurationPolicy.clamped(Self.decodeVal(c, Double.self, .toastDurationSeconds) ?? ToastDurationPolicy.defaultSeconds)
        captureHistoryLimit = CaptureHistoryLimitPolicy.clamped(Self.decodeInt(c, .captureHistoryLimit, CaptureHistoryLimitPolicy.defaultLimit))
        collageOptions = Self.decodeVal(c, CollageOptions.self, .collageOptions) ?? CollageOptions()
        if let savedWM = Self.decodeVal(c, CaptureWatermarkConfig.self, .captureWatermark) {
            captureWatermark = savedWM
        } else {
            let seed = backdropWatermark.isEmpty ? collageOptions.watermarkText : backdropWatermark
            captureWatermark = CaptureWatermarkConfig(text: seed)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try Self.encodeVal(&c, hotKeyPreset, .hotKeyPreset)
        try Self.encodeVal(&c, hotKeysEnabled, .hotKeysEnabled)
        try Self.encodeVal(&c, forcePriorityHotKeys, .forcePriorityHotKeys)
        try Self.encodeVal(&c, globalHotKeyOverrides, .globalHotKeyOverrides)
        try Self.encodeVal(&c, customCanvasKeys, .customCanvasKeys)
        try Self.encodeVal(&c, defaultColorIndex, .defaultColorIndex)
        try Self.encodeVal(&c, defaultLineWidth, .defaultLineWidth)
        try c.encodeIfPresent(lastSaveDirectory, forKey: .lastSaveDirectory)
        try Self.encodeVal(&c, recentSaveDirectories, .recentSaveDirectories)
        try Self.encodeVal(&c, colorCopyFormat, .colorCopyFormat)
        try Self.encodeVal(&c, showShortcutTips, .showShortcutTips)
        try Self.encodeVal(&c, autoSnapWindowEnabled, .autoSnapWindowEnabled)
        try Self.encodeVal(&c, autoSnapControlEnabled, .autoSnapControlEnabled)
        // 降级到旧版时，只要仍开启任一识别层级就保留总开关开启。
        try Self.encodeVal(&c, autoSnapWindowEnabled || autoSnapControlEnabled, .autoSnapEnabled)
        try Self.encodeVal(&c, showMenuBarIcon, .showMenuBarIcon)
        try Self.encodeVal(&c, preferredRecordingFormat, .preferredRecordingFormat)
        try Self.encodeVal(&c, recordInteractionHUD, .recordInteractionHUD)
        try Self.encodeVal(&c, recordingOptions, .recordingOptions)
        try Self.encodeVal(&c, defaultTextCapsule, .defaultTextCapsule)
        try Self.encodeVal(&c, ocrPresentation == .dualPane, .ocrAutoOpenDualPane)
        try Self.encodeVal(&c, ocrPresentation, .ocrPresentation)
        try Self.encodeVal(&c, 2, .ocrPresentationRevision)
        try Self.encodeVal(&c, ocrAutoPolicy, .ocrAutoPolicy)
        try Self.encodeVal(&c, translateAutoOpenDualPane, .translateAutoOpenDualPane)
        try Self.encodeVal(&c, selectionBubbleEnabled, .selectionBubbleEnabled)
        try Self.encodeVal(&c, textTranslateShowDictionary, .textTranslateShowDictionary)
        try Self.encodeVal(&c, textTranslatePlacement, .textTranslatePlacement)
        try Self.encodeVal(&c, exportImageFormat, .exportImageFormat)
        try Self.encodeVal(&c, exportAt1xScale, .exportAt1xScale)
        try Self.encodeVal(&c, appearanceMode, .appearanceMode)
        try Self.encodeVal(&c, surfaceStyle, .surfaceStyle)
        try Self.encodeVal(&c, terminalPasteAdaptEnabled, .terminalPasteAdaptEnabled)
        try Self.encodeVal(&c, filenameTemplate, .filenameTemplate)
        try Self.encodeVal(&c, backdropAspectRatio, .backdropAspectRatio)
        try Self.encodeVal(&c, backdropWatermark, .backdropWatermark)
        try Self.encodeVal(&c, captureWatermark, .captureWatermark)
        try Self.encodeVal(&c, (captureCornerRadiusRatio.isFinite && captureCornerRadiusRatio >= 0.005) ? min(1.0, captureCornerRadiusRatio) : 0, .captureCornerRadiusRatio)
        try Self.encodeVal(&c, min(1.0, max(0.0, pinGlowStrength)), .pinGlowStrength)
        try Self.encodeVal(&c, topShelfTriggerMode != .manualOnly, .topShelfHoverEnabled)
        try Self.encodeVal(&c, topShelfTriggerMode, .topShelfTriggerMode)
        try Self.encodeVal(&c, topShelfTriggerZone, .topShelfTriggerZone)
        try Self.encodeVal(&c, quickAccessMode != .off, .showQuickAccessOverlay)
        try Self.encodeVal(&c, quickAccessMode, .quickAccessMode)
        try Self.encodeVal(&c, ToastDurationPolicy.clamped(toastDurationSeconds), .toastDurationSeconds)
        try Self.encodeVal(&c, CaptureHistoryLimitPolicy.clamped(captureHistoryLimit), .captureHistoryLimit)
        try Self.encodeVal(&c, collageOptions, .collageOptions)
    }

    func activeCombo(for action: GlobalHotKeyAction) -> KeyCombo? {
        if let ov = globalHotKeyOverrides[action.rawValue] {
            switch ov {
            case .custom(let combo): return combo
            case .disabled:          return nil
            }
        }
        return hotKeyPreset.defaultCombo(for: action)
    }

    mutating func setGlobalCombo(_ combo: KeyCombo?, for action: GlobalHotKeyAction) {
        let def = hotKeyPreset.defaultCombo(for: action)
        if combo == def {
            globalHotKeyOverrides.removeValue(forKey: action.rawValue)
        } else if let combo {
            globalHotKeyOverrides[action.rawValue] = .custom(combo)
        } else {
            globalHotKeyOverrides[action.rawValue] = .disabled
        }
    }

    var hasCustomHotKeys: Bool { !globalHotKeyOverrides.isEmpty }

    mutating func clearCustomHotKeys() {
        globalHotKeyOverrides.removeAll()
    }

    func canvasKey(for action: CanvasAction) -> String {
        (customCanvasKeys[action.rawValue] ?? action.defaultKey).lowercased()
    }

    var resolvedCanvasKeyMap: [CanvasAction: String] {
        var map: [CanvasAction: String] = [:]
        for action in CanvasAction.allCases { map[action] = canvasKey(for: action) }
        return map
    }

    @discardableResult
    mutating func setCanvasKey(_ key: String, for action: CanvasAction) -> CanvasAction? {
        CanvasAction.bind(key: key, to: action, in: &customCanvasKeys)
    }

    mutating func resetCanvasKey(for action: CanvasAction) {
        let def = action.defaultKey
        _ = CanvasAction.bind(key: def, to: action, in: &customCanvasKeys)
    }

    mutating func resetAllCanvasKeys() {
        customCanvasKeys.removeAll()
    }

    var hasCustomCanvasKeys: Bool { !customCanvasKeys.isEmpty }

    mutating func recordSaveDirectory(_ path: String, updateDefault: Bool = false) {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        if updateDefault { lastSaveDirectory = std }
        recentSaveDirectories.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == std }
        recentSaveDirectories.insert(std, at: 0)
        if recentSaveDirectories.count > 4 {
            recentSaveDirectories = Array(recentSaveDirectories.prefix(4))
        }
    }

    static var configURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let dir = base.appendingPathComponent("MSnip", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }

    static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: configURL) else { return AppConfig() }
        do {
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            MSnipLog.warning(.config, "config.json unreadable (\(data.count) bytes); using defaults", error: error)
            return AppConfig()
        }
    }

    private static let writeQueue = DispatchQueue(label: "top.xy.msnip.config.write", qos: .utility)
    @MainActor private static var pendingWrite: DispatchWorkItem?

    @MainActor func scheduleSave() {
        Self.pendingWrite?.cancel()
        let work = DispatchWorkItem { self.writeToDisk() }
        Self.pendingWrite = work
        Self.writeQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    @MainActor func save() {
        Self.pendingWrite?.cancel()
        Self.pendingWrite = nil
        // 旧快照可能已经开始写入。新值排到同一串行队列，返回时一定已最后写入。
        Self.writeQueue.sync { writeToDisk() }
    }

    @MainActor func flushPendingSave() {
        if Self.pendingWrite != nil { save() }
    }

    private func writeToDisk() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(self).write(to: Self.configURL, options: .atomic)
        } catch {
            MSnipLog.error(.config, "Saving config.json failed", error: error)
        }
    }

    var selectedColor: RGBAColor {
        let presets = RGBAColor.presets
        let idx = min(max(0, defaultColorIndex), presets.count - 1)
        return presets[idx]
    }
}

/// 开机自启管理：优先 SMAppService；注册失败或未以 .app 运行（如 swift run）时回退 LaunchAgents plist
enum LaunchAtLoginManager {
    private static let agentLabel = "top.xy.msnip.launch"
    private static var cachedEnabled: Bool?

    private static var plistURL: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/LaunchAgents/\(agentLabel).plist")
    }

    static var isEnabled: Bool {
        if let cached = cachedEnabled { return cached }
        return refreshCache()
    }

    @discardableResult
    static func refreshCache() -> Bool {
        let hasPlist = FileManager.default.fileExists(atPath: plistURL.path)
        let enabled: Bool
        if Bundle.main.bundlePath.hasSuffix(".app") {
            enabled = (SMAppService.mainApp.status == .enabled || hasPlist)
        } else {
            enabled = hasPlist
        }
        cachedEnabled = enabled
        return enabled
    }

    /// 复用旧标签，避免同一用户注册两个登录项。只在正式安装位置迁移旧版路径。
    static func upgradeLegacyAgentIfNeeded() {
        guard let data = try? Data(contentsOf: plistURL),
              var plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["Label"] as? String == agentLabel,
              let args = plist["ProgramArguments"] as? [String], !args.isEmpty else { return }
        var updated = args
        if args[0] == "/Applications/MSnip.app/Contents/MacOS/MSnip",
           Bundle.main.executablePath == "/Applications/Peekly.app/Contents/MacOS/Peekly" {
            updated[0] = "/Applications/Peekly.app/Contents/MacOS/Peekly"
        }
        if !updated.contains("--tray") { updated.append("--tray") }
        guard updated != args else { return }
        plist["ProgramArguments"] = updated
        _ = writeAgentPlist(plist)
    }

    private static func writeAgentPlist(_ plist: [String: Any]) -> Bool {
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return false }
        do {
            try data.write(to: plistURL, options: .atomic)
            return true
        } catch {
            MSnipLog.error(.config, "Writing LaunchAgent plist failed", error: error)
            return false
        }
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        if Bundle.main.bundlePath.hasSuffix(".app") {
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                    try? FileManager.default.removeItem(at: plistURL)
                } else {
                    try SMAppService.mainApp.unregister()
                    try? FileManager.default.removeItem(at: plistURL)
                }
                cachedEnabled = enabled
                return true
            } catch {
                MSnipLog.warning(.config, "SMAppService \(enabled ? "register" : "unregister") failed; falling back to LaunchAgent", error: error)
            }
        }
        if enabled {
            guard let execPath = Bundle.main.executablePath else { return false }
            // 带 `--tray`：launchd 直接拉起时没有真实的启动事件，AppKit 会补一个与手动打开相同的事件，靠参数区分出这是登录自启
            let plist: [String: Any] = ["Label": agentLabel, "ProgramArguments": [execPath, "--tray"], "RunAtLoad": true]
            guard writeAgentPlist(plist) else { return false }
            cachedEnabled = true
            return true
        } else {
            try? FileManager.default.removeItem(at: plistURL)
            cachedEnabled = false
            return true
        }
    }
}

// MARK: - 配置导出导入与诊断报告

/// 非敏感常规偏好配置导入/导出与系统环境诊断报告工具（严格排除所有 API Key 与凭据）
@MainActor
enum AppConfigPortability {
    static func exportConfigInteractive(_ config: AppConfig) {
        let panel = NSSavePanel()
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd"
        panel.nameFieldStringValue = "Peekly-config-\(df.string(from: Date())).json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.title = L("导出 Peekly 配置文件（不含任何 API 密钥）")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(config) else {
            ToastHUD.show(message: L("导出配置失败：序列化异常"))
            return
        }
        do {
            try data.write(to: url, options: .atomic)
            ToastHUD.show(
                message: L("✓ 已导出配置文件（不含 API 密钥）"),
                subtitle: url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"),
                actionTitle: L("在访达中显示 ›"),
                onAction: { ClipboardAndSave.revealInFinder(url) }
            )
        } catch {
            ToastHUD.show(message: L("写入配置文件失败：%@", error.localizedDescription))
        }
    }

    static func importConfigInteractive() -> AppConfig? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = L("选择 Peekly 配置文件 (.json)")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let data = try? Data(contentsOf: url),
              let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              Self.looksLikeMSnipConfig(rawObj),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            ToastHUD.show(message: L("导入失败：文件格式无效或不是 Peekly 配置文件"))
            return nil
        }
        ToastHUD.show(message: L("✓ 已导入配置并即时生效"))
        return decoded
    }

    private static let knownConfigKeys: Set<String> = """
    hotKeyPreset colorCopyFormat exportImageFormat appearanceMode surfaceStyle recordingOptions ocrPresentation \
    preferredRecordingFormat topShelfTriggerMode topShelfTriggerZone pinGlowStrength terminalPasteAdaptEnabled
    """.wordSet

    private static func looksLikeMSnipConfig(_ dict: [String: Any]) -> Bool {
        !knownConfigKeys.isDisjoint(with: dict.keys)
    }

    static func buildDiagnosticReport(config: AppConfig) -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let ver = (info["CFBundleShortVersionString"] as? String) ?? "dev"
        let build = (info["CFBundleVersion"] as? String) ?? "1"
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        #if arch(arm64)
        let arch = "arm64 (Apple Silicon)"
        #else
        let arch = "x86_64 (Intel)"
        #endif
        let screenOK = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        let axOK = RegionDetector.checkAccessibilityPermission(prompt: false)
        let signed = CredentialVault.hasStableCodeSignature()
        let screens = NSScreen.screens.enumerated().map { idx, scr in
            let f = scr.frame
            return "  - Display \(idx + 1): \(Int(f.width))×\(Int(f.height)) @\(Int(scr.backingScaleFactor))x \(scr.maximumFramesPerSecond)Hz origin=(\(Int(f.minX)), \(Int(f.minY)))"
        }.joined(separator: "\n")
        let transKind = TranslationService.shared.settings.resolvedActiveProfile?.kind.rawValue ?? "none"
        let ro = config.recordingOptions

        return """
        Peekly Diagnostic Report
        -----------------------
        App: Peekly v\(ver) (\(build))
        Bundle: \(Bundle.main.bundlePath)
        Architecture: \(arch)
        macOS: \(osVer)
        Code Signature Stable: \(signed ? "Yes" : "Ad-hoc/Dev")
        TCC Screen Recording: \(screenOK ? "Granted" : "Missing")
        TCC Accessibility: \(axOK ? "Granted" : "Missing")
        Displays (\(NSScreen.screens.count)):
        \(screens)
        Preferences (Non-Secret):
          - HotKey Preset: \(config.hotKeyPreset.rawValue) (forceTap=\(config.forcePriorityHotKeys))
          - Pin Glow: \(Int((config.pinGlowStrength * 100).rounded()))%
          - Export Format: \(config.exportImageFormat.rawValue) (1xScale=\(config.exportAt1xScale))
          - Recording: \(config.preferredRecordingFormat.rawValue), GIF \(ro.clampedGifFPS)fps/\(ro.clampedGifMaxLongSide)px, MP4 \(ro.mp4Resolution.rawValue)/\(ro.mp4FPSMode.rawValue), cursor=\(ro.showsCursor), audio=\(ro.captureSystemAudio), mic=\(ro.captureMicrophone)
          - Translation Active Kind: \(transKind), selectionBubble=\(config.selectionBubbleEnabled), dict=\(config.textTranslateShowDictionary), placement=\(config.textTranslatePlacement.rawValue)
          - Appearance: \(config.appearanceMode.rawValue) (surface=\(config.surfaceStyle.rawValue))
          - Top Shelf: \(config.topShelfTriggerMode.rawValue) (zone=\(config.topShelfTriggerZone.rawValue))
          - Terminal Paste Adapt: \(config.terminalPasteAdaptEnabled)
          - Menu Bar Icon: \(config.showMenuBarIcon ? "Shown" : "Hidden")
        \(DiagnosticLogging.reportSection())
        """
    }
}
