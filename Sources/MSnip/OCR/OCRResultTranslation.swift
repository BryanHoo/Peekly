import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 双栏对照浮窗流式翻译控制条（自定义清爽胶囊下拉选择器 + 实时流式译文输出）扩展
@MainActor
extension OCRResultController {
    func syncPinButton() {
        guard let pinTopButton else { return }
        pinTopButton.isToggledOn = isPinned
        pinTopButton.symbolName = isPinned ? "pin.fill" : "pin"
        pinTopButton.toolTip = isPinned
            ? L("当前已固定置顶（点击取消固定，失焦后自动收起）")
            : L("固定在屏幕上（当前失焦自动收起，点击钉住保持显示）")
    }

    func togglePin() {
        isPinned.toggle()
        ResultWindowKind.ocr.isAlwaysOnTop = isPinned
        if let win = window { ResultWindowChrome.applyWindowLevel(to: win, alwaysOnTop: true) }
        syncPinButton()
    }

    func closeWindow() {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        FloatingTooltipHUD.hideAll()
        LanguagePickerPopover.shared.closeIfShown()
        MSnipOptionPopover.shared.closeIfShown()
        window?.close()
    }

    /// 用户点复制按钮或按 ⌘↩ 复制后：窗口没置顶就关掉（提示改用 Toast），置顶了则留着继续用
    func finishUserCopy(message: String) {
        if !isPinned {
            ToastHUD.show(message: message)
            closeWindow()
        } else {
            setStatusBadge(message, color: MSnipUITheme.success)
            relayoutContent()
        }
    }

    /// 未固定状态下点击窗口外部失焦后自动关闭（避开下拉菜单、语种弹窗、系统语言包弹窗与刚打开时的窗口切换期）
    func scheduleAutoCloseIfUnpinned() {
        guard !isPinned, !isSuppressingAutoClose else { return }
        pendingAutoCloseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPinned, !self.isSuppressingAutoClose,
                      let win = self.window, win.isVisible, !win.isKeyWindow,
                      win.attachedSheet == nil,
                      NSApp.modalWindow == nil,
                      !LanguagePickerPopover.shared.isShown,
                      !MSnipOptionPopover.shared.isShown,
                      NSApp.keyWindow == nil else { return }
                win.close()
            }
        }
        pendingAutoCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    func buildOCREngineControls(in container: NSView) {
        let engPill = LightDropdownPill(symbol: "text.viewfinder", items: OCREngineKind.allCases.map(\.shortName))
        engPill.fontSize = 10.5
        engPill.toolTip = L("快速切换文字识别引擎（Apple 离线 / AI 视觉 / 百度 / 腾讯 / 有道 / 自定义 HTTP）")
        engPill.onSelect = { [weak self] idx in
            guard let self, OCREngineKind.allCases.indices.contains(idx), let img = self.currentCGImage else { return }
            self.selectedOCREngine = OCREngineKind.allCases[idx]
            self.exactModeButton?.isHidden = (self.selectedOCREngine != .appleVision)
            self.requestToken &+= 1
            self.relayoutContent()
            self.runSelectedOCREngine(on: img, token: self.requestToken)
        }
        container.addSubview(engPill)
        self.ocrEnginePill = engPill

        if ocrConfigObserver == nil {
            ocrConfigObserver = NotificationCenter.default.addObserver(forName: .msnipOCRLatexConfigChanged, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.selectedOCREngine = OCRRecognitionConfig.load().engineKind
                    self.ocrEnginePill?.selectedIndex = OCREngineKind.allCases.firstIndex(of: self.selectedOCREngine) ?? 0
                    self.exactModeButton?.isHidden = (self.selectedOCREngine != .appleVision)
                    self.refreshTranslationPopups(); self.relayoutContent()
                }
            }
        }
    }

    func applyPreRecognizedOutcome(_ out: VisionLLMOCROutcome, on image: CGImage, token: UInt64) {
        attachLiveTextAndBarcodes(for: image, token: token)
        applyNonAppleOutcome(out, alreadyCopied: true)
    }

    func attachLiveTextOnly(for image: CGImage, token: UInt64) {
        Task { @MainActor [weak self] in
            let live = await VisionTextExtractor.analyzeLiveTextOverlay(cgImage: image)
            guard let self, self.requestToken == token else { return }
            self.liveImageView?.applyPrecomputedAnalysis(live, highlightBlocks: false)
        }
    }

    func attachLiveTextAndBarcodes(for image: CGImage, token: UInt64) {
        Task { @MainActor [weak self] in
            async let liveObj = VisionTextExtractor.analyzeLiveTextOverlay(cgImage: image)
            async let codes = VisionTextExtractor.detectBarcodesOffMain(cgImage: image)
            let (live, qrList) = await (liveObj, codes)
            guard let self, self.requestToken == token else { return }
            self.liveImageView?.applyPrecomputedAnalysis(live, highlightBlocks: false)
            self.nonAppleQRPayloads = qrList
            if let firstQR = qrList.first {
                self.qrBannerBox.isHidden = false
                self.qrValueLabel.stringValue = L("二维码：%@", firstQR)
                self.qrValueLabel.toolTip = firstQR
                let low = firstQR.lowercased(); self.qrOpenBtn.isHidden = !(low.hasPrefix("http://") || low.hasPrefix("https://"))
                self.relayoutContent()
            }
        }
    }

    private func applyNonAppleOutcome(_ out: VisionLLMOCROutcome, alreadyCopied: Bool) {
        currentOutput = nil; rawNonAppleText = out.text
        let shown = (layoutMode == .mergeParagraphs) ? OCRTextFormatter.mergeTranscriptLines(out.text) : out.text
        textView.string = shown
        if !isTranslationActive {
            let elapsed = TextTranslationPipeline.elapsedText(milliseconds: out.elapsedMs)
            let text = alreadyCopied ? L("✓ %@ · %@ · 已复制", out.providerName, elapsed) : "✓ \(out.providerName) · \(elapsed)"
            setStatusBadge(text, color: MSnipUITheme.success)
        }
        updateStatsLabel(); relayoutContent()
        if isTranslationActive { triggerStreamingTranslation() }
    }

    func runSelectedOCREngine(on image: CGImage, token: UInt64) {
        visionOCRTask?.cancel(); visionOCRTask = nil
        if selectedOCREngine != .appleVision {
            let engine = selectedOCREngine
            let ocrCfg = OCRRecognitionConfig.load()
            let activeID = TranslationService.shared.settings.activeProfileID
            let profiles = VisionLLMOCRService.availableVisionLLMProfiles()
            setStatusBadge(L("正在用「%@」识别…", engine.shortName), color: MSnipUITheme.accent)
            tableCopyButton?.isHidden = true; relayoutContent()
            // 仅挂载左图 Live Text + 轻量二维码扫描，绝不冗余跑整套离线 OCR
            attachLiveTextAndBarcodes(for: image, token: token)
            visionOCRTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let out = try await CloudOCRService.recognizeText(
                        image: image, engine: engine, config: ocrCfg, activeProfileID: activeID, profiles: profiles
                    )
                    guard !Task.isCancelled, self.requestToken == token else { return }
                    self.applyNonAppleOutcome(out, alreadyCopied: false)
                } catch {
                    guard !Task.isCancelled, self.requestToken == token else { return }
                    let warn = L("⚠ %@（已回退离线）", error.localizedDescription)
                    let output = await VisionTextExtractor.recognizeTextOnlyOffMain(cgImage: image, exactCodeMode: self.exactCodeMode)
                    guard !Task.isCancelled, self.requestToken == token else { return }
                    self.applyRecognitionOutput(output, fallbackWarning: warn)
                }
            }
            return
        }
        setStatusBadge(L("正在离线识别…"), color: MSnipUITheme.inkSecondary)
        relayoutContent()
        // 主 Vision 识字与左侧实况文本完全解耦：右栏原文秒出，不再被 VisionKit / mediaanalysisd 偶发卡顿拖死
        let exact = exactCodeMode
        attachLiveTextOnly(for: image, token: token)
        visionOCRTask = Task { @MainActor [weak self] in
            let output = await VisionTextExtractor.recognizeTextOnlyOffMain(cgImage: image, exactCodeMode: exact)
            guard let self, !Task.isCancelled, self.requestToken == token else { return }
            self.applyRecognitionOutput(output)
            // 主 Vision 没认出字（艺术字、竖排海报）时用实况文本补位。左图的实况文本与主识字谁先回来不确定，
            // 所以这里在主识字之后再单独分析一次，只走这条少见的空结果路径
            guard output.preservedText.isEmpty else { return }
            let live = await VisionTextExtractor.analyzeLiveTextOverlay(cgImage: image)
            guard !Task.isCancelled, self.requestToken == token,
                  let fallback = VisionTextExtractor.fallbackOutput(from: live, existingQR: output.qrPayloads) else { return }
            self.applyRecognitionOutput(fallback)
        }
    }

    func buildTableCopyButton(in root: NSView) {
        let btn = OCRPillButton(title: L("复制表格"), symbol: "tablecells", height: 26, fontSize: 11.5)
        btn.toolTip = L("复制为 Markdown 表格（按住 ⌥ 点击复制 TSV，可直接粘贴进 Excel / Numbers 分列）")
        btn.isHidden = true
        btn.onClick = { [weak self] in
            guard let self, let tbl = self.currentOutput?.tableResult else { return }
            let useTSV = NSEvent.modifierFlags.contains(.option)
            ClipboardAndSave.copyText(useTSV ? tbl.tsv : tbl.markdown)
            let msg = useTSV
                ? L("✓ 已复制 TSV 表格（%@×%@）", tbl.rows.count, tbl.columnCount)
                : L("✓ 已复制 Markdown 表格（%@×%@）", tbl.rows.count, tbl.columnCount)
            self.finishUserCopy(message: msg)
        }
        root.addSubview(btn)
        self.tableCopyButton = btn
    }

    func applyWindowTheme(dark: Bool) {
        guard let win = window, let root = win.contentView else { return }
        ResultWindowChrome.applyAppearance(to: win, dark: dark)
        if let themeButton { ResultWindowChrome.syncThemeButton(themeButton, dark: dark) }
        topDivider.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.borderHairline, dark: dark)
        for card in [leftCard!, sourceCard!, transCard!] { ResultWindowChrome.styleCardLayer(card, dark: dark) }
        let well = ResultTheme.cgColor(ResultTheme.well, dark: dark)
        imageWell.layer?.backgroundColor = well
        languageGroup.styleRoundedLayer(radius: 6, fill: well)
        engineGroup.styleRoundedLayer(radius: 6, fill: well)
        qrBannerBox?.layer?.backgroundColor = ResultTheme.cgColor(ResultTheme.activeSoftFill, dark: dark)
        ResultWindowChrome.invalidateSubtree(root)
    }

    func buildTranslationSubtree(in root: NSView) {
        let card = TextCardView(cornerRadius: 10)
        card.isHidden = true

        card.addSubview(languageGroup)
        card.addSubview(engineGroup)
        let hdr = ResultWindowChrome.makeLabel(L("译文"), size: 11, weight: .semibold, color: ResultTheme.selectedInk)
        card.addSubview(hdr)
        self.transHeaderLabel = hdr

        let srcPill = LightDropdownPill()
        srcPill.fontSize = 10.5
        srcPill.customDisplayTitle = (selectedSourceLang ?? .auto).shortDisplayName
        srcPill.toolTip = L("选择源语种（默认自动检测；手动指定可避免短词误判）")
        srcPill.setAccessibilityLabel(L("源语种"))
        srcPill.onCustomClick = { [weak self] anchor in
            guard let self else { return }
            let cur = self.selectedSourceLang ?? .auto
            LanguagePickerPopover.shared.showSource(anchoredTo: anchor, current: cur, dark: ResultWindowChrome.prefersDarkAppearance) { [weak self] picked in
                guard let self else { return }
                self.selectedSourceLang = picked
                self.sourceLangPill?.customDisplayTitle = picked.shortDisplayName
                self.relayoutContent()
                self.triggerStreamingTranslation()
            }
        }
        card.addSubview(srcPill)
        self.sourceLangPill = srcPill

        let swapBtn = OCRPillButton(title: "", symbol: "arrow.left.arrow.right", height: 20)
        swapBtn.toolTip = L("互换源语种与目标语种")
        swapBtn.setAccessibilityLabel(L("互换语种"))
        swapBtn.onClick = { [weak self] in
            guard let self else { return }
            let cfg = TranslationService.shared.settings
            let curSrc = self.selectedSourceLang ?? .auto
            let curDst = self.selectedTargetLang ?? cfg.targetLang
            guard let swapped = TranslationLanguageSwap.swap(source: curSrc, target: curDst, sampleText: self.textView?.string ?? "") else { return }
            self.selectedSourceLang = swapped.source
            self.selectedTargetLang = swapped.target
            self.sourceLangPill?.customDisplayTitle = swapped.source.shortDisplayName
            self.targetLangPill?.customDisplayTitle = swapped.target.shortDisplayName
            self.relayoutContent()
            self.triggerStreamingTranslation()
        }
        card.addSubview(swapBtn)
        self.swapLangBtn = swapBtn

        let langPill = LightDropdownPill()
        langPill.fontSize = 10.5
        langPill.customDisplayTitle = TranslationService.shared.settings.targetLang.shortDisplayName
        langPill.toolTip = L("选择目标语种或输入自定义风格")
        langPill.setAccessibilityLabel(L("目标语种"))
        langPill.onCustomClick = { [weak self] anchor in
            guard let self else { return }
            let cur = self.selectedTargetLang ?? TranslationService.shared.settings.targetLang
            LanguagePickerPopover.shared.show(anchoredTo: anchor, current: cur, dark: ResultWindowChrome.prefersDarkAppearance) { [weak self] picked in
                guard let self else { return }
                self.selectedTargetLang = picked
                self.targetLangPill?.customDisplayTitle = picked.shortDisplayName
                TranslationService.shared.updateSettings { $0.targetLang = picked }
                self.relayoutContent()
                self.triggerStreamingTranslation()
            }
        }
        card.addSubview(langPill)
        self.targetLangPill = langPill

        let engPill = LightDropdownPill(symbol: "cpu")
        engPill.fontSize = 10.5
        engPill.toolTip = L("切换当前翻译引擎")
        engPill.setAccessibilityLabel(L("翻译引擎"))
        engPill.onSelect = { [weak self] idx in
            guard let self else { return }
            let list = TranslationService.shared.selectableProfiles
            guard list.indices.contains(idx) else { return }
            let pid = list[idx].id
            self.selectedEngineID = pid
            TranslationService.shared.updateSettings { $0.activeProfileID = pid }
            self.relayoutContent()
            self.triggerStreamingTranslation()
        }
        card.addSubview(engPill)
        self.enginePill = engPill

        let rtBtn = OCRPillButton(title: "", symbol: "arrow.clockwise", height: 20)
        rtBtn.toolTip = L("按当前原文与所选翻译引擎重新翻译")
        rtBtn.setAccessibilityLabel(L("重新请求此引擎"))
        rtBtn.onClick = { [weak self] in self?.triggerStreamingTranslation() }
        card.addSubview(rtBtn); self.retranslateBtn = rtBtn

        let cpBtn = OCRPillButton(title: "", symbol: "doc.on.doc", height: 20)
        cpBtn.toolTip = L("复制此条译文")
        cpBtn.setAccessibilityLabel(L("复制此条译文"))
        cpBtn.onClick = { [weak self] in _ = self?.copyTranslationText() }
        card.addSubview(cpBtn); self.copyTransMiniBtn = cpBtn

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 360, height: 180))
        scroll.configureOverlayScroll()
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 340, height: 180))
        tv.configurePlainEditor(
            minHeight: 60, font: .systemFont(ofSize: editorFontSize), textColor: ResultTheme.text,
            inset: NSSize(width: 3, height: 8), lineSpacing: 4.5
        )
        scroll.documentView = tv; card.addSubview(scroll)
        card.targetTextView = tv
        root.addSubview(card)
        self.transCard = card; self.transScrollView = scroll; self.transTextView = tv
    }

    func layoutTranslationCardContent() {
        let W = transCard.bounds.width, H = transCard.bounds.height
        let hdrH: CGFloat = 28
        let hdrY = H - hdrH

        transHeaderLabel.sizeToFit()
        ResultWindowChrome.placeCenteredNonFlipped(transHeaderLabel, x: 12, width: transHeaderLabel.frame.width + 2, centerY: hdrY + hdrH * 0.5)

        let btnY = round(hdrY + (hdrH - 20) * 0.5)
        let gap = ResultControlSpacing.tools
        copyTransMiniBtn.frame = NSRect(x: W - 8 - 20, y: btnY, width: 20, height: 20)
        retranslateBtn.frame = NSRect(x: copyTransMiniBtn.frame.minX - gap - 20, y: btnY, width: 20, height: 20)

        let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        let srcTitle = sourceLangPill.customDisplayTitle ?? ""
        let dstTitle = targetLangPill.customDisplayTitle ?? ""
        let engTitle = enginePill.items.indices.contains(enginePill.selectedIndex) ? enginePill.items[enginePill.selectedIndex] : ""
        let srcW = min(116, max(58, ceil(GeekTheme.measureTextWidth(srcTitle, font: font)) + 28))
        let dstW = min(116, max(56, ceil(GeekTheme.measureTextWidth(dstTitle, font: font)) + 28))
        let desiredEngineW = min(176, max(104, ceil(GeekTheme.measureTextWidth(engTitle, font: font)) + 44))
        let swapW: CGFloat = 20
        let groupW = srcW + dstW + swapW + gap * 2 + ResultControlSpacing.actions

        // 先让出装饰图标。长语种组合再单独占一行，避免引擎名挤掉语言选择器。
        let space = retranslateBtn.frame.minX - gap - transHeaderLabel.frame.maxX - 8 - groupW
        let wrapped = desiredEngineW - 16 > space
        let availRight = wrapped ? W - 8 : retranslateBtn.frame.minX - gap
        let available = wrapped ? availRight - 8 - groupW : space
        let showIcon = desiredEngineW <= available
        enginePill.symbolName = showIcon ? "cpu" : nil
        let engW = min(available, desiredEngineW - (showIcon ? 0 : 16))
        let rowY = wrapped ? btnY - 23 : btnY
        let engX = availRight - engW
        let dstX = engX - ResultControlSpacing.actions - dstW
        let swapX = dstX - gap - swapW
        let srcX = swapX - gap - srcW
        sourceLangPill.frame = NSRect(x: srcX, y: rowY, width: srcW, height: 20)
        swapLangBtn.frame = NSRect(x: swapX, y: rowY, width: swapW, height: 20)
        targetLangPill.frame = NSRect(x: dstX, y: rowY, width: dstW, height: 20)
        enginePill.frame = NSRect(x: engX, y: rowY, width: engW, height: 20)

        languageGroup.frame = sourceLangPill.frame.union(targetLangPill.frame).insetBy(dx: 0, dy: -0.5)
        engineGroup.frame = enginePill.frame.insetBy(dx: 0, dy: -0.5)

        let bodyTop = rowY - 4
        transScrollView.frame = NSRect(x: 4, y: 2, width: W - 8, height: max(40, bodyTop - 3))
        transCard.bodyMaxY = bodyTop
        TextCardMetrics.syncTextViewBounds(transTextView, in: transScrollView)
    }

    func refreshTranslationPopups() {
        guard enginePill != nil, targetLangPill != nil else { return }
        let cfg = TranslationService.shared.settings
        let enabled = TranslationService.shared.selectableProfiles
        enginePill.items = enabled.map(\.displayName)
        enginePill.itemSubtitles = enabled.map { TextTranslateWindowController.serviceKindBadge($0.kind) }
        let activeID = selectedEngineID ?? cfg.resolvedActiveProfile?.id ?? cfg.activeProfileID
        if let idx = enabled.firstIndex(where: { $0.id == activeID }) {
            enginePill.selectedIndex = idx
        } else {
            enginePill.selectedIndex = 0
        }

        let source = selectedSourceLang ?? .auto
        sourceLangPill?.customDisplayTitle = source.shortDisplayName

        let target = selectedTargetLang ?? cfg.targetLang
        targetLangPill.customDisplayTitle = target.shortDisplayName
    }

    func currentTranslationSignature() -> String {
        let source = textView?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cfg = TranslationService.shared.settings
        let eng = (selectedEngineID ?? cfg.resolvedActiveProfile?.id)?.uuidString ?? "auto"
        let srcLang = (selectedSourceLang ?? .auto).rawValue
        let lang = (selectedTargetLang ?? cfg.targetLang).rawValue
        return "\(eng)|\(srcLang)|\(lang)|\(source)"
    }

    func syncTranslationMode() {
        translateButton.isToggledOn = isTranslationActive
        titleLabel.stringValue = isTranslationActive ? L("截图翻译") : L("截图识字")
        copyButton.title = isTranslationActive ? L("复制译文") : L("复制文本")
    }

    func toggleTranslationPane() {
        isTranslationActive.toggle()
        syncTranslationMode()
        relayoutContent()
        if isTranslationActive {
            refreshTranslationPopups()
            relayoutContent()
            let curSig = currentTranslationSignature()
            let existing = transTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if lastTranslationFailed || lastTranslatedSignature != curSig || existing.isEmpty {
                triggerStreamingTranslation()
            }
        }
    }

    func triggerStreamingTranslation() {
        guard isTranslationActive else { return }
        let source = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else {
            transTextView.string = L("等待识别原文…")
            return
        }

        translationTask?.cancel(); translationToken &+= 1
        let tToken = translationToken
        let requestSig = currentTranslationSignature()
        lastTranslationFailed = false
        lastTranslatedSignature = nil
        transTextView.string = L("正在翻译…")
        setStatusBadge(L("正在请求翻译…"), color: MSnipUITheme.accent)
        relayoutContent()

        let hostWin = self.window; let engID = self.selectedEngineID; let srcLang = self.selectedSourceLang; let lang = self.selectedTargetLang

        translationTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let res = try await TranslationService.shared.translateDocument(
                    text: source, sourceOverride: srcLang, targetOverride: lang, profileOverrideID: engID, hostWindow: hostWin,
                    onStreamChunk: { [weak self] partial in
                        guard let self, self.translationToken == tToken else { return }
                        self.transTextView.string = partial
                    }
                )
                guard !Task.isCancelled, self.translationToken == tToken else { return }
                self.lastTranslationFailed = false
                self.lastTranslatedSignature = requestSig
                self.transTextView.string = res.translatedText
                TranslationService.shared.recordReadTranslation(
                    appKey: self.sourceAppKey,
                    sourceText: source,
                    explicitSource: srcLang ?? .auto
                )
                let fbNote = res.usedFallback ? L(" (备选)") : ""
                let skipNote = res.skippedDefault.map { " · \($0.shortReasonText)" } ?? ""
                let elapsed = TextTranslationPipeline.elapsedText(milliseconds: res.elapsedMs)
                self.setStatusBadge("✓ \(res.providerName)\(fbNote) · \(elapsed)\(skipNote)", color: MSnipUITheme.success)
                self.relayoutContent()
            } catch {
                guard !Task.isCancelled, self.translationToken == tToken else { return }
                self.lastTranslationFailed = true
                self.transTextView.string = L("翻译未完成：%@\n\n点击右上角设置图标可切换免费的 macOS 原生离线翻译或检查 API Key。", error.localizedDescription)
                self.setStatusBadge(L("翻译未完成"), color: MSnipUITheme.warning)
                self.relayoutContent()
            }
        }
    }

    #if DEBUG
    func debugPrepareForAudit(withTranslation: Bool, sampleImage: CGImage?) {
        ensureWindowCreated()
        isTranslationActive = withTranslation
        layoutMode = withTranslation ? .mergeParagraphs : .preserveLines
        selectedOCREngine = .appleVision
        mergeModeButton.isToggledOn = (layoutMode == .mergeParagraphs)
        syncTranslationMode()
        ocrEnginePill.selectedIndex = 0
        exactModeButton.isHidden = false
        exactModeButton.isToggledOn = false
        qrBannerBox.isHidden = true
        tableCopyButton.isHidden = true
        if let img = sampleImage {
            let logical = NSSize(width: CGFloat(img.width) * 0.5, height: CGFloat(img.height) * 0.5)
            liveImageView.setPreviewImageOnly(cgImage: img, logicalSize: logical, highlightBlocks: false)
        }
        textView.string = "Lightweight native screenshot, OCR and translation tool for macOS.\nSupports offline Vision OCR, LaTeX formulas, and side-by-side translation."
        if withTranslation {
            sourceLangPill.customDisplayTitle = TranslationSourceLang.auto.shortDisplayName
            targetLangPill.customDisplayTitle = TranslationTargetLang.autoZhEn.shortDisplayName
            enginePill.items = [L("Apple 离线翻译"), "DeepSeek Chat"]
            enginePill.selectedIndex = 0
            transTextView.string = "适用于 macOS 的轻量纯原生截图、离线识字与翻译工具。\n支持离线 Vision 识字、LaTeX 公式识别与双栏流式翻译对照。"
            setStatusBadge("✓ \(L("Apple 离线翻译")) · 48 ms", color: MSnipUITheme.success)
        } else {
            transTextView.string = ""
            setStatusBadge(L("✓ 识别完成 · %@ 字", textView.string.count), color: MSnipUITheme.success)
        }
        updateStatsLabel()
        relayoutContent()
    }
    #endif
}

// MARK: - 结果浮窗自定义按钮与控件

/// OCR 与翻译对照窗使用的清爽浅色白底胶囊按钮（支持高亮激活态、主色调 CTA 态及手指光标）
final class OCRPillButton: NSView {
    var title: String { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var symbolName: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var isBorderless = false { didSet { needsDisplay = true } }
    var shortcutHint: String? { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var isToggledOn: Bool = false { didSet { needsDisplay = true } }
    var isPrimaryAccent: Bool = false { didSet { needsDisplay = true } }
    var pillHeight: CGFloat = 28 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var fontSize: CGFloat = 12 { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    var onClick: (() -> Void)?

    private var hovered = false
    private var hoverToolTip: String?

    override var toolTip: String? {
        get { hoverToolTip }
        set {
            hoverToolTip = newValue
            super.toolTip = nil
            if hovered { FloatingTooltipHUD.show(newValue, anchorRectInView: bounds, of: self) }
        }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(title: String, symbol: String? = nil, primary: Bool = false, height: CGFloat = 28, fontSize: CGFloat = 12) {
        self.title = title
        self.symbolName = symbol
        self.isPrimaryAccent = primary
        self.pillHeight = height
        self.fontSize = fontSize
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        if let shortcutHint {
            let label = GeekTheme.measureTextWidth(title, font: .systemFont(ofSize: fontSize, weight: .semibold))
            let keys = GeekTheme.measureTextWidth(shortcutHint, font: .systemFont(ofSize: 10, weight: .medium))
            let padding = ResultControlSpacing.inset * 2 + ResultControlSpacing.shortcut
            return NSSize(width: ceil(label + keys) + padding, height: pillHeight)
        }
        if title.isEmpty, let sym = symbolName {
            let iconPt: CGFloat = pillHeight <= 18 ? 9.5 : (pillHeight <= 20 ? 10.5 : (pillHeight <= 22 ? 11.0 : (pillHeight <= 24 ? 11.5 : 13.0)))
            let symW = GeekTheme.symbolEntry(sym, pointSize: iconPt, weight: .medium)?.pointSize.width ?? 0
            let w = (symW > pillHeight - 4) ? ceil(symW) + 8 : pillHeight
            return NSSize(width: max(pillHeight, w), height: pillHeight)
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: .medium)]
        let tw = (title as NSString).size(withAttributes: attrs).width
        let iconW: CGFloat = symbolName != nil ? (fontSize + 3.5) : 0
        let hPad: CGFloat = pillHeight <= 20 ? 13 : (pillHeight <= 24 ? 16 : 18)
        return NSSize(width: ceil(tw + iconW + hPad), height: pillHeight)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
        FloatingTooltipHUD.show(hoverToolTip, anchorRectInView: bounds, of: self)
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
        FloatingTooltipHUD.hide(for: self)
    }

    override func mouseDown(with event: NSEvent) { _ = activate() }

    func activate() -> Bool {
        guard let onClick, !isHiddenOrHasHiddenAncestor else { return false }
        FloatingTooltipHUD.hide(for: self)
        onClick()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            hovered = false
            FloatingTooltipHUD.hide(for: self)
        }
    }

    override func viewDidHide() {
        super.viewDidHide()
        hovered = false
        FloatingTooltipHUD.hide(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cornerR: CGFloat = pillHeight <= 20 ? 5.0 : (pillHeight <= 24 ? 5.5 : 7.0)
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = CGPath(roundedRect: r, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)

        ctx.saveGState()
        let fg: NSColor
        if isBorderless {
            if isToggledOn || hovered {
                let fill = isToggledOn ? ResultTheme.accent.withAlphaComponent(0.12) : ResultTheme.inkPrimary.withAlphaComponent(0.08)
                ctx.fillRoundedRect(r, radius: cornerR, color: fill.cgColor)
            }
            fg = isToggledOn ? ResultTheme.accent : (hovered ? ResultTheme.inkPrimary : ResultTheme.inkSecondary)
        } else if isPrimaryAccent {
            MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: r, radius: cornerR, hovered: hovered)
            fg = .white
        } else if isToggledOn {
            ctx.setFillColor(ResultTheme.activeSoftFill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(ResultTheme.accent.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path)
            ctx.strokePath()
            fg = ResultTheme.accent
        } else {
            ctx.setFillColor((hovered ? ResultTheme.subtleFill : ResultTheme.cardSolid).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(ResultTheme.borderStrong.cgColor)
            ctx.setLineWidth(1.0)
            ctx.addPath(path)
            ctx.strokePath()
            fg = ResultTheme.inkPrimary
        }

        if let shortcutHint {
            let content = bounds.insetBy(dx: ResultControlSpacing.inset, dy: 0)
            GeekTheme.drawText(title, in: content, font: .systemFont(ofSize: fontSize, weight: .semibold), color: fg)
            GeekTheme.drawText(shortcutHint, in: content, font: .systemFont(ofSize: 10, weight: .medium),
                               color: fg.withAlphaComponent(isPrimaryAccent ? 0.82 : 0.61), align: .right)
            ctx.restoreGState()
            return
        }
        let iconPt: CGFloat = pillHeight <= 18 ? 9.5 : (pillHeight <= 20 ? 10.5 : (pillHeight <= 22 ? 11.0 : (pillHeight <= 24 ? 11.5 : 13.0)))
        if title.isEmpty, let sym = symbolName {
            GeekTheme.drawSymbol(sym, pointSize: iconPt, weight: .medium, in: bounds, alpha: 0.96, tint: fg)
            ctx.restoreGState()
            return
        }

        let font = NSFont.systemFont(ofSize: fontSize, weight: (isPrimaryAccent || isToggledOn) ? .semibold : .medium)
        let symPt = max(9.5, fontSize - 0.5)
        let symEntry = symbolName.flatMap { GeekTheme.symbolEntry($0, pointSize: symPt, weight: .medium) }
        let iconW = symEntry?.pointSize.width ?? 0
        let gap = symEntry != nil ? ResultControlSpacing.iconTitle : 0
        let textW = GeekTheme.measureTextWidth(title, font: font)
        var startX = max(5, GeekTheme.snap((bounds.width - (iconW + gap + textW)) * 0.5))

        if let sym = symbolName, symEntry != nil {
            GeekTheme.drawSymbol(sym, pointSize: symPt, weight: .medium, in: CGRect(x: startX, y: 0, width: iconW, height: bounds.height), alpha: 0.96, tint: fg)
            startX += iconW + gap
        }
        GeekTheme.drawText(title, in: CGRect(x: startX, y: 0, width: max(12, bounds.width - startX - 5), height: bounds.height), font: font, color: fg)
        ctx.restoreGState()
    }
}
