import AppKit
import ApplicationServices
import Foundation
import MSnipCore

/// 设置页「识字与翻译」的统一「翻译」卡片（默认引擎 / 目标语言 / 截图展示 / 划词与词典偏好）
extension TranslationSettingsWindow {
    func buildTranslateAndSelectionSections(
        in content: GeekFlippedView,
        cardX: CGFloat, cardW: CGFloat, headerX: CGFloat
    ) {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let segW: CGFloat = 276, segX = cardW - insetX - segW

        // 1) 翻译（聚合截图翻译与划词/文本翻译，顶栏右侧直达划词快捷键）
        let trHdr = NSTextField(labelWithString: L("翻译"))
        trHdr.font = .systemFont(ofSize: 12.0, weight: .semibold); trHdr.textColor = GeekTheme.inkSecondary
        GeekTheme.placeCentered(trHdr, x: headerX, width: 180, centerY: 0)
        content.addSubview(trHdr); ocrLatex.transHeaderLabel = trHdr

        let hkBtn = GeekButton(title: L("绑定快捷键 ›"), style: .ghost)
        hkBtn.toolTip = L("在任意应用中选中文字后按此快捷键直接划词翻译，未选中则打开输入翻译小窗（点击前往「快捷键」修改）")
        hkBtn.autoresizingMask = [.minXMargin]
        hkBtn.onClick = { [weak self] in self?.revealGlobalShortcuts(.textTranslate, .translateReplace) }
        content.addSubview(hkBtn); ocrLatex.textTransHotKeyBtn = hkBtn

        let trCard = GeekCardView(frame: NSRect(x: cardX, y: 0, width: cardW, height: rowH * 8))
        trCard.autoresizingMask = [.width]
        content.addSubview(trCard); ocrLatex.transCard = trCard

        let trEngTip = L("从「模型与服务」池中挑选默认翻译引擎（同时用于截图翻译与划词 / 文本翻译）")
        addRowLabel(L("默认翻译引擎"), y: 0, height: rowH, in: trCard, toolTip: trEngTip)
        let trEngPill = GeekDropdownPill(symbol: "apple.logo", items: [])
        trEngPill.helpText = trEngTip
        trEngPill.frame = NSRect(x: segX, y: ctrlY, width: segW, height: ctrlH)
        trEngPill.autoresizingMask = [.minXMargin]
        trEngPill.onCustomClick = { [weak self] anchor in self?.presentTranslationEngineMenu(anchoredTo: anchor) }
        ocrLatex.transEnginePill = trEngPill; trCard.addSubview(trEngPill)

        trCard.addHairline(atY: rowH)
        addRowLabel(L("默认目标语言"), y: rowH, height: rowH, in: trCard)
        targetLangPill = GeekDropdownPill(symbol: "globe")
        targetLangPill.customDisplayTitle = draft.targetLang.displayName
        targetLangPill.frame = NSRect(x: segX, y: rowH + ctrlY, width: segW, height: ctrlH)
        targetLangPill.autoresizingMask = [.minXMargin]
        targetLangPill.onCustomClick = { [weak self] anchor in self?.presentTargetLanguagePicker(from: anchor) }
        trCard.addSubview(targetLangPill)

        trCard.addHairline(atY: rowH * 2)
        let replaceTip = L("仅用于「翻译并原地替换」。选择反译后，30 分钟内在同一应用回复时优先译回上次原文的语言，否则跟随默认目标语言。")
        addRowLabel(L("原地替换目标语言"), y: rowH * 2, height: rowH, in: trCard, toolTip: replaceTip)
        let replacePill = GeekDropdownPill(symbol: "arrow.left.arrow.right")
        replacePill.helpText = replaceTip
        replacePill.customDisplayTitle = replaceTargetLangTitle
        replacePill.frame = NSRect(x: segX, y: rowH * 2 + ctrlY, width: segW, height: ctrlH)
        replacePill.autoresizingMask = [.minXMargin]
        replacePill.onCustomClick = { [weak self] anchor in self?.presentReplaceTargetLanguagePicker(from: anchor) }
        trCard.addSubview(replacePill); replaceTargetLangPill = replacePill

        ocrLatex.transModeSegment = addSegmentRow(
            L("截图翻译展示方式"), row: 3, width: segW, items: [L("原位译文"), L("双栏面板")],
            tip: L("原位译文：在截图选区内直接悬浮替换译文；双栏面板：打开双栏流式翻译对照窗（按住 ⌥ 点击可临时切换）。只对截图时生效，翻译贴图和长截图总是打开双栏面板"),
            in: trCard
        ) { [weak self] idx in
            self?.onAppConfigMutated? { $0.translateAutoOpenDualPane = (idx == 1) }
        }

        // 划词与文本翻译偏好（并入翻译卡片，保持「翻译 / OCR / LaTeX」三卡片对齐）
        ocrLatex.textPlacementSegment = addSegmentRow(
            L("翻译窗口显示位置"), row: 4, width: segW, items: TextTranslateWindowPlacement.allCases.map(\.title),
            tip: L("跟随鼠标：在划词或光标附近弹出；固定位置：默认在屏幕中央显示，拖动或调宽后自动记忆位置，跨屏时自动居中到当前屏"),
            in: trCard
        ) { [weak self] idx in
            let all = TextTranslateWindowPlacement.allCases
            guard all.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.textTranslatePlacement = all[idx] }
        }

        ocrLatex.selectionBubbleSwitch = addSwitchRow(
            L("选中文字后显示悬浮译标"), row: 5, isOn: true,
            tip: L("需授予「辅助功能」权限。未出现译标时，请选中文字并从菜单栏打开「划词 / 文本翻译」。通过拷贝菜单取得文字后，可在小窗为该应用开启增强划词。"),
            in: trCard
        ) { [weak self] on in
            self?.onAppConfigMutated? { $0.selectionBubbleEnabled = on }
            self?.relayoutOCRLatexCards()
        }

        // 动态权限轻提醒（仅开启悬浮译标且未授「辅助功能」权限时展开）
        let axRow = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: cardW, height: 40))
        axRow.autoresizingMask = [.width]
        let axDiv = GeekSurfaceView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: 1), fill: GeekTheme.divider)
        axDiv.autoresizingMask = [.width]
        axRow.addSubview(axDiv)
        let axBtn = GeekButton(title: L("前往开启"), style: .accent)
        let axBtnW = axBtn.widthFitting(atLeast: 84)
        axBtn.frame = NSRect(x: cardW - insetX - axBtnW, y: 6, width: axBtnW, height: 28)
        axBtn.autoresizingMask = [.minXMargin]
        axBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.accessibility) }
        axRow.addSubview(axBtn)
        let axDot = GeekDotLabel(frame: NSRect(x: insetX, y: 0, width: axBtn.frame.minX - insetX - 10, height: 40))
        axDot.autoresizingMask = [.width]
        axDot.dotColor = GeekTheme.amber
        axDot.text = L("自动划词取词与悬浮译标需要「辅助功能」权限")
        axRow.addSubview(axDot)
        trCard.addSubview(axRow); ocrLatex.selectionAXHintRow = axRow

        (ocrLatex.textAutoMergeRow, ocrLatex.textAutoMergeSwitch) = addDynSwitchRow(
            L("划词时自动合并断行"), cardW: cardW, isOn: draft.autoMergeLineBreaks,
            tip: L("从 PDF、论文或终端划词取词时，自动将多行硬换行合并成连贯段落后再翻译（小窗内可随时点「合并断行」还原）"),
            in: trCard
        ) { [weak self] on in self?.draft.autoMergeLineBreaks = on; self?.persistDraft() }

        (ocrLatex.textDictRow, ocrLatex.textDictSwitch) = addDynSwitchRow(
            L("查词自动显示系统词典"), cardW: cardW,
            tip: L("选中或输入 1–3 个词时，在译文上方同步展示 macOS 内建词典音标与释义"),
            in: trCard, onToggle: bindBoolConfig(\.textTranslateShowDictionary)
        )
    }

    /// 「原地替换目标语言」下拉的显示文字：未单独设置时显示「跟随默认目标语言」
    var replaceTargetLangTitle: String { draft.replaceTargetLang?.displayName ?? L("跟随默认目标语言") }

    func presentReplaceTargetLanguagePicker(from anchor: NSView) {
        LanguagePickerPopover.shared.showReplaceTarget(
            anchoredTo: anchor, current: draft.replaceTargetLang, dark: GeekTheme.isDark
        ) { [weak self] picked in
            guard let self else { return }
            self.commitCurrentFormEdits()
            self.draft.replaceTargetLang = picked
            self.replaceTargetLangPill?.customDisplayTitle = self.replaceTargetLangTitle
            self.persistDraft()
        }
    }

    private func translationProviderSymbol(_ kind: TranslationProviderKind) -> String {
        switch kind {
        case .appleNative:   return "apple.logo"
        case .googleFree:    return "globe"
        case .customWebhook: return "network"
        default:             return kind.isLLMProtocol ? "cpu" : "cloud"
        }
    }

    private func translationProviderSubtitle(_ prof: TranslationProviderProfile) -> String? {
        switch prof.kind {
        case .appleNative: return L("免费离线")
        case .googleFree:  return L("免 Key")
        default:
            if let issue = prof.configurationIssue { return issue.setupStatus ?? L("待填写密钥") }
            if prof.kind.isLLMProtocol {
                let m = prof.model.trimmingCharacters(in: .whitespacesAndNewlines)
                return m.isEmpty ? nil : m
            }
            return L("云翻译")
        }
    }

    func refreshTranslationEnginePill() {
        guard let pill = ocrLatex.transEnginePill else { return }
        let enabled = draft.profiles.filter(\.isEnabled)
        ocrLatex.translationProfiles = enabled
        if let active = draft.resolvedActiveProfile {
            pill.symbolName = translationProviderSymbol(active.kind)
            pill.customDisplayTitle = active.displayName
        } else {
            pill.symbolName = "cpu"
            pill.customDisplayTitle = L("暂无可用服务")
        }
    }

    func selectTranslationEngine(profileID pickedID: UUID) {
        guard draft.profiles.contains(where: { $0.id == pickedID && $0.unreadyReason == nil }) else { return }
        let prevOCRProf = resolvedVisionProfileID(for: .ocr)
        let prevLatexProf = resolvedVisionProfileID(for: .latex)
        let previous = draft.activeProfileID
        draft.activeProfileID = pickedID
        guard persistDraft() else {
            draft.activeProfileID = previous
            refreshSaveStatus()
            return
        }
        if let row = draft.profiles.firstIndex(where: { $0.id == pickedID }) {
            // 「模型与服务」页按需构建，没打开过时服务列表还不存在：只记下选中行，打开该页时按它显示
            if let table = tableView {
                table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            } else {
                selectedIndex = row
            }
        }
        if ocrLatex.hasLoadedConfigs {
            if ocrLatex.ocrConfig.engineKind == .visionLLM {
                clearIncompatibleVisionOverrideIfNeeded(for: .ocr, previousProfileID: prevOCRProf)
            }
            if ocrLatex.latexConfig.engineKind == .autoVisionLLM {
                clearIncompatibleVisionOverrideIfNeeded(for: .latex, previousProfileID: prevLatexProf)
            }
            saveOCRAndLatexConfigs()
        }
        refreshTranslationEnginePill()
        syncOCRLatexEnginePills()
    }

    func presentTranslationEngineMenu(anchoredTo anchor: NSView) {
        let enabled = draft.profiles.filter(\.isEnabled)
        ocrLatex.translationProfiles = enabled
        let activeID = draft.resolvedActiveProfile?.id

        let builtins = enabled.filter { $0.kind == .appleNative || $0.kind == .googleFree }
        let llms = enabled.filter { $0.kind.isLLMProtocol }
        let clouds = enabled.filter { $0.kind != .appleNative && $0.kind != .googleFree && !$0.kind.isLLMProtocol }

        var items: [MSnipOptionItem] = []
        func appendGroup(_ headerID: String, title: String, list: [TranslationProviderProfile]) {
            guard !list.isEmpty else { return }
            items.append(MSnipOptionItem(id: headerID, title: title, isSectionHeader: true))
            for prof in list {
                items.append(MSnipOptionItem(
                    id: "tr:\(prof.id.uuidString)",
                    title: prof.displayName,
                    subtitle: translationProviderSubtitle(prof),
                    symbol: translationProviderSymbol(prof.kind),
                    isSelected: prof.id == activeID,
                    isEnabled: prof.isConfiguredReady
                ))
            }
        }
        appendGroup("sec:builtin", title: L("内置与免 Key"), list: builtins)
        appendGroup("sec:llm", title: L("AI 大模型"), list: llms)
        appendGroup("sec:cloud", title: L("专用翻译接口"), list: clouds)
        if items.isEmpty {
            items.append(MSnipOptionItem(id: "action:manage", title: L("暂无可用服务"), symbol: "plus.circle"))
        }

        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: anchor, dark: GeekTheme.isDark, items: items,
            footer: MSnipOptionFooterAction(title: L("管理「模型与服务」…"), symbol: "slider.horizontal.3") { [weak self] in
                self?.switchTab(.translation)
            },
            minWidth: max(300, anchor.bounds.width), maxWidth: 420, maxListHeight: 400
        ) { [weak self] _, picked in
            guard let self else { return }
            if picked.id == "action:manage" { self.switchTab(.translation); return }
            if picked.id.hasPrefix("tr:"), let uuid = UUID(uuidString: String(picked.id.dropFirst(3))) {
                self.selectTranslationEngine(profileID: uuid)
                GeekAccessibility.announceValueChange(anchor)
            }
        }
    }

    func refreshTextTranslateHotKeyBadge() {
        guard let btn = ocrLatex.textTransHotKeyBtn, let card = ocrLatex.transCard else { return }
        let cfg = appConfigProvider?() ?? AppConfig()
        let combo = cfg.hotKeysEnabled ? cfg.activeCombo(for: .textTranslate)?.displayString : nil
        btn.title = combo.map { L("划词快捷键 · %@ ›", $0) } ?? L("绑定快捷键 ›")
        let btnW = btn.widthFitting(atLeast: 96)
        btn.frame.size = NSSize(width: btnW, height: 24)
        btn.frame.origin.x = card.frame.maxX - 16 - btnW
    }

    func layoutTranslateSection(topY startY: CGFloat) -> CGFloat {
        guard let trCard = ocrLatex.transCard else { return startY }
        if let hdr = ocrLatex.transHeaderLabel {
            GeekTheme.placeCentered(hdr, x: trCard.frame.minX + 16, width: 180, centerY: startY + 8.0)
        }
        if let btn = ocrLatex.textTransHotKeyBtn {
            refreshTextTranslateHotKeyBadge()
            btn.frame.origin.y = startY - 4
        }
        trCard.frame.origin.y = startY + 24

        let showAXHint = (ocrLatex.selectionBubbleSwitch?.isOn == true) && !AXIsProcessTrusted()
        let rows: [(GeekFlippedView?, Bool)] = [
            (ocrLatex.selectionAXHintRow, showAXHint),
            (ocrLatex.textAutoMergeRow, true),
            (ocrLatex.textDictRow, true)
        ]
        var y: CGFloat = 44 * 6
        for (row, vis) in rows {
            row?.isHidden = !vis
            if vis, let r = row { r.frame.origin.y = y; y += r.frame.height }
        }
        trCard.frame.size.height = y
        return trCard.frame.maxY
    }
}
