import AppKit
import Foundation
import MSnipCore

/// 翻译页两步极简状态绑定：默认仅露核心密钥框、一键获取 Key、一键粘贴、测通自动启用
extension TranslationSettingsWindow {
    func refreshTopBarPopups() {
        targetLangPill?.customDisplayTitle = draft.targetLang.displayName
        replaceTargetLangPill?.customDisplayTitle = replaceTargetLangTitle
        ocrLatex.transModeSegment?.selectedIndex = (appConfigProvider?().translateAutoOpenDualPane ?? false) ? 1 : 0
        removeBtn?.isEnabled = draft.profiles.count > 1
        refreshTranslationEnginePill()
    }

    func presentTargetLanguagePicker(from anchor: NSView) {
        LanguagePickerPopover.shared.show(anchoredTo: anchor, current: draft.targetLang, dark: GeekTheme.isDark) { [weak self] picked in
            guard let self else { return }
            self.commitCurrentFormEdits()
            self.draft.targetLang = picked
            self.targetLangPill.customDisplayTitle = picked.displayName
            self.persistDraft()
        }
    }

    func loadSelectedProfileIntoForm() {
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        let p = draft.profiles[selectedIndex]
        detailHeaderTitle.setTextWithTooltip(p.displayName)
        detailHeaderSubtitle.setTextWithTooltip(makeSubtitle(for: p))
        nameField.stringValue = p.name

        let isMain = (p.id == draft.activeProfileID)
        setDefaultBtn.title = isMain ? L("使用中") : L("设为当前")
        setDefaultBtn.symbolName = isMain ? "checkmark" : nil
        setDefaultBtn.style = isMain ? .emeraldSoft : .subtle
        setDefaultBtn.isEnabled = !isMain

        testBtn.title = isMain ? L("测试连接") : L("测试并启用")

        if let kIdx = TranslationProviderKind.allCases.firstIndex(of: p.kind) { kindPill.selectedIndex = kIdx }
        if let pIdx = TranslationProviderKind.llmProtocolCases.firstIndex(of: p.kind) { llmProtocolPill.selectedIndex = pIdx }
        llmPresetPill.customDisplayTitle = LLMQuickPreset.match(endpoint: p.endpoint)?.shortName ?? L("自定义 / 中转站")
        appIdField.stringValue = p.appIdOrSecretId
        endpointField.stringValue = p.endpoint
        displayAPIKey(p.apiKey, revealed: formProfileID == p.id && isAPIKeyRevealed)
        modelField.stringValue = p.model
        testStatusLabel.setTextWithTooltip("")
        updateFieldVisibility(for: p)
        formProfileID = p.id
    }

    private func makeSubtitle(for p: TranslationProviderProfile) -> String {
        switch p.kind {
        case .appleNative: return L("macOS 内置神经网络 · 免费离线")
        case .googleFree:  return L("Google 翻译 · 免密钥直连")
        case .microsoft:   return L("微软 Azure 翻译 · 填入订阅密钥即用")
        case .openAICompatible, .openAIResponses, .anthropicCompatible, .geminiNative:
            let m = p.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let tag = m.isEmpty ? L("默认模型") : L("模型 %@", m)
            return p.isLocalNoKeyEndpoint ? L("%@ · 本机离线免密钥", tag) : L("%@ · 仅需填入 API 密钥", tag)
        case .tencent: return L("腾讯云机器翻译 · 填入 SecretId / SecretKey")
        case .baidu: return L("百度翻译开放平台 · 填入 AppID / 密钥")
        case .youdao: return L("有道智云 · 填入应用 ID / 应用密钥")
        case .caiyun: return L("彩云小译 · 填入 Token 即用")
        case .niutrans: return L("小牛翻译 · 填入 API Key 即用")
        case .deepl: return p.isLocalNoKeyEndpoint ? L("自建 DeepLX · 无需 Auth Key") : L("DeepL 官方 · 仅需填入 Auth Key")
        case .customWebhook: return L("自定义 HTTP JSON 接口")
        }
    }

    func toggleAPIKeyVisibility() {
        let wasFocused = (window?.firstResponder as? NSTextView)?.delegate as AnyObject?
            === (isAPIKeyRevealed ? apiKeyPlainField : apiKeySecureField)
        window?.makeFirstResponder(nil)
        let key = isAPIKeyRevealed ? apiKeyPlainField.stringValue : apiKeySecureField.stringValue
        displayAPIKey(key, revealed: !isAPIKeyRevealed)
        if wasFocused {
            window?.makeFirstResponder(isAPIKeyRevealed ? apiKeyPlainField : apiKeySecureField)
        }
    }

    private func displayAPIKey(_ key: String, revealed: Bool) {
        isAPIKeyRevealed = revealed
        apiKeyPlainBox.isHidden = !revealed
        apiKeySecureBox.isHidden = revealed
        eyeToggleBtn.symbolName = revealed ? "eye.slash" : "eye"
        apiKeySecureField.stringValue = key
        apiKeyPlainField.stringValue = revealed ? key : ""
    }

    func onPasteAPIKeyClicked() {
        guard let raw = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            testStatusLabel.setTextWithTooltip(L("剪贴板中暂无文本"), color: GeekTheme.amber)
            return
        }
        displayAPIKey(raw, revealed: isAPIKeyRevealed)
        commitCurrentFormEdits()
        persistDraft()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        testStatusLabel.setTextWithTooltip(L("✓ 已粘贴密钥 · 点左侧「%@」验证", testBtn.title), color: GeekTheme.emerald)
    }

    func onOpenConsoleURLClicked() {
        guard draft.profiles.indices.contains(selectedIndex),
              let urlStr = draft.profiles[selectedIndex].consoleURL,
              let url = URL(string: urlStr) else { return }
        NSWorkspace.shared.open(url)
    }

    func updateFieldVisibility(for p: TranslationProviderProfile) {
        let kind = p.kind
        let isNative = (kind == .appleNative)
        let isCustom = (kind == .customWebhook)
        let isLLMKind = kind.isLLMProtocol

        nativeCardBox.isHidden = !isNative
        guideCard.isHidden = isNative || isLLMKind

        if !guideCard.isHidden {
            guideLabel.setTextWithTooltip(p.quickGuideText)
            getKeyBtn.isHidden = (p.consoleURL == nil)
        }
        let hasLLMLink = isLLMKind && (LLMQuickPreset.match(endpoint: p.endpoint)?.consoleURL != nil)
        presetGetKeyBtn.isHidden = !hasLLMLink

        // 大模型统一表单：请求协议 + 快捷模版 + 接口地址 + API 密钥 + 模型名称(+拉取) 一屏直出
        let primaryNeedsAppId = (kind == .tencent || kind == .baidu || kind == .youdao)
        let primaryNeedsKey = !isNative && kind != .googleFree && !(kind == .deepl && p.isLocalNoKeyEndpoint)
        let primaryNeedsModel = isLLMKind
        let primaryNeedsEndpoint = isLLMKind || isCustom || (kind == .deepl && p.isLocalNoKeyEndpoint)

        let supportsModel = isLLMKind || (kind == .tencent) || (kind == .microsoft)
        let supportsExtra = isLLMKind || isCustom

        llmProtocolRow.isHidden = !isLLMKind
        presetRowView.isHidden = !isLLMKind
        appIdRow.isHidden = !primaryNeedsAppId
        apiKeyRow.isHidden = !primaryNeedsKey
        fetchModelsBtn.isHidden = !isLLMKind
        pickCachedModelBtn.isHidden = !isLLMKind
        syncCachedModelButton(for: p)

        let keyPlaceholder = (isLLMKind && p.isLocalNoKeyEndpoint) ? L("可选（本机/局域网免鉴权可留空）") : L("粘贴 API Key 即可使用")
        apiKeySecureField.setGeekPlaceholder(keyPlaceholder)
        apiKeyPlainField.setGeekPlaceholder(keyPlaceholder)

        advancedToggleBtn.isHidden = isNative
        advancedToggleBtn.symbolName = isAdvancedExpanded ? "chevron.down" : "chevron.right"
        advancedToggleBtn.title = isAdvancedExpanded
            ? L("收起高级设置")
            : (isLLMKind ? L("高级设置（显示名称 / 提示词 / 请求头）") : L("更多设置（显示名称 / 类型 / 地址 / 参数）"))

        nameRow.isHidden = isNative || !isAdvancedExpanded
        kindRow.isHidden = isNative || isLLMKind || !isAdvancedExpanded
        endpointRow.isHidden = isNative || (!primaryNeedsEndpoint && !isAdvancedExpanded)
        modelRow.isHidden = isNative || !supportsModel || (!primaryNeedsModel && !isAdvancedExpanded)
        extra1Row.isHidden = isNative || !supportsExtra || !isAdvancedExpanded
        extra2Row.isHidden = isNative || !supportsExtra || !isAdvancedExpanded

        configureFieldLabels(for: p)

        // 按「指引条/LLM协议模版 → 核心必填项 → 展开按钮 → 高级设置」舒适排布
        var cursorY: CGFloat = 14
        if !guideCard.isHidden {
            guideCard.frame.origin.y = cursorY
            cursorY += 52
        }
        var primaryRows: [GeekFlippedView] = []
        if isLLMKind { primaryRows.append(contentsOf: [presetRowView, llmProtocolRow]) }
        if primaryNeedsAppId { primaryRows.append(appIdRow) }
        if primaryNeedsEndpoint { primaryRows.append(endpointRow) }
        if primaryNeedsKey { primaryRows.append(apiKeyRow) }
        if primaryNeedsModel { primaryRows.append(modelRow) }
        for row in primaryRows where !row.isHidden {
            row.frame.origin.y = cursorY
            cursorY += row.frame.height + 4
        }

        if !advancedToggleBtn.isHidden {
            advancedToggleBtn.frame.origin.y = cursorY + 4
            cursorY += 36
        }

        var advancedRows: [GeekFlippedView] = [nameRow, kindRow]
        if !primaryNeedsEndpoint { advancedRows.append(endpointRow) }
        if !primaryNeedsModel { advancedRows.append(modelRow) }
        advancedRows.append(contentsOf: [extra1Row, extra2Row])
        for row in advancedRows where !row.isHidden {
            row.frame.origin.y = cursorY
            cursorY += row.frame.height + 4
        }

        let minH = formScrollView.contentSize.height
        let contentH = isNative ? minH : max(minH, cursorY + 12)
        formContentView.frame = NSRect(x: 0, y: 0, width: formScrollView.contentSize.width, height: contentH)
        syncTranslationDetailDynamicWidths()
    }

    private func configureFieldLabels(for p: TranslationProviderProfile) {
        switch p.kind {
        case .appleNative:
            nativeInfoLabel.stringValue = L("macOS 系统内置离线神经网络翻译\n完全免费 · 无需 API 密钥 · 断网可用\n\n正在检测本机离线语言包状态…")
            Task { @MainActor [weak self] in
                let status = await AppleNativeTranslator.queryAvailabilitySummary()
                self?.nativeInfoLabel.stringValue = L("macOS 系统内置离线神经网络翻译\n完全免费 · 无需 API 密钥 · 断网可用\n\n%@", status)
            }
        case .openAICompatible, .openAIResponses, .anthropicCompatible, .geminiNative:
            endpointLabel.stringValue = L("接口地址"); apiKeyLabel.stringValue = L("API 密钥"); modelLabel.stringValue = L("模型名称")
            let epSuffix = p.kind == .openAIResponses ? "/v1/responses" : (p.kind == .anthropicCompatible ? "/v1/messages" : (p.kind == .geminiNative ? "/v1beta" : "/v1/chat/completions"))
            endpointField.setGeekPlaceholder(L("https://your-relay.com（自动补全 %@）", epSuffix))
            extraLabel1.stringValue = L("提示词"); extraField1.setGeekPlaceholder(L("留空使用内置精准截图翻译提示词"))
            extraField1.stringValue = p.systemPrompt
            extraLabel2.stringValue = L("请求头"); extraField2.setGeekPlaceholder(L("可选 JSON，如 {\"X-Key\":\"val\"}"))
            extraField2.stringValue = p.customHeadersJSON
        case .googleFree:
            endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认 Google 翻译地址（可填镜像）"))
        case .microsoft:
            apiKeyLabel.stringValue = L("Azure 密钥")
            endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认微软官方翻译地址"))
            modelLabel.stringValue = L("区域"); modelField.setGeekPlaceholder(L("可选（如 eastasia / global）"))
        case .tencent:
            appIdLabel.stringValue = "SecretId"; appIdField.setGeekPlaceholder(L("填入腾讯云 SecretId"))
            apiKeyLabel.stringValue = "SecretKey"; endpointLabel.stringValue = L("请求域名"); endpointField.setGeekPlaceholder(L("默认 tmt.tencentcloudapi.com"))
            modelLabel.stringValue = L("地域"); modelField.setGeekPlaceholder(L("默认 ap-guangzhou"))
        case .baidu:
            appIdLabel.stringValue = "AppID"; appIdField.setGeekPlaceholder(L("填入百度翻译 AppID"))
            apiKeyLabel.stringValue = L("密钥"); endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认百度通用翻译 API"))
        case .youdao:
            appIdLabel.stringValue = L("应用 ID"); appIdField.setGeekPlaceholder(L("填入有道应用 ID"))
            apiKeyLabel.stringValue = L("应用密钥"); endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认有道智云文本翻译 API"))
        case .caiyun:
            apiKeyLabel.stringValue = "Token"; endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认彩云小译 API"))
        case .niutrans:
            apiKeyLabel.stringValue = "API Key"; endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认小牛翻译 API"))
        case .deepl:
            endpointLabel.stringValue = L("接口地址"); endpointField.setGeekPlaceholder(L("默认 DeepL 官方或自建 DeepLX 地址")); apiKeyLabel.stringValue = "Auth Key"
        case .customWebhook:
            endpointLabel.stringValue = L("请求 URL"); endpointField.setGeekPlaceholder("https://your-service/translate")
            apiKeyLabel.stringValue = "Bearer"; extraLabel1.stringValue = "Body"; extraField1.setGeekPlaceholder(L("JSON 模板，支持 {{text}} {{target}}"))
            extraField1.stringValue = p.customBodyTemplate; extraLabel2.stringValue = L("JSON 路径"); extraField2.setGeekPlaceholder(L("如 data.translatedText")); extraField2.stringValue = p.customResponsePath
        }
    }

    func commitCurrentFormEdits() {
        guard draft.profiles.indices.contains(selectedIndex), formProfileID == draft.profiles[selectedIndex].id else { return }
        let old = draft.profiles[selectedIndex]
        var p = old
        func clean(_ text: String, original: String) -> String {
            text == original ? original : text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let trimmedName = clean(nameField.stringValue, original: old.name)
        if !trimmedName.isEmpty { p.name = trimmedName }
        p.appIdOrSecretId = clean(appIdField.stringValue, original: old.appIdOrSecretId)
        p.endpoint = clean(endpointField.stringValue, original: old.endpoint)
        let activeKey = isAPIKeyRevealed ? apiKeyPlainField.stringValue : apiKeySecureField.stringValue
        p.apiKey = clean(activeKey, original: old.apiKey)
        p.model = clean(modelField.stringValue, original: old.model)
        if p.kind == .customWebhook {
            p.customBodyTemplate = extraField1.stringValue; p.customResponsePath = clean(extraField2.stringValue, original: old.customResponsePath)
        } else if p.kind.isLLMProtocol {
            p.systemPrompt = extraField1.stringValue; p.customHeadersJSON = extraField2.stringValue
        }
        guard p != old else { return }
        let userEditedFields = (p.endpoint != old.endpoint || p.model != old.model || p.name != old.name
            || p.customBodyTemplate != old.customBodyTemplate || p.customResponsePath != old.customResponsePath)
        if p.kind == .appleNative || !p.apiKey.isEmpty || !p.appIdOrSecretId.isEmpty || (userEditedFields && p.isConfiguredReady) {
            p.isEnabled = true
        }
        draft.profiles[selectedIndex] = p
        detailHeaderTitle.setTextWithTooltip(p.displayName); detailHeaderSubtitle.setTextWithTooltip(makeSubtitle(for: p))
    }

    func onSetAsPrimaryClicked() {
        commitCurrentFormEdits()
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        draft.profiles[selectedIndex].isEnabled = true; draft.activeProfileID = draft.profiles[selectedIndex].id
        persistDraft(); refreshTopBarPopups()
        tableView.reloadData(); tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        loadSelectedProfileIntoForm()
        testStatusLabel.setTextWithTooltip(L("✓ 已设为当前翻译引擎"), color: GeekTheme.emerald)
    }

    func onTestClicked() {
        commitCurrentFormEdits(); persistDraft()
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        let prof = draft.profiles[selectedIndex]
        activeTestTask?.cancel(); testBtn.isEnabled = false
        testStatusLabel.setTextWithTooltip(L("正在探测连通性…"), color: GeekTheme.inkSecondary)
        activeTestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let res = await TranslationService.shared.testConnectivity(profile: prof, hostWindow: self.window)
            guard !Task.isCancelled, self.draft.profiles.indices.contains(self.selectedIndex),
                  self.draft.profiles[self.selectedIndex].id == prof.id else { return }
            self.testBtn.isEnabled = true
            if res.ok {
                self.draft.profiles[self.selectedIndex].isEnabled = true
                if self.draft.activeProfileID != prof.id {
                    self.draft.activeProfileID = prof.id
                    self.persistDraft(); self.refreshTopBarPopups(); self.loadSelectedProfileIntoForm()
                    self.testStatusLabel.setTextWithTooltip(L("%@ · 已启用", res.message), color: GeekTheme.emerald)
                } else {
                    self.persistDraft(); self.testStatusLabel.setTextWithTooltip(res.message, color: GeekTheme.emerald)
                }
            } else {
                self.testStatusLabel.setTextWithTooltip(res.message, color: GeekTheme.amber)
            }
            self.tableView.reloadData(); self.tableView.selectRowIndexes(IndexSet(integer: self.selectedIndex), byExtendingSelection: false)
        }
    }
}

// MARK: - 模型下拉选择与快速切换

/// 翻译设置窗：一键从兼容协议服务端 `/v1/models` 拉取模型列表并下拉选择
extension TranslationSettingsWindow {
    func onFetchModelsClicked() {
        commitCurrentFormEdits()
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        let prof = draft.profiles[selectedIndex]
        activeFetchModelsTask?.cancel(); fetchModelsBtn.isEnabled = false
        testStatusLabel.setTextWithTooltip(L("正在拉取服务端模型列表…"), color: GeekTheme.inkSecondary)

        activeFetchModelsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.fetchModelsBtn.isEnabled = true } }
            do {
                let models = try await LLMModelFetcher.fetchModels(profile: prof)
                guard !Task.isCancelled, self.draft.profiles.indices.contains(self.selectedIndex),
                      self.draft.profiles[self.selectedIndex].id == prof.id else { return }
                self.storeFetchedModels(models, for: prof.id)
                self.testStatusLabel.setTextWithTooltip(L("✓ 已拉取 %@ 个可用模型，请选择", models.count), color: GeekTheme.emerald)
                self.presentModelChoicesPopover(anchoredTo: self.modelInputBox, models: models, selectedID: prof.model, defaultResetTitle: nil) { [weak self] id in
                    self?.applyFetchedModel(id)
                }
            } catch {
                guard !Task.isCancelled, self.draft.profiles.indices.contains(self.selectedIndex),
                      self.draft.profiles[self.selectedIndex].id == prof.id else { return }
                self.testStatusLabel.setTextWithTooltip("✗ \(error.localizedDescription)", color: GeekTheme.amber)
            }
        }
    }

    /// 从上次拉取的模型里直接选；接口地址改过或还没拉取过时提示先拉取
    func onPickCachedModelClicked() {
        commitCurrentFormEdits()
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        let prof = draft.profiles[selectedIndex]
        let models = prof.cachedModelChoices
        guard !models.isEmpty else {
            testStatusLabel.setTextWithTooltip(L("还没有拉取过这个接口的模型列表，请点「拉取」"), color: GeekTheme.inkSecondary)
            syncCachedModelButton(for: prof)
            return
        }
        presentModelChoicesPopover(anchoredTo: modelInputBox, models: models, selectedID: prof.model, defaultResetTitle: nil) { [weak self] id in
            self?.applyFetchedModel(id)
        }
    }

    func syncCachedModelButton(for p: TranslationProviderProfile) {
        let count = p.cachedModelChoices.count
        pickCachedModelBtn.isEnabled = count > 0
        pickCachedModelBtn.toolTip = count > 0
            ? L("从已拉取的 %@ 个模型中选择", count)
            : L("还没有拉取过这个接口的模型列表，请点「拉取」")
    }

    private func storeFetchedModels(_ models: [String], for profileID: UUID) {
        guard let idx = draft.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        draft.profiles[idx].rememberFetchedModels(models)
        persistDraft()
        if selectedIndex == idx, pickCachedModelBtn != nil { syncCachedModelButton(for: draft.profiles[idx]) }
        syncVisionModelButtons()
    }

    private func presentModelChoicesPopover(
        anchoredTo anchor: NSView, models: [String], selectedID: String, defaultResetTitle: String?,
        footer: MSnipOptionFooterAction? = nil, onPick: @escaping (String) -> Void
    ) {
        var opts: [MSnipOptionItem] = []
        if let resetTitle = defaultResetTitle {
            opts.append(MSnipOptionItem(id: "", title: resetTitle, isSelected: selectedID.isEmpty))
        }
        opts += models.map { id in
            MSnipOptionItem(id: id, title: id, isSelected: !selectedID.isEmpty && id == selectedID)
        }
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: anchor,
            dark: GeekTheme.isDark,
            headerTitle: models.isEmpty ? nil : L("可用模型 (%@)", models.count),
            items: opts,
            searchable: models.count > 8,
            searchPlaceholder: L("搜索模型名称…"),
            footer: footer,
            minWidth: max(280, anchor.bounds.width),
            maxWidth: 400
        ) { _, picked in onPick(picked.id) }
    }

    private func applyFetchedModel(_ modelID: String) {
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        modelField.stringValue = modelID
        commitCurrentFormEdits()
        persistDraft()
        testStatusLabel.setTextWithTooltip(L("✓ 已选择模型：%@", modelID), color: GeekTheme.emerald)
    }

    // MARK: - OCR / LaTeX 一级分组引擎下拉与视觉模型选择

    enum VisionModelTarget { case ocr, latex }

    private func resolvedVisionProfile(for target: VisionModelTarget) -> TranslationProviderProfile? {
        let preferredID = (target == .ocr) ? ocrLatex.ocrConfig.visionProfileID : ocrLatex.latexConfig.visionProfileID
        let llmProfiles = draft.profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol }
        if let ready = OCRRecognitionConfig.resolveVisionProfile(preferredID: preferredID, activeID: draft.activeProfileID, profiles: llmProfiles) {
            return ready
        }
        if let pid = preferredID, let exact = llmProfiles.first(where: { $0.id == pid }) { return exact }
        if let aid = draft.activeProfileID, let active = llmProfiles.first(where: { $0.id == aid }) { return active }
        return llmProfiles.first
    }

    private func activeVisionSavedID(_ savedID: UUID?, in list: [TranslationProviderProfile]) -> UUID? {
        guard let id = savedID, list.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    func clearIncompatibleVisionOverrideIfNeeded(for target: VisionModelTarget, previousProfileID: UUID?) {
        guard let newProf = resolvedVisionProfile(for: target), newProf.id != previousProfileID else { return }
        let current = ((target == .ocr) ? ocrLatex.ocrConfig.visionModelOverride : ocrLatex.latexConfig.visionModelOverride)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isEmpty else { return }
        if current == newProf.model.trimmingCharacters(in: .whitespacesAndNewlines) || newProf.cachedModelChoices.contains(current) { return }
        if target == .ocr {
            ocrLatex.ocrConfig.visionModelOverride = ""
            ocrLatex.ocrVisionModelField?.stringValue = ""
        } else {
            ocrLatex.latexConfig.visionModelOverride = ""
            ocrLatex.latexVisionModelField?.stringValue = ""
        }
    }

    func resolvedVisionProfileID(for target: VisionModelTarget) -> UUID? {
        resolvedVisionProfile(for: target)?.id
    }

    func syncOCRLatexEnginePills() {
        ocrLatex.visionProfiles = draft.profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol }
        let list = ocrLatex.visionProfiles

        func visionLabel(for target: VisionModelTarget, savedID: UUID?) -> (String, String) {
            if list.isEmpty { return ("cpu", L("视觉大模型（未配置服务）")) }
            let effID = activeVisionSavedID(savedID, in: list)
            if list.count >= 2 && effID == nil {
                let active = resolvedVisionProfile(for: target)
                return ("sparkles", active.map { L("自动跟随 · %@（AI 视觉）", $0.displayName) } ?? L("自动跟随当前接口"))
            }
            if let prof = resolvedVisionProfile(for: target) { return ("cpu", L("%@（AI 视觉）", prof.displayName)) }
            return ("cpu", L("视觉大模型（未配置服务）"))
        }

        if let pill = ocrLatex.ocrEnginePill {
            let kind = ocrLatex.ocrConfig.engineKind
            switch kind {
            case .visionLLM:
                let (sym, title) = visionLabel(for: .ocr, savedID: ocrLatex.ocrConfig.visionProfileID)
                pill.symbolName = sym; pill.customDisplayTitle = title
            case .appleVision:
                pill.symbolName = "text.viewfinder"; pill.customDisplayTitle = kind.displayName
            case .baiduOCR, .tencentOCR, .youdaoOCR:
                pill.symbolName = "cloud"; pill.customDisplayTitle = kind.displayName
            case .customHTTP:
                pill.symbolName = "network"; pill.customDisplayTitle = kind.displayName
            }
        }
        if let pill = ocrLatex.latexEnginePill {
            let kind = ocrLatex.latexConfig.engineKind
            switch kind {
            case .autoVisionLLM:
                let (sym, title) = visionLabel(for: .latex, savedID: ocrLatex.latexConfig.visionProfileID)
                pill.symbolName = sym; pill.customDisplayTitle = title
            case .simpleTex, .mathpix:
                pill.symbolName = "function"; pill.customDisplayTitle = kind.displayName
            case .offlineBasic:
                pill.symbolName = "text.viewfinder"; pill.customDisplayTitle = kind.displayName
            }
        }
        syncVisionModelButtons()
    }

    private func buildVisionLLMMenuItems(currentIsLLM: Bool, savedProfileID: UUID?) -> [MSnipOptionItem] {
        var items = [MSnipOptionItem(id: "sec:llm", title: L("AI 视觉大模型（复用「模型与服务」）"), isSectionHeader: true)]
        let list = ocrLatex.visionProfiles
        if list.isEmpty {
            items.append(MSnipOptionItem(id: "action:manage", title: L("去「模型与服务」添加大模型…"), symbol: "plus.circle"))
            return items
        }
        let effID = activeVisionSavedID(savedProfileID, in: list)
        if list.count >= 2 {
            let active = OCRRecognitionConfig.resolveVisionProfile(preferredID: nil, activeID: draft.activeProfileID, profiles: list)
                ?? draft.activeProfileID.flatMap { aid in list.first { $0.id == aid } }
                ?? list.first
            items.append(MSnipOptionItem(
                id: "llm:auto", title: L("自动跟随当前接口"), subtitle: active?.displayName,
                symbol: "sparkles", isSelected: currentIsLLM && effID == nil
            ))
        }
        for prof in list {
            let isSel = currentIsLLM && (list.count == 1 ? true : effID == prof.id)
            let defModel = prof.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let sub: String? = !prof.isConfiguredReady ? L("待填写密钥") : (defModel.isEmpty ? nil : defModel)
            items.append(MSnipOptionItem(
                id: "llm:\(prof.id.uuidString)", title: prof.displayName,
                subtitle: sub, symbol: "cpu", isSelected: isSel
            ))
        }
        return items
    }

    @inline(never)
    private func showRecognitionEngineMenu(
        target: VisionModelTarget,
        items: [MSnipOptionItem],
        anchoredTo anchor: NSView,
        onKind: @escaping (String) -> Void
    ) {
        MSnipOptionPopover.shared.showSingleSelect(
            anchoredTo: anchor, dark: GeekTheme.isDark, items: items,
            footer: MSnipOptionFooterAction(title: L("管理「模型与服务」…"), symbol: "slider.horizontal.3") { [weak self] in self?.switchTab(.translation) },
            minWidth: max(300, anchor.bounds.width), maxWidth: 420, maxListHeight: 400
        ) { [weak self] _, picked in
            guard let self else { return }
            if picked.id == "action:manage" { self.switchTab(.translation); return }
            let prevProfID = self.resolvedVisionProfileID(for: target)
            if picked.id == "llm:auto" || picked.id.hasPrefix("llm:") {
                let uuid: UUID? = picked.id == "llm:auto" ? nil : UUID(uuidString: String(picked.id.dropFirst(4)))
                if picked.id == "llm:auto" || uuid != nil {
                    if target == .ocr {
                        self.ocrLatex.ocrConfig.engineKind = .visionLLM
                        self.ocrLatex.ocrConfig.visionProfileID = uuid
                    } else {
                        self.ocrLatex.latexConfig.engineKind = .autoVisionLLM
                        self.ocrLatex.latexConfig.visionProfileID = uuid
                    }
                    self.clearIncompatibleVisionOverrideIfNeeded(for: target, previousProfileID: prevProfID)
                }
            } else if picked.id.hasPrefix("kind:") {
                onKind(String(picked.id.dropFirst(5)))
            }
            self.saveOCRAndLatexConfigs(); self.relayoutOCRLatexCards()
            GeekAccessibility.announceValueChange(anchor)
        }
    }

    func presentOCREngineMenu(anchoredTo anchor: NSView) {
        commitOCRAndLatexEdits()
        ocrLatex.visionProfiles = draft.profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol }
        let kind = ocrLatex.ocrConfig.engineKind
        var items: [MSnipOptionItem] = [
            MSnipOptionItem(id: "sec:offline", title: L("离线"), isSectionHeader: true),
            MSnipOptionItem(id: "kind:\(OCREngineKind.appleVision.rawValue)", title: OCREngineKind.appleVision.displayName, subtitle: L("极速 · 免费"), symbol: "text.viewfinder", isSelected: kind == .appleVision)
        ]
        items += buildVisionLLMMenuItems(currentIsLLM: kind == .visionLLM, savedProfileID: ocrLatex.ocrConfig.visionProfileID)
        items += [
            MSnipOptionItem(id: "sec:cloud", title: L("专用 OCR 接口"), isSectionHeader: true),
            MSnipOptionItem(id: "kind:\(OCREngineKind.baiduOCR.rawValue)", title: OCREngineKind.baiduOCR.displayName, subtitle: L("高精度 · 含免费额度"), symbol: "cloud", isSelected: kind == .baiduOCR),
            MSnipOptionItem(id: "kind:\(OCREngineKind.tencentOCR.rawValue)", title: OCREngineKind.tencentOCR.displayName, subtitle: L("通用高精度"), symbol: "cloud", isSelected: kind == .tencentOCR),
            MSnipOptionItem(id: "kind:\(OCREngineKind.youdaoOCR.rawValue)", title: OCREngineKind.youdaoOCR.displayName, subtitle: L("通用图文识别"), symbol: "cloud", isSelected: kind == .youdaoOCR),
            MSnipOptionItem(id: "kind:\(OCREngineKind.customHTTP.rawValue)", title: OCREngineKind.customHTTP.displayName, subtitle: L("通用适配接口"), symbol: "network", isSelected: kind == .customHTTP)
        ]
        showRecognitionEngineMenu(target: .ocr, items: items, anchoredTo: anchor) { [weak self] raw in
            if let k = OCREngineKind(rawValue: raw) { self?.ocrLatex.ocrConfig.engineKind = k }
        }
    }

    func presentLatexEngineMenu(anchoredTo anchor: NSView) {
        commitOCRAndLatexEdits()
        ocrLatex.visionProfiles = draft.profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol }
        let kind = ocrLatex.latexConfig.engineKind
        var items = buildVisionLLMMenuItems(currentIsLLM: kind == .autoVisionLLM, savedProfileID: ocrLatex.latexConfig.visionProfileID)
        items += [
            MSnipOptionItem(id: "sec:latex", title: L("专用公式与离线引擎"), isSectionHeader: true),
            MSnipOptionItem(id: "kind:\(LatexEngineKind.simpleTex.rawValue)", title: LatexEngineKind.simpleTex.displayName, subtitle: L("印刷体 / 手写公式"), symbol: "function", isSelected: kind == .simpleTex),
            MSnipOptionItem(id: "kind:\(LatexEngineKind.mathpix.rawValue)", title: LatexEngineKind.mathpix.displayName, subtitle: L("论文复杂排版"), symbol: "function", isSelected: kind == .mathpix),
            MSnipOptionItem(id: "kind:\(LatexEngineKind.offlineBasic.rawValue)", title: LatexEngineKind.offlineBasic.displayName, subtitle: L("Apple Vision · 免费"), symbol: "text.viewfinder", isSelected: kind == .offlineBasic)
        ]
        showRecognitionEngineMenu(target: .latex, items: items, anchoredTo: anchor) { [weak self] raw in
            if let k = LatexEngineKind(rawValue: raw) { self?.ocrLatex.latexConfig.engineKind = k }
        }
    }

    func syncVisionModelButtons() {
        for target in [VisionModelTarget.ocr, .latex] {
            let field = (target == .ocr) ? ocrLatex.ocrVisionModelField : ocrLatex.latexVisionModelField
            let pickBtn = (target == .ocr) ? ocrLatex.ocrVisionPickBtn : ocrLatex.latexVisionPickBtn
            if let prof = resolvedVisionProfile(for: target) {
                let defModel = prof.model.trimmingCharacters(in: .whitespacesAndNewlines)
                field?.setGeekPlaceholder(defModel.isEmpty ? L("选填，留空沿用接口默认模型") : L("留空沿用：%@", defModel))
                let count = prof.cachedModelChoices.count
                pickBtn?.isEnabled = true
                pickBtn?.toolTip = count > 0
                    ? L("从「%@」已拉取的 %@ 个模型中选择", prof.displayName, count)
                    : L("跟随「模型与服务」已拉取的模型列表，点击可前往拉取")
            } else {
                field?.setGeekPlaceholder(L("选填，留空沿用接口默认模型"))
                pickBtn?.isEnabled = false
                pickBtn?.toolTip = L("请先在「模型与服务」添加并启用大模型接口")
            }
        }
    }

    func onPickVisionModelClicked(for target: VisionModelTarget) {
        commitOCRAndLatexEdits()
        let statusLabel = (target == .ocr) ? ocrLatex.ocrTestStatusLabel : ocrLatex.latexTestStatusLabel
        guard let prof = resolvedVisionProfile(for: target),
              let anchor = (target == .ocr) ? ocrLatex.ocrVisionModelBox : ocrLatex.latexVisionModelBox else {
            statusLabel?.setTextWithTooltip(L("请先在「模型与服务」添加并启用大模型接口"), color: GeekTheme.amber)
            return
        }
        let cached = prof.cachedModelChoices
        let current = ((target == .ocr) ? ocrLatex.ocrConfig.visionModelOverride : ocrLatex.latexConfig.visionModelOverride)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let defaultTitle = prof.model.isEmpty ? L("沿用接口默认模型") : L("沿用接口默认模型 (%@)", prof.model)
        var ordered = cached
        if !ordered.isEmpty && !prof.model.isEmpty && !ordered.contains(prof.model) { ordered.insert(prof.model, at: 0) }
        let footer = MSnipOptionFooterAction(
            title: cached.isEmpty ? L("前往「模型与服务」拉取模型…") : L("管理「模型与服务」…"),
            symbol: cached.isEmpty ? "arrow.right.circle" : "slider.horizontal.3"
        ) { [weak self] in
            guard let self else { return }
            if let idx = self.draft.profiles.firstIndex(where: { $0.id == prof.id }) { self.selectedIndex = idx }
            self.switchTab(.translation)
        }
        presentModelChoicesPopover(anchoredTo: anchor, models: ordered, selectedID: current, defaultResetTitle: defaultTitle, footer: footer) { [weak self] id in
            self?.applyVisionModel(id, for: target)
        }
    }

    private func applyVisionModel(_ modelID: String, for target: VisionModelTarget) {
        let statusLabel = (target == .ocr) ? ocrLatex.ocrTestStatusLabel : ocrLatex.latexTestStatusLabel
        if target == .ocr {
            ocrLatex.ocrVisionModelField?.stringValue = modelID
            ocrLatex.ocrConfig.visionModelOverride = modelID
        } else {
            ocrLatex.latexVisionModelField?.stringValue = modelID
            ocrLatex.latexConfig.visionModelOverride = modelID
        }
        saveOCRAndLatexConfigs()
        statusLabel?.setTextWithTooltip(modelID.isEmpty ? L("✓ 已设为沿用接口默认模型") : L("✓ 已选择模型：%@", modelID), color: GeekTheme.emerald)
    }

    func popAddProviderMenu() {
        commitCurrentFormEdits()
        ProviderAddAndPresetPopover.shared.showAddService(anchoredTo: addBtn) { [weak self] created in
            guard let self else { return }
            self.draft.profiles.append(created)
            self.selectedIndex = self.draft.profiles.count - 1
            self.isAdvancedExpanded = (created.kind == .customWebhook)
            self.persistDraft()
            self.refreshTopBarPopups()
            self.tableView.reloadData()
            self.tableView.selectRowIndexes(IndexSet(integer: self.selectedIndex), byExtendingSelection: false)
            self.loadSelectedProfileIntoForm()
        }
    }

    func removeSelectedProvider() {
        guard draft.profiles.count > 1, draft.profiles.indices.contains(selectedIndex) else { NSSound.beep(); return }
        let removed = draft.profiles.remove(at: selectedIndex)
        TranslationSettingsConfig.deleteKeychainSecret(for: removed.id)
        selectedIndex = max(0, min(selectedIndex, draft.profiles.count - 1))
        if !draft.profiles.contains(where: { $0.id == draft.activeProfileID }) { draft.activeProfileID = draft.profiles.first?.id }
        isAdvancedExpanded = false
        persistDraft(); refreshTopBarPopups(); tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        loadSelectedProfileIntoForm()
    }

    func onSelectLLMProtocolIndex(_ idx: Int) {
        let kinds = TranslationProviderKind.llmProtocolCases
        guard kinds.indices.contains(idx), draft.profiles.indices.contains(selectedIndex) else { return }
        commitCurrentFormEdits()
        let nextKind = kinds[idx]
        var p = draft.profiles[selectedIndex]
        guard p.kind != nextKind else { return }
        // 切换「接口格式」绝不擅自改写用户的接口地址、密钥、模型或预设归属
        p.kind = nextKind
        draft.profiles[selectedIndex] = p
        persistDraft()
        loadSelectedProfileIntoForm()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
    }

    func onSelectKindIndex(_ kIdx: Int) {
        guard draft.profiles.indices.contains(selectedIndex), TranslationProviderKind.allCases.indices.contains(kIdx) else { return }
        commitCurrentFormEdits()
        let newKind = TranslationProviderKind.allCases[kIdx]
        let tpl = TranslationProviderProfile.makePreset(newKind)
        var p = draft.profiles[selectedIndex]
        p.kind = newKind
        if p.endpoint.isEmpty { p.endpoint = tpl.endpoint }
        if p.model.isEmpty { p.model = tpl.model }
        if p.customBodyTemplate.isEmpty { p.customBodyTemplate = tpl.customBodyTemplate }
        if p.customResponsePath.isEmpty { p.customResponsePath = tpl.customResponsePath }
        draft.profiles[selectedIndex] = p
        loadSelectedProfileIntoForm()
    }

    func popLLMPresetMenu(from anchor: NSView) {
        commitCurrentFormEdits()
        let currentEndpoint = draft.profiles.indices.contains(selectedIndex) ? draft.profiles[selectedIndex].endpoint : ""
        ProviderAddAndPresetPopover.shared.showLLMPresetPicker(anchoredTo: anchor, currentEndpoint: currentEndpoint) { [weak self] preset in
            guard let self, self.draft.profiles.indices.contains(self.selectedIndex) else { return }
            self.commitCurrentFormEdits()
            var p = self.draft.profiles[self.selectedIndex]
            if preset == .customOpenAI {
                // 切换为「自定义 / 中转站」：完整保留当前「接口格式」，仅清理旧官网预设预填的地址与默认模型
                if let prevOfficial = LLMQuickPreset.match(endpoint: p.endpoint) {
                    p.endpoint = ""
                    if p.model == prevOfficial.defaultModel { p.model = "" }
                    if p.name == prevOfficial.shortName { p.name = preset.shortName }
                }
            } else {
                p.kind = preset.providerKind
                p.name = preset.shortName
                p.endpoint = preset.baseURL
                p.model = preset.defaultModel
            }
            self.draft.profiles[self.selectedIndex] = p
            self.persistDraft()
            self.loadSelectedProfileIntoForm()
            self.tableView.reloadData()
            self.tableView.selectRowIndexes(IndexSet(integer: self.selectedIndex), byExtendingSelection: false)
            if preset == .customOpenAI && p.endpoint.isEmpty { self.window?.makeFirstResponder(self.endpointField) }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let endpointField, (obj.object as? NSTextField) === endpointField,
              draft.profiles.indices.contains(selectedIndex),
              draft.profiles[selectedIndex].kind.isLLMProtocol else { return }
        let ep = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = LLMQuickPreset.match(endpoint: ep)
        llmPresetPill.customDisplayTitle = matched?.shortName ?? L("自定义 / 中转站")
        let hasLink = (matched?.consoleURL != nil)
        presetGetKeyBtn.isHidden = !hasLink
        let fullW = formScrollView.bounds.width - 114
        llmPresetPill.frame.size.width = hasLink ? (fullW - 94) : fullW
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            control.window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if activeTab == .ocrAndLatex {
            commitOCRAndLatexEdits(); saveOCRAndLatexConfigs()
        } else if activeTab == .translation {
            commitCurrentFormEdits(); persistDraft()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        flushActiveSettingsPage()
        scheduleAutoCloseIfInactive()
    }
}
