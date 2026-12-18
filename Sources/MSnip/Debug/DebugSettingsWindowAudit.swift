#if DEBUG
import AppKit
import MSnipCore

extension TranslationSettingsWindow {
    @MainActor
    func debugRender(to dir: URL, suffix: String) {
        appConfigProvider = { AppConfig() }
        draft = TranslationSettingsConfig(profiles: TranslationSettingsConfig.defaultStarterProfiles() + [
            TranslationProviderProfile.makePreset(.openAICompatible, llmPreset: .zhipuFree),
            TranslationProviderProfile.makePreset(.tencent),
            TranslationProviderProfile.makePreset(.baidu)
        ])
        ocrLatex.ocrConfig = OCRRecognitionConfig()
        ocrLatex.latexConfig = LatexRecognitionConfig()
        selectedIndex = 2
        ensureWindowBuilt()
        guard let win = window, let root = win.contentView else { return }
        // 断开窗口代理：windowWillClose 会把草稿与 OCR 配置写回磁盘，调试渲染绝不能触发
        win.delegate = nil
        let pages = SettingsTab.allCases.map { ($0, loadPage($0, in: root)) }
        refreshTopBarPopups()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        loadSelectedProfileIntoForm()
        refreshGeneralPageUI()
        refreshPermissionsRows()
        refreshShortcutsPageUI()

        func show(_ tab: SettingsTab) {
            for (t, page) in pages { page.isHidden = (t != tab) }
            activeTab = tab
            tabSegment.selectedIndex = tab.rawValue
        }
        // 「模型与服务」页：逐个服务类型渲染基础与高级表单
        let extraKinds: [TranslationProviderKind] = [.microsoft, .youdao, .caiyun, .niutrans, .deepl, .customWebhook, .openAIResponses, .anthropicCompatible, .geminiNative]
        draft.profiles += extraKinds.map { TranslationProviderProfile.makePreset($0) }
        tableView.reloadData()
        show(.translation)
        for i in draft.profiles.indices {
            for advanced in [false, true] {
                selectedIndex = i; isAdvancedExpanded = advanced
                tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
                loadSelectedProfileIntoForm()
                write(root, named: "\(suffix)-3-service\(i)\(advanced ? "-adv" : "")", to: dir)
            }
        }
        isAdvancedExpanded = false; selectedIndex = 2
        tableView.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        loadSelectedProfileIntoForm()

        // 「识字与翻译」页：逐个 OCR / 公式引擎渲染动态行（第 0 张默认折叠自动规则，第 1 张展开规则并截图，校验双态无截断）
        show(.ocrAndLatex)
        for i in 0..<max(OCREngineKind.allCases.count, LatexEngineKind.allCases.count) {
            ocrLatex.ocrAutoRulesExpanded = (i == 1)
            syncOCRAutoRulesToggle(with: .defaultPolicy)
            ocrLatex.ocrConfig.engineKind = OCREngineKind.allCases[i % OCREngineKind.allCases.count]
            ocrLatex.latexConfig.engineKind = LatexEngineKind.allCases[i % LatexEngineKind.allCases.count]
            relayoutOCRLatexCards()
            for scroll in scrollViews(in: loadedPages[.ocrAndLatex]!) {
                if let doc = scroll.documentView { write(doc, named: "\(suffix)-2-engines\(i)", to: dir) }
            }
        }
        ocrLatex.ocrAutoRulesExpanded = false
        syncOCRAutoRulesToggle(with: .defaultPolicy)
        // 同步离屏渲染分组翻译与 OCR 引擎下拉菜单，供人工与截断审计检查
        DebugSettingsSnapshot.suppressPopoverPresentation = true
        if let trPill = ocrLatex.transEnginePill {
            presentTranslationEngineMenu(anchoredTo: trPill)
            if let pop = MSnipOptionPopover.shared.debugContentView { write(pop, named: "\(suffix)-pop-trans-engine", to: dir) }
            MSnipOptionPopover.shared.closeIfShown()
        }
        if let engPill = ocrLatex.ocrEnginePill {
            presentOCREngineMenu(anchoredTo: engPill)
            if let pop = MSnipOptionPopover.shared.debugContentView { write(pop, named: "\(suffix)-pop-ocr-engine", to: dir) }
            MSnipOptionPopover.shared.closeIfShown()
        }
        DebugSettingsSnapshot.suppressPopoverPresentation = false

        for (tab, page) in pages {
            show(tab)
            if tab == .ocrAndLatex {
                ocrLatex.ocrConfig.engineKind = .customHTTP
                ocrLatex.latexConfig.engineKind = .autoVisionLLM
                relayoutOCRLatexCards()
            }
            if tab == .shortcuts { shortcutSubMode = 0 }
            write(root, named: "\(suffix)-\(tab.rawValue)-window", to: dir)
            for (i, scroll) in scrollViews(in: page).enumerated() {
                guard let doc = scroll.documentView, doc.bounds.height > scroll.contentSize.height + 1 else { continue }
                write(doc, named: "\(suffix)-\(tab.rawValue)-scroll\(i)", to: dir)
            }
        }
        // 快捷键页第二子模式（截图内单键）
        show(.shortcuts)
        globalShortcutsBox.isHidden = true
        canvasShortcutsBox.isHidden = false
        shortcutModeSegment.selectedIndex = 1
        presetPill.isHidden = true; presetLabel?.isHidden = true // 与 switchShortcutSubMode 一致：预设只属于全局热键
        write(root, named: "\(suffix)-1-canvas-window", to: dir)
        for (i, scroll) in scrollViews(in: canvasShortcutsBox).enumerated() {
            guard let doc = scroll.documentView else { continue }
            write(doc, named: "\(suffix)-1-canvas-scroll\(i)", to: dir)
        }
        // 缩放自适应审计：在最小尺寸与放大尺寸下检查全部 4 个标签页（含窄窗更新微胶囊与截图内单键）无重叠与零截断
        shortcutSubMode = 0
        globalShortcutsBox.isHidden = false
        canvasShortcutsBox.isHidden = true
        shortcutModeSegment.selectedIndex = 0
        presetPill.isHidden = false; presetLabel?.isHidden = false
        for (sizeTag, targetSize) in [("min", Self.minWindowSize), ("wide", NSSize(width: 1020, height: 740))] {
            win.setContentSize(targetSize)
            layoutSettingsWindow()
            for (tab, _) in pages {
                show(tab)
                if tab == .ocrAndLatex { relayoutOCRLatexCards() }
                write(root, named: "\(suffix)-\(tab.rawValue)-window-\(sizeTag)", to: dir)
            }
            if sizeTag == "min" {
                show(.general)
                refreshAvailableUpdate("1.0.4")
                write(root, named: "\(suffix)-0-window-min-update", to: dir)
                refreshAvailableUpdate(nil)
            }
        }
        win.setContentSize(Self.defaultWindowSize)
        layoutSettingsWindow()

        // 通用页左上角版本胶囊「有新版本」高亮态（深浅双模）
        show(.general)
        refreshAvailableUpdate("1.0.4")
        write(root, named: "\(suffix)-0-window-update", to: dir)
        let savedAppearance = win.appearance
        win.appearance = NSAppearance(named: .aqua)
        write(root, named: "\(suffix)-0-window-update-light", to: dir)
        win.appearance = savedAppearance
        refreshAvailableUpdate(nil)
        // 不调用 close()：进程随即退出，避免任何收尾保存逻辑
    }

    /// 所有截图完成后，用虚构凭据、内存配置驱动真实控件，不调用任何配置写盘入口。
    func debugCheckFormBindings() -> [String] {
        guard window != nil, let preview = modeControls.extra.filenamePreviewLabel,
              let field = modeControls.extra.filenameField else { return ["Settings form unavailable"] }
        var failures: [String] = []
        let firstRow = draft.profiles.count
        for key in ["fixture-a", "fixture-b"] {
            var profile = TranslationProviderProfile.makePreset(.openAICompatible)
            profile.apiKey = key
            draft.profiles.append(profile)
        }
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: firstRow), byExtendingSelection: false)
        toggleAPIKeyVisibility()
        if apiKeyPlainBox.isHidden || apiKeyPlainField.stringValue != "fixture-a" {
            failures.append("Could not reveal the selected service key")
        }
        tableView.selectRowIndexes(IndexSet(integer: firstRow + 1), byExtendingSelection: false)
        if !apiKeyPlainBox.isHidden || !apiKeyPlainField.stringValue.isEmpty || apiKeySecureBox.isHidden || apiKeySecureField.stringValue != "fixture-b" {
            failures.append("Selecting another service must mask its own key")
        }

        var config = AppConfig()
        appConfigProvider = { config }
        onAppConfigMutated = { $0(&config) }
        field.stringValue = "sample-{w}"
        for format: CaptureExportFormat in [.jpeg, .png] {
            guard let index = CaptureExportFormat.supportedFormats.firstIndex(of: format) else { return failures + ["Missing \(format) export format"] }
            modeControls.exportFmtPill?.onSelect?(index)
            let filename = "sample-1920.\(format.fileExtension)"
            if !preview.stringValue.hasSuffix(filename) || preview.toolTip?.hasSuffix(filename) != true {
                failures.append("Export format change did not refresh the filename example for \(format)")
            }
        }

        return failures
    }

    private func scrollViews(in view: NSView) -> [NSScrollView] {
        var out: [NSScrollView] = []
        for sub in view.subviews {
            if let s = sub as? NSScrollView, !s.isHidden { out.append(s) } else { out += scrollViews(in: sub) }
        }
        return out
    }

    private func write(_ view: NSView, named name: String, to dir: URL) {
        DebugSettingsSnapshot.writePNG(view, named: name, to: dir, background: window?.backgroundColor ?? .windowBackgroundColor)
    }
}
#endif
