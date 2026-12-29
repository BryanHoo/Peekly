import AppKit
import Foundation
import MSnipCore

/// 独立纯文本翻译浮窗的翻译执行、多引擎并行调度、词典/朗读联动、历史回看与复制/回填动作扩展
@MainActor
extension TextTranslateWindowController {
    func syncControlsFromState() {
        modeBar.selectedMode = selectedMode
        sourceLangPill.customDisplayTitle = selectedSourceLang.shortDisplayName
        targetLangPill.customDisplayTitle = selectedTargetLang.shortDisplayName
        mergeLinesBtn.isToggledOn = autoMergeLines

        let enabled = TranslationService.shared.selectableProfiles
        enginePill.items = enabled.map(\.displayName)
        enginePill.itemSubtitles = enabled.map { Self.serviceKindBadge($0.kind) }
        let configuredParallel = activeCompareProfiles
        let parallel = modeCompareProfiles
        compareBtn.isToggledOn = configuredParallel.count >= 2
        if parallel.count >= 2 {
            enginePill.customDisplayTitle = L("并行 · %@ 个引擎", parallel.count)
        } else if configuredParallel.count >= 2 {
            enginePill.customDisplayTitle = parallel.first?.displayName
                ?? TranslationService.shared.firstReadyLLMProfile?.displayName
                ?? L("并行 · %@ 个引擎", configuredParallel.count)
        } else {
            enginePill.customDisplayTitle = nil
            if let id = currentSingleEngineID, let idx = enabled.firstIndex(where: { $0.id == id }) {
                enginePill.selectedIndex = idx
            } else {
                enginePill.selectedIndex = 0
            }
        }
        syncPinButton()
    }

    func syncPinButton() {
        pinBtn.isToggledOn = isPinned
        pinBtn.symbolName = isPinned ? "pin.fill" : "pin"
        pinBtn.toolTip = isPinned
            ? L("当前已固定置顶（点击取消固定，失焦后自动收起）")
            : L("固定在屏幕上（当前失焦自动收起，点击钉住保持显示）")
    }

    func togglePin() {
        isPinned.toggle()
        ResultWindowKind.textTranslate.isAlwaysOnTop = isPinned
        if isPinned, let f = window?.frame {
            ResultWindowKind.textTranslate.saveFixedFrame(f)
        }
        syncPinButton()
        syncOutsideClickMonitor()
    }

    func selectMode(_ mode: TranslationTaskMode) {
        selectedMode = mode
        modeBar.selectedMode = mode
        if mode != .translate {
            dictionaryTask?.cancel()
            currentDictEntry = nil
            dictionaryCard.isHidden = true
        }
        rebuildResultCards()
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    static func serviceKindBadge(_ kind: TranslationProviderKind) -> String {
        switch kind {
        case .appleNative:
            return L("免费离线")
        case .googleFree:
            return L("免 Key")
        case .openAICompatible, .openAIResponses, .anthropicCompatible, .geminiNative:
            return "LLM"
        case .customWebhook:
            return "Webhook"
        case .microsoft, .tencent, .baidu, .youdao, .caiyun, .niutrans, .deepl:
            return L("云翻译")
        }
    }

    func flushPendingAutoHeightIfNeeded() {
        guard pendingAutoHeightAfterPopover else { return }
        pendingAutoHeightAfterPopover = false
        relayoutContent(autoAdjustHeight: true)
    }

    func showCompareProfilesMenu(anchoredTo anchor: NSView) {
        let cap = CompareEngineSelection.maxParallelCount
        MSnipOptionPopover.shared.showMultiSelect(
            anchoredTo: anchor,
            dark: ResultWindowChrome.prefersDarkAppearance,
            headerTitle: L("多引擎并行对照"),
            headerSubtitle: L("勾选 2–%@ 个服务，拖动排序", cap),
            maxSelection: cap,
            itemsProvider: { [weak self] in
                guard let self else { return [] }
                let selectedIDs = self.effectiveCompareSelectionIDs
                let atCap = selectedIDs.count >= cap
                let ordered = CompareEngineSelection.orderedProfiles(TranslationService.shared.selectableProfiles, selectedIDs: selectedIDs)
                return ordered.map { profile in
                    let checked = selectedIDs.contains(profile.id)
                    return MSnipOptionItem(
                        id: profile.id.uuidString,
                        title: profile.displayName,
                        subtitle: Self.serviceKindBadge(profile.kind),
                        isSelected: checked,
                        isEnabled: checked || !atCap
                    )
                }
            },
            footerProvider: { [weak self] in
                guard let self else { return nil }
                if self.activeCompareProfiles.count >= 2 {
                    return MSnipOptionFooterAction(
                        title: L("切回单引擎模式"),
                        symbol: "arrow.uturn.backward",
                        isEnabled: true
                    ) { [weak self] in
                        self?.resetSingleEngineMode()
                    }
                }
                return MSnipOptionFooterAction(
                    title: L("再勾选 1 个服务开启并行对比"),
                    symbol: "info.circle",
                    isEnabled: false
                )
            },
            minWidth: 236,
            maxWidth: 344,
            onDidClose: { [weak self] in
                self?.flushPendingAutoHeightIfNeeded()
            },
            onReorder: { [weak self] from, to in
                self?.reorderCompareProfile(from: from, to: to)
            }
        ) { [weak self] _, item in
            if let pid = UUID(uuidString: item.id) {
                self?.toggleCompareProfile(id: pid)
            }
        }
    }

    private func toggleCompareProfile(id pid: UUID) {
        let enabled = TranslationService.shared.selectableProfiles
        let next = CompareEngineSelection.toggle(
            profileID: pid,
            compareIDs: compareProfileIDs,
            activeSingleID: currentSingleEngineID,
            availableIDs: enabled.map(\.id)
        )
        guard next.activeSingleID != selectedEngineID || next.compareIDs != compareProfileIDs else { return }
        selectedEngineID = next.activeSingleID
        compareProfileIDs = next.compareIDs
        TranslationService.shared.updateSettings {
            $0.activeProfileID = next.activeSingleID
            $0.compareProfileIDs = next.compareIDs
        }
        rebuildResultCards()
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    private func reorderCompareProfile(from sourceIndex: Int, to destinationIndex: Int) {
        let enabled = TranslationService.shared.selectableProfiles
        let next = CompareEngineSelection.reorder(
            from: sourceIndex,
            to: destinationIndex,
            compareIDs: compareProfileIDs,
            availableIDs: enabled.map(\.id)
        )
        guard next != compareProfileIDs else { return }
        compareProfileIDs = next
        TranslationService.shared.updateSettings { $0.compareProfileIDs = next }
        let activeMode = modeCompareProfiles
        if activeMode.count >= 2, resultCards.count == activeMode.count {
            var reordered: [TranslationResultCardView] = []
            for p in activeMode {
                if let c = resultCards.first(where: { $0.profileID == p.id }) { reordered.append(c) }
            }
            if reordered.count == resultCards.count {
                resultCards = reordered
                syncControlsFromState()
                relayoutContent(autoAdjustHeight: false)
                return
            }
        }
        guard activeMode.count != 1 || resultCards.first?.profileID != activeMode[0].id else { return }
        rebuildResultCards()
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    private func resetSingleEngineMode() {
        let fallbackSingle = activeCompareProfiles.first?.id ?? currentSingleEngineID
        selectedEngineID = fallbackSingle
        compareProfileIDs = []
        TranslationService.shared.updateSettings {
            $0.activeProfileID = fallbackSingle
            $0.compareProfileIDs = []
        }
        rebuildResultCards()
        syncControlsFromState()
        relayoutContent(autoAdjustHeight: true)
        triggerTranslationIfNonEmpty()
    }

    func toggleMergeLineBreaks() {
        autoMergeLines.toggle()
        mergeLinesBtn.isToggledOn = autoMergeLines
        TranslationService.shared.updateSettings { $0.autoMergeLineBreaks = autoMergeLines }

        let current = sourceTextView.string
        guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if autoMergeLines {
            if rawSourceBeforeMerge == nil { rawSourceBeforeMerge = current }
            setSourceTextProgrammatically(TextTranslationPipeline.mergeLineBreaks(current))
        } else if let original = rawSourceBeforeMerge {
            setSourceTextProgrammatically(original)
        }
        updateSourceMeta(autoResize: true)
        triggerTranslation()
    }

    func applySplitCodeIdentifiers() {
        let current = sourceTextView.string
        guard !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let split = TextTranslationPipeline.splitCodeIdentifiers(current)
        guard split != current else { return }
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically(split)
        updateSourceMeta(autoResize: true)
        triggerTranslation()
    }

    func swapLanguages() {
        let sample = sourceTextView.string
        guard let swapped = TranslationLanguageSwap.swap(source: selectedSourceLang, target: selectedTargetLang, sampleText: sample) else {
            showTemporaryHint(L("自定义目标风格不支持直接互换"))
            return
        }
        selectedSourceLang = swapped.source
        selectedTargetLang = swapped.target
        sourceLangPill.customDisplayTitle = swapped.source.shortDisplayName
        targetLangPill.customDisplayTitle = swapped.target.shortDisplayName
        // 互换只作用于这个窗口：写进全局会把截图翻译的「自动互译」换成固定方向
        if let activeText = activeResultText(), activeResultSucceeded() {
            rawSourceBeforeMerge = nil
            setSourceTextProgrammatically(activeText)
            updateSourceMeta(autoResize: true)
        }
        triggerTranslationIfNonEmpty()
    }

    func clearInput() {
        translationTask?.cancel()
        dictionaryTask?.cancel()
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        speechPronouncer.stop()
        translationToken &+= 1
        rawSourceBeforeMerge = nil
        currentDictEntry = nil
        cachedDictSource = nil
        cachedDictEntry = nil
        sessionResultCache.removeAll()
        dictionaryCard.isHidden = true
        setSourceTextProgrammatically("")
        resetResultCardsText(placeholder: "")
        updateSourceMeta(autoResize: true)
        window?.makeFirstResponder(sourceTextView)
    }

    func triggerTranslationIfNonEmpty(forceRefresh: Bool = false) {
        guard !sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        triggerTranslation(forceRefresh: forceRefresh)
    }

    func triggerTranslation(forceRefresh: Bool = false) {
        let source = sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            window?.makeFirstResponder(sourceTextView)
            return
        }
        translationTask?.cancel()
        dictionaryTask?.cancel()
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        speechPronouncer.stop()
        translationToken &+= 1
        let token = translationToken

        // 1) 单词 / 短语毫秒查系统内建词典（仅翻译模式且开启系统词典设置）
        refreshDictionaryIfEligible(for: source, token: token)

        // 2) 单引擎或 2–6 引擎并行流式请求（润色/纠错/解释自动过滤非大模型服务，命中同会话缓存直接秒显）
        let parallelProfiles = modeCompareProfiles
        if parallelProfiles.count >= 2 {
            runParallelTranslation(source: source, profiles: parallelProfiles, token: token, forceRefresh: forceRefresh)
        } else {
            runSingleTranslation(source: source, token: token, forceRefresh: forceRefresh)
        }
    }

    private func setCardState(_ card: TranslationResultCardView, text: String, badge: String, finished: Bool, color: NSColor, relayoutCard: Bool = false, scrollToTop: Bool = false) {
        card.textView.string = text
        card.setBadge(badge, color: color)
        card.hasFinishedResult = finished
        if scrollToTop { card.scrollView.contentView.scroll(to: .zero) }
        if relayoutCard || scrollToTop { card.layoutCard() }
    }

    /// 合并多路流式输出引起的全窗重排（65ms 节流合并，单引擎/6 引擎并发流式不反复触发全量 CoreText 测高与 setFrame）
    func scheduleStreamingRelayout() {
        guard streamingRelayoutWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.streamingRelayoutWork = nil
                self.relayoutContent(autoAdjustHeight: true)
            }
        }
        streamingRelayoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.065, execute: work)
    }

    func flushStreamingRelayoutNow() {
        streamingRelayoutWork?.cancel()
        streamingRelayoutWork = nil
        relayoutContent(autoAdjustHeight: true)
    }

    private func runSingleTranslation(source: String, token: UInt64, forceRefresh: Bool) {
        if resultCards.count != 1 { rebuildResultCards() }
        guard let card = resultCards.first else { return }
        let srcLang = selectedSourceLang, dstLang = selectedTargetLang
        let mode = selectedMode, solo = soloParallelProfile
        let engID = effectiveSingleEngineID, hostWin = self.window
        // 菜单显示可用服务，默认调度仍需告知用户跳过了哪个未就绪的服务。
        let usesDefault = solo == nil && selectedEngineID == TranslationService.shared.settings.activeProfileID
        card.titleLabel.stringValue = solo?.displayName ?? mode.title

        if !forceRefresh, let hit = sessionResultCache.lookup(source: source, sourceLang: srcLang, targetLang: dstLang, mode: mode, profileID: engID, isParallel: solo != nil) {
            recordReadSourceLanguageIfNeeded(source: source, sourceLang: srcLang, mode: mode)
            setCardState(card, text: hit.text, badge: hit.badge, finished: true, color: MSnipUITheme.success, scrollToTop: true)
            flushStreamingRelayoutNow()
            return
        }

        setCardState(card, text: L("正在翻译…"), badge: L("正在请求翻译…"), finished: false, color: MSnipUITheme.accent, relayoutCard: true)
        flushStreamingRelayoutNow()

        var lastGrowthLen = 0

        translationTask = Task { @MainActor [weak self, weak card] in
            guard let self, let card else { return }
            do {
                let res = try await TranslationService.shared.translateDocument(
                    text: source, sourceOverride: srcLang, targetOverride: dstLang,
                    mode: mode, profileOverrideID: usesDefault ? nil : engID, hostWindow: hostWin,
                    onStreamChunk: { [weak self, weak card] partial in
                        guard let self, let card, self.translationToken == token else { return }
                        card.textView.string = partial
                        if partial.count - lastGrowthLen >= 48 {
                            lastGrowthLen = partial.count
                            self.scheduleStreamingRelayout()
                        }
                    }
                )
                guard !Task.isCancelled, self.translationToken == token else { return }
                let fbNote = res.usedFallback ? L(" (备选)") : ""
                let skipNote = res.skippedDefault.map { " · \($0.shortReasonText)" } ?? ""
                let elapsed = TextTranslationPipeline.elapsedText(milliseconds: res.elapsedMs)
                let singleBadge = "✓ \(res.providerName)\(fbNote) · \(elapsed)\(skipNote)"
                let parallelBadge = "✓ \(elapsed)"
                self.sessionResultCache.store(
                    text: res.translatedText, parallelBadge: parallelBadge,
                    singleBadge: "✓ \(res.providerName) · \(elapsed)",
                    source: source, sourceLang: srcLang, targetLang: dstLang, mode: mode,
                    requestedID: engID, actualID: res.profileID
                )
                let shownBadge = (solo != nil && !res.usedFallback && res.skippedDefault == nil) ? parallelBadge : singleBadge
                self.setCardState(card, text: res.translatedText, badge: shownBadge, finished: true, color: MSnipUITheme.success)
                self.flushStreamingRelayoutNow()
                self.recordReadSourceLanguageIfNeeded(source: source, sourceLang: srcLang, mode: mode)
                self.onRecordHistory?(TextTranslationHistoryItem(
                    sourceText: source, translatedText: res.translatedText,
                    sourceLang: srcLang, targetLang: dstLang, mode: mode,
                    providerName: res.providerName, profileID: res.profileID
                ))
            } catch {
                guard !Task.isCancelled, self.translationToken == token else { return }
                self.setCardState(card, text: L("翻译未完成：%@\n\n点击右上角设置图标可切换免费的 macOS 原生离线翻译或检查 API Key。", error.localizedDescription),
                                  badge: L("翻译未完成"), finished: false, color: MSnipUITheme.warning)
                self.flushStreamingRelayoutNow()
            }
        }
    }

    @inline(never)
    private func runExplicitCard(
        profile: TranslationProviderProfile, card: TranslationResultCardView,
        source: String, srcLang: TranslationSourceLang, dstLang: TranslationTargetLang,
        mode: TranslationTaskMode, hostWin: NSWindow?, token: UInt64
    ) async {
        var lastGrowthLen = 0
        do {
            let res = try await TranslationService.shared.translateExplicitProfile(
                text: source, sourceOverride: srcLang, targetOverride: dstLang,
                mode: mode, profile: profile, hostWindow: hostWin,
                onStreamChunk: { [weak self, weak card] partial in
                    guard let self, let card, self.translationToken == token else { return }
                    card.textView.string = partial
                    if partial.count - lastGrowthLen >= 40 {
                        lastGrowthLen = partial.count
                        self.scheduleStreamingRelayout()
                    }
                }
            )
            guard !Task.isCancelled, self.translationToken == token else { return }
            let elapsed = TextTranslationPipeline.elapsedText(milliseconds: res.elapsedMs)
            let pBadge = "✓ \(elapsed)"
            let sBadge = "✓ \(res.providerName) · \(elapsed)"
            sessionResultCache.store(text: res.translatedText, parallelBadge: pBadge, singleBadge: sBadge,
                              source: source, sourceLang: srcLang, targetLang: dstLang, mode: mode, requestedID: profile.id, actualID: res.profileID)
            setCardState(card, text: res.translatedText, badge: pBadge, finished: true, color: MSnipUITheme.success)
            flushStreamingRelayoutNow()
            recordReadSourceLanguageIfNeeded(source: source, sourceLang: srcLang, mode: mode)
            onRecordHistory?(TextTranslationHistoryItem(
                sourceText: source, translatedText: res.translatedText,
                sourceLang: srcLang, targetLang: dstLang, mode: mode,
                providerName: res.providerName, profileID: res.profileID
            ))
        } catch {
            guard !Task.isCancelled, self.translationToken == token else { return }
            setCardState(card, text: error.localizedDescription, badge: L("翻译未完成"), finished: false, color: MSnipUITheme.warning)
            flushStreamingRelayoutNow()
        }
    }

    private func runParallelTranslation(source: String, profiles: [TranslationProviderProfile], token: UInt64, forceRefresh: Bool) {
        if resultCards.count != profiles.count { rebuildResultCards() }
        let srcLang = selectedSourceLang, dstLang = selectedTargetLang
        let mode = selectedMode, hostWin = self.window
        let cardsSnapshot = resultCards

        var pending: [(TranslationProviderProfile, TranslationResultCardView)] = []
        for (idx, profile) in profiles.enumerated() {
            guard cardsSnapshot.indices.contains(idx) else { continue }
            let card = cardsSnapshot[idx]
            if !forceRefresh, let hit = sessionResultCache.lookup(source: source, sourceLang: srcLang, targetLang: dstLang, mode: mode, profileID: profile.id, isParallel: true) {
                setCardState(card, text: hit.text, badge: hit.badge, finished: true, color: MSnipUITheme.success, scrollToTop: true)
            } else {
                setCardState(card, text: L("正在翻译…"), badge: L("请求中…"), finished: false, color: MSnipUITheme.accent, relayoutCard: true)
                pending.append((profile, card))
            }
        }
        flushStreamingRelayoutNow()
        guard !pending.isEmpty else {
            recordReadSourceLanguageIfNeeded(source: source, sourceLang: srcLang, mode: mode)
            return
        }

        translationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                for (profile, card) in pending {
                    group.addTask { @MainActor [weak self, weak card] in
                        guard let self, let card else { return }
                        await self.runExplicitCard(profile: profile, card: card, source: source,
                                                   srcLang: srcLang, dstLang: dstLang, mode: mode, hostWin: hostWin, token: token)
                    }
                }
            }
        }
    }

    func retranslateSingleCard(_ card: TranslationResultCardView) {
        guard let pid = card.profileID,
              let profile = TranslationService.shared.selectableProfiles.first(where: { $0.id == pid }) else {
            triggerTranslation(forceRefresh: true)
            return
        }
        let source = sourceTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return }
        let token = translationToken
        let srcLang = selectedSourceLang, dstLang = selectedTargetLang
        let mode = selectedMode, hostWin = self.window
        card.isCollapsed = false
        setCardState(card, text: L("正在翻译…"), badge: L("请求中…"), finished: false, color: MSnipUITheme.accent, relayoutCard: true)
        relayoutContent(autoAdjustHeight: true)
        Task { @MainActor [weak self, weak card] in
            guard let self, let card else { return }
            await self.runExplicitCard(profile: profile, card: card, source: source,
                                       srcLang: srcLang, dstLang: dstLang, mode: mode, hostWin: hostWin, token: token)
        }
    }

    func copyTextWithFeedback(_ text: String, closeAfterIfUnpinned: Bool = false) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { NSSound.beep(); return }
        ClipboardAndSave.copyText(trimmed)
        showTemporaryHint(L("✓ 已复制译文"))
        if closeAfterIfUnpinned && !isPinned { closeWindow() }
    }

    func copyActiveResult(closeAfterIfUnpinned: Bool) {
        guard let text = activeResultText() else { NSSound.beep(); return }
        copyTextWithFeedback(text, closeAfterIfUnpinned: closeAfterIfUnpinned)
    }

    func performPasteBack() {
        guard let text = activeResultText() else { NSSound.beep(); return }
        guard let target = sourceApp, !target.isTerminated else {
            copyTextWithFeedback(text)
            return
        }
        guard AXIsProcessTrusted() else {
            needsAccessibilityBanner = true
            relayoutContent(autoAdjustHeight: true)
            ToastHUD.show(message: L("请先授予「辅助功能」权限以支持一键回填"), actionTitle: L("前往授权 ›"), essential: true) { [weak self] in
                self?.onOpenAccessibilityGuide?()
            }
            return
        }
        let appToRestore = target
        if !isPinned { closeWindow() }
        _ = SelectionTextGrabber.pasteBack(text: text, to: appToRestore)
    }

    func showHistoryMenu() {
        let items = Array((historyItemsProvider?() ?? []).prefix(15))
        let opts = items.enumerated().map { idx, item in
            MSnipOptionItem(id: "\(idx)", title: item.previewLine, subtitle: item.translatedPreviewLine)
        }
        let footer: MSnipOptionFooterAction? = items.isEmpty ? nil : MSnipOptionFooterAction(
            title: L("清空翻译历史"),
            symbol: "trash",
            isDestructive: true
        ) { [weak self] in
            self?.onClearHistory?()
        }
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: historyBtn,
            dark: ResultWindowChrome.prefersDarkAppearance,
            headerTitle: L("翻译历史"),
            items: opts,
            emptyMessage: L("暂无翻译记录"),
            footer: footer,
            minWidth: 280,
            maxWidth: 360,
            onDidClose: { [weak self] in
                self?.flushPendingAutoHeightIfNeeded()
            }
        ) { [weak self] idx, _ in
            self?.applyHistoryItem(at: idx)
        }
    }

    private func refreshDictionaryIfEligible(for source: String, token: UInt64) {
        let allowDict = showDictionaryProvider?() ?? true
        if allowDict && selectedMode == .translate && TextTranslationPipeline.isLikelyDictionaryQuery(source) {
            if cachedDictSource == source {
                currentDictEntry = cachedDictEntry
                if let entry = cachedDictEntry {
                    dictionaryCard.configure(entry: entry)
                    dictionaryCard.isHidden = false
                } else {
                    dictionaryCard.isHidden = true
                }
                relayoutContent(autoAdjustHeight: true)
                return
            }
            dictionaryTask = Task { @MainActor [weak self] in
                let entry = await SystemDictionaryLookup.lookupOffMain(source)
                guard let self, !Task.isCancelled, self.translationToken == token else { return }
                self.cachedDictSource = source
                self.cachedDictEntry = entry
                self.currentDictEntry = entry
                if let entry {
                    self.dictionaryCard.configure(entry: entry)
                    self.dictionaryCard.isHidden = false
                } else {
                    self.dictionaryCard.isHidden = true
                }
                self.relayoutContent(autoAdjustHeight: true)
            }
        } else {
            currentDictEntry = nil
            dictionaryCard.isHidden = true
        }
    }

    private func applyHistoryItem(at index: Int) {
        let items = historyItemsProvider?() ?? []
        guard items.indices.contains(index) else { return }
        let entry = items[index]

        translationTask?.cancel()
        dictionaryTask?.cancel()
        streamingRelayoutWork?.cancel(); streamingRelayoutWork = nil
        speechPronouncer.stop()
        translationToken &+= 1
        let token = translationToken

        selectedMode = entry.mode
        modeBar.selectedMode = entry.mode
        rebuildResultCards()
        syncControlsFromState()
        selectedSourceLang = entry.sourceLang
        selectedTargetLang = entry.targetLang
        sourceLangPill.customDisplayTitle = entry.sourceLang.shortDisplayName
        targetLangPill.customDisplayTitle = entry.targetLang.shortDisplayName
        rawSourceBeforeMerge = nil
        setSourceTextProgrammatically(entry.sourceText)
        sourceScrollView.contentView.scroll(to: .zero)
        sourceScrollView.reflectScrolledClipView(sourceScrollView.contentView)

        var missingCards: [TranslationResultCardView] = []
        if isParallelMode {
            for card in resultCards {
                card.isCollapsed = false
                if let hit = entry.result(forProfileID: card.profileID, providerName: card.titleLabel.stringValue) {
                    setCardState(card, text: hit.translatedText, badge: "✓ \(L("历史"))", finished: true, color: MSnipUITheme.success, scrollToTop: true)
                } else {
                    setCardState(card, text: "", badge: "", finished: false, color: MSnipUITheme.inkMuted, relayoutCard: true)
                    missingCards.append(card)
                }
            }
        } else if let first = resultCards.first {
            let hit = entry.result(forProfileID: effectiveSingleEngineID) ?? entry.results.first
            let solo = soloParallelProfile
            first.isCollapsed = false
            first.titleLabel.stringValue = solo?.displayName ?? entry.mode.title
            let badge = solo != nil ? "✓ \(L("历史"))" : "✓ \(hit?.providerName ?? entry.providerName) · \(L("历史"))"
            setCardState(first, text: hit?.translatedText ?? entry.translatedText, badge: badge, finished: true, color: MSnipUITheme.success, scrollToTop: true)
        }

        refreshDictionaryIfEligible(for: entry.sourceText, token: token)
        updateSourceMeta(autoResize: true)
        window?.makeKey()
        for card in missingCards {
            retranslateSingleCard(card)
        }
    }

    // MARK: - Helpers

    func activeResultCard() -> TranslationResultCardView? {
        if let key = selectedResultCardKey, let hit = resultCards.first(where: { $0.cardKey == key }) { return hit }
        return resultCards.first
    }

    /// 可复制 / 回填的译文：只取已完成的卡片，失败信息和流式中途的半截文字不能贴进用户的文档
    func activeResultText() -> String? {
        let candidates = [activeResultCard()].compactMap { $0 } + resultCards
        for card in candidates where card.hasFinishedResult {
            let s = card.textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { return s }
        }
        return nil
    }

    private func activeResultSucceeded() -> Bool {
        activeResultCard()?.hasFinishedResult == true
    }

    func resetResultCardsText(placeholder: String) {
        for card in resultCards {
            card.textView.string = placeholder
            card.badgeLabel.stringValue = ""
            card.hasFinishedResult = false
            card.layoutCard()
        }
    }

    func setSourceTextProgrammatically(_ text: String) {
        isApplyingProgrammaticSourceEdit = true
        sourceTextView.string = text
        isApplyingProgrammaticSourceEdit = false
    }

    func updateSourceMeta(autoResize: Bool) {
        let count = sourceTextView.string.count
        sourceCountLabel.stringValue = count > 0 ? L("%@ 字", count) : ""
        relayoutContent(autoAdjustHeight: autoResize)
    }

    func updatePasteBackButtonVisibility() {
        let canPasteBack = (sourceApp != nil && !(sourceApp?.isTerminated ?? true))
        pasteBackBtn.isHidden = !canPasteBack
        if let appName = sourceApp?.localizedName, !appName.isEmpty {
            pasteBackBtn.toolTip = L("将译文直接回填至「%@」的光标或选区处 (⌥↩)", appName)
        }
    }

    func syncSpeakingIndicators(activeOwnerID: String?) {
        let srcSpeaking = (activeOwnerID == "source")
        sourceSpeakBtn?.isToggledOn = srcSpeaking
        sourceSpeakBtn?.symbolName = srcSpeaking ? "stop.circle" : "speaker.wave.2"
        dictionaryCard?.setSpeaking(activeOwnerID == "dict")
        for card in resultCards {
            card.setSpeaking(activeOwnerID == card.cardKey)
        }
    }

    func showTemporaryHint(_ text: String) {
        copyFeedbackWork?.cancel()
        hintLabel.stringValue = text
        hintLabel.textColor = MSnipUITheme.success
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.copyFeedbackWork = nil
                self.hintLabel.stringValue = L("↩ 翻译 · ⇧↩ 换行")
                self.hintLabel.textColor = ResultTheme.inkMuted
                self.relayoutContent(autoAdjustHeight: false)
            }
        }
        copyFeedbackWork = work
        relayoutContent(autoAdjustHeight: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    func adjustFontSize(_ step: Int) {
        editorFontSize = (step == 0) ? 13.5 : min(22.0, max(11.0, editorFontSize + CGFloat(step) * 1.5))
        applyFontSize(editorFontSize)
        onFontSizeChanged?(editorFontSize)
        relayoutContent(autoAdjustHeight: true)
    }

    func applyFontSize(_ size: CGFloat) {
        let font = NSFont.systemFont(ofSize: size)
        sourceTextView?.font = font
        if let para = sourceTextView?.defaultParagraphStyle {
            sourceTextView?.typingAttributes = [.font: font, .foregroundColor: ResultTheme.text, .paragraphStyle: para]
        }
        for card in resultCards { card.applyFontSize(size) }
    }
}
