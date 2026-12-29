import AppKit
import Foundation
import MSnipCore

/// 设置窗口独立「快捷键」标签页：顶栏只放视图切换、预设与恢复默认；全局热键按菜单分组列出，
/// 冲突状态在列表右上角，总开关与强制接管收在底部「高级」栏；截图内 25 项单键另一页
extension TranslationSettingsWindow {
    func buildShortcutsPage(in page: GeekFlippedView) {
        let cardW = page.bounds.width - 56 // 724

        // 1) 顶栏：左边切换视图，右边是预设下拉（仅全局热键）与恢复默认
        let topStrip = GeekCardView(frame: NSRect(x: 28, y: 16, width: cardW, height: 48))
        topStrip.autoresizingMask = [.width]
        shortcutAudit.topStrip = topStrip
        page.addSubview(topStrip)

        shortcutModeSegment = GeekSegmentControl(
            items: [L("全局热键 (%@)", GlobalHotKeyAction.allCases.count), L("截图内按键 (%@)", CanvasAction.allCases.count)],
            selectedIndex: 0
        )
        shortcutModeSegment.frame = NSRect(x: 16, y: 8, width: 268, height: 32)
        shortcutModeSegment.onSelect = { [weak self] idx in self?.switchShortcutSubMode(idx) }
        shortcutModeSegment.setAccessibilityLabel(L("快捷键"))
        topStrip.addSubview(shortcutModeSegment)

        resetShortcutsBtn = GeekButton(title: L("恢复默认"), symbol: "arrow.counterclockwise", style: .subtle)
        resetShortcutsBtn.frame = NSRect(x: cardW - 16 - 94, y: 8, width: 94, height: 32)
        resetShortcutsBtn.autoresizingMask = [.minXMargin]
        resetShortcutsBtn.onClick = { [weak self] in self?.resetCurrentShortcutSubMode() }
        topStrip.addSubview(resetShortcutsBtn)

        presetPill = GeekDropdownPill(symbol: "keyboard", items: HotKeyPreset.allCases.map(\.segmentTitle))
        presetPill.frame = NSRect(x: resetShortcutsBtn.frame.minX - 8 - 236, y: 9, width: 236, height: 30)
        presetPill.autoresizingMask = [.minXMargin]
        presetPill.setAccessibilityLabel(L("快捷预设"))
        presetPill.onSelect = { [weak self] idx in
            guard let self, HotKeyPreset.allCases.indices.contains(idx) else { return }
            self.cancelInlineHotKeyRecording(restoreHotKeys: false)
            let preset = HotKeyPreset.allCases[idx]
            self.onAppConfigMutated? { $0.hotKeyPreset = preset; $0.clearCustomHotKeys(); $0.hotKeysEnabled = true }
            _ = self.rescanHotKeyConflicts()
            self.refreshShortcutsPageUI()
        }
        topStrip.addSubview(presetPill)

        let presetLbl = NSTextField.msnipLabel(L("快捷预设"), size: 12.5, color: GeekTheme.inkSecondary, align: .right)
        presetLbl.sizeToFit()
        let presetLblW = ceil(presetLbl.frame.width) + 4
        GeekTheme.placeCentered(presetLbl, x: presetPill.frame.minX - 8 - presetLblW, width: presetLblW, centerY: 24.0)
        presetLbl.autoresizingMask = [.minXMargin]
        presetLabel = presetLbl
        topStrip.addSubview(presetLbl)

        // 2) 子页面容器
        let subFrame = NSRect(x: 0, y: 74, width: page.bounds.width, height: page.bounds.height - 74)
        globalShortcutsBox = GeekFlippedView(frame: subFrame)
        globalShortcutsBox.autoresizingMask = [.width, .height]
        canvasShortcutsBox = GeekFlippedView(frame: subFrame)
        canvasShortcutsBox.autoresizingMask = [.width, .height]
        canvasShortcutsBox.isHidden = true
        page.addSubview(globalShortcutsBox)
        page.addSubview(canvasShortcutsBox)

        buildGlobalShortcutsSubPage(in: globalShortcutsBox, cardW: cardW)
        buildCanvasShortcutsSubPage(in: canvasShortcutsBox, cardW: cardW)
    }

    private func buildGlobalShortcutsSubPage(in container: GeekFlippedView, cardW: CGFloat) {
        let scroll = NSScrollView(frame: container.bounds)
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)
        shortcutAudit.globalScrollView = scroll
        container.addSubview(scroll)

        // 整页统一滚动：顶部总开关与优先接管卡片 → 录入说明与冲突体检行 → 分组快捷键列表卡
        let headerH: CGFloat = 28, rowH: CGFloat = 38
        let groups = GlobalHotKeyActionGroup.allCases
        let listTotalH = CGFloat(groups.count) * headerH + CGFloat(GlobalHotKeyAction.allCases.count) * rowH + 6
        let contentW = scroll.contentSize.width
        let content = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: contentW, height: listTotalH + 170))
        content.autoresizingMask = [.width]
        shortcutAudit.globalScrollContent = content
        scroll.documentView = content

        let advBottom = buildHotKeyAdvancedCard(in: content, cardX: 28, cardW: cardW, topY: 2)
        let hintY = advBottom + 14

        // 列表上方：左边是录入说明（录入时变成实时提示），右边是冲突体检入口（无冲突时只是灰字）
        let auditBtn = GeekButton(title: L("无冲突"), symbol: "checkmark.shield", style: .ghost)
        auditBtn.toolTip = L("点击实时查看 macOS 系统热键占用、后台运行中应用冲突，并支持一键更换推荐键")
        auditBtn.frame = NSRect(x: 28 + cardW - 132, y: hintY, width: 132, height: 26)
        auditBtn.autoresizingMask = [.minXMargin]
        auditBtn.onClick = { [weak self] in self?.presentHotKeyConflictPopover() }
        shortcutAudit.auditButton = auditBtn
        content.addSubview(auditBtn)

        hotKeyHintLabel = .msnipLabel(L("点击键帽录入双键（如 ⌥A、⌃1、F1） · Esc 取消 · ⌫ 停用单项"), size: 11.5, color: GeekTheme.inkMuted, truncate: .byTruncatingTail)
        hotKeyHintLabel.toolTip = hotKeyHintLabel.stringValue
        GeekTheme.placeCentered(hotKeyHintLabel, x: 44, width: auditBtn.frame.minX - 8 - 44, centerY: hintY + 13.0)
        hotKeyHintLabel.autoresizingMask = [.width]
        content.addSubview(hotKeyHintLabel)

        let listCard = GeekCardView(frame: NSRect(x: 28, y: hintY + 30, width: cardW, height: listTotalH))
        shortcutAudit.globalListCard = listCard
        content.addSubview(listCard)

        let docW = cardW
        var y: CGFloat = 2
        for (gIdx, group) in groups.enumerated() {
            let hdrBar = GeekFlippedView(frame: NSRect(x: 0, y: y, width: docW, height: headerH))
            hdrBar.autoresizingMask = [.width]
            if gIdx > 0 {
                let div = GeekSurfaceView(frame: NSRect(x: 16, y: 0, width: docW - 32, height: 1), fill: GeekTheme.border)
                div.autoresizingMask = [.width]
                hdrBar.addSubview(div)
            }
            let hdr = NSTextField.msnipLabel(group.title, size: 11.5, weight: .semibold, color: GeekTheme.accent)
            GeekTheme.placeCentered(hdr, x: 16, width: 280, centerY: headerH * 0.5 + 1)
            hdrBar.addSubview(hdr)
            listCard.addSubview(hdrBar)
            y += headerH

            for (i, slot) in group.actions.enumerated() {
                let row = GeekHoverRowView(frame: NSRect(x: 0, y: y, width: docW, height: rowH))
                row.autoresizingMask = [.width]
                if i > 0 {
                    let div = GeekSurfaceView(frame: NSRect(x: 16, y: 0, width: docW - 32, height: 1), fill: GeekTheme.divider)
                    div.autoresizingMask = [.width]
                    row.addSubview(div)
                }
                row.addSubview(GeekCustomDrawView.shortcutBadge(symbol: slot.symbol, pointSize: 12.5, frame: NSRect(x: 16, y: 5, width: 28, height: 28)))

                let titleLbl = NSTextField.msnipLabel(slot.title, size: 13.5, color: GeekTheme.inkPrimary, truncate: .byTruncatingTail)
                titleLbl.toolTip = "\(slot.title)\n\(slot.subtitle)"
                row.toolTip = titleLbl.toolTip
                GeekTheme.placeCentered(titleLbl, x: 54, width: docW - 54 - 160, centerY: rowH * 0.5)
                titleLbl.autoresizingMask = [.width]
                row.addSubview(titleLbl)
                shortcutAudit.rowTitleLabels[slot] = titleLbl

                let badge = HotKeyConflictBadgeView(frame: NSRect(x: docW - 266, y: 8, width: 114, height: 22))
                badge.autoresizingMask = [.minXMargin]
                badge.isHidden = true
                badge.onClick = { [weak self] in self?.presentHotKeyConflictPopover() }
                shortcutAudit.rowBadges[slot] = badge
                row.addSubview(badge)

                let pill = GeekHotKeyPill(frame: NSRect(x: docW - 144, y: 5, width: 128, height: 28))
                pill.autoresizingMask = [.minXMargin]
                pill.toolTip = L("点击录入新组合键 · 录入时按 ⌫ 停用该项")
                pill.onClick = { [weak self] in self?.toggleInlineGlobalHotKey(slot) }
                hotKeyPills[slot] = pill
                row.addSubview(pill)
                listCard.addSubview(row)
                y += rowH
            }
        }

        content.frame.size.height = listCard.frame.maxY + 20
    }

    /// 功能旁的链接直达对应的全局热键，普通标签切换仍保留上次查看的子页。
    func revealGlobalShortcuts(_ actions: GlobalHotKeyAction...) {
        if activeTab != .shortcuts { switchTab(.shortcuts) }
        if shortcutSubMode != 0 { switchShortcutSubMode(0, forceRescan: false) }
        var targets = actions.compactMap { hotKeyPills[$0]?.superview }
        if actions.isEmpty, let badge = shortcutAudit.auditButton { targets.append(badge) }
        for target in targets { target.scrollToVisible(target.bounds) }
    }

    func switchShortcutSubMode(_ idx: Int, forceRescan: Bool = true) {
        HotKeyConflictPopover.shared.closeIfShown()
        cancelInlineHotKeyRecording(restoreHotKeys: true)
        let prevIdx = shortcutSubMode
        shortcutSubMode = idx
        shortcutModeSegment.selectedIndex = idx
        globalShortcutsBox.isHidden = (idx != 0)
        canvasShortcutsBox.isHidden = (idx != 1)
        presetPill.isHidden = (idx != 0)
        presetLabel?.isHidden = (idx != 0)
        syncShortcutsResizeMetrics()
        if idx == 0 && forceRescan { _ = rescanHotKeyConflicts() }
        refreshShortcutsPageUI()
        if prevIdx != idx, window?.isVisible == true,
           let target = (idx == 0) ? globalShortcutsBox : canvasShortcutsBox {
            MSnipUITheme.animateTabPageEntrance(target, fromDirection: idx > prevIdx ? 1.0 : -1.0)
        }
    }

    private func resetCurrentShortcutSubMode() {
        cancelInlineHotKeyRecording(restoreHotKeys: true)
        if shortcutSubMode == 0 {
            onAppConfigMutated? { $0.clearCustomHotKeys(); $0.hotKeysEnabled = true }
            _ = rescanHotKeyConflicts()
            hotKeyHintLabel.textColor = GeekTheme.emerald
            hotKeyHintLabel.stringValue = L("✓ 已恢复为当前预设方案默认热键")
        } else {
            onAppConfigMutated? { $0.resetAllCanvasKeys() }
            canvasKeyHintLabel.textColor = GeekTheme.emerald
            canvasKeyHintLabel.stringValue = L("✓ 已恢复全部截图内按键为默认单键")
        }
        refreshShortcutsPageUI()
    }

    func refreshShortcutsPageUI(accessibilityGranted: Bool = RegionDetector.checkAccessibilityPermission(prompt: false)) {
        guard hotKeyEnableSwitch != nil else { return }
        let cfg = appConfigProvider?() ?? AppConfig()
        if Date().timeIntervalSince(shortcutAudit.snapshot.scannedAt) > 2.5 {
            _ = rescanHotKeyConflicts(with: cfg)
        }
        retryPriorityHotKeysIfNeeded(with: cfg, accessibilityGranted: accessibilityGranted)
        let priorityActive = syncPriorityTakeoverStatus(with: cfg, accessibilityGranted: accessibilityGranted)
        hotKeyEnableSwitch.isOn = cfg.hotKeysEnabled
        presetPill.selectedIndex = HotKeyPreset.allCases.firstIndex(of: cfg.hotKeyPreset) ?? 0
        // 改过单项后仍以所选预设为底，只是标出「已改动」；重新选择预设会清掉单项改动
        presetPill.customDisplayTitle = cfg.hasCustomHotKeys ? L("%@ · 已改动", cfg.hotKeyPreset.segmentTitle) : nil
        let failedRegs = (cfg.hotKeysEnabled && !priorityActive) ? (shortcutAudit.failedHotKeyActionsProvider?() ?? []) : []
        var blockingCount = 0
        var warningCount = 0
        for slot in GlobalHotKeyAction.allCases {
            let active = cfg.activeCombo(for: slot)
            let isMod = cfg.globalHotKeyOverrides[slot.rawValue] != nil
            var conflicts = (cfg.hotKeysEnabled && active != nil)
                ? HotKeyConflictScanner.evaluate(combo: active!, for: slot, config: cfg, snapshot: shortcutAudit.snapshot)
                : []
            if active != nil && failedRegs.contains(slot) && !conflicts.contains(where: { $0.severity == .blocking }) {
                conflicts.insert(HotKeyConflict(
                    severity: .blocking,
                    owner: L("系统热键注册"),
                    shortBadge: L("注册失败"),
                    detailMessage: L("常规 Carbon 热键注册被系统拒绝（已被独占），请更换键位或开启下方「冲突时强制优先接管」"),
                    requiresDoublePressConfirm: true
                ), at: 0)
            }
            let top = conflicts.first
            if let sev = top?.severity {
                if sev == .blocking { blockingCount += 1 } else { warningCount += 1 }
            }
            shortcutAudit.rowBadges[slot]?.configure(conflict: top, overridden: priorityActive)
            if let titleLbl = shortcutAudit.rowTitleLabels[slot], let rowW = titleLbl.superview?.bounds.width {
                titleLbl.frame.size.width = (top != nil) ? (rowW - 54 - 274) : (rowW - 54 - 160)
            }
            hotKeyPills[slot]?.configure(
                label: active?.displayString,
                recording: activeRecordingSlot == slot,
                modified: isMod,
                conflict: priorityActive ? nil : top?.severity,
                prompt: L("按下双键…")
            )
        }
        if let btn = shortcutAudit.auditButton {
            let total = blockingCount + warningCount
            if priorityActive && total > 0 {
                btn.title = L("已优先接管 · 查看")
                btn.symbolName = "bolt.shield"
                btn.style = .accent
            } else if blockingCount > 0 {
                btn.title = L("%@ 项冲突 · 查看", total)
                btn.symbolName = "exclamationmark.triangle"
                btn.style = .dangerSoft
            } else if warningCount > 0 {
                btn.title = L("%@ 项预警 · 查看", total)
                btn.symbolName = "exclamationmark.triangle"
                btn.style = .amberSoft
            } else {
                btn.title = L("无冲突")
                btn.symbolName = "checkmark.shield"
                btn.style = .ghost
            }
            let w = max(96, btn.fittingWidth + 8)
            btn.frame = NSRect(x: btn.frame.maxX - w, y: btn.frame.minY, width: w, height: btn.frame.height)
            syncShortcutsResizeMetrics()
        }
        for act in CanvasAction.allCases {
            let k = cfg.canvasKey(for: act)
            canvasKeyPills[act]?.configure(
                label: k.uppercased(),
                recording: activeCanvasRecording == act,
                modified: k != act.defaultKey,
                prompt: L("按单键…")
            )
        }
    }

    private func toggleInlineGlobalHotKey(_ slot: GlobalHotKeyAction) {
        if activeRecordingSlot == slot { cancelInlineHotKeyRecording(restoreHotKeys: true); return }
        activeCanvasRecording = nil
        shortcutAudit.pendingForceCombo = nil
        activeRecordingSlot = slot
        onBeginHotKeyRecording?()
        _ = rescanHotKeyConflicts()
        hotKeyHintLabel.setTextWithTooltip(L("请按下「%@」快捷键（实时检测系统与应用冲突 · Esc 取消 · ⌫ 停用）", slot.title), color: GeekTheme.accent)
        refreshShortcutsPageUI()
    }

    func cancelInlineHotKeyRecording(restoreHotKeys: Bool) {
        let hadGlobal = (activeRecordingSlot != nil)
        let hadCanvas = (activeCanvasRecording != nil)
        guard hadGlobal || hadCanvas else { return }
        activeRecordingSlot = nil
        activeCanvasRecording = nil
        shortcutAudit.pendingForceCombo = nil
        if hadGlobal && restoreHotKeys { onEndHotKeyRecording?() }
        hotKeyHintLabel?.setTextWithTooltip(L("点击键帽录入双键（如 ⌥A、⌃1、F1） · Esc 取消 · ⌫ 停用单项"), color: GeekTheme.inkMuted)
        canvasKeyHintLabel?.setTextWithTooltip(L("点击键帽直接按单键修改（中英文通用 · 冲突自动互换 · ⌫ 恢复默认）"), color: GeekTheme.inkMuted)
        refreshShortcutsPageUI()
    }
}

// MARK: - 画布内快捷键自定义设置卡

/// 设置窗口「截图内按键」子页面构建与全局/画布双模式按键录入路由扩展
extension TranslationSettingsWindow {
    func buildCanvasShortcutsSubPage(in container: GeekFlippedView, cardW: CGFloat) {
        canvasKeyHintLabel = .msnipLabel(L("点击键帽直接按单键修改（中英文通用 · 冲突自动互换 · ⌫ 恢复默认）"), size: 11.5, color: GeekTheme.inkMuted, truncate: .byTruncatingTail)
        canvasKeyHintLabel.toolTip = canvasKeyHintLabel.stringValue
        GeekTheme.placeCentered(canvasKeyHintLabel, x: 44, width: cardW - 32, centerY: 13.0)
        canvasKeyHintLabel.autoresizingMask = [.width]
        container.addSubview(canvasKeyHintLabel)

        let listCard = GeekCardView(frame: NSRect(x: 28, y: 32, width: cardW, height: max(380, container.bounds.height - 46)))
        listCard.autoresizingMask = [.width, .height]
        shortcutAudit.canvasListCard = listCard
        container.addSubview(listCard)

        let scroll = NSScrollView(frame: listCard.bounds.insetBy(dx: 0, dy: 2))
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)

        let headerH: CGFloat = 32, rowH: CGFloat = 44
        let groups = CanvasActionGroup.allCases
        let totalH = CGFloat(groups.count) * headerH + CGFloat(CanvasAction.allCases.count) * rowH + 8
        let docW = scroll.contentSize.width
        let docView = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: docW, height: totalH))
        docView.autoresizingMask = [.width]

        var y: CGFloat = 4
        for (gIdx, group) in groups.enumerated() {
            let hdrBar = GeekFlippedView(frame: NSRect(x: 0, y: y, width: docW, height: headerH))
            hdrBar.autoresizingMask = [.width]
            if gIdx > 0 {
                let div = GeekSurfaceView(frame: NSRect(x: 16, y: 0, width: docW - 32, height: 1), fill: GeekTheme.border)
                div.autoresizingMask = [.width]
                hdrBar.addSubview(div)
            }
            let hdr = NSTextField.msnipLabel(group.title, size: 11.5, weight: .semibold, color: GeekTheme.accent)
            GeekTheme.placeCentered(hdr, x: 16, width: 280, centerY: headerH * 0.5 + 1)
            hdrBar.addSubview(hdr)
            docView.addSubview(hdrBar)
            y += headerH

            let items = CanvasAction.allCases.filter { $0.group == group }
            for (i, act) in items.enumerated() {
                let row = GeekHoverRowView(frame: NSRect(x: 0, y: y, width: docW, height: rowH))
                row.autoresizingMask = [.width]
                if i > 0 {
                    let div = GeekSurfaceView(frame: NSRect(x: 16, y: 0, width: docW - 32, height: 1), fill: GeekTheme.divider)
                    div.autoresizingMask = [.width]
                    row.addSubview(div)
                }
                row.addSubview(GeekCustomDrawView.shortcutBadge(symbol: act.symbol, pointSize: 12.5, frame: NSRect(x: 16, y: 8, width: 28, height: 28)))

                let titleLbl = NSTextField.msnipLabel(act.title, size: 13.5, color: GeekTheme.inkPrimary, truncate: .byTruncatingTail)
                titleLbl.toolTip = act.title
                row.toolTip = act.title
                GeekTheme.placeCentered(titleLbl, x: 54, width: docW - 180, centerY: rowH * 0.5)
                titleLbl.autoresizingMask = [.width]
                row.addSubview(titleLbl)

                let pill = GeekHotKeyPill(frame: NSRect(x: docW - 108, y: 8, width: 92, height: 28))
                pill.autoresizingMask = [.minXMargin]
                pill.toolTip = L("点击后按下任意单字母键修改（默认 %@）", act.defaultKey.uppercased())
                pill.onClick = { [weak self] in self?.toggleInlineCanvasKey(act) }
                canvasKeyPills[act] = pill
                row.addSubview(pill)
                docView.addSubview(row)
                y += rowH
            }
        }
        scroll.documentView = docView
        listCard.addSubview(scroll)
    }

    private func toggleInlineCanvasKey(_ action: CanvasAction) {
        if activeCanvasRecording == action { cancelInlineHotKeyRecording(restoreHotKeys: false); return }
        if activeRecordingSlot != nil {
            activeRecordingSlot = nil
            onEndHotKeyRecording?()
        }
        activeCanvasRecording = action
        canvasKeyHintLabel.textColor = GeekTheme.accent
        canvasKeyHintLabel.stringValue = L("请直接按下「%@」的单键（无需按 ⌘/⌥ · Esc 取消 · ⌫ 恢复默认 %@）", action.title, action.defaultKey.uppercased())
        refreshShortcutsPageUI()
    }

    func handleInlineHotKeyEvent(_ event: NSEvent) -> Bool {
        if shortcutAudit.liveDetective.isListening {
            if event.keyCode == 53 { stopLiveHotKeyProbe(restoreHotKeys: true); return true }
            if let combo = KeyCombo.from(event: event) {
                let cfg = appConfigProvider?() ?? AppConfig(); let snap = shortcutAudit.snapshot
                shortcutAudit.liveDetective.noteLocalKeyPressed(combo) {
                    HotKeyConflictScanner.evaluate(
                        combo: combo, for: nil, config: cfg, snapshot: snap,
                        probeLiveExclusive: true, ignoreDefaultGuesses: true, excludeOwnBindings: true
                    )
                }
                return true
            }
            return false
        }
        if let canvasAct = activeCanvasRecording { return handleCanvasKeyRecordingEvent(event, for: canvasAct) }
        guard let slot = activeRecordingSlot else { return false }
        if event.keyCode == 53 { cancelInlineHotKeyRecording(restoreHotKeys: true); return true }
        if event.keyCode == 51 || event.keyCode == 117 {
            applyGlobalCombo(nil, for: slot)
            hotKeyHintLabel.textColor = GeekTheme.inkSecondary
            hotKeyHintLabel.stringValue = L("已停用「%@」全局热键（可随时点击重新绑定或点右上角恢复默认）", slot.title)
            return true
        }
        guard let combo = KeyCombo.from(event: event) else {
            NSSound.beep()
            hotKeyHintLabel.textColor = GeekTheme.amber
            hotKeyHintLabel.stringValue = L("请按双键组合（如 ⌥A、⌥1、⌘E）或直接按 F1–F19")
            return true
        }
        let cfg = appConfigProvider?() ?? AppConfig()
        let conflicts = HotKeyConflictScanner.evaluate(
            combo: combo,
            for: slot,
            config: cfg,
            snapshot: shortcutAudit.snapshot,
            probeLiveExclusive: true
        )
        if let internalHit = conflicts.first(where: { $0.owner == "Peekly" }) {
            NSSound.beep()
            shortcutAudit.pendingForceCombo = nil
            hotKeyHintLabel.setTextWithTooltip(L("%@，请换一个按键", internalHit.detailMessage), color: GeekTheme.danger)
            return true
        }
        if let top = conflicts.first, top.requiresDoublePressConfirm {
            if shortcutAudit.pendingForceCombo != combo {
                NSSound.beep()
                shortcutAudit.pendingForceCombo = combo
                hotKeyHintLabel.setTextWithTooltip(L("⚠ %@ · 建议换键（再按一次 %@ 强制绑定）", top.detailMessage, combo.displayString), color: (top.severity == .blocking) ? GeekTheme.danger : GeekTheme.amber)
                return true
            }
            shortcutAudit.pendingForceCombo = nil
            applyGlobalCombo(combo, for: slot)
            hotKeyHintLabel.setTextWithTooltip(L("⚠ 已强制设为 %@（%@）", combo.displayString, top.detailMessage), color: GeekTheme.amber)
            return true
        }
        shortcutAudit.pendingForceCombo = nil
        applyGlobalCombo(combo, for: slot)
        if let warn = conflicts.first {
            hotKeyHintLabel.setTextWithTooltip(L("⚠ 已设为 %@ · %@", combo.displayString, warn.detailMessage), color: GeekTheme.amber)
        } else {
            hotKeyHintLabel.setTextWithTooltip(L("✓ 「%@」已设为 %@ · 系统与运行中应用均无冲突", slot.title, combo.displayString), color: GeekTheme.emerald)
        }
        return true
    }

    private func handleCanvasKeyRecordingEvent(_ event: NSEvent, for action: CanvasAction) -> Bool {
        if (54...63).contains(event.keyCode) { return true }
        if event.keyCode == 53 { cancelInlineHotKeyRecording(restoreHotKeys: false); return true }
        if event.keyCode == 51 || event.keyCode == 117 {
            onAppConfigMutated? { $0.resetCanvasKey(for: action) }
            activeCanvasRecording = nil
            canvasKeyHintLabel.textColor = GeekTheme.emerald
            canvasKeyHintLabel.stringValue = L("✓ 「%@」已恢复为默认键 %@", action.title, action.defaultKey.uppercased())
            refreshShortcutsPageUI()
            return true
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.option) || flags.contains(.control) {
            NSSound.beep()
            canvasKeyHintLabel.textColor = GeekTheme.amber
            canvasKeyHintLabel.stringValue = L("截图内快捷键只需按单个字母键（无需按住 ⌘ / ⌥ / ⌃）")
            return true
        }
        guard let token = CanvasAction.singleKeyToken(for: event.keyCode) else {
            NSSound.beep()
            canvasKeyHintLabel.textColor = GeekTheme.amber
            canvasKeyHintLabel.stringValue = L("请使用 A–Z 字母或 ; ' , . \\ 单键（数字 1–9 与方向键已保留）")
            return true
        }
        var swapped: CanvasAction?
        let oldKey = (appConfigProvider?().canvasKey(for: action) ?? action.defaultKey).uppercased()
        onAppConfigMutated? { swapped = $0.setCanvasKey(token, for: action) }
        activeCanvasRecording = nil
        canvasKeyHintLabel.textColor = GeekTheme.emerald
        if let other = swapped {
            canvasKeyHintLabel.stringValue = L("✓ 已设为 %@（原占用项「%@」已自动互换为 %@）", token.uppercased(), other.title, oldKey)
        } else {
            canvasKeyHintLabel.stringValue = L("✓ 「%@」已更新为单键 %@", action.title, token.uppercased())
        }
        refreshShortcutsPageUI()
        return true
    }

    private func applyGlobalCombo(_ combo: KeyCombo?, for slot: GlobalHotKeyAction) {
        onAppConfigMutated? { c in
            if combo != nil { c.hotKeysEnabled = true }
            c.setGlobalCombo(combo, for: slot)
        }
        activeRecordingSlot = nil
        _ = rescanHotKeyConflicts()
        refreshShortcutsPageUI()
    }

    func rescanHotKeyConflicts(with cfg: AppConfig? = nil) -> HotKeyConflictSnapshot {
        let cur = cfg ?? appConfigProvider?() ?? AppConfig()
        let activeCombos = cur.hotKeysEnabled
            ? GlobalHotKeyAction.allCases.compactMap { cur.activeCombo(for: $0) }
            : []
        // 关键：瞬时暂卸 MSnip 自身热键后再做 Carbon 独占探测，彻底杜绝同进程探测撞上自己（-9878 误报）
        let needsSuspend = (activeRecordingSlot == nil && !shortcutAudit.liveDetective.isListening)
        if needsSuspend { onBeginHotKeyRecording?() }
        let snap = HotKeyConflictScanner.scan(probing: activeCombos)
        if needsSuspend { onEndHotKeyRecording?() }
        shortcutAudit.snapshot = snap
        return snap
    }

    func presentHotKeyConflictPopover() {
        guard let anchor = shortcutAudit.auditButton else { return }
        _ = rescanHotKeyConflicts()
        refreshShortcutsPageUI()
        HotKeyConflictPopover.shared.show(
            anchoredTo: anchor,
            configProvider: { [weak self] in self?.appConfigProvider?() ?? AppConfig() },
            snapshotProvider: { [weak self] in self?.shortcutAudit.snapshot ?? .empty },
            isPriorityActiveProvider: { [weak self] in self?.isPriorityTapActiveProvider?() ?? false },
            onRescan: { [weak self] in
                guard let self else { return .empty }
                let snap = self.rescanHotKeyConflicts()
                self.refreshShortcutsPageUI()
                return snap
            },
            onApplyRecommended: { [weak self] slot, combo in
                guard let self else { return }
                self.onAppConfigMutated? { c in c.hotKeysEnabled = true; c.setGlobalCombo(combo, for: slot) }
                _ = self.rescanHotKeyConflicts()
                self.hotKeyHintLabel.setTextWithTooltip(L("✓ 「%@」已更换为零冲突推荐键 %@", slot.title, combo.displayString), color: GeekTheme.emerald)
                self.refreshShortcutsPageUI()
            },
            onApplyBatchRecommended: { [weak self] pairs in
                guard let self else { return }
                self.onAppConfigMutated? { c in
                    c.hotKeysEnabled = true
                    for (slot, combo) in pairs { c.setGlobalCombo(combo, for: slot) }
                }
                _ = self.rescanHotKeyConflicts()
                self.hotKeyHintLabel.setTextWithTooltip(L("✓ 已一键为 %@ 项动作切换为零冲突组合键", pairs.count), color: GeekTheme.emerald)
                self.refreshShortcutsPageUI()
            },
            onDismissDefault: { [weak self] owner, combo in
                guard let self else { return }
                HotKeyConflictScanner.dismissDefaultHint(owner: owner, combo: combo)
                _ = self.rescanHotKeyConflicts()
                self.refreshShortcutsPageUI()
            },
            onRestoreDismissedDefaults: { [weak self] in
                guard let self else { return }
                HotKeyConflictScanner.restoreDismissedDefaultHints()
                _ = self.rescanHotKeyConflicts()
                self.refreshShortcutsPageUI()
            },
            onToggleLiveProbe: { [weak self] in self?.toggleLiveHotKeyProbe() },
            onPopoverClosed: { [weak self] in self?.stopLiveHotKeyProbe(restoreHotKeys: true) }
        )
    }

    func toggleLiveHotKeyProbe() {
        if shortcutAudit.liveDetective.isListening {
            stopLiveHotKeyProbe(restoreHotKeys: true)
            return
        }
        cancelInlineHotKeyRecording(restoreHotKeys: false)
        _ = rescanHotKeyConflicts()
        onBeginHotKeyRecording?()
        HotKeyConflictPopover.shared.setProbingStarted(duration: 10)
        shortcutAudit.liveDetective.start(duration: 10.0) { [weak self] outcome in
            guard let self else { return }
            self.onEndHotKeyRecording?()
            let now = HotKeyConflictPopover.formatTime(Date())
            switch outcome {
            case .appTriggered(let appName, let viaWindow):
                let detail = viaWindow
                    ? L("按下后捕获到「%@」弹出了界面/浮层。可在「%@」设置中改键，或在 Peekly 换用其他组合键。", appName, appName)
                    : L("按下后激活了前台应用「%@」。可在「%@」中关闭该键，或在 Peekly 改用其他组合键。", appName, appName)
                let entry = LiveProbeLogEntry(timeText: now, title: L("🎯 实测命中：由「%@」占用", appName), detail: detail, color: GeekTheme.danger, symbol: "exclamationmark.triangle.fill")
                HotKeyConflictPopover.shared.finishProbing(entry: entry)
                ToastHUD.show(message: L("🎯 实测命中：该快捷键由「%@」占用", appName), subtitle: viaWindow ? L("触发了「%@」浮层窗口", appName) : L("激活了「%@」", appName), essential: true)
            case .localKeyConflict(let combo, let hit):
                let entry = LiveProbeLogEntry(timeText: now, title: L("⚠ %@ 存在系统或通用冲突", combo.displayString), detail: hit.detailMessage, color: GeekTheme.amber, symbol: "exclamationmark.triangle")
                HotKeyConflictPopover.shared.finishProbing(entry: entry)
                ToastHUD.show(message: L("⚠ %@ 存在冲突", combo.displayString), subtitle: hit.detailMessage, essential: true)
            case .localKeyClean(let combo):
                let cleared = HotKeyConflictScanner.dismissMatchingDefaultHints(for: combo, in: self.shortcutAudit.snapshot)
                if cleared > 0 {
                    _ = self.rescanHotKeyConflicts()
                    self.refreshShortcutsPageUI()
                }
                let detail = cleared > 0
                    ? L("未触发任何后台应用，已同步消除 %@ 条对应默认参考预警。", cleared)
                    : L("未触发任何后台应用，且与 macOS 系统热键及通用快捷键均无冲突。")
                let entry = LiveProbeLogEntry(timeText: now, title: L("✓ 实测通过：%@ 可放心使用", combo.displayString), detail: detail, color: GeekTheme.emerald, symbol: "checkmark.shield.fill")
                HotKeyConflictPopover.shared.finishProbing(entry: entry)
                ToastHUD.show(message: L("✓ 实测通过：%@ 未被其他应用占用", combo.displayString), essential: true)
            case .timedOut:
                let entry = LiveProbeLogEntry(timeText: now, title: L("监听已超时（10 秒内未捕获响应）"), detail: L("若刚按了某快捷键却毫无反应，可能是被无窗口的静默系统热键拦截；可点上方「开始按键实测」重试。"), color: GeekTheme.inkSecondary, symbol: "clock")
                HotKeyConflictPopover.shared.finishProbing(entry: entry)
            case .cancelled:
                HotKeyConflictPopover.shared.finishProbing(entry: nil)
            }
        }
    }

    func stopLiveHotKeyProbe(restoreHotKeys: Bool) {
        guard shortcutAudit.liveDetective.isListening else { return }
        shortcutAudit.liveDetective.stop(notify: false)
        if restoreHotKeys { onEndHotKeyRecording?() }
        HotKeyConflictPopover.shared.finishProbing(entry: nil)
    }
}
