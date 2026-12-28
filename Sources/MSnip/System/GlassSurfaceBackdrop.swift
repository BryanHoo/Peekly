import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 界面质感变化时无需切换深浅即可实时刷新的自绘容器协议
@MainActor
protocol SurfaceRefreshable: AnyObject {
    func refreshSurfaceAppearance()
}

/// 玻璃背板应用场景角色（决定模糊混合模式、原生液态风格、材质浓度与圆角描边）
enum MSnipGlassRole {
    /// 全尺寸窗口底衬（设置中心、划词翻译窗、结果窗、拼图工作室、权限引导窗）
    case window
    /// 文字密集型悬浮说明卡与提示气泡（macOS 26+ 用 `.regular` 保文字清晰，保留完整曲面高光折光边）
    case floatingReadable
    /// 独立悬浮胶囊、暂存架与浮条（顶部暂存架、轻提示 Toast、速览卡、录屏控制栏、长截图控制条、贴图悬浮条、划词浮标、倒计时环）
    case floatingPanel
    /// 截图冻结覆盖层内的悬浮工具栏（依所在窗口是否透明自动选择 `.withinWindow` 或 `.behindWindow`）
    case overlayBar
}

/// 统一苹果磨砂亚克力 / 液态玻璃原生背板组件：
/// - `.classic`：彻底隐藏并释放模糊子视图，零额外 GPU/内存开销；
/// - `.frosted`（哑光喷砂亚克力）：`NSVisualEffectView` + 柔和丝绒雾面 + 1px 物理像素细颗粒喷砂，零折光、高可读，macOS 14–27 全版本一致；
/// - `.liquidGlass`：macOS 26+ 使用原生玻璃与深浅底色，macOS 27+ 交互浮条启用 `effectIsInteractive`，旧系统回退为无颗粒镜面玻璃。
@MainActor
final class MSnipGlassBackdropView: NSView, SurfaceRefreshable {
    private static let windowBackdropID = NSUserInterfaceItemIdentifier("MSnip.WindowGlassBackdrop")

    /// 共享 1px Retina 细颗粒单色喷砂噪点图（仅 64 KB，零磁盘素材）
    static let acrylicNoiseImage: CGImage = {
        let size = 128
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        let alpha: UInt8 = 14
        let a16 = UInt16(alpha)
        for i in 0..<(size * size) {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            let v = UInt8(seed & 0xFF)
            let pv = UInt8((UInt16(v) * a16) / 255)
            let o = i * 4
            pixels[o] = pv
            pixels[o + 1] = pv
            pixels[o + 2] = pv
            pixels[o + 3] = alpha
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let data = Data(pixels)
        let provider = CGDataProvider(data: data as CFData)!
        return CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: size * 4, space: cs,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }()

    let role: MSnipGlassRole
    var cornerRadius: CGFloat {
        didSet {
            if abs(oldValue - cornerRadius) > 0.1 { syncStyle() }
        }
    }
    /// 为 true 时在 `.classic` 下仍保持基础 `NSVisualEffectView`（用于顶部暂存架等原本就带毛玻璃的面板）
    var keepClassicVibrancy: Bool = false
    /// macOS 27+ 原生液态玻璃是否启用悬停/点击动态光学反馈（默认仅交互型浮条/胶囊开启）
    var isInteractiveGlass: Bool {
        didSet {
            if oldValue != isInteractiveGlass { syncStyle() }
        }
    }

    private var effectView: NSVisualEffectView?
    private var nativeGlassHost: NSView?
    private var polishOverlay: GlassPolishOverlayView?
    private var renderedStyle: AppSurfaceStyle?
    private var renderedDark: Bool?
    private var renderedWithinWindow: Bool?
    private var renderedCornerRadius: CGFloat = -1
    private var renderedInteractive: Bool?

    init(
        frame: NSRect = .zero,
        role: MSnipGlassRole,
        cornerRadius: CGFloat = 0,
        keepClassicVibrancy: Bool = false,
        isInteractiveGlass: Bool? = nil
    ) {
        self.role = role
        self.cornerRadius = cornerRadius
        self.keepClassicVibrancy = keepClassicVibrancy
        self.isInteractiveGlass = isInteractiveGlass ?? (role == .overlayBar || role == .floatingPanel)
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        syncStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncStyle()
    }

    override func layout() {
        super.layout()
        effectView?.frame = bounds
        nativeGlassHost?.frame = bounds
        polishOverlay?.frame = bounds
    }

    func refreshSurfaceAppearance() {
        syncStyle()
    }

    func syncStyle() {
        let style = GeekTheme.effectiveSurfaceStyle
        let dark = resolvedDark()
        let withinWindow = resolvedWithinWindow()

        if style == .classic && !keepClassicVibrancy {
            if renderedStyle == .classic && isHidden && effectView == nil && nativeGlassHost == nil {
                return
            }
            layer?.cornerRadius = cornerRadius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = cornerRadius > 0
            teardownChildren()
            isHidden = true
            renderedStyle = .classic
            renderedDark = dark
            renderedWithinWindow = withinWindow
            renderedCornerRadius = cornerRadius
            renderedInteractive = isInteractiveGlass
            return
        }

        isHidden = false
        let useNativeLiquid = Self.usesNativeLiquidGlass(for: style)
        let needsRebuild = (renderedStyle != style)
            || (renderedWithinWindow != withinWindow)
            || (useNativeLiquid && nativeGlassHost == nil)
            || (!useNativeLiquid && effectView == nil)

        if !needsRebuild
            && renderedDark == dark
            && abs(renderedCornerRadius - cornerRadius) <= 0.1
            && renderedInteractive == isInteractiveGlass {
            return
        }

        // 原生 NSGlassEffectView 绝不能被外层 masksToBounds 裁切，否则四周曲面镜面高光环与外折射光晕会被一刀切平
        if useNativeLiquid {
            layer?.masksToBounds = false
            layer?.cornerRadius = 0
        } else {
            layer?.cornerRadius = cornerRadius
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = cornerRadius > 0
        }

        if needsRebuild {
            teardownChildren()
            if useNativeLiquid {
                installNativeLiquidGlass(dark: dark)
            } else {
                installVisualEffect(style: style, dark: dark, withinWindow: withinWindow)
            }
        } else {
            updateExistingChildren(style: style, dark: dark, withinWindow: withinWindow)
        }

        renderedStyle = style
        renderedDark = dark
        renderedWithinWindow = withinWindow
        renderedCornerRadius = cornerRadius
        renderedInteractive = isInteractiveGlass
    }

    private func resolvedDark() -> Bool {
        if window != nil {
            return effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return GeekTheme.isDark
    }

    private func resolvedWithinWindow() -> Bool {
        switch role {
        case .window, .floatingReadable, .floatingPanel:
            return false
        case .overlayBar:
            guard let win = window else { return true }
            return win.isOpaque
        }
    }

    static func usesNativeLiquidGlass(for style: AppSurfaceStyle? = nil) -> Bool {
        let resolved = style ?? GeekTheme.effectiveSurfaceStyle
        guard resolved == .liquidGlass else { return false }
        if #available(macOS 26.0, *) { return true }
        return false
    }

    private func teardownChildren() {
        effectView?.removeFromSuperview(); effectView = nil
        nativeGlassHost?.removeFromSuperview(); nativeGlassHost = nil
        polishOverlay?.removeFromSuperview(); polishOverlay = nil
    }

    private func insertAtBottom(_ view: NSView) {
        if let first = subviews.first {
            addSubview(view, positioned: .below, relativeTo: first)
        } else {
            addSubview(view)
        }
    }

    private func installNativeLiquidGlass(dark: Bool) {
        if #available(macOS 26.0, *) {
            let gv = NSGlassEffectView(frame: bounds)
            gv.autoresizingMask = [.width, .height]
            gv.wantsLayer = true
            configureNativeGlass(gv, dark: dark)
            insertAtBottom(gv)
            nativeGlassHost = gv
        }
    }

    @available(macOS 26.0, *)
    private func configureNativeGlass(_ gv: NSGlassEffectView, dark: Bool) {
        // 统一使用苹果官方工具栏/面板标准的 `.regular`：保留完整的曲面折光高光环与饱和色彩穿透，
        // 同时避免 `.clear` 在密集文字或暗色截图遮罩上透出底字导致图标与面板看不清
        gv.style = .regular
        gv.cornerRadius = (role == .window && cornerRadius <= 0) ? 16.0 : cornerRadius
        // 系统着色无法稳定提亮暗背景。在玻璃自身的圆角图层上衬底，保留边缘折光和深浅模式的文字对比度。
        gv.layer?.cornerRadius = gv.cornerRadius
        let light: UInt32 = role == .window ? 0xF4F7FCA8 : 0xF5F7FCC4
        gv.layer?.backgroundColor = MSnipUITheme.rgba(dark ? 0x0A0D14A8 : light).cgColor
        // 兼容 macOS 26 SDK 编译（CI 环境）与 macOS 27+ 运行时动态光学交互
        if #available(macOS 27.0, *), gv.responds(to: Selector(("setEffectIsInteractive:"))) {
            gv.setValue(isInteractiveGlass, forKey: "effectIsInteractive")
        }
    }

    private func installVisualEffect(style: AppSurfaceStyle, dark: Bool, withinWindow: Bool) {
        let ev = NSVisualEffectView(frame: bounds)
        ev.autoresizingMask = [.width, .height]
        ev.state = .active
        ev.blendingMode = withinWindow ? .withinWindow : .behindWindow
        ev.material = Self.material(for: role, style: style, dark: dark)
        ev.wantsLayer = true
        ev.layer?.cornerRadius = cornerRadius
        ev.layer?.cornerCurve = .continuous
        ev.layer?.masksToBounds = cornerRadius > 0
        insertAtBottom(ev)
        effectView = ev

        if style != .classic {
            let polish = GlassPolishOverlayView(frame: bounds, role: role, style: style, cornerRadius: cornerRadius, isDark: dark)
            polish.autoresizingMask = [.width, .height]
            addSubview(polish, positioned: .above, relativeTo: ev)
            polishOverlay = polish
        }
    }

    private func updateExistingChildren(style: AppSurfaceStyle, dark: Bool, withinWindow: Bool) {
        if let gv = nativeGlassHost {
            if #available(macOS 26.0, *), let glass = gv as? NSGlassEffectView {
                configureNativeGlass(glass, dark: dark)
            }
            return
        }
        if let ev = effectView {
            ev.blendingMode = withinWindow ? .withinWindow : .behindWindow
            ev.material = Self.material(for: role, style: style, dark: dark)
            ev.layer?.cornerRadius = cornerRadius
            ev.layer?.masksToBounds = cornerRadius > 0
        }
        if style == .classic {
            polishOverlay?.removeFromSuperview(); polishOverlay = nil
        } else if let polish = polishOverlay {
            polish.update(style: style, cornerRadius: cornerRadius, isDark: dark)
        } else if let ev = effectView {
            let polish = GlassPolishOverlayView(frame: bounds, role: role, style: style, cornerRadius: cornerRadius, isDark: dark)
            polish.autoresizingMask = [.width, .height]
            addSubview(polish, positioned: .above, relativeTo: ev)
            polishOverlay = polish
        }
    }

    private static func material(for role: MSnipGlassRole, style: AppSurfaceStyle, dark: Bool) -> NSVisualEffectView.Material {
        switch role {
        case .window:
            if style == .liquidGlass { return dark ? .fullScreenUI : .popover }
            return dark ? .hudWindow : .popover
        case .floatingReadable, .floatingPanel, .overlayBar:
            if style == .classic { return .popover }
            return dark ? .hudWindow : .popover
        }
    }

    // MARK: - Window & Bar Helpers

    /// 在窗口 `contentView` 最底层按需挂载或同步整窗玻璃背板（关闭窗口自动随视图树销毁，零循环引用）
    @discardableResult
    static func syncWindowBackdrop(in root: NSView, active: Bool) -> MSnipGlassBackdropView? {
        let existing = root.subviews.first { $0.identifier == windowBackdropID } as? MSnipGlassBackdropView
        guard active else {
            existing?.removeFromSuperview()
            return nil
        }
        if let existing {
            existing.frame = root.bounds
            existing.syncStyle()
            return existing
        }
        let bg = MSnipGlassBackdropView(frame: root.bounds, role: .window, cornerRadius: 0)
        bg.identifier = windowBackdropID
        bg.autoresizingMask = [.width, .height]
        if let first = root.subviews.first {
            root.addSubview(bg, positioned: .below, relativeTo: first)
        } else {
            root.addSubview(bg)
        }
        return bg
    }
}

/// 伴随悬浮工具条/控制栏的兄弟玻璃背板管理器：自动插在目标视图下方并同步坐标、阴影、入场动效与生命周期，不干扰自绘与事件命中
@MainActor
final class MSnipGlassCompanion {
    private static let companionRegistry = NSMapTable<NSView, NSView>.weakToWeakObjects()

    private let role: MSnipGlassRole
    private let cornerRadius: CGFloat
    private weak var shadowWrapper: NSView?
    private weak var backdrop: MSnipGlassBackdropView?
    private weak var lastHost: NSView?
    private var savedHostShadowOpacity: Float?

    init(role: MSnipGlassRole = .overlayBar, cornerRadius: CGFloat) {
        self.role = role
        self.cornerRadius = cornerRadius
    }

    static func companionView(for host: NSView) -> NSView? {
        companionRegistry.object(forKey: host)
    }

    /// 同步兄弟玻璃背板；返回 `true` 表示当前由玻璃背板承担底衬（调用方跳过不透明烤瓷填充）
    @discardableResult
    func sync(for host: NSView, insetRect: CGRect? = nil) -> Bool {
        guard GeekTheme.usesGlassSurface, let superview = host.superview, !host.isHidden else {
            detach()
            return false
        }
        // 玻璃模式下关闭宿主前景图层的阴影，避免透明画布给每个小图标投出毛刺影；改由伴随外框承接柔和投影
        if lastHost !== host { restoreHostShadow() }
        lastHost = host
        if savedHostShadowOpacity == nil, let layer = host.layer, layer.shadowOpacity > 0 {
            savedHostShadowOpacity = layer.shadowOpacity
            layer.shadowOpacity = 0
        }

        let targetFrame: NSRect
        if let inset = insetRect {
            targetFrame = superview.convert(inset, from: host)
        } else {
            targetFrame = host.frame
        }
        let wrap: NSView
        let bg: MSnipGlassBackdropView
        if let existingWrap = shadowWrapper, let existingBg = backdrop, existingWrap.superview === superview {
            wrap = existingWrap
            bg = existingBg
        } else {
            shadowWrapper?.removeFromSuperview()
            let createdWrap = GeekCustomDrawView(frame: targetFrame, flipped: false, passThrough: true)
            createdWrap.wantsLayer = true
            createdWrap.layer?.masksToBounds = false
            let createdBg = MSnipGlassBackdropView(frame: NSRect(origin: .zero, size: targetFrame.size), role: role, cornerRadius: cornerRadius)
            createdBg.autoresizingMask = [.width, .height]
            createdWrap.addSubview(createdBg)
            superview.addSubview(createdWrap, positioned: .below, relativeTo: host)
            shadowWrapper = createdWrap
            backdrop = createdBg
            wrap = createdWrap
            bg = createdBg
        }
        Self.companionRegistry.setObject(wrap, forKey: host)
        if wrap.frame != targetFrame { wrap.frame = targetFrame }
        if bg.frame != wrap.bounds { bg.frame = wrap.bounds }
        wrap.alphaValue = host.alphaValue
        bg.syncStyle()
        syncCompanionShadow(on: wrap, host: host)
        return true
    }

    func detach() {
        if let host = lastHost { Self.companionRegistry.removeObject(forKey: host) }
        restoreHostShadow()
        shadowWrapper?.removeFromSuperview()
        shadowWrapper = nil
        backdrop = nil
        lastHost = nil
    }

    private func restoreHostShadow() {
        if let host = lastHost, let prev = savedHostShadowOpacity {
            host.layer?.shadowOpacity = prev
        }
        savedHostShadowOpacity = nil
    }

    private func syncCompanionShadow(on wrap: NSView, host: NSView) {
        guard let layer = wrap.layer else { return }
        // 原生 NSGlassEffectView 自带纯净光学投影；再叠加 shadowPath 会在透明玻璃背后投出整块脏灰底板，必须关闭
        if MSnipGlassBackdropView.usesNativeLiquidGlass() {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
            return
        }
        // 仅在全屏不透明画布窗口（如 OverlayWindow）内由伴随层画圆角投影；独立浮窗由 panel.hasShadow 承接
        let drawLayerShadow = (host.window?.isOpaque ?? true)
        if drawLayerShadow {
            let dark = GeekTheme.isDark
            layer.shadowColor = MSnipUITheme.rgba(0x050A1AFF).cgColor
            layer.shadowOpacity = dark ? 0.34 : 0.18
            layer.shadowRadius = 8
            layer.shadowOffset = CGSize(width: 0, height: -2)
            layer.shadowPath = CGPath(roundedRect: wrap.bounds, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        } else {
            layer.shadowOpacity = 0
            layer.shadowPath = nil
        }
    }
}

/// 带外围投影留白的独立悬浮卡容器（供 ToastHUD / 速览卡在保持面板坐标系不变的前提下承载真毛玻璃背板与柔和投影）
@MainActor
final class MSnipGlassPanelHostView: NSView, SurfaceRefreshable {
    private let shadowHolder = NSView()
    private let backdrop: MSnipGlassBackdropView
    private let cardRectProvider: () -> CGRect
    private let radiusProvider: () -> CGFloat

    override var isFlipped: Bool { true }

    init(
        frame: NSRect,
        content: NSView,
        role: MSnipGlassRole = .floatingPanel,
        isInteractiveGlass: Bool? = nil,
        cardRectProvider: @escaping () -> CGRect,
        radiusProvider: @escaping () -> CGFloat
    ) {
        self.cardRectProvider = cardRectProvider
        self.radiusProvider = radiusProvider
        let r = cardRectProvider()
        let cr = radiusProvider()
        self.backdrop = MSnipGlassBackdropView(
            frame: NSRect(origin: .zero, size: r.size),
            role: role,
            cornerRadius: cr,
            isInteractiveGlass: isInteractiveGlass
        )
        super.init(frame: frame)
        shadowHolder.frame = r
        shadowHolder.wantsLayer = true
        shadowHolder.layer?.masksToBounds = false
        backdrop.autoresizingMask = [.width, .height]
        shadowHolder.addSubview(backdrop)
        addSubview(shadowHolder)
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        refreshSurfaceAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncCardGeometry()
    }

    override func layout() {
        super.layout()
        syncCardGeometry()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshSurfaceAppearance()
    }

    func refreshSurfaceAppearance() {
        let glass = GeekTheme.usesGlassSurface
        shadowHolder.isHidden = !glass
        guard glass else { return }
        syncCardGeometry()
        backdrop.syncStyle()
        // 原生 NSGlassEffectView 自带干净的光学投影与立体高光边，若叠加 CALayer shadowPath 会在高透玻璃背后出现灰脏底板
        if MSnipGlassBackdropView.usesNativeLiquidGlass() {
            shadowHolder.layer?.shadowOpacity = 0
            shadowHolder.layer?.shadowPath = nil
            return
        }
        let r = cardRectProvider()
        let hasOuterPad = (r.minX > 0.5 || r.minY > 0.5)
        if !hasOuterPad {
            shadowHolder.layer?.shadowOpacity = 0
            shadowHolder.layer?.shadowPath = nil
            return
        }
        let dark = (window != nil)
            ? (effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            : GeekTheme.isDark
        shadowHolder.layer?.shadowColor = MSnipUITheme.rgba(0x050A1AFF).cgColor
        shadowHolder.layer?.shadowOpacity = dark ? 0.44 : 0.20
        shadowHolder.layer?.shadowRadius = 16
        shadowHolder.layer?.shadowOffset = CGSize(width: 0, height: -6)
    }

    private func syncCardGeometry() {
        let r = cardRectProvider()
        let cr = radiusProvider()
        shadowHolder.frame = r
        backdrop.frame = NSRect(origin: .zero, size: r.size)
        backdrop.cornerRadius = cr
        if MSnipGlassBackdropView.usesNativeLiquidGlass() || !(r.minX > 0.5 || r.minY > 0.5) {
            shadowHolder.layer?.shadowPath = nil
        } else {
            shadowHolder.layer?.shadowPath = CGPath(roundedRect: NSRect(origin: .zero, size: r.size), cornerWidth: cr, cornerHeight: cr, transform: nil)
        }
    }
}

/// 截图遮罩内各浮条/弹出子面板共用基类：自动挂接兄弟玻璃背板并同步显隐、位姿与质感切换
@MainActor
class GlassOverlayBarView: NSView, SurfaceRefreshable {
    let glassCompanion: MSnipGlassCompanion

    init(frame frameRect: NSRect, cornerRadius: CGFloat) {
        self.glassCompanion = MSnipGlassCompanion(role: .overlayBar, cornerRadius: cornerRadius)
        super.init(frame: frameRect)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHidden: Bool {
        didSet { _ = glassCompanion.sync(for: self) }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { glassCompanion.detach() }
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil { glassCompanion.detach() } else { _ = glassCompanion.sync(for: self) }
    }
    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin); _ = glassCompanion.sync(for: self)
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize); _ = glassCompanion.sync(for: self)
    }
    func refreshSurfaceAppearance() {
        _ = glassCompanion.sync(for: self)
        needsDisplay = true
    }
}

/// 磨砂亚克力 / 液态回退表面的半透润色、1px Retina 微颗粒噪点与双层光学描边层
private final class GlassPolishOverlayView: NSView {
    private let role: MSnipGlassRole
    private var style: AppSurfaceStyle
    private var cornerRadius: CGFloat
    private var isDark: Bool

    init(frame: NSRect, role: MSnipGlassRole, style: AppSurfaceStyle, cornerRadius: CGFloat, isDark: Bool) {
        self.role = role
        self.style = style
        self.cornerRadius = cornerRadius
        self.isDark = isDark
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func update(style: AppSurfaceStyle, cornerRadius: CGFloat, isDark: Bool) {
        if self.style != style || abs(self.cornerRadius - cornerRadius) > 0.1 || self.isDark != isDark {
            self.style = style
            self.cornerRadius = cornerRadius
            self.isDark = isDark
            needsDisplay = true
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if style == .frosted { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 2, bounds.height > 2 else { return }
        let r = cornerRadius > 0 ? bounds.insetBy(dx: 0.5, dy: 0.5) : bounds
        let cr = cornerRadius > 0 ? min(cornerRadius, min(r.width, r.height) * 0.5) : 0
        let path = cr > 0 ? CGPath(roundedRect: r, cornerWidth: cr, cornerHeight: cr, transform: nil) : CGPath(rect: r, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        switch style {
        case .classic:
            break
        case .frosted:
            // 哑光丝绒喷砂亚克力：柔和均匀雾面 + 细腻颗粒，无折射耀光，与液态玻璃形成鲜明材质反差
            let wash = MSnipUITheme.rgba(role == .window
                ? (isDark ? 0x12161D47 : 0xFAFBFD57)
                : (isDark ? 0x15182042 : 0xFBFCFE52))
            ctx.setFillColor(wash.cgColor)
            ctx.fill(r)

            // 1px 物理像素喷砂微颗粒（按当前窗口 backingScaleFactor 自适应，兼容 1× 外接屏与 2× Retina 屏）
            let backingScale = max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0)
            let noiseTile = 128.0 / backingScale
            ctx.saveGState()
            ctx.setAlpha(role == .window ? (isDark ? 0.50 : 0.40) : (isDark ? 0.56 : 0.46))
            ctx.draw(MSnipGlassBackdropView.acrylicNoiseImage, in: CGRect(x: 0, y: 0, width: noiseTile, height: noiseTile), byTiling: true)
            ctx.restoreGState()

            if cr > 0 {
                let inner = r.insetBy(dx: 0.9, dy: 0.9)
                let innerPath = CGPath(roundedRect: inner, cornerWidth: max(1, cr - 0.9), cornerHeight: max(1, cr - 0.9), transform: nil)
                ctx.setStrokeColor((isDark ? MSnipUITheme.rgba(0xFFFFFF29) : MSnipUITheme.rgba(0xFFFFFFB2)).cgColor)
                ctx.setLineWidth(0.85)
                ctx.addPath(innerPath)
                ctx.strokePath()
            }
        case .liquidGlass:
            // macOS 14–15 回退晶透镜面玻璃：零颗粒、极薄通透 + 顶部镜面反光渐变与亮高光边
            let wash = MSnipUITheme.rgba(role == .window || role == .floatingReadable
                ? (isDark ? 0x0E11181C : 0xFEFEFF1A)
                : (isDark ? 0x0F131B14 : 0xFEFEFF12))
            ctx.setFillColor(wash.cgColor)
            ctx.fill(r)

            if let grad = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [
                    NSColor.white.withAlphaComponent(isDark ? 0.14 : 0.44).cgColor,
                    MSnipUITheme.rgba(0xFFFFFF00).cgColor
                ] as CFArray,
                locations: [0.0, 0.42]
            ) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: r.midX, y: r.minY), end: CGPoint(x: r.midX, y: r.maxY), options: [])
            }

            if cr > 0 {
                let inner = r.insetBy(dx: 0.85, dy: 0.85)
                let innerPath = CGPath(roundedRect: inner, cornerWidth: max(1, cr - 0.85), cornerHeight: max(1, cr - 0.85), transform: nil)
                ctx.setStrokeColor((isDark ? MSnipUITheme.rgba(0xFFFFFF5C) : MSnipUITheme.rgba(0xFFFFFFF2)).cgColor)
                ctx.setLineWidth(1.05)
                ctx.addPath(innerPath)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()

        if cr > 0 && style != .classic {
            let border = isDark ? MSnipUITheme.rgba(0xFFFFFF2E) : MSnipUITheme.rgba(0x0000001F)
            ctx.setStrokeColor(border.cgColor)
            ctx.setLineWidth(0.9)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }
}
