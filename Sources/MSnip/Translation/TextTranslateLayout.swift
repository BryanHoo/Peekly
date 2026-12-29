import AppKit
import Foundation
import MSnipCore

/// 独立纯文本翻译浮窗的紧凑视图树、多引擎卡片组与按内容智能弹性排版扩展
@MainActor
extension TextTranslateWindowController {
    func buildSubtree(in root: NSView) {
        modeBar = TextTranslateModeBar()
        modeBar.selectedMode = selectedMode
        modeBar.onSelectMode = { [weak self] mode in self?.selectMode(mode) }
        root.addSubview(modeBar)

        pinBtn = ResultWindowChrome.addPill(symbol: isPinned ? "pin.fill" : "pin", a11y: L("固定窗口"), in: root) { [weak self] in self?.togglePin() }
        themeBtn = ResultWindowChrome.addPill(symbol: ResultWindowChrome.prefersDarkAppearance ? "sun.max" : "moon", a11y: L("切换深浅外观"), in: root) {
            AppAppearanceCoordinator.shared.toggleDarkLight()
        }
        ResultWindowChrome.syncThemeButton(themeBtn, dark: ResultWindowChrome.prefersDarkAppearance)
        historyBtn = ResultWindowChrome.addPill(symbol: "clock", tip: L("查看本次启动后的最近翻译记录"), a11y: L("翻译历史"), in: root) { [weak self] in self?.showHistoryMenu() }
        settingsBtn = ResultWindowChrome.addPill(symbol: "slider.horizontal.3", tip: L("前往「设置 → 模型与服务」配置翻译引擎"), a11y: L("翻译设置"), in: root) { [weak self] in
            self?.isSuppressingAutoClose = true
            self?.onOpenSettings?()
        }

        // 两组控件各自共用一块底板，弹窗依然锚定在原来的语种 / 引擎按钮上。
        languageGroup = GeekCustomDrawView(passThrough: true)
        engineGroup = GeekCustomDrawView(passThrough: true)
        root.addSubview(languageGroup)
        root.addSubview(engineGroup)
        sourceLangPill = LightDropdownPill()
        sourceLangPill.fontSize = 11
        sourceLangPill.toolTip = L("选择源语种（默认自动检测；手动指定可避免短词误判）")
        sourceLangPill.setAccessibilityLabel(L("源语种"))
        sourceLangPill.onCustomClick = { [weak self] anchor in
            guard let self else { return }
            LanguagePickerPopover.shared.showSource(
                anchoredTo: anchor, current: self.selectedSourceLang, dark: ResultWindowChrome.prefersDarkAppearance
            ) { [weak self] picked in
                guard let self else { return }
                self.selectedSourceLang = picked
                self.sourceLangPill.customDisplayTitle = picked.shortDisplayName
                self.triggerTranslationIfNonEmpty()
            }
        }
        root.addSubview(sourceLangPill)

        swapLangBtn = ResultWindowChrome.addPill(symbol: "arrow.left.arrow.right", height: 22, tip: L("互换源语种与目标语种"), a11y: L("互换语种"), in: root) { [weak self] in self?.swapLanguages() }

        targetLangPill = LightDropdownPill()
        targetLangPill.fontSize = 11
        targetLangPill.toolTip = L("选择目标语种或输入自定义风格")
        targetLangPill.setAccessibilityLabel(L("目标语种"))
        targetLangPill.onCustomClick = { [weak self] anchor in
            guard let self else { return }
            LanguagePickerPopover.shared.show(
                anchoredTo: anchor, current: self.selectedTargetLang, dark: ResultWindowChrome.prefersDarkAppearance
            ) { [weak self] picked in
                guard let self else { return }
                self.selectedTargetLang = picked
                self.targetLangPill.customDisplayTitle = picked.shortDisplayName
                TranslationService.shared.updateSettings { $0.targetLang = picked }
                self.triggerTranslationIfNonEmpty()
            }
        }
        root.addSubview(targetLangPill)

        enginePill = LightDropdownPill()
        enginePill.fontSize = 11
        enginePill.toolTip = L("切换当前翻译引擎（点击右侧图标可勾选多引擎并行对照）")
        enginePill.setAccessibilityLabel(L("翻译引擎"))
        enginePill.onSelect = { [weak self] idx in
            guard let self else { return }
            let list = TranslationService.shared.selectableProfiles
            guard list.indices.contains(idx) else { return }
            let pid = list[idx].id
            self.selectedEngineID = pid
            self.compareProfileIDs = []
            TranslationService.shared.updateSettings {
                $0.activeProfileID = pid
                $0.compareProfileIDs = []
            }
            self.rebuildResultCards()
            self.syncControlsFromState()
            self.relayoutContent(autoAdjustHeight: true)
            self.triggerTranslationIfNonEmpty()
        }
        root.addSubview(enginePill)

        compareBtn = ResultWindowChrome.addPill(
            symbol: "square.split.1x2", height: 22,
            tip: L("多引擎并行对照：勾选 2–%@ 个已启用服务同屏对比结果", CompareEngineSelection.maxParallelCount),
            a11y: L("多引擎并行对照"), in: root
        ) { [weak self] in
            guard let self else { return }
            self.showCompareProfilesMenu(anchoredTo: self.compareBtn)
        }

        // 辅助功能权限轻提醒栏
        axBanner = NSView()
        axBanner.styleRoundedLayer(radius: 7)
        axBanner.isHidden = true
        axBannerLabel = ResultWindowChrome.makeLabel(L("开启「辅助功能」后支持自动划词取词与一键回填"), size: 10.5, weight: .medium, color: ResultTheme.inkPrimary)
        axBannerLabel.lineBreakMode = .byTruncatingTail
        axBanner.addSubview(axBannerLabel)
        axGrantBtn = ResultWindowChrome.addPill(L("前往授权 ›"), height: 20, fontSize: 10.5, in: axBanner) { [weak self] in
            self?.isSuppressingAutoClose = true
            self?.onOpenAccessibilityGuide?()
        }
        root.addSubview(axBanner)

        // 原文卡片，标题栏与译文使用相同的图标和留白。
        let srcCard = TextCardView(cornerRadius: 10)
        sourceCard = srcCard
        sourceHeaderLabel = ResultWindowChrome.makeLabel(L("原文"), size: 10.5, weight: .semibold, color: ResultTheme.inkSecondary)
        sourceCard.addSubview(sourceHeaderLabel)
        sourceCountLabel = ResultWindowChrome.makeLabel("", size: 10, weight: .regular, color: ResultTheme.inkMuted)
        sourceCard.addSubview(sourceCountLabel)

        mergeLinesBtn = ResultWindowChrome.addPill(
            L("合并断行"), symbol: "text.alignleft", height: 18, fontSize: 10.5,
            tip: L("智能合并 PDF 与终端复制产生的硬换行"), in: sourceCard
        ) { [weak self] in self?.toggleMergeLineBreaks() }
        splitCodeBtn = ResultWindowChrome.addPill(
            symbol: "curlybraces", height: 18, tip: L("拆分驼峰与下划线标识符（便于查代码词义）"),
            a11y: L("拆分代码标识符"), in: sourceCard
        ) { [weak self] in self?.applySplitCodeIdentifiers() }
        sourceSpeakBtn = ResultWindowChrome.addPill(
            symbol: "speaker.wave.2", height: 18, tip: L("朗读原文"), a11y: L("朗读原文"), in: sourceCard
        ) { [weak self] in
            guard let self else { return }
            self.speechPronouncer.toggleSpeak(
                text: self.sourceTextView.string,
                ownerID: "source",
                preferredLanguageCode: self.selectedSourceLang.isAuto ? nil : self.selectedSourceLang.rawValue
            )
        }

        clearBtn = ResultWindowChrome.addPill(symbol: "xmark.circle", height: 18, tip: L("清空原文"), a11y: L("清空原文"), in: sourceCard) { [weak self] in self?.clearInput() }

        let translateSymbol: String = {
            if #available(macOS 15.0, *) { return "translate" }
            return "character.bubble"
        }()
        translateNowBtn = ResultWindowChrome.addPill(symbol: translateSymbol, height: 18, tip: L("立即翻译 (↩)"), a11y: L("立即翻译"), in: sourceCard) { [weak self] in self?.triggerTranslation(forceRefresh: true) }
        translateNowBtn.isToggledOn = true
        for button in [pinBtn!, themeBtn!, historyBtn!, settingsBtn!, swapLangBtn!, compareBtn!,
                       mergeLinesBtn!, splitCodeBtn!, sourceSpeakBtn!, clearBtn!, translateNowBtn!] {
            button.isBorderless = true
        }
        for dropdown in [sourceLangPill!, targetLangPill!, enginePill!] { dropdown.isBorderless = true }

        let (srcScroll, srcTV) = makeSourceEditor()
        srcTV.delegate = self
        sourceScrollView = srcScroll
        sourceTextView = srcTV
        srcCard.targetTextView = srcTV
        sourceCard.addSubview(srcScroll)

        sourcePlaceholderLabel = PassThroughLabel(labelWithString: L("输入或粘贴文字，按 ↩ 翻译（⇧↩ 换行）"))
        sourcePlaceholderLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        sourcePlaceholderLabel.textColor = ResultTheme.inkMuted
        sourcePlaceholderLabel.lineBreakMode = .byTruncatingTail
        sourceCard.addSubview(sourcePlaceholderLabel)
        srcTV.textStorage?.delegate = self
        root.addSubview(sourceCard)

        // 原生系统词典释义卡（仅查词命中时出现）
        dictionaryCard = DictionaryCardView(frame: .zero)
        dictionaryCard.isHidden = true
        dictionaryCard.onSpeak = { [weak self] word in
            guard let self else { return }
            self.speechPronouncer.toggleSpeak(
                text: word,
                ownerID: "dict",
                preferredLanguageCode: self.selectedSourceLang.isAuto ? nil : self.selectedSourceLang.rawValue
            )
        }
        dictionaryCard.onDismiss = { [weak self] in
            guard let self else { return }
            self.currentDictEntry = nil
            self.dictionaryCard.isHidden = true
            self.relayoutContent(autoAdjustHeight: true)
        }
        root.addSubview(dictionaryCard)

        // 译文卡片滚动容器（单引擎无冗余滚动条，多引擎并行时垂直堆叠平滑滚动）
        let rScroll = NSScrollView(frame: .zero)
        rScroll.configureOverlayScroll()
        let doc = GeekFlippedView(frame: .zero)
        rScroll.documentView = doc
        resultsScrollView = rScroll
        resultsDocView = doc
        root.addSubview(rScroll)

        // 底部动作条
        hintLabel = ResultWindowChrome.makeLabel(L("↩ 翻译 · ⇧↩ 换行"), size: 10.5, weight: .regular, color: ResultTheme.inkMuted)
        hintLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(hintLabel)
        selectionRuleButton = OCRPillButton(title: "", height: 22, fontSize: 11)
        selectionRuleButton.isHidden = true
        root.addSubview(selectionRuleButton)

        pasteBackBtn = ResultWindowChrome.addPill(
            L("回填"), height: 24, fontSize: 11,
            tip: L("将译文直接粘贴回呼出前的应用选区或光标处"), in: root
        ) { [weak self] in self?.performPasteBack() }
        pasteBackBtn.shortcutHint = "⌥↩"

        copyBtn = ResultWindowChrome.addPill(
            L("复制"), primary: true, height: 24, fontSize: 11,
            tip: L("复制当前译文到剪贴板 (⌘↩)"), in: root
        ) { [weak self] in self?.copyActiveResult(closeAfterIfUnpinned: false) }
        copyBtn.shortcutHint = "⌘↩"
    }

    func rebuildResultCards() {
        for old in resultCards { old.removeFromSuperview() }
        resultCards.removeAll()

        let parallel = modeCompareProfiles
        let isPar = parallel.count >= 2
        if isPar {
            for profile in parallel {
                let card = makeResultCard(
                    cardKey: profile.id.uuidString,
                    profileID: profile.id,
                    title: profile.displayName,
                    isParallel: true
                )
                resultCards.append(card)
                resultsDocView.addSubview(card)
            }
        } else {
            let solo = soloParallelProfile
            let card = makeResultCard(
                cardKey: solo?.id.uuidString ?? "primary",
                profileID: solo?.id,
                title: solo?.displayName ?? selectedMode.title,
                isParallel: false
            )
            resultCards.append(card)
            resultsDocView.addSubview(card)
        }
        if let first = resultCards.first {
            if selectedResultCardKey == nil || !resultCards.contains(where: { $0.cardKey == selectedResultCardKey }) {
                selectedResultCardKey = first.cardKey
            }
        }
        updateResultCardSelectionBorder()
        applyWindowTheme(dark: ResultWindowChrome.prefersDarkAppearance)
        resultsScrollView.contentView.scroll(to: .zero)
        resultsScrollView.reflectScrolledClipView(resultsScrollView.contentView)
    }

    private func makeResultCard(cardKey: String, profileID: UUID?, title: String, isParallel: Bool) -> TranslationResultCardView {
        let card = TranslationResultCardView(
            cardKey: cardKey, profileID: profileID, title: title, isParallel: isParallel, fontSize: editorFontSize
        )
        card.onSelectCard = { [weak self] in
            self?.selectedResultCardKey = cardKey
            self?.updateResultCardSelectionBorder()
        }
        card.onToggleCollapse = { [weak self] in
            self?.relayoutContent(autoAdjustHeight: true)
        }
        card.onContentHeightChanged = { [weak self] in
            self?.relayoutContent(autoAdjustHeight: true)
        }
        card.onSpeak = { [weak self] text in
            guard let self else { return }
            let hint: String? = (self.selectedTargetLang == .autoZhEn || self.selectedTargetLang.isCustom)
                ? nil
                : self.selectedTargetLang.rawValue
            self.speechPronouncer.toggleSpeak(text: text, ownerID: cardKey, preferredLanguageCode: hint)
        }
        card.onCopy = { [weak self] text in
            self?.copyTextWithFeedback(text)
        }
        card.onRetranslate = { [weak self, weak card] in
            guard let self, let card else { return }
            self.retranslateSingleCard(card)
        }
        return card
    }

    private func updateResultCardSelectionBorder() {
        let dark = ResultWindowChrome.prefersDarkAppearance
        for card in resultCards {
            card.isSelectedCard = (card.cardKey == selectedResultCardKey)
            card.applyTheme(dark: dark)
        }
    }

    private func makeSourceEditor() -> (NSScrollView, NSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 80))
        scroll.configureOverlayScroll()

        let tv = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.configurePlainEditor(
            minHeight: 40, font: .systemFont(ofSize: editorFontSize), textColor: ResultTheme.text,
            inset: NSSize(width: 3, height: 7), lineSpacing: 4.0
        )
        scroll.documentView = tv
        return (scroll, tv)
    }

    func relayoutContent(autoAdjustHeight: Bool = false) {
        guard let win = window, let root = win.contentView else { return }
        let pad: CGFloat = 12
        let isDenseParallel = resultCards.count >= 4
        let topH: CGFloat = 32, rowH: CGFloat = 22, botH: CGFloat = 34, cardGap: CGFloat = isDenseParallel ? 5 : 7
        let axH: CGFloat = needsAccessibilityBanner ? (28 + 7) : 0
        let chromeH = topH + 1 + rowH + 7 + axH + botH

        let contentW = root.bounds.width - pad * 2
        let srcTextH = TextCardMetrics.measureTextViewHeight(
            sourceTextView,
            forCardWidth: contentW,
            fallbackFontSize: editorFontSize,
            fallbackLineSpacing: 4.0
        )
        let dictTextH: CGFloat? = (!dictionaryCard.isHidden && currentDictEntry != nil)
            ? dictionaryCard.measuredTextHeight(forCardWidth: contentW)
            : nil
        let resTextHeights = resultCards.map { $0.measuredTextHeight(forCardWidth: contentW) }
        let collapsedIndices = resultCards.enumerated().compactMap { $0.element.isCollapsed ? $0.offset : nil }

        let screen = win.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleH = screen?.visibleFrame.height ?? 860
        let maxWinH: CGFloat = isDenseParallel
            ? min(820, visibleH * 0.88)
            : min(680, visibleH * 0.80)
        let plan = TextTranslateAutoHeightPlan.compute(
            chromeHeight: chromeH,
            sourceContentHeight: srcTextH,
            dictionaryContentHeight: dictTextH,
            resultContentHeights: resTextHeights,
            collapsedResultIndices: collapsedIndices,
            cardHeaderHeight: 24,
            cardGap: cardGap,
            minWindowHeight: 240,
            maxWindowHeight: maxWinH
        )

        // 自动弹性高度：保持窗口顶边锚定不动，向下平滑延展；下拉弹窗展开期间暂缓改变父窗尺寸，防止 AppKit 子弹窗随父窗原点偏移错位
        let popoverBlockingResize = MSnipOptionPopover.shared.isActive || LanguagePickerPopover.shared.isShown
        if autoAdjustHeight && !userManuallyResized && abs(win.frame.height - plan.windowHeight) >= 6 {
            if popoverBlockingResize {
                pendingAutoHeightAfterPopover = true
            } else {
                pendingAutoHeightAfterPopover = false
                var nextFrame = win.frame
                let topEdge = nextFrame.maxY
                nextFrame.size.height = plan.windowHeight
                nextFrame.origin.y = topEdge - plan.windowHeight
                if let vf = screen?.visibleFrame {
                    if nextFrame.minY < vf.minY + 12 { nextFrame.origin.y = vf.minY + 12 }
                    if nextFrame.maxY > vf.maxY - 12 { nextFrame.origin.y = vf.maxY - 12 - nextFrame.height }
                }
                isProgrammaticResize = true
                win.setFrame(nextFrame.integral, display: true, animate: false)
                isProgrammaticResize = false
            }
        }

        let W = root.bounds.width, H = root.bounds.height
        let finalContentW = W - pad * 2
        ResultWindowChrome.alignTrafficLights(in: win, barHeight: topH, customX: [pad])

        // 1) 轻巧顶栏：[●] [翻译 | 润色 | 纠错 | 解释] ... [⚙][⏱][☀][📌]
        let topBtnY = round(H - topH + (topH - 20) * 0.5)
        var rightX = W - pad
        for btn in [pinBtn!, themeBtn!, historyBtn!, settingsBtn!] {
            let sz = btn.intrinsicContentSize
            rightX -= sz.width
            btn.frame = NSRect(x: rightX, y: topBtnY, width: sz.width, height: sz.height)
            rightX -= ResultControlSpacing.tools
        }
        let modeX = pad + 20
        let modeW = min(modeBar.intrinsicContentSize.width, max(120, rightX - modeX - 6))
        modeBar.frame = NSRect(x: modeX, y: topBtnY, width: modeW, height: 20)

        // 2) 紧凑语种与引擎行（含并行对比图标按钮，左右与卡片边界严丝合缝）
        let rowY = H - topH - rowH - 1
        let swapW: CGFloat = 22, cmpW: CGFloat = 22, smallGap = ResultControlSpacing.tools, groupGap: CGFloat = 10
        let pillsSpan = max(170, finalContentW - swapW - cmpW - smallGap * 2 - groupGap - 3)
        // 最窄窗口也为英文 Auto-detect 留出文字、内边距和下拉箭头的位置。
        let srcW = max(86, round(pillsSpan * 0.25))
        let dstW = round(pillsSpan * 0.26)
        let engW = pillsSpan - srcW - dstW
        sourceLangPill.frame = NSRect(x: pad, y: rowY, width: srcW, height: rowH)
        swapLangBtn.frame = NSRect(x: sourceLangPill.frame.maxX + smallGap, y: rowY, width: swapW, height: rowH)
        targetLangPill.frame = NSRect(x: swapLangBtn.frame.maxX + smallGap, y: rowY, width: dstW, height: rowH)
        languageGroup.frame = sourceLangPill.frame.union(targetLangPill.frame)
        enginePill.frame = NSRect(x: languageGroup.frame.maxX + groupGap, y: rowY, width: engW, height: rowH)
        compareBtn.frame = NSRect(x: enginePill.frame.maxX, y: rowY + 1, width: cmpW, height: rowH - 2)
        engineGroup.frame = NSRect(x: enginePill.frame.minX, y: rowY, width: engW + cmpW + 3, height: rowH)

        var availTopY = rowY - 7

        // 3) 可选辅助功能提示条
        if needsAccessibilityBanner {
            let bh: CGFloat = 28
            axBanner.isHidden = false
            axBanner.frame = NSRect(x: pad, y: availTopY - bh, width: finalContentW, height: bh)
            let gsz = axGrantBtn.intrinsicContentSize
            axGrantBtn.frame = NSRect(x: finalContentW - gsz.width - 5, y: round((bh - gsz.height) * 0.5), width: gsz.width, height: gsz.height)
            ResultWindowChrome.placeCenteredNonFlipped(axBannerLabel, x: 12, width: max(40, axGrantBtn.frame.minX - 18), centerY: bh * 0.5)
            availTopY = axBanner.frame.minY - 7
        } else {
            axBanner.isHidden = true
        }

        // 4) 按当前窗口实际高度分配原文卡 / 词典卡 / 译文卡区
        let bodyBottomY = botH
        let totalBodyH = max(140, availTopY - bodyBottomY)
        let showDict = (!dictionaryCard.isHidden && currentDictEntry != nil)
        let gapCount = 1 + (showDict ? 1 : 0)
        let netBodyH = max(120, totalBodyH - CGFloat(gapCount) * cardGap)

        let srcH: CGFloat
        let dictH: CGFloat
        let resAreaH: CGFloat
        let srcMinH: CGFloat = isDenseParallel ? 66 : 72
        if !userManuallyResized {
            srcH = min(plan.sourceCardHeight, max(srcMinH, netBodyH - (showDict ? 66 : 0) - 60))
            dictH = showDict ? min(plan.dictionaryCardHeight, max(66, netBodyH - srcH - 60)) : 0
            resAreaH = max(60, netBodyH - srcH - dictH)
        } else {
            dictH = showDict ? min(isDenseParallel ? 96 : 112, max(66, round(netBodyH * 0.22))) : 0
            let srcShare: CGFloat = isDenseParallel ? 0.28 : 0.38
            srcH = max(srcMinH, round((netBodyH - dictH) * srcShare))
            resAreaH = max(60, netBodyH - dictH - srcH)
        }

        let cardHeaderH: CGFloat = 24
        sourceCard.frame = NSRect(x: pad, y: availTopY - srcH, width: finalContentW, height: srcH)
        let hdrY = srcH - cardHeaderH
        let headerCenterY = hdrY + cardHeaderH * 0.5 - 2
        var sRightX = finalContentW - 5
        let miniBtnY = round(headerCenterY - 9)
        for btn in [translateNowBtn!, clearBtn!, sourceSpeakBtn!, splitCodeBtn!, mergeLinesBtn!] {
            let sz = btn.intrinsicContentSize
            sRightX -= sz.width
            btn.frame = NSRect(x: sRightX, y: miniBtnY, width: sz.width, height: sz.height)
            sRightX -= ResultControlSpacing.tools
        }
        sourceHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(sourceHeaderLabel, x: 12, width: sourceHeaderLabel.frame.width + 2, centerY: headerCenterY)
        sourceCountLabel.sizeToFit()
        let cntX = sourceHeaderLabel.frame.maxX + 6
        ResultWindowChrome.placeCenteredNonFlipped(sourceCountLabel, x: cntX, width: max(0, min(sourceCountLabel.frame.width + 2, sRightX - cntX - 4)), centerY: headerCenterY)

        sourceScrollView.frame = NSRect(x: 4, y: 2, width: finalContentW - 8, height: max(36, hdrY - 3))
        (sourceCard as? TextCardView)?.bodyMaxY = hdrY
        TextCardMetrics.syncTextViewBounds(sourceTextView, in: sourceScrollView)
        sourcePlaceholderLabel.sizeToFit()
        sourcePlaceholderLabel.frame = NSRect(
            x: 12,
            y: max(6, sourceScrollView.frame.maxY - sourcePlaceholderLabel.frame.height - 7),
            width: max(40, finalContentW - 24),
            height: sourcePlaceholderLabel.frame.height
        )

        var cursorTop = sourceCard.frame.minY - cardGap
        if showDict {
            dictionaryCard.frame = NSRect(x: pad, y: cursorTop - dictH, width: finalContentW, height: dictH)
            dictionaryCard.layoutCard()
            cursorTop = dictionaryCard.frame.minY - cardGap
        }

        // 5) 译文区：单引擎满铺无冗余滚动；多引擎并行卡片按真实内容完整展开且透传滚轮，
        //    整片译文区只保留右侧这一条外层主滚动条（落在右侧留白里，不压住卡片右上角按钮）
        let scrollerGutter = pad
        resultsScrollView.scrollerInsets = NSEdgeInsets(top: 2, left: 0, bottom: 2, right: 1)
        resultsScrollView.frame = NSRect(x: pad, y: bodyBottomY, width: finalContentW + scrollerGutter, height: resAreaH)
        if resultCards.count == 1, let single = resultCards.first {
            resultsScrollView.hasVerticalScroller = false
            resultsDocView.frame = NSRect(x: 0, y: 0, width: finalContentW + scrollerGutter, height: resAreaH)
            single.frame = NSRect(x: 0, y: 0, width: finalContentW, height: resAreaH)
            single.layoutCard()
            resultsScrollView.reflectScrolledClipView(resultsScrollView.contentView)
        } else {
            resultsScrollView.hasVerticalScroller = true
            var cardHeights: [CGFloat] = resultCards.enumerated().map { idx, _ in
                idx < plan.perResultCardHeights.count ? plan.perResultCardHeights[idx] : 66
            }
            let gaps = CGFloat(max(0, resultCards.count - 1)) * cardGap
            let stackedH = cardHeights.reduce(0, +) + gaps
            // 放得下时只把多出的高度平分给未折叠的展开卡片，已折叠卡片维持紧凑标题条
            let expandedIndices = resultCards.indices.filter { !resultCards[$0].isCollapsed }
            if stackedH < resAreaH, !expandedIndices.isEmpty {
                let extra = floor((resAreaH - stackedH) / CGFloat(expandedIndices.count))
                for idx in expandedIndices { cardHeights[idx] += extra }
            }
            let totalH = max(resAreaH, cardHeights.reduce(0, +) + gaps)
            resultsDocView.frame = NSRect(x: 0, y: 0, width: finalContentW + scrollerGutter, height: totalH)
            var y: CGFloat = 0
            for (idx, card) in resultCards.enumerated() {
                let h = cardHeights[idx]
                card.frame = NSRect(x: 0, y: y, width: finalContentW, height: h)
                card.layoutCard()
                y += h + cardGap
            }
            let maxScrollY = max(0, totalH - resAreaH)
            let curY = resultsScrollView.contentView.bounds.origin.y
            if curY > maxScrollY {
                resultsScrollView.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
            }
            resultsScrollView.reflectScrolledClipView(resultsScrollView.contentView)
            // 刚出现超出一屏的内容时闪一下滚动条，提示下面还有引擎结果
            let overflows = totalH > resAreaH + 1
            if overflows && !resultsOverflowHinted { resultsScrollView.flashScrollers() }
            resultsOverflowHinted = overflows
        }

        // 6) 紧凑底栏
        let botBtnY = round((botH - 24) * 0.5)
        let cpSz = copyBtn.intrinsicContentSize
        copyBtn.frame = NSRect(x: W - pad - cpSz.width, y: botBtnY, width: cpSz.width, height: 24)
        var leftEdgeX = copyBtn.frame.minX - 8
        if !pasteBackBtn.isHidden {
            let pbSz = pasteBackBtn.intrinsicContentSize
            pasteBackBtn.frame = NSRect(x: copyBtn.frame.minX - pbSz.width - ResultControlSpacing.actions, y: botBtnY, width: pbSz.width, height: 24)
            leftEdgeX = pasteBackBtn.frame.minX - 8
        }
        // 复用底栏左侧，复制成功等短时反馈优先，避免最窄窗口挤压回填和复制按钮。
        let showRule = selectionRule != nil && copyFeedbackWork == nil && !needsAccessibilityBanner
        selectionRuleButton.isHidden = !showRule
        hintLabel.isHidden = showRule
        if showRule {
            let size = selectionRuleButton.intrinsicContentSize
            selectionRuleButton.frame = NSRect(x: pad, y: round((botH - size.height) / 2), width: size.width, height: size.height)
        }
        hintLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(hintLabel, x: pad, width: max(0, leftEdgeX - pad - 2), centerY: botH * 0.5)
    }

    func applyWindowTheme(dark: Bool) {
        guard let win = window, let root = win.contentView else { return }
        ResultWindowChrome.applyAppearance(to: win, dark: dark)
        ResultWindowChrome.syncThemeButton(themeBtn, dark: dark)
        ResultWindowChrome.styleCardLayer(languageGroup, dark: dark, radius: 8)
        ResultWindowChrome.styleCardLayer(engineGroup, dark: dark, radius: 8)
        axBanner.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.activeSoftFill, dark: dark)
        ResultWindowChrome.styleCardLayer(sourceCard, dark: dark)
        dictionaryCard.applyTheme(dark: dark)
        for card in resultCards { card.applyTheme(dark: dark) }
        ResultWindowChrome.invalidateSubtree(root)
    }

    #if DEBUG
    func debugPrepareForAudit() {
        // 单引擎样例不沿用本机勾选的并行服务，避免额外的空卡片干扰截图。
        compareProfileIDs = []
        ensureWindowCreated()
        enginePill.customDisplayTitle = L("Apple 离线翻译")
        needsAccessibilityBanner = true
        setSourceTextProgrammatically("serendipity")
        let sampleEntry = SystemDictionaryEntry(
            headword: "serendipity",
            phonetic: "/ˌserənˈdipədē/",
            definition: "noun the occurrence and development of events by chance in a happy or beneficial way."
        )
        currentDictEntry = sampleEntry
        dictionaryCard.configure(entry: sampleEntry)
        dictionaryCard.isHidden = false
        if let first = resultCards.first {
            first.textView.string = "机缘巧合；意外发现珍奇事物的运气。"
            first.setBadge("✓ \(L("Apple 离线翻译")) · 42 ms", color: MSnipUITheme.success)
        }
        pasteBackBtn.isHidden = false
        updateSourceMeta(autoResize: true)
    }

    func debugPrepareParallelForAudit() {
        ensureWindowCreated()
        needsAccessibilityBanner = false
        currentDictEntry = nil
        dictionaryCard.isHidden = true
        let p1 = TranslationProviderProfile.makePreset(.appleNative)
        let p2 = TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .deepseek)
        for old in resultCards { old.removeFromSuperview() }
        resultCards = [
            makeResultCard(cardKey: p1.id.uuidString, profileID: p1.id, title: p1.displayName, isParallel: true),
            makeResultCard(cardKey: p2.id.uuidString, profileID: p2.id, title: p2.displayName, isParallel: true)
        ]
        for c in resultCards { resultsDocView.addSubview(c) }
        selectedResultCardKey = resultCards.first?.cardKey
        enginePill.customDisplayTitle = L("并行 · %@ 个引擎", 2)
        compareBtn.isToggledOn = true
        setSourceTextProgrammatically("Lightweight native screenshot and translation tool for macOS.")
        resultCards[0].textView.string = "适用于 macOS 的轻量原生截图与翻译工具。"
        resultCards[0].setBadge("✓ \(TextTranslationPipeline.elapsedText(milliseconds: 238))", color: MSnipUITheme.success)
        resultCards[1].textView.string = "专为 macOS 打造的轻量化纯原生截图与翻译工具。"
        resultCards[1].setBadge("✓ \(TextTranslationPipeline.elapsedText(milliseconds: 1465))", color: MSnipUITheme.success)
        pasteBackBtn.isHidden = false
        updateResultCardSelectionBorder()
        updateSourceMeta(autoResize: true)
    }
    #endif
}
