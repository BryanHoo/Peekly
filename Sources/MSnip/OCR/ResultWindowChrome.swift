import AppKit
import Foundation
import MSnipCore

/// 文本翻译、双栏识字、公式、最近截图和编辑器共用的结果窗口配色。
enum ResultTheme {
    private static let palette: [NSColor] = {
        let pairs: [(NSColor, UInt32)] = [
            (MSnipUITheme.rgba(0xF1F4F8FF), 0x171C25FF), // 0 canvasBg
            (MSnipUITheme.rgba(0xF2F5F9FF), 0x1C222DFF), // 1 well
            (MSnipUITheme.subtleFill,       0x232832FF), // 2 subtleFill
            (MSnipUITheme.rgba(0x1469DAFF), 0x65AEFFFF), // 3 selectedInk
            (MSnipUITheme.activeSoftFill,   0x247AFA38), // 4 activeSoftFill
            (MSnipUITheme.borderHairline,   0xFFFFFF17), // 5 borderHairline
            (MSnipUITheme.inkPrimary,       0xEEF2F8FF), // 6 inkPrimary
            (MSnipUITheme.inkSecondary,     0xA6B1C3FF), // 7 inkSecondary
            (MSnipUITheme.rgba(0x657287FF), 0x92A0B5FF), // 8 inkMuted
            (MSnipUITheme.accent,           0x4A9CFFFF), // 9 accent
            (MSnipUITheme.rgba(0x168D64FF), 0x59CBA1FF)  // 10 success
        ]
        return pairs.map { light, hex in
            let dark = MSnipUITheme.rgba(hex)
            return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
        }
    }()

    static var canvasBg: NSColor { palette[0] }
    static var well: NSColor { palette[1] }
    static var subtleFill: NSColor { palette[2] }
    static var selectedInk: NSColor { palette[3] }
    static var activeSoftFill: NSColor { palette[4] }
    static var borderHairline: NSColor { palette[5] }
    static var inkPrimary: NSColor { palette[6] }
    static var inkSecondary: NSColor { palette[7] }
    static var inkMuted: NSColor { palette[8] }
    static var accent: NSColor { palette[9] }
    static var success: NSColor { palette[10] }
    static var cardSolid: NSColor { MSnipUITheme.cardSolid }
    static var borderStrong: NSColor { MSnipUITheme.borderStrong }
    static var text: NSColor { MSnipUITheme.resultText }

    static func cgColor(_ color: NSColor, dark: Bool) -> CGColor {
        let app = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        var resolved: CGColor = color.cgColor
        app.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        return resolved
    }
}

/// OCR 与 LaTeX 双栏对照窗口的持久化外观配置（默认顶层悬浮高于贴图，可一键切换常规层级与深浅外观，并记忆窗口位置与尺寸）
enum ResultWindowKind: String {
    case ocr
    case latex
    case textTranslate

    private var frameKey: String { "Peekly.ResultWindow.frame.\(rawValue)" }
    private var fixedFrameKey: String { "Peekly.ResultWindow.fixedFrame.\(rawValue)" }
    private var pinKey: String {
        self == .ocr
            ? "Peekly.ResultWindow.alwaysOnTop.v3.\(rawValue)"
            : "Peekly.ResultWindow.alwaysOnTop.v2.\(rawValue)"
    }

    var isAlwaysOnTop: Bool {
        get {
            guard UserDefaults.standard.object(forKey: pinKey) != nil else { return self == .latex }
            return UserDefaults.standard.bool(forKey: pinKey)
        }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: pinKey) }
    }

    /// 记忆纯文本翻译浮窗的宽和高（未固定时每次跟光标弹出，但保留用户习惯尺寸）
    var savedSize: NSSize? {
        guard let raw = UserDefaults.standard.string(forKey: frameKey) else { return nil }
        let r = NSRectFromString(raw)
        guard r.width >= 360, r.height >= 260 else { return nil }
        return r.size
    }

    @MainActor
    func resolveInitialFrame(defaultSize: NSSize, minSize: NSSize, on screen: NSScreen) -> NSRect {
        let saved = UserDefaults.standard.string(forKey: frameKey).map(NSRectFromString)
        return WindowPlacementGeometry.resolveFrame(
            saved: saved,
            defaultSize: defaultSize,
            minSize: minSize,
            targetVisibleFrame: screen.visibleFrame
        )
    }

    /// 首次弹出按目标屏幕落位（同屏恢复记忆坐标，跨屏保留习惯尺寸并居中）；已打开但停在另一块屏幕时自动迁回当前焦点屏
    @MainActor
    func place(_ window: NSWindow, defaultSize: NSSize, on screen: NSScreen) {
        if !window.isVisible {
            let frame = resolveInitialFrame(defaultSize: defaultSize, minSize: window.minSize, on: screen)
            window.setFrame(frame, display: true)
        } else if let moved = WindowPlacementGeometry.repositionVisibleFrame(window.frame, onto: screen.visibleFrame) {
            window.setFrame(moved, display: true)
        }
    }

    func saveFrame(_ frame: NSRect) {
        guard frame.width >= 300, frame.height >= 200 else { return }
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: frameKey)
    }

    /// 独立存储「固定位置」模式下的记忆坐标与尺寸（不与跟随鼠标时的临时坐标互相污染）
    var savedFixedFrame: NSRect? {
        guard let raw = UserDefaults.standard.string(forKey: fixedFrameKey) else { return nil }
        let r = NSRectFromString(raw)
        guard r.width >= 300, r.height >= 200 else { return nil }
        return r
    }

    func saveFixedFrame(_ frame: NSRect) {
        guard frame.width >= 300, frame.height >= 200 else { return }
        UserDefaults.standard.set(NSStringFromRect(frame), forKey: fixedFrameKey)
    }
}

/// 结果窗口按内容排版。图标按钮保留原有点击范围，只调整相邻控件的空隙。
enum ResultControlSpacing {
    static let inset: CGFloat = 8
    static let iconTitle: CGFloat = 4.5
    static let shortcut: CGFloat = 7
    static let tools: CGFloat = 3
    static let actions: CGFloat = 5
}

/// 识字与公式窗口共用左右对照区。默认窗口和最小窗口都给原图留出 42%。
struct ResultPaneLayout {
    static let padding: CGFloat = 12
    static let top: CGFloat = 38
    static let bottom: CGFloat = 42
    static let cardGap: CGFloat = 8
    let left: CGRect
    let right: CGRect

    init(size: CGSize) {
        let width = size.width - 2 * Self.padding - 10
        let height = max(180, size.height - Self.top - Self.bottom)
        let imageWidth = round(width * 0.42)
        left = CGRect(x: Self.padding, y: Self.bottom, width: imageWidth, height: height)
        right = CGRect(x: left.maxX + 10, y: Self.bottom, width: width - imageWidth, height: height)
    }
}

/// OCR / LaTeX 对照窗口共用标题栏置顶按钮、深浅色外观切换、窗口层级控制与卡片工厂
enum ResultWindowChrome {
    private static let appearanceKey = "Peekly.ResultWindow.appearanceMode"

    @MainActor
    static var prefersDarkAppearance: Bool {
        get {
            if let raw = UserDefaults.standard.string(forKey: appearanceKey) {
                return raw == "dark"
            }
            return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        set {
            UserDefaults.standard.set(newValue ? "dark" : "light", forKey: appearanceKey)
        }
    }

    @MainActor
    static func applyAppearance(to window: NSWindow, dark: Bool) {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let glass = GeekTheme.usesGlassSurface
        window.isOpaque = !glass
        window.backgroundColor = glass ? .clear : ResultTheme.canvasBg
        if let root = window.contentView {
            MSnipGlassBackdropView.syncWindowBackdrop(in: root, active: glass)
            root.layer?.backgroundColor = glass ? nil : ResultTheme.cgColor(ResultTheme.canvasBg, dark: dark)
        }
    }

    /// 高于置顶贴图（.floating=3）与贴图操作/编辑条（.floating+1=4），低于系统模态弹窗（.modalPanel=8）与菜单栏（.mainMenu=24）
    private static let abovePinsLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)

    /// 置顶：始终浮在最上层。常规层级：MSnip 在前台时仍高于贴图（自己的贴图不该挡住刚打开的双栏），
    /// 切到别的 App 后回到普通层级，不压住其他 App。前后台切换由 `observeAppActivation` 重新套用
    @MainActor
    static func applyWindowLevel(to window: NSWindow, alwaysOnTop: Bool) {
        window.hidesOnDeactivate = false
        if alwaysOnTop {
            window.level = abovePinsLevel
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            window.level = NSApp.isActive ? abovePinsLevel : .normal
            window.collectionBehavior = [.moveToActiveSpace]
        }
    }

    /// 结果窗跟随应用切换层级，划词浮窗自行决定是否关闭。关窗时移除观察者。
    @MainActor
    static func observeAppActivation(of window: NSWindow, kind: ResultWindowKind? = nil,
                                     onChange: (@MainActor (Bool) -> Void)? = nil) -> [NSObjectProtocol] {
        [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window, window.isVisible else { return }
                    if let kind { applyWindowLevel(to: window, alwaysOnTop: kind.isAlwaysOnTop) }
                    onChange?(name == NSApplication.didBecomeActiveNotification)
                }
            }
        }
    }

    @MainActor
    static func syncPinButton(_ button: OCRPillButton, alwaysOnTop: Bool) {
        button.isToggledOn = alwaysOnTop
        button.symbolName = alwaysOnTop ? "pin.fill" : "pin"
        button.toolTip = alwaysOnTop
            ? L("当前已置顶浮于其他窗口上方（点击取消置顶）")
            : L("置顶此窗口（当前为常规层级：使用 Peekly 时仍在贴图上方，切到其他应用后不再浮在上面；点击恢复始终置顶）")
    }

    @MainActor
    static func syncThemeButton(_ button: OCRPillButton, dark: Bool) {
        button.symbolName = dark ? "sun.max" : "moon"
        button.toolTip = dark ? L("当前深色外观（点击切换为浅色瓷白外观）") : L("当前浅色外观（点击切换为深色极客外观）")
        button.needsDisplay = true
    }

    @MainActor
    static func makePinButton(kind: ResultWindowKind, windowProvider: @escaping () -> NSWindow?) -> OCRPillButton {
        let initial = kind.isAlwaysOnTop
        let btn = OCRPillButton(title: "", symbol: initial ? "pin.fill" : "pin")
        syncPinButton(btn, alwaysOnTop: initial)
        btn.onClick = { [weak btn] in
            let next = !kind.isAlwaysOnTop
            kind.isAlwaysOnTop = next
            if let btn { syncPinButton(btn, alwaysOnTop: next) }
            if let win = windowProvider() { applyWindowLevel(to: win, alwaysOnTop: next) }
        }
        return btn
    }

    @MainActor
    static func makeThemeButton(onToggle: @escaping (Bool) -> Void) -> OCRPillButton {
        let initial = prefersDarkAppearance
        let btn = OCRPillButton(title: "", symbol: initial ? "sun.max" : "moon")
        syncThemeButton(btn, dark: initial)
        btn.onClick = {
            AppAppearanceCoordinator.shared.toggleDarkLight()
        }
        return btn
    }

    @inline(never) static func makeLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: size, weight: weight)
        lbl.textColor = color
        return lbl
    }

    @MainActor @inline(never) static func styleCardLayer(_ view: NSView, dark: Bool, selected: Bool = false, radius: CGFloat = 10) {
        let fill = MSnipUITheme.rgba(selected ? (dark ? 0x222D40FF : 0xFAFCFFFF) : (dark ? 0x242A36FF : 0xFFFFFFFF))
        let edge = MSnipUITheme.rgba(selected ? (dark ? 0x4784D5FF : 0x70A8F3FF) : (dark ? 0xFFFFFF20 : 0x1523421A))
        let opacity: CGFloat
        switch GeekTheme._effectiveSurfaceStyle {
        case .classic: opacity = 1
        case .frosted: opacity = 0.84
        case .liquidGlass: opacity = 0.76
        }
        view.styleRoundedLayer(radius: radius, fill: fill.withAlphaComponent(opacity).cgColor, border: edge.cgColor,
                               borderWidth: selected ? 0.85 : 0.5)
        view.layer?.masksToBounds = true
    }

    /// 仅成功对勾着色，来源与耗时用次要文字色。请求中、失败等状态仍用各自的提示色。
    @MainActor @inline(never)
    static func setStatus(_ label: NSTextField, text: String, color: NSColor) {
        guard text.first == "✓" else {
            label.stringValue = text
            label.textColor = color
            return
        }
        let badge = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: label.font?.pointSize ?? 11, weight: .regular),
            .foregroundColor: ResultTheme.inkMuted
        ])
        badge.addAttribute(.foregroundColor, value: ResultTheme.success, range: NSRange(location: 0, length: 1))
        label.attributedStringValue = badge
    }

    @MainActor
    static func invalidateSubtree(_ view: NSView) {
        (view as? SurfaceRefreshable)?.refreshSurfaceAppearance()
        view.needsDisplay = true
        for sub in view.subviews { invalidateSubtree(sub) }
    }

    /// 将无标题栏（`fullSizeContentView`）窗口的原生交通灯垂直居中到自定义顶栏高度 `barHeight`
    @MainActor
    static func alignTrafficLights(in window: NSWindow?, barHeight: CGFloat, customX: [CGFloat]? = nil) {
        guard let window else { return }
        let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, kind) in kinds.enumerated() {
            guard let btn = window.standardWindowButton(kind), let sup = btn.superview else { continue }
            let cy = max(0, round(sup.bounds.height - barHeight * 0.5 - btn.frame.height * 0.5))
            let x = (customX?.indices.contains(i) == true) ? customX![i] : btn.frame.origin.x
            btn.setFrameOrigin(NSPoint(x: x, y: cy))
        }
    }

    /// 在非翻转（`isFlipped == false`）容器内将单行 `NSTextField` 按真实文字高度垂直居中到 `centerY`
    @MainActor
    @inline(never) static func placeCenteredNonFlipped(_ field: NSTextField, x: CGFloat, width: CGFloat, centerY: CGFloat) {
        let naturalH = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 600, height: 40)).height ?? 16)
        field.frame = NSRect(x: x, y: GeekTheme.snap(centerY - naturalH * 0.5), width: width, height: naturalH)
    }

    @MainActor @inline(never)
    static func addPill(
        _ title: String = "", symbol: String? = nil, primary: Bool = false,
        height: CGFloat = 20, fontSize: CGFloat = 12,
        tip: String? = nil, a11y: String? = nil, in parent: NSView,
        onClick: @escaping () -> Void
    ) -> OCRPillButton {
        let b = OCRPillButton(title: title, symbol: symbol, primary: primary, height: height, fontSize: fontSize)
        if let tip { b.toolTip = tip }
        if let a11y { b.setAccessibilityLabel(a11y) }
        b.onClick = onClick
        parent.addSubview(b)
        return b
    }
}
