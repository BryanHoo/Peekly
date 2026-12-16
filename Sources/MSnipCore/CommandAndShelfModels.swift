import CoreGraphics
import Foundation

/// 识字（OCR）默认呈现方式。所有识字入口（截图、长截图、贴图、速览卡、暂存架、菜单栏历史）都按它执行：
/// - 自动（默认）：小块区域静默直拷；大区域和长截图直接打开双栏对照。大段文字不对照原图几乎没法核对。
/// - 静默直拷：关闭截图并在后台识别，结果直接写进剪贴板。
/// - 双栏面板：打开原图与文字的双栏对照窗。
/// 按住 ⌥ 换成另一种（静默 ↔ 双栏）。旧配置里的 `inPlace`（页内划词，已移除）解码失败后按自动处理
public enum OCRDefaultPresentation: String, CaseIterable, Codable, Sendable {
    case auto = "auto"
    case silentCopy = "silentCopy"
    case dualPane   = "dualPane"

    public var title: String {
        switch self {
        case .auto:       return L("自动")
        case .silentCopy: return L("静默直拷")
        case .dualPane:   return L("双栏面板")
        }
    }

    /// 识别前决定怎么呈现。`imageSizePt` 是要识别的图在屏幕上的逻辑尺寸，`screenSizePt` 是所在屏幕的逻辑尺寸
    public func decide(
        imageSizePt: CGSize,
        screenSizePt: CGSize,
        isLongImage: Bool = false,
        optionHeld: Bool = false,
        policy: OCRAutoOpenPolicy = .defaultPolicy
    ) -> OCRPresentationDecision {
        let dual: Bool
        switch self {
        case .silentCopy: dual = false
        case .dualPane:   dual = true
        case .auto:       dual = policy.openOnLargeRegion && (isLongImage || OCRAutoPresentation.isLarge(imageSizePt, screenSizePt: screenSizePt))
        }
        let opensDual = optionHeld ? !dual : dual
        // 自动选了静默、又不是按 ⌥ 换来的：识别出满足行数/字数/表格条件的内容时仍打开双栏核对
        return OCRPresentationDecision(
            opensDualPane: opensDual,
            reviewsLongResult: self == .auto && !optionHeld && !opensDual && policy.hasPostRecognitionChecks
        )
    }
}

/// 一次识字该怎么呈现
public struct OCRPresentationDecision: Equatable, Sendable {
    /// 直接打开双栏对照窗；否则静默识别并复制
    public let opensDualPane: Bool
    /// 静默识别完成后，若文字很多（见 `OCRAutoPresentation.needsReview`）照样复制，再打开双栏核对
    public let reviewsLongResult: Bool

    public init(opensDualPane: Bool, reviewsLongResult: Bool) {
        self.opensDualPane = opensDualPane
        self.reviewsLongResult = reviewsLongResult
    }
}

/// 「自动」识字方式的自定义触发阈值（满足任一启用条件时打开双栏对照，其余静默直拷）
public struct OCRAutoOpenPolicy: Codable, Equatable, Sendable {
    /// 非空行数超过该值时打开双栏；0 表示不按行数限制
    public var maxSilentLines: Int
    /// 有效字符数（不含空白）超过该值时打开双栏；0 表示不按字数限制
    public var maxSilentChars: Int
    /// 识别出表格时打开双栏
    public var openOnTable: Bool
    /// 选区较大（高度 > 400pt、面积 > 屏幕 1/3）或滚动长截图时直接打开双栏
    public var openOnLargeRegion: Bool

    public static let defaultMaxSilentLines = 15
    public static let defaultMaxSilentChars = 300
    public static let lineLimitRange = 0...200
    public static let charLimitRange = 0...10_000
    public static let lineQuickPresets = [0, 5, 10, 15]
    public static let charQuickPresets = [0, 100, 200, 300]
    public static let defaultPolicy = OCRAutoOpenPolicy()

    public init(
        maxSilentLines: Int = defaultMaxSilentLines,
        maxSilentChars: Int = defaultMaxSilentChars,
        openOnTable: Bool = true,
        openOnLargeRegion: Bool = true
    ) {
        self.maxSilentLines = Self.clampedLines(maxSilentLines)
        self.maxSilentChars = Self.clampedChars(maxSilentChars)
        self.openOnTable = openOnTable
        self.openOnLargeRegion = openOnLargeRegion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maxSilentLines = Self.clampedLines((try? c.decodeIfPresent(Int.self, forKey: .maxSilentLines)) ?? Self.defaultMaxSilentLines)
        maxSilentChars = Self.clampedChars((try? c.decodeIfPresent(Int.self, forKey: .maxSilentChars)) ?? Self.defaultMaxSilentChars)
        openOnTable = (try? c.decodeIfPresent(Bool.self, forKey: .openOnTable)) ?? true
        openOnLargeRegion = (try? c.decodeIfPresent(Bool.self, forKey: .openOnLargeRegion)) ?? true
    }

    public var hasPostRecognitionChecks: Bool {
        maxSilentLines > 0 || maxSilentChars > 0 || openOnTable
    }

    public static func clampedLines(_ v: Int) -> Int { min(lineLimitRange.upperBound, max(lineLimitRange.lowerBound, v)) }
    public static func clampedChars(_ v: Int) -> Int { min(charLimitRange.upperBound, max(charLimitRange.lowerBound, v)) }

    /// 解析用户输入的阈值文本（空字符串 / 0 / 不限 / off 均视为 0；带单位如 "20行"、"500字" 也能识别）
    public static func parseLimit(_ raw: String, range: ClosedRange<Int>, fallback: Int) -> Int {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return 0 }
        let lower = trimmed.lowercased()
        if lower == "off" || lower == "none" || trimmed == "不限" || trimmed == "无" { return 0 }
        let digits = trimmed.filter(\.isASCII).filter(\.isNumber)
        guard !digits.isEmpty, let n = Int(digits) else { return min(range.upperBound, max(range.lowerBound, fallback)) }
        return min(range.upperBound, max(range.lowerBound, n))
    }
}

/// 「自动」方式的取舍阈值与判定函数
public enum OCRAutoPresentation {
    /// 选区高于这个值（逻辑点）就算大区域
    public static let largeHeightPt: CGFloat = 400
    /// 选区面积超过屏幕的这个比例也算大区域
    public static let largeAreaFraction: CGFloat = 1.0 / 3.0
    /// 默认静默行数阈值（向后兼容常量）
    public static let reviewLineCount = OCRAutoOpenPolicy.defaultMaxSilentLines

    public static func isLarge(_ size: CGSize, screenSizePt: CGSize) -> Bool {
        if size.height > largeHeightPt { return true }
        let screenArea = screenSizePt.width * screenSizePt.height
        return screenArea > 0 && size.width * size.height > screenArea * largeAreaFraction
    }

    /// 识别结果需要对照原图核对：命中表格、行数超限或字数超限（均为 0 时仅看启用项）
    public static func needsReview(text: String, hasTable: Bool, policy: OCRAutoOpenPolicy = .defaultPolicy) -> Bool {
        if policy.openOnTable && hasTable { return true }
        if policy.maxSilentLines > 0 {
            let nonEmptyLines = text.splitLines().filter { !$0.allSatisfy(\.isWhitespace) }.count
            if nonEmptyLines > policy.maxSilentLines { return true }
        }
        if policy.maxSilentChars > 0 {
            let charCount = text.filter { !$0.isWhitespace }.count
            if charCount > policy.maxSilentChars { return true }
        }
        return false
    }
}

package enum PeeklyIdentity {
    package static let bundleID = "com.bryanhoo.Peekly"
    package static let legacyID = "top.xy.msnip"

    /// 只迁移用户主动选择的偏好。权限凭据和更新缓存绑定旧应用身份，不能带到新版。
    package static func migratePreferences(_ defaults: UserDefaults, from legacy: String, to current: String) {
        var domain = defaults.persistentDomain(forName: current) ?? [:]
        let marker = "Peekly.migratedMSnipPreferences"
        guard domain[marker] == nil else { return }
        let old = defaults.persistentDomain(forName: legacy) ?? [:]
        for (key, value) in old where domain[key] == nil {
            if key == "AppleLanguages" || key == "msnip.dismissedDefaultHotKeyHints" ||
                key.hasPrefix("MSnip.SettingsWindow.") || key.hasPrefix("MSnip.ResultWindow.") {
                domain[key] = value
            }
        }
        domain[marker] = true
        defaults.setPersistentDomain(domain, forName: current)
    }
}

/// 命令行参数与 `peekly://` URL Scheme 统一启动动作（适配 Raycast / Alfred / Apple Shortcuts / 终端联动）
public enum MSnipLaunchCommand: String, CaseIterable, Codable, Sendable {
    case capture
    case fullscreen
    case delay
    case pin
    case ocr
    case silentOCR
    case translate
    case textTranslate
    case translateReplace
    case long
    case record
    case latex
    case shelf
    case settings
    case tray

    public static let ipcNotificationName = PeeklyIdentity.bundleID + ".remoteCommand"

    /// 解析命令行参数（支持 `--enter=ocr` / `--ocr` / `--capture` / `--shelf` 等常见写法）
    public static func parse(arguments: [String]) -> MSnipLaunchCommand? {
        for raw in arguments.dropFirst() {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if trimmed.lowercased().hasPrefix("--enter=") {
                let val = String(trimmed.dropFirst("--enter=".count))
                if let cmd = matchToken(val) { return cmd }
            } else if trimmed.hasPrefix("--") {
                let val = String(trimmed.dropFirst(2))
                if let cmd = matchToken(val) { return cmd }
            } else if let url = URL(string: trimmed) {
                if let cmd = parse(url: url) { return cmd }
            }
        }
        return nil
    }

    /// 解析 `peekly://<action>` URL Scheme（如 `peekly://ocr`、`peekly://silent-ocr`、`peekly://shelf`）
    public static func parse(url: URL) -> MSnipLaunchCommand? {
        // 继续接受旧版快捷指令里保存的链接。
        guard let scheme = url.scheme?.lowercased(), scheme == "peekly" || scheme == "msnip" else { return nil }
        let host = (url.host ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !host.isEmpty, let cmd = matchToken(host) { return cmd }
        let pathToken = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !pathToken.isEmpty, let cmd = matchToken(pathToken) { return cmd }
        return nil
    }

    private static func matchToken(_ raw: String) -> MSnipLaunchCommand? {
        let key = raw.lowercased().replacingOccurrences(of: "_", with: "-")
        switch key {
        case "capture", "snip", "shot", "area":           return .capture
        case "fullscreen", "full", "screen":              return .fullscreen
        case "delay", "delayed", "timer":                 return .delay
        case "pin":                                       return .pin
        case "ocr", "text":                               return .ocr
        case "silent-ocr", "silentocr", "ocr-copy":       return .silentOCR
        case "translate", "trans":                        return .translate
        case "text-translate", "lookup", "select-trans":          return .textTranslate
        case "translate-replace", "replace", "replace-trans":     return .translateReplace
        case "long", "longshot", "scroll":                return .long
        case "record", "video", "gif", "mp4":             return .record
        case "latex", "formula", "math":                  return .latex
        case "shelf", "rack", "tray-shelf", "hanger":     return .shelf
        case "settings", "prefs", "preferences":          return .settings
        case "tray", "idle":                              return .tray
        default:                                          return nil
        }
    }

    /// 外部渠道（`peekly://` URL Scheme、命令行参数、分布式通知 IPC）无法校验调用方身份，任何本地进程都能借此驱动
    /// MSnip 已获授权的「屏幕录制」权限。凡会在无用户交互下直接产出屏幕像素的命令，一律降级为需用户在覆盖层中亲手确认的
    /// 交互式截图，杜绝无权限进程借道静默截屏、再从剪贴板或历史缓存中读走画面。
    public var resolvedForExternalTrigger: MSnipLaunchCommand {
        switch self {
        case .fullscreen: return .capture
        default:          return self
        }
    }
}

/// 冷启动来源：用户手动打开（访达、启动台、程序坞、Spotlight、`open`）、登录时自动启动，或无启动事件的后台拉起（LaunchAgent 另带 `--tray`）
public enum MSnipLaunchOrigin: String, Equatable, Sendable {
    case manual
    case loginItem
    case background

    /// 隐藏了菜单栏图标时，手动冷启动且不带其他命令要直接打开设置，否则用户看不到任何界面；登录自启与后台拉起保持安静
    public static func shouldOpenSettingsOnLaunch(origin: MSnipLaunchOrigin, menuBarIconVisible: Bool, launchCommand: MSnipLaunchCommand?) -> Bool {
        !menuBarIconVisible && origin == .manual && launchCommand == nil
    }
}

/// 顶部暂存架（MSnip Shelf）自定义挂架条目类型（图片截图直接共享 `CaptureHistoryRing`，零重复落盘）
public enum ShelfCustomItemKind: String, Codable, Equatable, Sendable {
    case file
    case text
}

/// 顶部暂存架用户主动拖入或挂起的非截图条目（文件引用 / 文本便签片段）
public struct ShelfCustomItem: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let kind: ShelfCustomItemKind
    public let createdAt: Date
    public let title: String
    public let filePath: String?
    public let textContent: String?

    public init(
        id: UUID = UUID(),
        kind: ShelfCustomItemKind,
        createdAt: Date = Date(),
        title: String,
        filePath: String? = nil,
        textContent: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
        self.title = title
        self.filePath = filePath
        self.textContent = textContent
    }

    public var isValidOnDisk: Bool {
        switch kind {
        case .text:
            return !(textContent ?? "").isEmpty
        case .file:
            guard let p = filePath, !p.isEmpty else { return false }
            return FileManager.default.fileExists(atPath: p)
        }
    }
}

/// 顶部晾衣架（暂存架）显示方式：对齐轻雪晾衣架 3 种直觉模式（兼容旧配置 `"smartDragAndOption"` 自动迁移至悬停展开）
public enum TopShelfTriggerMode: String, CaseIterable, Codable, Sendable {
    case topEdgeHover = "topEdgeHover"
    case manualOnly   = "manualOnly"
    case alwaysShown  = "alwaysShown"

    public var title: String {
        switch self {
        case .topEdgeHover: return L("悬停展开")
        case .manualOnly:   return L("快捷键切换")
        case .alwaysShown:  return L("常驻显示")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        if raw == "smartDragAndOption" {
            self = .topEdgeHover
        } else if let mode = TopShelfTriggerMode(rawValue: raw) {
            self = mode
        } else {
            self = .topEdgeHover
        }
    }
}

/// 顶部暂存架悬停热区策略（兼容 MacBook 刘海屏与各类灵动岛 App）
public enum TopShelfTriggerZone: String, CaseIterable, Codable, Sendable {
    /// 自动识别顶边中央是否有第三方灵动岛悬浮窗：有则切换左右双翼避让，否则沿用顶边中央
    case auto       = "auto"
    /// 始终使用顶边中央热区
    case center     = "center"
    /// 始终避开刘海/灵动岛区域，仅在顶边左右双翼触发
    case avoidNotch = "avoidNotch"

    public var title: String {
        switch self {
        case .auto:       return L("自动避让")
        case .center:     return L("顶边中央")
        case .avoidNotch: return L("避开灵动岛")
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = TopShelfTriggerZone(rawValue: raw) ?? .auto
    }
}

/// 显示器与物理刘海几何摘要（AppKit 左下角原点坐标系），供纯函数计算顶边热区与灵动岛避让
public struct ShelfScreenMetrics: Equatable, Sendable {
    public let frame: CGRect
    public let visibleFrame: CGRect
    /// 物理刘海横向区间 `[minX, maxX]`（由 `NSScreen.auxiliaryTopLeftArea` / `auxiliaryTopRightArea` 推得；无刘海屏为 `nil`）
    public let hardwareNotchSpanX: ClosedRange<CGFloat>?

    public init(frame: CGRect, visibleFrame: CGRect, hardwareNotchSpanX: ClosedRange<CGFloat>? = nil) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.hardwareNotchSpanX = hardwareNotchSpanX
    }
}

/// 外部可见悬浮窗几何摘要（AppKit 左下角原点坐标系），用于识别顶边中央第三方灵动岛应用
public struct ShelfExternalWindow: Equatable, Sendable {
    public let frame: CGRect
    public let layer: Int
    public let ownerName: String
    public let bundleIdentifier: String?
    public let alpha: Double

    public init(
        frame: CGRect,
        layer: Int,
        ownerName: String,
        bundleIdentifier: String? = nil,
        alpha: Double = 1.0
    ) {
        self.frame = frame
        self.layer = layer
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.alpha = alpha
    }
}

/// 第三方灵动岛悬浮窗纯几何探测器（零白名单硬编码，仅按顶边居中浮层特征判定，排除系统原生组件）
public enum ShelfDynamicIslandDetector {
    private static let ignoredOwners: Set<String> = [
        "window server", "windowserver", "systemuiserver",
        "control center", "controlcenter", "dock",
        "notification center", "notificationcenter",
        "spotlight", "textinputmenuagent", "textinputswitcher",
        "loginwindow", "finder", "peekly", "msnip"
    ]

    private static func isIgnoredWindow(_ w: ShelfExternalWindow) -> Bool {
        if let bid = w.bundleIdentifier?.trimmingCharacters(in: .whitespaces).lowercased(), !bid.isEmpty {
            if bid.hasPrefix("com.apple.") || bid == PeeklyIdentity.legacyID || bid == PeeklyIdentity.bundleID.lowercased() { return true }
        }
        return ignoredOwners.contains(w.ownerName.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// 在目标屏幕上探测是否存在停靠于物理顶边中央的第三方灵动岛悬浮窗，并返回其有效横向区间
    public static func detectedIslandSpanX(
        on metrics: ShelfScreenMetrics,
        in windows: [ShelfExternalWindow]
    ) -> ClosedRange<CGFloat>? {
        let scr = metrics.frame
        guard scr.width >= 400, scr.height >= 300 else { return nil }
        let centerTol = max(90.0, scr.width * 0.08)
        let maxWinW = min(980.0, scr.width * 0.72)
        let maxWinH = scr.height * 0.65
        let clampedBoxW = min(340.0, scr.width * 0.26)

        var unionLow: CGFloat?
        var unionHigh: CGFloat?
        for w in windows {
            guard w.alpha > 0.01, w.layer >= 3, !isIgnoredWindow(w) else { continue }
            let f = w.frame
            guard f.width >= 110.0, f.width <= maxWinW, f.height >= 22.0, f.height <= maxWinH else { continue }
            guard f.midX >= scr.minX, f.midX <= scr.maxX else { continue }
            guard f.maxY >= scr.maxY - 14.0, f.maxY <= scr.maxY + 12.0 else { continue }
            guard abs(f.midX - scr.midX) <= centerTol else { continue }

            // 部分 SwiftUI 灵动岛在收起态也会保留较宽的透明动画容器窗（如 640×220），
            // 此处仍判定为存在灵动岛，但把横向占宽约束在岛体常见宽度内，避免吞掉左右触发翼。
            let low: CGFloat
            let high: CGFloat
            if f.width <= 380.0 {
                low = f.minX
                high = f.maxX
            } else {
                let half = clampedBoxW * 0.5
                low = f.midX - half
                high = f.midX + half
            }
            unionLow = unionLow.map { min($0, low) } ?? low
            unionHigh = unionHigh.map { max($0, high) } ?? high
        }
        guard let lo = unionLow, let hi = unionHigh, hi > lo else { return nil }
        return lo...hi
    }

    /// 结合用户热区偏好与实时探测结果，决定某块屏幕是否启用灵动岛双翼避让
    public static func resolveAvoidance(
        zone: TopShelfTriggerZone,
        on metrics: ShelfScreenMetrics,
        externalWindows: [ShelfExternalWindow]
    ) -> (avoidNotch: Bool, observedIslandSpanX: ClosedRange<CGFloat>?) {
        switch zone {
        case .center:
            return (false, nil)
        case .avoidNotch:
            return (true, detectedIslandSpanX(on: metrics, in: externalWindows))
        case .auto:
            if let span = detectedIslandSpanX(on: metrics, in: externalWindows) {
                return (true, span)
            }
            return (false, nil)
        }
    }
}

/// 速览预览卡触发来源分类
public enum QuickAccessTriggerKind: Sendable {
    /// 磁盘保存落盘文件或录屏输出（含复制/保存）
    case fileOrRecording
    /// 无选框一键盲抓（一键全屏、重截上次选区、纯净独立窗口）
    case blindCapture
    /// 用户亲手框选后的纯复制（区域截图复制、长截图复制）
    case interactiveCopy
}

/// 右下角悬浮速览卡触发模式（兼容旧布尔键 `showQuickAccessOverlay` 自动迁移）
public enum QuickAccessDisplayMode: String, CaseIterable, Codable, Sendable {
    case off            = "off"
    case saveAndCapture = "saveAndCapture"
    case all            = "all"

    public var title: String {
        switch self {
        case .off:            return L("关闭")
        case .saveAndCapture: return L("保存与录屏")
        case .all:            return L("全部截图")
        }
    }

    public func shouldShow(for kind: QuickAccessTriggerKind) -> Bool {
        switch self {
        case .off:            return false
        case .saveAndCapture: return kind != .interactiveCopy
        case .all:            return true
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = QuickAccessDisplayMode(rawValue: raw) ?? .saveAndCapture
    }
}

/// 顶部暂存架边缘命中与防误收安全区纯几何计算（AppKit 左下角原点坐标系，严格兼容 `pt.y == screenFrame.maxY` 顶边贴边）
public enum ShelfTriggerGeometry {
    /// 含闭区间边界校验判断光标是否落入目标屏幕（避免 `CGRect.contains` 在 `pt.y == maxY` 顶边处返回 false）
    public static func containsInclusive(_ rect: CGRect, point: CGPoint) -> Bool {
        point.x >= rect.minX - 1.0 && point.x <= rect.maxX + 1.0
            && point.y >= rect.minY - 1.0 && point.y <= rect.maxY + 2.0
    }

    /// 计算屏幕物理最顶边中央 2pt 透明悬停感应条矩形（与 `hitsTopCenterTrigger` 水平热区严格一致）
    public static func topCenterSensorRect(for screenFrame: CGRect, thickness: CGFloat = 2.0) -> CGRect {
        let halfBand = max(240.0, screenFrame.width * 0.22)
        let w = min(screenFrame.width, round(halfBand * 2.0))
        let h = max(1.0, thickness)
        return CGRect(
            x: round(screenFrame.midX - w * 0.5),
            y: screenFrame.maxY - h,
            width: w,
            height: h
        )
    }

    /// 判断光标是否严格贴紧屏幕物理最顶边中央触发热区（仅当光标真正推到顶边 `≤ 1.5pt` 时才触发，差一点不到顶绝不误弹）
    public static func hitsTopCenterTrigger(point: CGPoint, screenFrame: CGRect, isDragging: Bool) -> Bool {
        guard containsInclusive(screenFrame, point: point) else { return false }
        let topDist = screenFrame.maxY - point.y
        let topThreshold: CGFloat = isDragging ? 2.0 : 1.5
        let halfBand = max(240.0, screenFrame.width * 0.22)
        return topDist <= topThreshold && abs(point.x - screenFrame.midX) <= halfBand
    }

    /// 展开后点击屏幕最顶栏（自动适配刘海屏菜单栏高度，最小 30pt）可立即收起晾衣架并在离开顶边前抑制重弹
    public static func hitsTopBarDismissBand(point: CGPoint, screenFrame: CGRect, menuBarHeight: CGFloat = 30.0) -> Bool {
        guard containsInclusive(screenFrame, point: point) else { return false }
        return (screenFrame.maxY - point.y) <= max(30.0, menuBarHeight)
    }

    /// 计算悬链晾衣绳在水平坐标 `x` 处的下垂 Y 坐标（flipped 左上角原点二次贝塞尔弧线，供夹子精准卡在线上）
    public static func ropeY(
        atX x: CGFloat,
        startX: CGFloat,
        endX: CGFloat,
        baseY: CGFloat,
        sag: CGFloat
    ) -> CGFloat {
        let span = max(1.0, endX - startX)
        let t = min(1.0, max(0.0, (x - startX) / span))
        return baseY + 4.0 * sag * t * (1.0 - t)
    }

    /// 计算实用紧凑型顶部暂存条的自适应宽度：少量条目自动收窄不空旷，多条目铺满至多 `maxWidth` 同屏展示更多卡片
    public static func dockPanelWidth(
        itemCount: Int,
        cardWidth: CGFloat = 106,
        cardGap: CGFloat = 7,
        railWidth: CGFloat = 104,
        maxWidth: CGFloat
    ) -> CGFloat {
        let cap = max(360.0, maxWidth)
        guard itemCount > 0 else { return min(cap, 440.0) }
        let cardsW = CGFloat(itemCount) * cardWidth + CGFloat(max(0, itemCount - 1)) * cardGap
        let desired = 16.0 + cardsW + railWidth
        return min(cap, max(360.0, desired))
    }

    /// 计算展开后的安全保持区：向上完整贯通至物理屏幕顶边 `screenFrame.maxY + 4`，避免光标刚触发即被菜单栏间隙误判离开
    public static func safeKeepRect(panelFrame: CGRect, screenFrame: CGRect) -> CGRect {
        let minX = panelFrame.minX - 24.0
        let maxX = panelFrame.maxX + 24.0
        let minY = panelFrame.minY - 24.0
        let maxY = max(panelFrame.maxY + 24.0, screenFrame.maxY + 4.0)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 计算灵动岛 / 刘海中央禁区横向范围 `[minX, maxX]`（刘海屏按物理刘海外扩缓冲，外接屏按居中虚拟岛预留）
    public static func islandExclusionSpanX(
        for metrics: ShelfScreenMetrics,
        observedIslandSpanX: ClosedRange<CGFloat>? = nil
    ) -> ClosedRange<CGFloat> {
        let scr = metrics.frame
        let maxSpan = max(200.0, scr.width * 0.42)
        var lo: CGFloat
        var hi: CGFloat
        if let hw = metrics.hardwareNotchSpanX {
            let pad: CGFloat = 58.0
            lo = hw.lowerBound - pad
            hi = hw.upperBound + pad
        } else {
            let virtualW = min(320.0, max(220.0, scr.width * 0.22))
            lo = scr.midX - virtualW * 0.5
            hi = scr.midX + virtualW * 0.5
        }
        if let obs = observedIslandSpanX {
            lo = min(lo, obs.lowerBound - 18.0)
            hi = max(hi, obs.upperBound + 18.0)
        }
        if hi - lo > maxSpan {
            let mid = (lo + hi) * 0.5
            lo = mid - maxSpan * 0.5
            hi = mid + maxSpan * 0.5
        }
        lo = max(scr.minX, round(lo))
        hi = min(scr.maxX, round(hi))
        return lo...max(lo + 1.0, hi)
    }

    /// 计算屏幕顶边 2pt 感应条矩形数组：关闭避让返回中央 1 条；开启灵动岛避让返回刘海/岛区左右 2 条翼区感应条
    public static func sensorRects(
        for metrics: ShelfScreenMetrics,
        avoidNotch: Bool,
        observedIslandSpanX: ClosedRange<CGFloat>? = nil,
        thickness: CGFloat = 2.0
    ) -> [CGRect] {
        guard avoidNotch else {
            return [topCenterSensorRect(for: metrics.frame, thickness: thickness)]
        }
        let scr = metrics.frame
        let h = max(1.0, thickness)
        let dead = islandExclusionSpanX(for: metrics, observedIslandSpanX: observedIslandSpanX)
        let leftSafeStart = scr.minX + min(150.0, scr.width * 0.12)
        let rightSafeEnd = scr.maxX - min(220.0, scr.width * 0.17)
        let wingW = max(180.0, min(320.0, scr.width * 0.18))

        var rects: [CGRect] = []
        let leftX0 = round(max(leftSafeStart, dead.lowerBound - wingW))
        let leftX1 = round(dead.lowerBound)
        if leftX1 - leftX0 >= 36.0 {
            rects.append(CGRect(x: leftX0, y: scr.maxY - h, width: leftX1 - leftX0, height: h))
        }
        let rightX0 = round(dead.upperBound)
        let rightX1 = round(min(rightSafeEnd, dead.upperBound + wingW))
        if rightX1 - rightX0 >= 36.0 {
            rects.append(CGRect(x: rightX0, y: scr.maxY - h, width: rightX1 - rightX0, height: h))
        }
        return rects.isEmpty ? [topCenterSensorRect(for: scr, thickness: thickness)] : rects
    }

    /// 判断光标是否命中当前屏幕的有效顶边触发热区（同步适配中央单条与灵动岛左右双翼）
    public static func hitsTrigger(
        point: CGPoint,
        metrics: ShelfScreenMetrics,
        avoidNotch: Bool,
        observedIslandSpanX: ClosedRange<CGFloat>? = nil,
        isDragging: Bool
    ) -> Bool {
        guard avoidNotch else {
            return hitsTopCenterTrigger(point: point, screenFrame: metrics.frame, isDragging: isDragging)
        }
        guard containsInclusive(metrics.frame, point: point) else { return false }
        let topDist = metrics.frame.maxY - point.y
        let topThreshold: CGFloat = isDragging ? 2.0 : 1.5
        guard topDist <= topThreshold else { return false }
        let rects = sensorRects(for: metrics, avoidNotch: true, observedIslandSpanX: observedIslandSpanX)
        return rects.contains { point.x >= $0.minX - 1.0 && point.x <= $0.maxX + 1.0 }
    }

    /// 展开后判断光标是否仍处于安全保持区：开启避让时把顶栏中央灵动岛区间镂空，光标上移进入刘海/灵动岛立刻判定离开并收起
    public static func isPointInSafeKeep(
        _ point: CGPoint,
        panelFrame: CGRect,
        metrics: ShelfScreenMetrics,
        avoidNotch: Bool,
        observedIslandSpanX: ClosedRange<CGFloat>? = nil
    ) -> Bool {
        let base = safeKeepRect(panelFrame: panelFrame, screenFrame: metrics.frame)
        guard containsInclusive(base, point: point) else { return false }
        guard avoidNotch else { return true }
        if point.y > panelFrame.maxY + 6.0 {
            let dead = islandExclusionSpanX(for: metrics, observedIslandSpanX: observedIslandSpanX)
            if point.x > dead.lowerBound + 2.0 && point.x < dead.upperBound - 2.0 {
                return false
            }
        }
        return true
    }

    /// 计算暂存架水平展开原点 X：双翼触发且暂存条较窄时向触发侧就近对齐并钳制在屏幕安全边距内，否则居中展开
    public static func panelOriginX(
        panelWidth: CGFloat,
        metrics: ShelfScreenMetrics,
        triggerAnchorX: CGFloat?,
        avoidNotch: Bool
    ) -> CGFloat {
        let scr = metrics.frame
        let minX = scr.minX + 20.0
        let maxX = max(minX, scr.maxX - panelWidth - 20.0)
        guard avoidNotch, let anchorX = triggerAnchorX else {
            return round(min(max(minX, scr.midX - panelWidth * 0.5), maxX))
        }
        let desired = anchorX - panelWidth * 0.5
        return round(min(max(minX, desired), maxX))
    }

    /// 将普通鼠标上下滚轮或触控板双指滚动统一换算为横向滚动条目标偏移量 `X`
    public static func nextHorizontalScrollX(
        currentX: CGFloat,
        maxX: CGFloat,
        deltaX: CGFloat,
        deltaY: CGFloat,
        hasPreciseDeltas: Bool
    ) -> CGFloat {
        guard maxX > 0 else { return 0 }
        let rawStep: CGFloat
        if abs(deltaX) > abs(deltaY) {
            rawStep = -deltaX * (hasPreciseDeltas ? 1.0 : 18.0)
        } else {
            rawStep = -deltaY * (hasPreciseDeltas ? 1.0 : 22.0)
        }
        return min(max(0, currentX + rawStep), maxX)
    }
}

/// 划词 / 文本翻译浮窗的弹出位置模式（跟随鼠标，或默认屏幕中央并记忆拖动位置）
public enum TextTranslateWindowPlacement: String, CaseIterable, Codable, Sendable {
    case followCursor = "followCursor"
    case fixed        = "fixed"

    public var title: String {
        switch self {
        case .followCursor: return L("跟随鼠标")
        case .fixed:        return L("固定位置")
        }
    }
}
