import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 快捷键页底部「高级」栏：全局热键总开关与冲突时强制优先接管（说明放在悬停提示里）
extension TranslationSettingsWindow {
    /// 构建位于全局热键列表上方的标准双行开关卡片（总开关与冲突优先接管，随整页自然滚动）
    @discardableResult
    func buildHotKeyAdvancedCard(in content: GeekFlippedView, cardX: CGFloat, cardW: CGFloat, topY: CGFloat) -> CGFloat {
        let rowH: CGFloat = 44
        let card = GeekCardView(frame: NSRect(x: cardX, y: topY, width: cardW, height: rowH * 2))
        shortcutAudit.advancedBar = card
        content.addSubview(card)

        // Row 0: 启用全局热键
        hotKeyEnableLabel = NSTextField(labelWithString: L("启用全局热键"))
        hotKeyEnableLabel.font = .systemFont(ofSize: 13.5, weight: .regular)
        hotKeyEnableLabel.textColor = GeekTheme.inkPrimary
        hotKeyEnableLabel.toolTip = L("关闭后所有全局热键都不响应，菜单栏菜单照常可用")
        hotKeyEnableLabel.sizeToFit()
        GeekTheme.placeCentered(hotKeyEnableLabel, x: 16, width: ceil(hotKeyEnableLabel.frame.width) + 6, centerY: rowH * 0.5)
        card.addSubview(hotKeyEnableLabel)

        hotKeyEnableSwitch = GeekToggleSwitch(isOn: true)
        hotKeyEnableSwitch.toolTip = hotKeyEnableLabel.toolTip
        hotKeyEnableSwitch.setAccessibilityLabel(L("启用全局热键"))
        hotKeyEnableSwitch.frame = NSRect(x: cardW - 16 - 38, y: 11, width: 38, height: 22)
        hotKeyEnableSwitch.autoresizingMask = [.minXMargin]
        hotKeyEnableSwitch.onToggle = { [weak self] on in
            self?.onAppConfigMutated? { $0.hotKeysEnabled = on }
            _ = self?.rescanHotKeyConflicts()
            self?.refreshShortcutsPageUI()
        }
        card.addSubview(hotKeyEnableSwitch)

        card.addHairline(atY: rowH)

        // Row 1: 冲突时强制优先接管
        let prioTip = L("开启后使用头部优先事件接管压过冲突应用与系统热键（需辅助功能权限）；关闭即彻底卸载监听、零残留无副作用")
        let prioTitle = NSTextField(labelWithString: L("冲突时强制优先接管"))
        prioTitle.font = .systemFont(ofSize: 13.5, weight: .regular); prioTitle.textColor = GeekTheme.inkPrimary
        prioTitle.toolTip = prioTip
        prioTitle.sizeToFit()
        GeekTheme.placeCentered(prioTitle, x: 16, width: ceil(prioTitle.frame.width) + 6, centerY: rowH + rowH * 0.5)
        shortcutAudit.priorityTitleLabel = prioTitle
        card.addSubview(prioTitle)

        let prioSw = GeekToggleSwitch(isOn: false)
        prioSw.toolTip = prioTip
        prioSw.setAccessibilityLabel(L("冲突时强制优先接管"))
        prioSw.frame = NSRect(x: cardW - 16 - 38, y: rowH + 11, width: 38, height: 22)
        prioSw.autoresizingMask = [.minXMargin]
        prioSw.onToggle = { [weak self] on in
            guard let self else { return }
            self.onAppConfigMutated? { $0.forcePriorityHotKeys = on; if on { $0.hotKeysEnabled = true } }
            if on && !(self.isPriorityTapActiveProvider?() ?? false)
                && !InputEventAccess.shared.applicationReplaced && !AXIsProcessTrusted() {
                self.onOpenPermissionGuide?(.accessibility)
            }
            self.refreshShortcutsPageUI()
        }
        shortcutAudit.prioritySwitch = prioSw
        card.addSubview(prioSw)

        let permBtn = GeekButton(title: L("去授权"), style: .amberSoft)
        let permW = permBtn.widthFitting(atLeast: 64)
        permBtn.frame = NSRect(x: prioSw.frame.minX - 10 - permW, y: rowH + 9, width: permW, height: 26)
        permBtn.autoresizingMask = [.minXMargin]
        permBtn.isHidden = true
        permBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.accessibility) }
        shortcutAudit.priorityPermBtn = permBtn
        card.addSubview(permBtn)

        let prioStatus = NSTextField(labelWithString: L("已关闭"))
        prioStatus.font = .systemFont(ofSize: 12.0, weight: .regular); prioStatus.textColor = GeekTheme.inkMuted
        prioStatus.alignment = .right
        prioStatus.lineBreakMode = .byTruncatingTail
        let statusX = prioTitle.frame.maxX + 10
        GeekTheme.placeCentered(prioStatus, x: statusX, width: max(40, prioSw.frame.minX - 10 - statusX), centerY: rowH + rowH * 0.5)
        prioStatus.autoresizingMask = [.width]
        shortcutAudit.priorityStatusLabel = prioStatus
        card.addSubview(prioStatus)

        return card.frame.maxY
    }

    @discardableResult
    func layoutHotKeyAdvancedCard(cardX: CGFloat, cardW: CGFloat, topY: CGFloat) -> CGFloat {
        guard let card = shortcutAudit.advancedBar,
              let prioTitle = shortcutAudit.priorityTitleLabel,
              let prioSw = shortcutAudit.prioritySwitch,
              let permBtn = shortcutAudit.priorityPermBtn,
              let prioStatus = shortcutAudit.priorityStatusLabel else { return topY }

        let rowH: CGFloat = 44
        card.frame = NSRect(x: cardX, y: topY, width: cardW, height: rowH * 2)

        let enableW = ceil(hotKeyEnableLabel.intrinsicContentSize.width) + 6
        GeekTheme.placeCentered(hotKeyEnableLabel, x: 16, width: enableW, centerY: rowH * 0.5)
        hotKeyEnableSwitch.frame = NSRect(x: cardW - 16 - 38, y: 11, width: 38, height: 22)

        let prioTitleW = ceil(prioTitle.intrinsicContentSize.width) + 6
        GeekTheme.placeCentered(prioTitle, x: 16, width: prioTitleW, centerY: rowH + rowH * 0.5)
        prioSw.frame = NSRect(x: cardW - 16 - 38, y: rowH + 11, width: 38, height: 22)
        let permW = permBtn.widthFitting(atLeast: 64)
        permBtn.frame = NSRect(x: prioSw.frame.minX - 10 - permW, y: rowH + 9, width: permW, height: 26)
        let statusRight = permBtn.isHidden ? (prioSw.frame.minX - 10) : (permBtn.frame.minX - 8)
        let statusX = prioTitle.frame.maxX + 10
        GeekTheme.placeCentered(prioStatus, x: statusX, width: max(40, statusRight - statusX), centerY: rowH + rowH * 0.5)
        return card.frame.maxY
    }

    /// 授权恢复时重试注册，不要求快捷键页面已创建。
    func retryPriorityHotKeysIfNeeded(with cfg: AppConfig, accessibilityGranted: Bool) {
        guard accessibilityGranted, cfg.hotKeysEnabled, cfg.forcePriorityHotKeys,
              !isRecordingHotKey, !shortcutAudit.liveDetective.isListening,
              isPriorityTapSuspendedProvider?() != true,
              !(isPriorityTapActiveProvider?() ?? false) else { return }
        onReapplyHotKeys?()
    }

    func syncPriorityTakeoverStatus(with cfg: AppConfig, accessibilityGranted: Bool) -> Bool {
        let active = cfg.hotKeysEnabled && cfg.forcePriorityHotKeys && (isPriorityTapActiveProvider?() ?? false)
        shortcutAudit.prioritySwitch?.isOn = cfg.forcePriorityHotKeys
        if !cfg.forcePriorityHotKeys {
            shortcutAudit.priorityStatusLabel?.setStatus(L("已关闭"), tip: L("已关闭 · 零底层监听（一键开关无副作用）"), color: GeekTheme.inkMuted)
            shortcutAudit.priorityPermBtn?.isHidden = true
        } else if !cfg.hotKeysEnabled {
            shortcutAudit.priorityStatusLabel?.setStatus(L("开启全局热键后生效"), tip: L("全局热键总开关关闭中 · 开启总开关后生效"), color: GeekTheme.inkSecondary)
            shortcutAudit.priorityPermBtn?.isHidden = true
        } else if active {
            shortcutAudit.priorityStatusLabel?.setStatus(L("● 已生效"), tip: L("● 已生效 · 优先压过冲突应用与系统热键（关闭即彻底卸载）"), color: GeekTheme.emerald)
            shortcutAudit.priorityPermBtn?.isHidden = true
        } else if isPriorityTapSuspendedProvider?() == true || accessibilityGranted {
            let tip = InputEventAccess.shared.applicationReplaced
                ? L("应用文件已更换，全局热键已暂停，请重新打开 Peekly")
                : L("优先接管已暂停，当前使用常规热键。关闭后重新开启此选项可重试。")
            shortcutAudit.priorityStatusLabel?.setStatus(L("已暂停"), tip: tip, color: GeekTheme.amber)
            shortcutAudit.priorityPermBtn?.isHidden = true
        } else {
            shortcutAudit.priorityStatusLabel?.setStatus(L("⚠ 需要辅助功能权限"), tip: L("⚠ 需先授予「辅助功能」权限，当前自动回退常规热键"), color: GeekTheme.amber)
            shortcutAudit.priorityPermBtn?.isHidden = false
        }
        return active
    }
}

private extension NSTextField {
    /// 状态栏位窄：只显示短状态，完整说明放进悬停提示
    func setStatus(_ text: String, tip: String, color: NSColor) {
        textColor = color; stringValue = text; toolTip = tip
    }
}

/// 设置页快捷键冲突体检、优先接管开关、实测侦探与行内徽标共享状态盒（保持主窗口文件精简）
@MainActor
final class ShortcutConflictUIState {
    var topStrip: GeekCardView?
    var globalScrollView: NSScrollView?
    var globalScrollContent: GeekFlippedView?
    var globalListCard: GeekCardView?
    var canvasListCard: GeekCardView?
    var advancedBar: GeekCardView?
    var priorityTitleLabel: NSTextField?
    var auditButton: GeekButton?
    var rowBadges: [GlobalHotKeyAction: HotKeyConflictBadgeView] = [:]
    var rowTitleLabels: [GlobalHotKeyAction: NSTextField] = [:]
    var prioritySwitch: GeekToggleSwitch?
    var priorityStatusLabel: NSTextField?
    var priorityPermBtn: GeekButton?
    var snapshot: HotKeyConflictSnapshot = .empty
    var pendingForceCombo: KeyCombo?
    var failedHotKeyActionsProvider: (() -> [GlobalHotKeyAction])?
    let liveDetective = HotKeyLiveDetective()
}

/// 快捷键列表行内冲突/接管微胶囊（冲突时红/橙预警，开启强制接管后转为清爽蓝色「已优先接管」）
final class HotKeyConflictBadgeView: NSView {
    var onClick: (() -> Void)?
    private var text: String = ""
    private var severity: HotKeyConflictSeverity = .warning
    private var isOverridden = false
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func configure(conflict: HotKeyConflict?, overridden: Bool = false) {
        guard let c = conflict else {
            isHidden = true; text = ""; isOverridden = false; toolTip = nil; return
        }
        isHidden = false
        isOverridden = overridden && (c.owner != "Peekly")
        text = isOverridden ? L("已优先接管") : c.shortBadge
        severity = c.severity
        toolTip = isOverridden
            ? L("已开启头部优先接管，将压过冲突：%@", c.detailMessage)
            : (c.detailMessage + L("（点击查看冲突体检或开启强制优先接管）"))
        needsDisplay = true
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { onClick?() }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let fg: NSColor = isOverridden ? GeekTheme.accent : ((severity == .blocking) ? GeekTheme.danger : GeekTheme.amber)
        let symName = isOverridden ? "bolt.fill" : "exclamationmark.triangle.fill"
        let bgAlpha: CGFloat = hovered ? 0.24 : 0.14
        let font = NSFont.systemFont(ofSize: 11.0, weight: .semibold)
        let tw = GeekTheme.measureTextWidth(text, font: font)
        let symW = GeekTheme.symbolEntry(symName, pointSize: 10.0, weight: .semibold)?.pointSize.width ?? 11
        let pillW = min(bounds.width, ceil(symW + 4 + tw + 14))
        let pillH: CGFloat = 22
        let r = CGRect(x: bounds.width - pillW, y: GeekTheme.snap((bounds.height - pillH) * 0.5), width: pillW, height: pillH)
        let p = CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6.0, cornerHeight: 6.0, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(fg.withAlphaComponent(bgAlpha).cgColor); ctx.addPath(p); ctx.fillPath()
        ctx.setStrokeColor(fg.withAlphaComponent(0.45).cgColor); ctx.setLineWidth(1.0); ctx.addPath(p); ctx.strokePath()
        let sx = r.minX + 7
        GeekTheme.drawSymbol(symName, pointSize: 10.0, weight: .semibold, in: CGRect(x: sx, y: r.minY, width: symW, height: r.height), alpha: 0.96, tint: fg)
        GeekTheme.drawText(text, in: CGRect(x: sx + symW + 4, y: r.minY, width: max(12, r.maxX - (sx + symW + 10)), height: r.height), font: font, color: fg)
        ctx.restoreGState()
    }
}
