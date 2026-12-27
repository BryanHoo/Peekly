import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

extension NSPanel {
    /// 屏幕休眠会暂停动画。先释放内容，再以零时长结束位置和透明度动画，避免 AppKit 继续持有空面板。
    func discardAnimatedPanel() {
        orderOut(nil)
        contentView = nil
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0
            animator().alphaValue = 0
            animator().setFrame(frame, display: false)
        }
    }
}

/// 高优先级非激活悬浮通知面板（四周预留真实投影边距，首击直达不吞事件）
final class ToastPanel: NSPanel {
    let interactive: Bool

    init(frame: NSRect, interactive: Bool) {
        self.interactive = interactive
        super.init(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.animationBehavior = .none
        self.isFloatingPanel = true
        // 严格位于全屏覆盖层（CGShieldingWindowLevel）之上且低于光标层（kCGCursorWindowLevel）与系统最大保留层
        let safeToastMax = Int(CGWindowLevelForKey(.maximumWindow)) - 2
        self.level = NSWindow.Level(rawValue: min(safeToastMax, max(
            NSWindow.Level.screenSaver.rawValue + 1,
            Int(CGShieldingWindowLevel()) + 1
        )))
        self.becomesKeyOnlyIfNeeded = true
        self.hidesOnDeactivate = false
        self.acceptsMouseMovedEvents = interactive
        self.ignoresMouseEvents = !interactive
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.appearance = GeekTheme.windowAppearance
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    override var canBecomeKey: Bool { interactive }
    override var canBecomeMain: Bool { false }

    /// 锁屏时动画完成回调可能推迟到解锁。按淡出时长安排关闭，沿用倒计时的取消机制处理悬停、拖动和替换。
    func fadeOut(to endFrame: NSRect, then dismiss: @escaping @MainActor () -> Void) -> DispatchWorkItem {
        let duration = 0.20
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            animator().alphaValue = 0
            animator().setFrame(endFrame, display: true)
        }
        let work = DispatchWorkItem { MainActor.assumeIsolated { dismiss() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        return work
    }
}

/// 陶瓷白立体悬浮通知卡片 HUD：
/// - 位于屏幕底部居中黄金视线区（Dock 上方），上滑回弹入场，不遮挡顶部标签栏与标题栏；
/// - 快存通知内置真实截图缩略图预览、底部倒计时细进度条（悬停自动暂停）与首击直达访达按钮。
@MainActor
enum ToastHUD {
    /// 常规轻提示停留秒数（由 `AppConfig.toastDurationSeconds` 同步；为 0 时关闭常规轻提示）
    static var configuredDurationSeconds: Double = ToastDurationPolicy.defaultSeconds

    private static var activePanel: ToastPanel?
    // 面板的 contentView 是背板容器，判断提示身份和原地更新都用容器里的卡片。
    private static var activeCard: ToastCardView?
    private static var activeTargetFrame: NSRect = .zero
    private static var isHovering = false
    private static var dismissWorkItem: DispatchWorkItem?
    private static var pendingPresentWorkItem: DispatchWorkItem?
    private static var scheduledPending: PendingToast?

    @inline(never)
    static func show(
        message: String,
        subtitle: String? = nil,
        preview: CGImage? = nil,
        swatch: RGBAColor? = nil,
        near screenPoint: NSPoint? = nil,
        actionTitle: String? = nil,
        compact: Bool = false,
        logFailure: Bool? = nil,
        essential: Bool = false,
        onAction: (() -> Void)? = nil
    ) {
        // 只记录失败类提示：普通提示可能携带二维码、窗口名、取色等用户内容；调用方可显式传 logFailure 覆盖自动判定
        let isFailure = logFailure ?? DiagnosticLogText.looksLikeFailure(message)
        if isFailure {
            MSnipLog.warning(.ui, "Toast: \(message)\(subtitle.map { " — \($0)" } ?? "")")
        }
        // 无论本次常规轻提示是否显示，都先收起上一个提示（包括进行中的 showPending / showProgress，防止停留时间为 0 时旧提示永久残留）
        dismissImmediate()
        let isInteractive = (actionTitle != nil && onAction != nil)
        // 设为 0 时静音日常成功/中性提示，但保留报错、异常受阻及显式 essential 的关键提醒
        let isAlert = essential || isFailure || (logFailure != false && MessageTone.classify(message) == .warning)
        guard let holdSeconds = ToastDurationPolicy.resolvedHoldSeconds(
            configured: configuredDurationSeconds,
            isInteractive: isInteractive,
            keepWhenMuted: isAlert
        ) else {
            return
        }
        let contentView = ToastCardView(
            rawMessage: message,
            subtitle: subtitle,
            preview: preview,
            swatch: swatch,
            actionTitle: actionTitle,
            compact: compact,
            onTrigger: {
                dismissImmediate()
                DispatchQueue.main.async { onAction?() }
            },
            onClose: { dismissImmediate() },
            onHoverChanged: { handleHoverChanged($0, holdSeconds: holdSeconds) }
        )
        present(view: contentView, interactive: isInteractive, near: screenPoint, holdSeconds: holdSeconds)
    }

    #if DEBUG
    private static var auditingOffscreen = false

    /// 走真实的面板和背板层级，检查下载到校验期间是否始终复用同一张卡片。
    static func auditProgressPresentation() -> [String] {
        auditingOffscreen = true
        defer { dismissImmediate(); auditingOffscreen = false }
        var failures: [String] = []
        showProgress(message: "Download", progress: 0.02)
        guard let panel = activePanel, let card = activeCard else { return ["Missing progress toast"] }
        for step in 1...12 {
            let fraction = Double(step) / 12
            showProgress(message: step == 12 ? "Verify" : "Download", subtitle: "\(step)/12", progress: fraction)
            if activePanel !== panel || activeCard !== card || !isShowingProgress || card.debugBarScale != fraction {
                failures.append("Progress toast must update in place at step \(step)")
                break
            }
        }
        let pending = showPending(message: "OCR", actionTitle: "Cancel") {}
        if !pending.isVisible || isShowingProgress { failures.append("Pending toast did not replace progress") }
        showProgress(message: "Download", progress: 0.5)
        if !pending.isVisible { failures.append("Download displaced an interactive toast") }
        pending.dismiss()
        if activePanel != nil || pending.isActive { failures.append("Pending toast failed to dismiss") }
        showProgress(message: "Download", progress: 0.75)
        pending.dismiss()
        if !isShowingProgress { failures.append("An old pending toast dismissed newer progress") }
        // 离屏推进倒计时。淡出中再次悬停后，旧任务不能打断新一轮展示。
        show(message: "Saved", actionTitle: "Open", onAction: {})
        guard let toast = activePanel, let view = activeCard else { return failures + ["Missing timed toast"] }
        startCountdown(duration: 1, for: toast, view: view)
        dismissWorkItem?.perform()
        let oldFade = dismissWorkItem
        handleHoverChanged(true, holdSeconds: 1)
        handleHoverChanged(false, holdSeconds: 1)
        oldFade?.perform()
        if activePanel !== toast { failures.append("Stale fade dismissed the resumed toast") }
        dismissWorkItem?.perform()
        dismissWorkItem?.perform()
        if activePanel != nil || toast.contentView != nil {
            failures.append("Timed toast retained its panel or content")
        }
        return failures
    }

    static func debugMakeCardView(message: String, subtitle: String?, actionTitle: String?, compact: Bool) -> NSView {
        ToastCardView(
            rawMessage: message, subtitle: subtitle, preview: nil, swatch: nil,
            actionTitle: actionTitle, compact: compact, onTrigger: nil, onClose: nil, onHoverChanged: nil
        )
    }

    /// 等待提示的真实顺序：卡片按创建时的文字定宽，之后原地换文字不会变宽，审计换文字后的样子
    static func debugMakeUpdatedPendingCard(initial: String, actionTitle: String, message: String, subtitle: String?) -> NSView {
        let card = ToastCardView(
            rawMessage: initial, subtitle: nil, preview: nil, swatch: nil,
            actionTitle: actionTitle, onTrigger: {}, onClose: {}, onHoverChanged: nil
        )
        card.updateProgress(message: message, subtitle: subtitle, progress: nil)
        return card
    }
    #endif

    /// 耗时任务进行中的提示：不自动消失，可原地改文字，带一个按钮；任务结束时用 `show` 替换或 `dismiss`。
    /// 常规轻提示已关闭（停留时间为 0）时延迟弹出，避免毫秒级离线识字/翻译闪现。
    @discardableResult
    static func showPending(message: String, actionTitle: String, onAction: @escaping () -> Void) -> PendingToast {
        dismissImmediate()
        let pending = PendingToast(message: message, actionTitle: actionTitle, onAction: onAction)
        let delay = ToastDurationPolicy.pendingDelaySeconds(configured: configuredDurationSeconds)
        if delay > 0 {
            scheduledPending = pending
            let work = DispatchWorkItem { [weak pending] in
                MainActor.assumeIsolated {
                    guard let pending, scheduledPending === pending, !pending.isDismissed else { return }
                    scheduledPending = nil
                    pendingPresentWorkItem = nil
                    presentPending(pending)
                }
            }
            pendingPresentWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            presentPending(pending)
        }
        return pending
    }

    private static func presentPending(_ pending: PendingToast) {
        let action = pending.onAction
        let view = ToastCardView(
            rawMessage: pending.currentMessage, subtitle: pending.currentSubtitle, preview: nil, swatch: nil,
            actionTitle: pending.actionTitle,
            onTrigger: { dismissImmediate(); DispatchQueue.main.async { action() } },
            onClose: { dismissImmediate() }, onHoverChanged: nil
        )
        pending.view = view
        present(view: view, interactive: true, near: nil, holdSeconds: nil)
    }

    /// `showPending` 的句柄：提示还在屏幕上或处于延迟等待（没被别的提示替换）时才更新或关闭
    @MainActor final class PendingToast {
        fileprivate weak var view: ToastCardView?
        fileprivate var currentMessage: String
        fileprivate var currentSubtitle: String?
        fileprivate let actionTitle: String
        fileprivate let onAction: () -> Void
        fileprivate var isDismissed = false

        fileprivate init(message: String, actionTitle: String, onAction: @escaping () -> Void) {
            self.currentMessage = message
            self.actionTitle = actionTitle
            self.onAction = onAction
        }

        private var isScheduled: Bool { !isDismissed && scheduledPending === self }
        var isVisible: Bool { view.map { activeCard === $0 } ?? false }
        var isActive: Bool { isScheduled || isVisible }

        /// 原地换文字：卡片宽度不变，较长的说明放进副标题
        func update(message: String, subtitle: String? = nil) {
            currentMessage = message
            currentSubtitle = subtitle
            if isVisible { view?.updateProgress(message: message, subtitle: subtitle, progress: nil) }
        }

        func dismiss() {
            isDismissed = true
            if scheduledPending === self {
                pendingPresentWorkItem?.cancel(); pendingPresentWorkItem = nil
                scheduledPending = nil
            }
            if isVisible { dismissImmediate() }
        }
    }

    static var isShowingProgress: Bool { activeCard?.isProgressMode == true }

    /// 持久进度提示卡（下载/校验等耗时操作）：原地更新文字与底部进度条，不闪屏、不自动消失，直到下一次 `show` 或 `dismissImmediate` 替换
    @inline(never)
    static func showProgress(message: String, subtitle: String? = nil, progress: Double) {
        if let view = activeCard {
            if view.isProgressMode {
                dismissWorkItem?.cancel(); dismissWorkItem = nil
                view.updateProgress(message: message, subtitle: subtitle, progress: progress)
                return
            }
            // 不打断用户正在查看的带操作按钮通知（如「在访达中显示」/ 错误提示）
            if view.hasAction { return }
        }
        dismissImmediate()
        let contentView = ToastCardView(
            rawMessage: message,
            subtitle: subtitle,
            preview: nil,
            swatch: nil,
            actionTitle: nil,
            progress: progress,
            onTrigger: nil,
            onClose: nil,
            onHoverChanged: nil
        )
        present(view: contentView, interactive: false, near: nil, holdSeconds: nil)
    }

    private static func present(view contentView: ToastCardView, interactive: Bool, near screenPoint: NSPoint?, holdSeconds: TimeInterval?) {
        let size = contentView.panelSize
        contentView.frame = NSRect(origin: .zero, size: size)

        let probe = screenPoint ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(probe) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let targetFrame: NSRect
        if let anchor = screenPoint {
            let x = min(max(vf.minX + 6, round(anchor.x - size.width * 0.5)), vf.maxX - size.width - 6)
            let prefY = round(anchor.y + 14)
            let y = (prefY + size.height <= vf.maxY) ? prefY : max(vf.minY + 6, round(anchor.y - size.height - 18))
            targetFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
        } else {
            let x = round(vf.midX - size.width * 0.5)
            let y = round(vf.minY + max(40, min(68, vf.height * 0.055)))
            targetFrame = NSRect(x: x, y: y, width: size.width, height: size.height)
        }

        let startFrame = (screenPoint == nil) ? targetFrame.offsetBy(dx: 0, dy: -18) : targetFrame
        activeTargetFrame = targetFrame
        isHovering = false
        let panel = ToastPanel(frame: startFrame, interactive: interactive)
        contentView.isHostedOverGlassBackdrop = true
        let host = MSnipGlassPanelHostView(
            frame: NSRect(origin: .zero, size: size),
            content: contentView,
            isInteractiveGlass: interactive,
            cardRectProvider: { [weak contentView] in contentView?.resolvedCardRect() ?? .zero },
            radiusProvider: { [weak contentView] in contentView?.resolvedCardRadius() ?? 12.0 }
        )
        panel.contentView = host
        activePanel = panel
        activeCard = contentView
        #if DEBUG
        if auditingOffscreen { return }
        #endif
        panel.alphaValue = (screenPoint == nil) ? 0.85 : 1.0
        panel.orderFrontRegardless()
        if screenPoint == nil {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.30, 1.0)
                panel.animator().setFrame(targetFrame, display: true)
                panel.animator().alphaValue = 1.0
            }
        }
        if let holdSeconds { startCountdown(duration: holdSeconds, for: panel, view: contentView) }
    }

    static func refreshAppearanceIfVisible() {
        activePanel?.appearance = GeekTheme.windowAppearance
        if let root = activePanel?.contentView { ResultWindowChrome.invalidateSubtree(root) }
    }

    static func dismissImmediate() {
        pendingPresentWorkItem?.cancel(); pendingPresentWorkItem = nil
        scheduledPending?.isDismissed = true; scheduledPending = nil
        dismissWorkItem?.cancel(); dismissWorkItem = nil
        isHovering = false
        activePanel?.discardAnimatedPanel()
        activePanel = nil; activeCard = nil
    }

    private static func handleHoverChanged(_ hovering: Bool, holdSeconds: TimeInterval) {
        isHovering = hovering
        guard let panel = activePanel, let view = activeCard else { return }
        if hovering {
            dismissWorkItem?.cancel(); dismissWorkItem = nil
            panel.setFrame(activeTargetFrame, display: true)
            panel.alphaValue = 1.0
            view.resetProgressBarFull()
        } else {
            startCountdown(duration: min(holdSeconds, 3.0), for: panel, view: view)
        }
    }

    private static func startCountdown(duration: TimeInterval, for panel: ToastPanel, view: ToastCardView) {
        dismissWorkItem?.cancel(); dismissWorkItem = nil
        guard !isHovering else { view.resetProgressBarFull(); return }
        if view.hasAction { view.startProgressAnimation(duration: duration) }
        let work = DispatchWorkItem { [weak panel] in
            MainActor.assumeIsolated {
                guard let panel, activePanel === panel, !isHovering else { return }
                dismissWorkItem = panel.fadeOut(to: activeTargetFrame.offsetBy(dx: 0, dy: -10)) { dismissImmediate() }
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

// MARK: - 轻提示卡片自绘视图

/// 立体陶瓷白通知卡片视图（兼顾深色编辑器极亮反差与浅色网页多层环境深阴影，支持真实截图等比裁切缩略图）
private final class ToastCardView: NSView {
    static let shadowPadX: CGFloat = 24
    static let shadowPadTop: CGFloat = 16
    static let shadowPadBot: CGFloat = 28

    private var cleanMessage: String
    private var subtitle: String?
    private let preview: CGImage?
    private let swatch: RGBAColor?
    private let statusSymbol: String
    private let badgeColor: NSColor
    private let actionTitle: String?
    private let compact: Bool
    let isProgressMode: Bool
    private var progressFraction: Double?
    private let onTrigger: (() -> Void)?
    private let onClose: (() -> Void)?
    private let onHoverChanged: ((Bool) -> Void)?

    var hasAction: Bool { actionTitle != nil }
    var isHostedOverGlassBackdrop: Bool = false
    private var cardRect: CGRect = .zero

    func resolvedCardRect() -> CGRect {
        CGRect(
            x: Self.shadowPadX,
            y: Self.shadowPadTop,
            width: max(0, bounds.width - Self.shadowPadX * 2),
            height: max(0, bounds.height - Self.shadowPadTop - Self.shadowPadBot)
        )
    }

    func resolvedCardRadius() -> CGFloat {
        let r = resolvedCardRect()
        return compact ? r.height * 0.5 : (hasAction ? 15.5 : 12.0)
    }
    private var actionBtnRect: CGRect = .zero
    private var closeBtnRect: CGRect = .zero
    private var hoveredAction = false { didSet { if oldValue != hoveredAction { needsDisplay = true } } }
    private var hoveredClose = false { didSet { if oldValue != hoveredClose { needsDisplay = true } } }
    private var progressClipLayer: CALayer?
    private var progressTrackLayer: CALayer?
    private var progressBarLayer: CALayer?
    #if DEBUG
    var debugBarScale: CGFloat? { progressBarLayer?.transform.m11 }
    #endif

    let panelSize: NSSize
    override var isFlipped: Bool { true }

    init(
        rawMessage: String,
        subtitle: String?,
        preview: CGImage?,
        swatch: RGBAColor?,
        actionTitle: String?,
        compact: Bool = false,
        progress: Double? = nil,
        onTrigger: (() -> Void)?,
        onClose: (() -> Void)?,
        onHoverChanged: ((Bool) -> Void)?
    ) {
        var trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let tone = MessageTone.classify(trimmed)
        let isWarn = tone == .warning
        let isOK = tone == .success
        if trimmed.hasPrefix("✓") || trimmed.hasPrefix("⚠") {
            trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        self.cleanMessage = trimmed
        self.subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preview = preview.flatMap { Self.makeCompactThumb($0) }
        self.swatch = swatch
        self.actionTitle = actionTitle
        self.compact = compact
        self.isProgressMode = (progress != nil)
        self.progressFraction = progress
        self.onTrigger = onTrigger
        self.onClose = onClose
        self.onHoverChanged = onHoverChanged
        self.statusSymbol = isProgressMode ? "arrow.down" : (isWarn ? "exclamationmark" : (isOK ? "checkmark" : "info"))
        self.badgeColor = isWarn
            ? MSnipUITheme.rgba(0xF28C14FF)
            : (isOK ? MSnipUITheme.rgba(0x0FAD70FF) : MSnipUITheme.accent)

        let interactive = (actionTitle != nil)
        let hasSub = !(self.subtitle ?? "").isEmpty
        let titleFont = NSFont.systemFont(ofSize: compact ? 11.5 : (interactive ? 14.0 : 13.5), weight: .semibold)
        let subFont = NSFont.systemFont(ofSize: compact ? 10.0 : 11.5, weight: .regular)
        let titleW = GeekTheme.measureTextWidth(trimmed, font: titleFont)
        let subW: CGFloat = hasSub ? GeekTheme.measureTextWidth(self.subtitle!, font: subFont) : 0
        let textW: CGFloat = compact
            ? ceil(max(min(176, titleW), min(132, subW))) + 3
            : min(580, ceil(max(titleW, subW)) + 4)
        let leftW: CGFloat = (preview != nil) ? 77 : ((swatch != nil) ? 47 : (compact ? 37 : (interactive ? 58 : 50)))
        let rightW: CGFloat = actionTitle.map {
            let f = NSFont.systemFont(ofSize: compact ? 10.5 : 12.5, weight: .semibold)
            return ceil(GeekTheme.measureTextWidth($0, font: f) + (compact ? 16 : 28)) + (compact ? 35 : 56)
        } ?? (compact ? 14 : 16)
        let minCardW: CGFloat = compact ? 168 : (interactive ? 440 : (isProgressMode ? 396 : 216))
        let cardW = max(minCardW, leftW + textW + rightW)
        let cardH: CGFloat = compact ? 38 : (interactive ? 64 : (isProgressMode ? 54 : 44))
        self.panelSize = NSSize(
            width: cardW + Self.shadowPadX * 2,
            height: cardH + Self.shadowPadTop + Self.shadowPadBot
        )
        super.init(frame: NSRect(origin: .zero, size: self.panelSize))
        self.wantsLayer = true
        recomputeRects()
        setupProgressLayerIfNeeded()
    }

    private func setupProgressLayerIfNeeded() {
        guard (hasAction || isProgressMode), let rootLayer = layer else { return }
        let radius: CGFloat = compact ? cardRect.height * 0.5 : (hasAction ? 15.5 : 12.0)
        let barH: CGFloat = isProgressMode ? 3.0 : (compact ? 2.0 : 2.5)
        let clip = CALayer()
        clip.frame = cardRect; clip.cornerRadius = radius; clip.cornerCurve = .continuous; clip.masksToBounds = true
        if isProgressMode {
            let track = CALayer()
            track.frame = CGRect(x: 0, y: cardRect.height - barH, width: cardRect.width, height: barH)
            track.backgroundColor = MSnipUITheme.accent.withAlphaComponent(0.16).cgColor
            clip.addSublayer(track)
            progressTrackLayer = track
        }
        let bar = CALayer()
        bar.anchorPoint = CGPoint(x: 0, y: 0.5)
        bar.position = CGPoint(x: 0, y: cardRect.height - barH * 0.5)
        bar.bounds = CGRect(x: 0, y: 0, width: cardRect.width, height: barH)
        bar.backgroundColor = MSnipUITheme.accent.withAlphaComponent(isProgressMode ? 0.90 : 0.32).cgColor
        if let frac = progressFraction {
            bar.transform = CATransform3DMakeScale(max(0.03, min(1.0, CGFloat(frac))), 1.0, 1.0)
        }
        clip.addSublayer(bar); rootLayer.addSublayer(clip)
        progressClipLayer = clip; progressBarLayer = bar
    }

    func updateProgress(message: String, subtitle: String?, progress: Double?) {
        cleanMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        self.subtitle = subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        progressFraction = progress
        if let bar = progressBarLayer, let frac = progress {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.12)
            bar.transform = CATransform3DMakeScale(max(0.03, min(1.0, CGFloat(frac))), 1.0, 1.0)
            CATransaction.commit()
        }
        needsDisplay = true
    }

    func startProgressAnimation(duration: TimeInterval) {
        guard let bar = progressBarLayer else { return }
        bar.removeAllAnimations()
        let anim = CABasicAnimation(keyPath: "transform.scale.x")
        anim.fromValue = 1.0; anim.toValue = 0.0; anim.duration = duration
        anim.fillMode = .forwards; anim.isRemovedOnCompletion = false
        bar.add(anim, forKey: "countdown")
    }

    func resetProgressBarFull() {
        progressBarLayer?.removeAllAnimations()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        progressBarLayer?.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); recomputeRects() }

    private func recomputeRects() {
        cardRect = CGRect(
            x: Self.shadowPadX,
            y: Self.shadowPadTop,
            width: bounds.width - Self.shadowPadX * 2,
            height: bounds.height - Self.shadowPadTop - Self.shadowPadBot
        )
        guard let act = actionTitle, cardRect.width > 0 else { return }
        let actFont = NSFont.systemFont(ofSize: compact ? 10.5 : 12.5, weight: .semibold)
        let actW = GeekTheme.measureTextWidth(act, font: actFont)
        let btnW = ceil(actW + (compact ? 16 : 28)), btnH: CGFloat = compact ? 22 : 34
        let closeSz: CGFloat = compact ? 16 : 24
        let rightPad: CGFloat = compact ? 7 : 10
        let gap: CGFloat = compact ? 4 : 8
        closeBtnRect = CGRect(x: cardRect.maxX - rightPad - closeSz, y: round(cardRect.midY - closeSz * 0.5), width: closeSz, height: closeSz)
        actionBtnRect = CGRect(x: closeBtnRect.minX - btnW - gap, y: round(cardRect.midY - btnH * 0.5), width: btnW, height: btnH)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        guard hasAction else { return }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true); updateHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { updateHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) {
        hoveredAction = false; hoveredClose = false; NSCursor.arrow.set(); onHoverChanged?(false)
    }

    private func updateHover(at pt: CGPoint) {
        guard cardRect.contains(pt) else {
            hoveredAction = false; hoveredClose = false; NSCursor.arrow.set(); return
        }
        hoveredClose = closeBtnRect.contains(pt)
        hoveredAction = !hoveredClose
        NSCursor.pointingHand.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard hasAction else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard cardRect.contains(pt) else { return }
        if closeBtnRect.contains(pt) { onClose?() } else { onTrigger?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        recomputeRects()
        guard let ctx = NSGraphicsContext.current?.cgContext, cardRect.width > 10 else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let radius: CGFloat = compact ? cardRect.height * 0.5 : (hasAction ? 15.5 : 12.0)
        let cardFill = isDark ? MSnipUITheme.rgba(0x1E2128F7) : NSColor.white
        let borderColor = isDark ? MSnipUITheme.rgba(0xFFFFFF24) : MSnipUITheme.rgba(0x0F1A2E29)
        let titleColor = isDark ? MSnipUITheme.rgba(0xF0F5FAFF) : MSnipUITheme.inkPrimary
        let subColor = isDark ? MSnipUITheme.rgba(0xA6B2C4FF) : MSnipUITheme.inkSecondary
        progressClipLayer?.frame = cardRect
        progressTrackLayer?.backgroundColor = MSnipUITheme.accent.withAlphaComponent(0.16).cgColor
        progressBarLayer?.backgroundColor = MSnipUITheme.accent.withAlphaComponent(isProgressMode ? 0.90 : 0.32).cgColor

        let useGlassBackdrop = isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface
        // 1) 自适应深浅色投影与立体卡片面（磨砂/液态玻璃模式由底层 MSnipGlassPanelHostView 承载背板与投影）
        if !useGlassBackdrop {
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -7),
                blur: 22,
                color: MSnipUITheme.rgba(isDark ? 0x050A1A85 : 0x050A1A47).cgColor
            )
            ctx.fillRoundedRect(cardRect, radius: radius, color: cardFill.cgColor)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.strokeRoundedRect(cardRect.insetBy(dx: 0.5, dy: 0.5), radius: radius, color: borderColor.cgColor)
            ctx.restoreGState()
        }

        // 2) 左侧：真实截图等比填充微缩略图（带状态小圆章）或实心圆角状态章
        let textX = drawLeadingVisual(in: ctx, cardFill: cardFill, isDark: isDark, useGlassBackdrop: useGlassBackdrop)

        // 3) 中间主副文案
        let maxTextW = max(40, (hasAction ? actionBtnRect.minX - (compact ? 8 : 14) : cardRect.maxX - (compact ? 12 : 16)) - textX)
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingMiddle
        let titleFontSize: CGFloat = compact ? 11.5 : (hasAction ? 14.0 : 13.5)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: titleFontSize, weight: .semibold),
            .foregroundColor: titleColor, .paragraphStyle: para
        ]
        let titleNs = cleanMessage as NSString
        let titleSz = titleNs.size(withAttributes: titleAttrs)
        if let sub = subtitle, !sub.isEmpty {
            let subSize: CGFloat = compact ? 10.0 : 11.5
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: isProgressMode
                    ? NSFont.monospacedDigitSystemFont(ofSize: subSize, weight: .regular)
                    : NSFont.systemFont(ofSize: subSize, weight: .regular),
                .foregroundColor: subColor, .paragraphStyle: para
            ]
            let subNs = sub as NSString
            let subSz = subNs.size(withAttributes: subAttrs)
            let lineGap: CGFloat = compact ? 0.5 : 2
            let topY = round(cardRect.midY - (titleSz.height + lineGap + subSz.height) * 0.5)
            titleNs.draw(in: CGRect(x: textX, y: topY, width: maxTextW, height: titleSz.height + 2), withAttributes: titleAttrs)
            subNs.draw(in: CGRect(x: textX, y: topY + titleSz.height + lineGap, width: maxTextW, height: subSz.height + 2), withAttributes: subAttrs)
        } else {
            GeekTheme.drawText(
                cleanMessage,
                in: CGRect(x: textX, y: cardRect.minY, width: maxTextW, height: cardRect.height),
                font: .systemFont(ofSize: titleFontSize, weight: .semibold),
                color: titleColor
            )
        }

        // 4) 右侧醒目圆角主按钮 + 轻量关闭钮
        if let act = actionTitle {
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: actionBtnRect, radius: compact ? actionBtnRect.height * 0.5 : 8.5, hovered: hoveredAction)
            GeekTheme.drawText(
                act,
                in: actionBtnRect.insetBy(dx: compact ? 4 : 6, dy: 0),
                font: .systemFont(ofSize: compact ? 10.5 : 12.5, weight: .semibold),
                color: .white,
                align: .center
            )
            if hoveredClose {
                ctx.setFillColor((isDark ? MSnipUITheme.rgba(0xFFFFFF1F) : MSnipUITheme.hoverFill).cgColor)
                ctx.fillEllipse(in: closeBtnRect)
            }
            let xInset: CGFloat = compact ? 4.3 : 6.5
            ToolbarView.drawSymbol("xmark", in: closeBtnRect.insetBy(dx: xInset, dy: xInset), alpha: hoveredClose ? 0.92 : 0.52, tint: subColor)
        }
    }

    private func drawLeadingVisual(in ctx: CGContext, cardFill: NSColor, isDark: Bool, useGlassBackdrop: Bool) -> CGFloat {
        if let cg = preview, cg.width > 0, cg.height > 0 {
            let thumbRect = CGRect(x: cardRect.minX + 13, y: round(cardRect.midY - 20), width: 50, height: 40)
            let thumbPath = CGPath(roundedRect: thumbRect, cornerWidth: 7.0, cornerHeight: 7.0, transform: nil)
            ctx.saveGState()
            ctx.setFillColor((isDark ? MSnipUITheme.rgba(0xFFFFFF0F) : MSnipUITheme.subtleFill).cgColor)
            ctx.addPath(thumbPath); ctx.fillPath()
            ctx.addPath(thumbPath); ctx.clip()
            let scale = max(thumbRect.width / CGFloat(cg.width), thumbRect.height / CGFloat(cg.height))
            let dw = CGFloat(cg.width) * scale, dh = CGFloat(cg.height) * scale
            let drawR = CGRect(x: thumbRect.midX - dw * 0.5, y: thumbRect.midY - dh * 0.5, width: dw, height: dh)
            NSImage(cgImage: cg, size: drawR.size).draw(in: drawR, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            ctx.restoreGState()
            ctx.setStrokeColor((isDark ? MSnipUITheme.rgba(0xFFFFFF29) : MSnipUITheme.borderStrong).cgColor)
            ctx.setLineWidth(1.0); ctx.addPath(thumbPath); ctx.strokePath()

            let dot = CGRect(x: thumbRect.maxX - 9, y: thumbRect.maxY - 9, width: 15, height: 15)
            if useGlassBackdrop {
                ctx.setStrokeColor((isDark ? MSnipUITheme.rgba(0x00000073) : MSnipUITheme.rgba(0xFFFFFFD9)).cgColor)
                ctx.setLineWidth(1.5); ctx.strokeEllipse(in: dot.insetBy(dx: -0.75, dy: -0.75))
            } else {
                ctx.setFillColor(cardFill.cgColor); ctx.fillEllipse(in: dot.insetBy(dx: -1.5, dy: -1.5))
            }
            ctx.setFillColor(badgeColor.cgColor); ctx.fillEllipse(in: dot)
            ToolbarView.drawSymbol("checkmark", in: dot.insetBy(dx: 3.2, dy: 3.2), alpha: 1.0, tint: .white)
            return thumbRect.maxX + 14
        }
        if let sw = swatch {
            let swRect = CGRect(x: cardRect.minX + 14, y: round(cardRect.midY - 11), width: 22, height: 22)
            ctx.drawRoundedRect(swRect, radius: 6, fill: sw.cgColor,
                                stroke: (isDark ? MSnipUITheme.rgba(0xFFFFFF38) : MSnipUITheme.borderStrong).cgColor)
            return swRect.maxX + 11
        }
        let sz: CGFloat = compact ? 20 : (hasAction ? 32 : 24)
        let padL: CGFloat = compact ? 9 : 14
        let bRect = CGRect(x: cardRect.minX + padL, y: round(cardRect.midY - sz * 0.5), width: sz, height: sz)
        ctx.fillRoundedRect(bRect, radius: compact ? sz * 0.5 : sz * 0.30, color: badgeColor.cgColor)
        ToolbarView.drawSymbol(statusSymbol, in: bRect.insetBy(dx: sz * 0.25, dy: sz * 0.25), alpha: 1.0, tint: .white)
        return bRect.maxX + (compact ? 8 : 12)
    }

    /// 初始化时一次性降采样为 `100×80 px` 微缩略图，立即释放外部传入的 5K 全屏 `CGImage`（省去 ~60 MB 驻留与 30fps 重缩放开销）
    private static func makeCompactThumb(_ src: CGImage) -> CGImage? {
        guard src.width > 120 || src.height > 96 else { return src }
        let w = 100, h = 80
        let cs = ColorSpaces.sRGB
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return src }
        let sc = max(CGFloat(w) / CGFloat(src.width), CGFloat(h) / CGFloat(src.height))
        let dw = CGFloat(src.width) * sc, dh = CGFloat(src.height) * sc
        ctx.interpolationQuality = .medium
        ctx.draw(src, in: CGRect(x: (CGFloat(w) - dw) * 0.5, y: (CGFloat(h) - dh) * 0.5, width: dw, height: dh))
        return ctx.makeImage() ?? src
    }
}
