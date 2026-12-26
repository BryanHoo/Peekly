import AppKit
import Foundation
import MSnipCore

/// 识字与翻译双栏面板默认行为控件盒（跨「通用」与「翻译」双标签页实时同步）
@MainActor
final class GeneralModeControls {
    var ocrModeSegment: GeekSegmentControl?
    var translateModeSegment: GeekSegmentControl?
    var transTabDualSwitch: GeekToggleSwitch?
    var exportFmtPill: GeekDropdownPill?
    var export1xSwitch: GeekToggleSwitch?
    var terminalAdaptSwitch: GeekToggleSwitch?
    var appearanceSegment: GeekSegmentControl?
    var surfaceStyleSegment: GeekSegmentControl?
    var languagePill: GeekDropdownPill?
    var themeToggleBtn: GeekButton?
    var gifPresetSegment: GeekSegmentControl?
    var mp4ResSegment: GeekSegmentControl?
    var mp4FpsSegment: GeekSegmentControl?
    var recordCursorSwitch: GeekToggleSwitch?
    var recordAudioSwitch: GeekToggleSwitch?
    var recordMicSwitch: GeekToggleSwitch?
    var extra = GeneralExtraControls()
}

/// 设置窗口「通用」标签页（基础设置、识字与翻译面板模式、导出格式与钥匙串密钥加密、系统权限状态）
extension TranslationSettingsWindow {
    func buildGeneralPage(in page: GeekFlippedView) {
        let cardX: CGFloat = 28, cardW = page.bounds.width - 56, insetX: CGFloat = 16
        let rowH: CGFloat = 44, segH: CGFloat = 28, segY: CGFloat = 8, sectionGap: CGFloat = 20

        let scroll = NSScrollView(frame: page.bounds)
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)
        let content = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 860))
        content.autoresizingMask = [.width]
        scroll.documentView = content; page.addSubview(scroll)
        var y: CGFloat = 18

        // 1) 系统权限（2 行，置顶方便一眼确认录屏与辅助功能状态）
        let permCard = makeSettingsCard(title: L("系统权限"), rows: 2, y: y, cardX: cardX, cardW: cardW, in: content)

        screenPermRow = GeekDotLabel(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: rowH))
        screenPermRow.autoresizingMask = [.width]
        permCard.addSubview(screenPermRow)
        screenPermBtn = GeekButton(title: L("前往开启"), style: .accent)
        screenPermBtn.frame = NSRect(x: cardW - insetX - 84, y: segY, width: 84, height: segH)
        screenPermBtn.autoresizingMask = [.minXMargin]
        screenPermBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.screenRecording) }
        permCard.addSubview(screenPermBtn)

        permCard.addHairline(atY: rowH)
        axPermRow = GeekDotLabel(frame: NSRect(x: insetX, y: rowH, width: cardW - insetX * 2, height: rowH))
        axPermRow.autoresizingMask = [.width]
        axPermRow.toolTip = L("用于窗口与控件自动吸附、划词自动取词与悬浮译标、译文一键回填，以及编辑器内置终端粘贴适配")
        permCard.addSubview(axPermRow)
        axPermBtn = GeekButton(title: L("前往开启"), style: .subtle)
        axPermBtn.frame = NSRect(x: cardW - insetX - 84, y: rowH + segY, width: 84, height: segH)
        axPermBtn.autoresizingMask = [.minXMargin]
        axPermBtn.onClick = { [weak self] in self?.onOpenPermissionGuide?(.accessibility) }
        permCard.addSubview(axPermBtn)

        // 2) 基础（9 行：外观模式、界面质感、界面语言、开机自启、菜单栏图标、快捷键提示、窗口识别、控件识别、保存位置）
        y = permCard.frame.maxY + sectionGap
        let baseCard = makeSettingsCard(title: L("基础"), rows: 9, y: y, cardX: cardX, cardW: cardW, in: content)

        modeControls.appearanceSegment = addSegmentRow(
            L("外观模式"), row: 0, width: 276, items: AppAppearanceMode.allCases.map(\.title),
            symbols: ["circle.lefthalf.filled", "sun.max", "moon"], selectedIndex: 2,
            tip: L("切换全应用窗口、悬浮通知与暂存架的外观主题（也可点击右上角一键切换）"), in: baseCard
        ) { [weak self] idx in
            guard AppAppearanceMode.allCases.indices.contains(idx) else { return }
            self?.applyAppearanceMode(AppAppearanceMode.allCases[idx], persist: true)
        }
        modeControls.surfaceStyleSegment = addSegmentRow(
            L("界面质感"), row: 1, width: 276, items: AppSurfaceStyle.allCases.map(\.title), selectedIndex: 0,
            tip: L("经典：纯色与烤瓷高对比界面；磨砂：微颗粒亚克力毛玻璃（全系统一致）；液态玻璃：macOS 26+ 原生折射玻璃，旧系统自动回退晶透磨砂（系统开启「降低透明度」时自动退回经典）"), in: baseCard
        ) { [weak self] idx in
            guard AppSurfaceStyle.allCases.indices.contains(idx) else { return }
            self?.applySurfaceStyle(AppSurfaceStyle.allCases[idx], persist: true)
        }
        modeControls.languagePill = addDropdownRow(
            L("界面语言"), row: 2, width: 160, symbol: "globe", items: MSnipInterfaceLanguage.allCases.map(\.nativeName),
            tip: L("切换 Peekly 的界面语言（重启后生效）；「跟随系统」时按 macOS 首选语言自动选择"), in: baseCard
        ) { idx in
            let all = MSnipInterfaceLanguage.allCases
            guard all.indices.contains(idx), all[idx] != MSnipInterfaceLanguage.current() else { return }
            MSnipInterfaceLanguage.apply(all[idx])
            ToastHUD.show(message: L("界面语言将在重启 Peekly 后切换"), actionTitle: L("立即重启 ›"), essential: true) {
                MSnipRelauncher.relaunch()
            }
        }
        loginSwitch = addSwitchRow(L("开机自动启动"), row: 3, in: baseCard) { on in _ = LaunchAtLoginManager.setEnabled(on) }
        menuBarIconSwitch = addBoolSwitchRow(
            L("在菜单栏中显示"), row: 4, isOn: true,
            tip: L("隐藏后快捷键仍然有效；在启动台或访达中再次打开 Peekly 即可回到设置"), in: baseCard, \.showMenuBarIcon
        )
        tipsSwitch = addBoolSwitchRow(L("截图时显示快捷键提示"), row: 5, in: baseCard, \.showShortcutTips)
        autoSnapWindowSwitch = addBoolSwitchRow(
            L("截图时自动识别窗口"), row: 6, isOn: true,
            tip: L("开启后，鼠标移到窗口上会自动高亮，单击即可选中；关闭后不会识别整个窗口。窗口与控件都关闭后，只能拖拽框选。截图时按「开 / 关自动识别」的单键（默认 U）可临时切换，只对本次截图生效"),
            in: baseCard, \.autoSnapWindowEnabled
        )
        autoSnapControlSwitch = addBoolSwitchRow(
            L("截图时自动识别控件"), row: 7, isOn: true,
            tip: L("开启后，鼠标移到按钮、面板、列表项等控件上会自动高亮，单击即可选中；关闭后不会识别控件。截图时按「开 / 关自动识别」的单键（默认 U）可临时切换，只对本次截图生效"),
            in: baseCard, \.autoSnapControlEnabled
        )

        baseCard.addHairline(atY: rowH * 8)
        addRowLabel(L("截图保存位置"), y: rowH * 8, height: rowH, in: baseCard)
        let chooseBtn = GeekButton(title: L("更改"), style: .subtle)
        let openDirBtn = GeekButton(title: L("打开"), style: .subtle)
        let openW = openDirBtn.widthFitting(atLeast: 56), chooseW = chooseBtn.widthFitting(atLeast: 56)
        let openX = cardW - insetX - openW
        let chooseX = openX - 8 - chooseW
        saveDirPathLabel = .msnipLabel("~/Pictures/Peekly", size: 12.0, color: GeekTheme.inkSecondary, align: .right, mono: true, truncate: .byTruncatingMiddle)
        saveDirPathLabel.usesSingleLineMode = true
        saveDirPathLabel.cell?.truncatesLastVisibleLine = true
        saveDirPathLabel.toolTip = "~/Pictures/Peekly"
        GeekTheme.placeCentered(saveDirPathLabel, x: 124, width: max(80, chooseX - 124 - 14), centerY: rowH * 8 + rowH * 0.5)
        saveDirPathLabel.autoresizingMask = [.width]
        baseCard.addSubview(saveDirPathLabel)

        chooseBtn.frame = NSRect(x: chooseX, y: rowH * 8 + segY, width: chooseW, height: segH)
        chooseBtn.autoresizingMask = [.minXMargin]
        chooseBtn.onClick = { [weak self] in self?.chooseQuickSaveDirectory() }
        baseCard.addSubview(chooseBtn)

        openDirBtn.frame = NSRect(x: openX, y: rowH * 8 + segY, width: openW, height: segH)
        openDirBtn.autoresizingMask = [.minXMargin]
        openDirBtn.onClick = { [weak self] in
            NSWorkspace.shared.open(ClipboardAndSave.resolveQuickSaveDirectory(preferred: self?.appConfigProvider?().lastSaveDirectory))
        }
        baseCard.addSubview(openDirBtn)

        // 3) 格式与安全（4 行；识字、公式与翻译偏好已统一收口至「识字与翻译」标签页。
        // 取色格式在截图放大镜里按 Tab 切换、录屏格式在录屏控制栏切换，都会记住上次的选择，这里不再重复）
        y = baseCard.frame.maxY + sectionGap
        let fmtCard = makeSettingsCard(title: L("格式与安全"), rows: 4, y: y, cardX: cardX, cardW: cardW, in: content)

        let supportedFmts = CaptureExportFormat.supportedFormats
        modeControls.exportFmtPill = addDropdownRow(
            L("截图保存格式"), row: 0, width: 276, symbol: "photo", items: supportedFmts.map(\.menuTitle),
            tip: L("快存与另存为的默认图片格式（按当前 macOS 原生硬件编码能力自动列出支持格式，低版本系统安全兼容）"), in: fmtCard
        ) { [weak self] idx in
            guard let self, supportedFmts.indices.contains(idx) else { return }
            self.onAppConfigMutated? { $0.exportImageFormat = supportedFmts[idx] }
            self.updateFilenamePreview()
        }

        modeControls.export1xSwitch = addBoolSwitchRow(
            L("高分屏保存缩为标准尺寸"), row: 1,
            tip: L("仅对保存的图片文件生效：在 Retina 高分屏（2×）上自动缩为 1× 标准尺寸，避免发文档或网页时大一倍并减小体积；普通 1080p 屏与剪贴板原图不受影响"),
            in: fmtCard, \.exportAt1xScale
        )
        modeControls.terminalAdaptSwitch = addBoolSwitchRow(
            L("终端、编辑器与访达粘贴适配"), row: 2, isOn: true,
            tip: L("开启后，独立终端自动粘贴临时 PNG 路径，访达自动粘贴文件；主流编辑器内置终端按 ⌘V 自动适配路径，切回 AI 聊天框/Markdown/微信/浏览器自动保持纯净图像（编辑器自动感应需开启辅助功能；截图时也可按 ⇧⌘C 或 ⌥↩ 强制带路径复制）"),
            in: fmtCard, \.terminalPasteAdaptEnabled
        )
        let kcTip = CredentialVault.hasStableCodeSignature()
            ? L("将翻译与公式 API 密钥存入 macOS 登录钥匙串，本地 JSON 自动脱敏留空")
            : L("将密钥转存至系统钥匙串（提示：建议先运行 scripts/setup-cert.sh 配置固定证书以免升级弹窗）")
        keychainSwitch = addSwitchRow(L("钥匙串加密存储 API 密钥"), row: 3, tip: kcTip, in: fmtCard) { [weak self] on in
            guard let self else { return }
            self.withAutoCloseSuppressed { self.changeCredentialStorage(to: on) }
        }

        let bottomY = appendRecordingAndBackupCards(in: content, startY: fmtCard.frame.maxY + sectionGap, cardX: cardX, cardW: cardW)
        content.frame.size.height = bottomY + 24
    }

    func refreshGeneralPageUI() {
        guard loginSwitch != nil else { return }
        let cfg = appConfigProvider?() ?? AppConfig()
        modeControls.appearanceSegment?.selectedIndex = AppAppearanceMode.allCases.firstIndex(of: appConfigProvider?().appearanceMode ?? GeekTheme.currentMode) ?? 0
        modeControls.surfaceStyleSegment?.selectedIndex = AppSurfaceStyle.allCases.firstIndex(of: appConfigProvider?().surfaceStyle ?? GeekTheme.currentSurfaceStyle) ?? 0
        LaunchAtLoginManager.refreshCache()
        loginSwitch.isOn = LaunchAtLoginManager.isEnabled
        menuBarIconSwitch?.isOn = cfg.showMenuBarIcon
        tipsSwitch.isOn = cfg.showShortcutTips
        autoSnapWindowSwitch.isOn = cfg.autoSnapWindowEnabled
        autoSnapControlSwitch.isOn = cfg.autoSnapControlEnabled
        modeControls.languagePill?.selectedIndex = MSnipInterfaceLanguage.allCases.firstIndex(of: .current()) ?? 0
        keychainSwitch?.isOn = draft.preferKeychainStorage
        let supportedFmts = CaptureExportFormat.supportedFormats
        let resolvedFmt = cfg.exportImageFormat.resolvedForCurrentOS
        if let eIdx = supportedFmts.firstIndex(of: resolvedFmt) { modeControls.exportFmtPill?.selectedIndex = eIdx }
        modeControls.export1xSwitch?.isOn = cfg.exportAt1xScale
        modeControls.terminalAdaptSwitch?.isOn = cfg.terminalPasteAdaptEnabled
        let resolvedDir = ClipboardAndSave.resolveQuickSaveDirectory(preferred: cfg.lastSaveDirectory).path
        saveDirPathLabel.stringValue = resolvedDir.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        saveDirPathLabel.toolTip = resolvedDir

        refreshRecordingControlsUI(with: cfg)
    }

    func refreshPermissionsRows(accessibilityGranted: Bool = RegionDetector.checkAccessibilityPermission(prompt: false)) {
        if activeTab == .shortcuts {
            if !isRecordingHotKey { refreshShortcutsPageUI(accessibilityGranted: accessibilityGranted) }
            return
        }
        retryPriorityHotKeysIfNeeded(with: appConfigProvider?() ?? AppConfig(), accessibilityGranted: accessibilityGranted)
        guard activeTab == .general, screenPermRow != nil else { return }
        let scrOK = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        screenPermRow.dotColor = scrOK ? GeekTheme.emerald : GeekTheme.amber
        screenPermRow.text = L("屏幕录制"); screenPermRow.detail = scrOK ? L("已授权") : ""
        screenPermBtn.isHidden = scrOK

        axPermRow.dotColor = accessibilityGranted ? GeekTheme.emerald : GeekTheme.inkMuted
        axPermRow.text = L("辅助功能"); axPermRow.detail = accessibilityGranted ? L("已授权") : ""
        axPermBtn.isHidden = accessibilityGranted
    }

    func chooseQuickSaveDirectory() {
        let pickedURL: URL? = withAutoCloseSuppressed {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false; panel.prompt = L("设为保存目录")
            panel.directoryURL = ClipboardAndSave.resolveQuickSaveDirectory(preferred: appConfigProvider?().lastSaveDirectory)
            return panel.runModal() == .OK ? panel.url : nil
        }
        guard let url = pickedURL else { return }
        onAppConfigMutated? { $0.lastSaveDirectory = url.path }
        refreshGeneralPageUI()
    }

    @inline(never) func addSectionHeader(_ text: String, x: CGFloat, y: CGFloat, in parent: NSView) {
        let lbl = NSTextField.msnipLabel(text, size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        lbl.sizeToFit()
        GeekTheme.placeCentered(lbl, x: x, width: max(180, ceil(lbl.frame.width) + 4), centerY: y + 8.0)
        parent.addSubview(lbl)
    }

    @inline(never) func addRowLabel(_ text: String, y: CGFloat, height: CGFloat, in card: GeekCardView, toolTip: String? = nil) {
        let lbl = NSTextField.msnipLabel(text, size: 13.5, color: GeekTheme.inkPrimary); lbl.sizeToFit()
        lbl.toolTip = toolTip
        GeekTheme.placeCentered(lbl, x: 16, width: lbl.frame.width + 6, centerY: y + height * 0.5)
        card.addSubview(lbl)
    }

    @inline(never)
    func makeSettingsCard(title: String, rows: Int, y: CGFloat, cardX: CGFloat, cardW: CGFloat, in content: NSView) -> GeekCardView {
        addSectionHeader(title, x: cardX + 16, y: y, in: content)
        let card = GeekCardView(frame: NSRect(x: cardX, y: y + 24, width: cardW, height: 44 * CGFloat(rows)))
        card.autoresizingMask = [.width]
        content.addSubview(card)
        return card
    }

    @inline(never)
    func bindBoolConfig(_ keyPath: WritableKeyPath<AppConfig, Bool>) -> (Bool) -> Void {
        { [weak self] on in self?.onAppConfigMutated? { $0[keyPath: keyPath] = on } }
    }

    @inline(never)
    func addBoolSwitchRow(
        _ title: String, row: Int, isOn: Bool = false, tip: String? = nil, in card: GeekCardView,
        _ keyPath: WritableKeyPath<AppConfig, Bool>
    ) -> GeekToggleSwitch {
        addSwitchRow(title, row: row, isOn: isOn, tip: tip, in: card, onToggle: bindBoolConfig(keyPath))
    }

    @inline(never)
    func addDynSwitchRow(
        _ title: String, cardW: CGFloat, isOn: Bool = true, tip: String? = nil, in card: GeekCardView,
        onToggle: @escaping (Bool) -> Void
    ) -> (GeekFlippedView, GeekToggleSwitch) {
        let row = makeOCRLatexDynRow(title, cardW: cardW, in: card, tip: tip)
        let sw = GeekToggleSwitch(isOn: isOn)
        sw.toolTip = tip
        sw.frame = NSRect(x: cardW - 16 - 38, y: 11, width: 38, height: 22)
        sw.autoresizingMask = [.minXMargin]
        sw.onToggle = onToggle
        row.addSubview(sw)
        return (row, sw)
    }

    @inline(never)
    func addSwitchRow(
        _ title: String, row: Int, isOn: Bool = false, tip: String? = nil, in card: GeekCardView,
        onToggle: @escaping (Bool) -> Void
    ) -> GeekToggleSwitch {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let sw = GeekToggleSwitch(isOn: isOn)
        sw.toolTip = tip
        sw.frame = NSRect(x: card.bounds.width - 16 - 38, y: y + 11, width: 38, height: 22)
        sw.autoresizingMask = [.minXMargin]
        sw.onToggle = onToggle
        card.addSubview(sw)
        return sw
    }

    @inline(never)
    func addSegmentRow(
        _ title: String, row: Int, width: CGFloat, items: [String], symbols: [String]? = nil,
        selectedIndex: Int = 0, mono: Bool = false, tip: String? = nil, in card: GeekCardView,
        onSelect: @escaping (Int) -> Void
    ) -> GeekSegmentControl {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let seg = GeekSegmentControl(items: items, symbols: symbols, selectedIndex: selectedIndex, mono: mono)
        seg.toolTip = tip
        seg.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        seg.autoresizingMask = [.minXMargin]
        seg.onSelect = onSelect
        card.addSubview(seg)
        return seg
    }

    @inline(never)
    func addDropdownRow(
        _ title: String, row: Int, width: CGFloat, symbol: String? = nil, items: [String],
        selectedIndex: Int = 0, tip: String? = nil, in card: GeekCardView,
        onSelect: @escaping (Int) -> Void
    ) -> GeekDropdownPill {
        let y = 44 * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: 44, in: card, toolTip: tip)
        let pill = GeekDropdownPill(symbol: symbol, items: items, selectedIndex: selectedIndex)
        pill.helpText = tip
        pill.frame = NSRect(x: card.bounds.width - 16 - width, y: y + 8, width: width, height: 28)
        pill.autoresizingMask = [.minXMargin]
        pill.onSelect = onSelect
        card.addSubview(pill)
        return pill
    }

    func changeCredentialStorage(to keychain: Bool) {
        guard draft.preferKeychainStorage != keychain else { return }
        defer { refreshSaveStatus() }
        // 在旧存储模式下读取所有凭据，包括从未打开过的识字页。
        reloadRecognitionConfigs()
        if !keychain {
            // 先让两份 JSON 可独立读取，再关闭钥匙串读取。途中失败仍能用旧模式打开。
            let ocrWritten = persistence.saveOCR(ocrLatex.ocrConfig, false, ocrLatex.savedOCR)
            let latexWritten = persistence.saveLatex(ocrLatex.latexConfig, false, ocrLatex.savedLatex)
            guard ocrWritten && latexWritten else {
                restoreKeychainAfterFailedMigration(ocr: ocrWritten, latex: latexWritten)
                return
            }
        }
        draft.preferKeychainStorage = keychain
        guard persistDraft(notify: false) else {
            draft.preferKeychainStorage = !keychain
            if !keychain { restoreKeychainAfterFailedMigration(ocr: true, latex: true) }
            keychainSwitch?.isOn = draft.preferKeychainStorage
            return
        }
        if keychain {
            // 先允许读钥匙串，再逐个迁入。即使部分失败，尚未迁入的 JSON 仍可读取。
            ocrLatex.savedOCR = nil; ocrLatex.savedLatex = nil
            saveOCRAndLatexConfigs(notifyForTranslation: true)
        } else {
            ocrLatex.savedOCR = ocrLatex.ocrConfig; ocrLatex.savedLatex = ocrLatex.latexConfig
            persistence.notify()
        }
    }

    private func restoreKeychainAfterFailedMigration(ocr: Bool, latex: Bool) {
        if ocr && !persistence.saveOCR(ocrLatex.ocrConfig, true, ocrLatex.savedOCR) { ocrLatex.savedOCR = nil }
        if latex && !persistence.saveLatex(ocrLatex.latexConfig, true, ocrLatex.savedLatex) { ocrLatex.savedLatex = nil }
        keychainSwitch?.isOn = true
    }

    func revealConfigDirectory() {
        flushActiveSettingsPage()
        if !FileManager.default.fileExists(atPath: AppConfig.configURL.path) { appConfigProvider?().save() }
        NSWorkspace.shared.open(AppConfig.configURL.deletingLastPathComponent())
    }
}

// MARK: - 录屏参数、导出美化与配置迁移

/// 通用页新增导出美化与反馈控件盒
@MainActor
struct GeneralExtraControls {
    var quickAccessModeSeg: GeekSegmentControl?
    var toastDurationStepper: GeekNumericStepper?
    var historyLimitStepper: GeekNumericStepper?
    var filenameField: NSTextField?
    var filenamePreviewLabel: NSTextField?
    var pinGlowSlider: GeekProgressSlider?
    var shelfTriggerSeg: GeekSegmentControl?
    var shelfTriggerZoneSeg: GeekSegmentControl?
    var fieldDelegates: [InlineGeekFieldDelegate] = []
}

/// 轻量输入框代理：实时更新预览、支持 ↑/↓ 步进，并在失焦或回车时自动保存（无需手动记着按回车）
@MainActor
final class InlineGeekFieldDelegate: NSObject, NSTextFieldDelegate {
    let onChange: ((String) -> Void)?
    let onStep: ((Int) -> Void)?
    let onCommit: (String) -> Void

    init(onChange: ((String) -> Void)? = nil, onStep: ((Int) -> Void)? = nil, onCommit: @escaping (String) -> Void) {
        self.onChange = onChange
        self.onStep = onStep
        self.onCommit = onCommit
    }

    func controlTextDidChange(_ obj: Notification) {
        if let tf = obj.object as? NSTextField { onChange?(tf.stringValue) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        if let onStep {
            if commandSelector == #selector(NSResponder.moveUp(_:)) { onStep(1); return true }
            if commandSelector == #selector(NSResponder.moveDown(_:)) { onStep(-1); return true }
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:))
            || commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            // 先结束编辑释放 field editor（自动触发一次 controlTextDidEndEditing 提交与钳位），避免回车后重新全选文本
            control.window?.makeFirstResponder(nil)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if let tf = obj.object as? NSTextField { onCommit(tf.stringValue) }
    }
}

/// 设置「通用」页扩展：录屏参数卡片 + 导出美化/命名/反馈卡片 + 配置迁移与诊断卡片
extension TranslationSettingsWindow {
    func appendRecordingAndBackupCards(in content: GeekFlippedView, startY: CGFloat, cardX: CGFloat, cardW: CGFloat) -> CGFloat {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, segH: CGFloat = 28, segY: CGFloat = 8, sectionGap: CGFloat = 20

        modeControls.extra.fieldDelegates.removeAll()

        // 1) 录屏参数（6 行）
        let recCard = makeSettingsCard(title: L("录屏参数"), rows: 6, y: startY, cardX: cardX, cardW: cardW, in: content)

        modeControls.gifPresetSegment = addSegmentRow(
            L("GIF 清晰度与帧率"), row: 0, width: 276,
            items: [L("轻巧·720px"), L("标准·960px"), L("高清·1280px")], selectedIndex: 1, mono: true,
            tip: L("轻巧：10fps · 最长边 ≤720px｜标准：12fps · 最长边 ≤960px（默认）｜高清：15fps · 最长边 ≤1280px"), in: recCard
        ) { [weak self] idx in
            let presets: [(Int, Int)] = [(10, 720), (12, 960), (15, 1280)]
            guard presets.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.recordingOptions.gifFPS = presets[idx].0; $0.recordingOptions.gifMaxLongSide = presets[idx].1 }
        }
        modeControls.mp4ResSegment = addSegmentRow(
            L("MP4 清晰度"), row: 1, width: 276, items: MP4ResolutionPreset.allCases.map(\.title), selectedIndex: 1,
            tip: L("标准：最长边 ≤1280px（适合聊天秒发）｜高清：最长边 ≤1920px（默认推荐）｜原画：Retina 1:1 原生像素"), in: recCard
        ) { [weak self] idx in
            let list = MP4ResolutionPreset.allCases
            guard list.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.recordingOptions.mp4Resolution = list[idx] }
        }
        let maxScreenHz = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        let nativeBadge = min(120, max(60, maxScreenHz))
        modeControls.mp4FpsSegment = addSegmentRow(
            L("MP4 录制帧率"), row: 2, width: 276, items: ["30 fps", "60 fps", L("原刷(%@)", nativeBadge)], mono: true,
            tip: L("「原刷」自动读取当前显示器刷新率（当前屏最高 %@fps；原画超 2560px 时自动稳帧 60fps 防硬件掉帧），码率随帧率自适应拉升", nativeBadge), in: recCard
        ) { [weak self] idx in
            let modes = MP4FrameRateMode.allCases
            guard modes.indices.contains(idx) else { return }
            let picked = modes[idx]
            self?.onAppConfigMutated? {
                $0.recordingOptions.mp4FPSMode = picked
                $0.recordingOptions.mp4FPS = (picked == .fps30) ? 30 : (picked == .fps60 ? 60 : nativeBadge)
            }
        }
        modeControls.recordCursorSwitch = addBoolSwitchRow(L("录屏显示鼠标光标"), row: 3, isOn: true, in: recCard, \.recordingOptions.showsCursor)
        modeControls.recordAudioSwitch = addBoolSwitchRow(
            L("MP4 录制系统音频"), row: 4,
            tip: L("仅对 MP4 生效（ScreenCaptureKit 原生内录系统声音，自动排除 Peekly 自身提示音）"), in: recCard, \.recordingOptions.captureSystemAudio
        )
        modeControls.recordMicSwitch = addSwitchRow(
            L("MP4 录制麦克风旁白"), row: 5,
            tip: L("仅对 MP4 生效（开启时按需申请系统麦克风权限，可与系统内录同时录制，录完自动释放设备）"), in: recCard
        ) { [weak self] on in
            guard let self else { return }
            if !on {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = false }
                return
            }
            if MicrophoneCapture.isAuthorized {
                self.onAppConfigMutated? { $0.recordingOptions.captureMicrophone = true }
                return
            }
            // 系统 TCC 弹窗抢焦点及点击「允许」期间抑制设置窗「失焦/点窗外自动收起」，并提前捕获持久化回调，
            // 防止点完系统授权框后设置窗已销毁导致开关状态未落盘、用户被迫再点第二次
            let mutateConfig = self.onAppConfigMutated
            Task { @MainActor [weak self] in
                let granted: Bool
                if let self {
                    granted = await self.withAutoCloseSuppressed {
                        await MicrophoneCapture.requestPermissionIfNeeded()
                    }
                } else {
                    granted = await MicrophoneCapture.requestPermissionIfNeeded()
                }
                if granted {
                    mutateConfig? { $0.recordingOptions.captureMicrophone = true }
                    self?.modeControls.recordMicSwitch?.isOn = true
                } else {
                    self?.modeControls.recordMicSwitch?.isOn = false
                    ToastHUD.show(
                        message: L("未获得麦克风权限"),
                        subtitle: L("请在「系统设置 › 隐私与安全性 › 麦克风」中允许 Peekly"),
                        actionTitle: L("打开设置 ›"),
                        essential: true,
                        onAction: {
                            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                                NSWorkspace.shared.open(u)
                            }
                        }
                    )
                }
            }
        }

        // 2) 命名、贴图与反馈（7 行，右侧 276pt 统一圆角控件列对齐 + 文件名实时预览）
        let yMid = recCard.frame.maxY + sectionGap
        let extCard = makeSettingsCard(title: L("命名、贴图与反馈"), rows: 7, y: yMid, cardX: cardX, cardW: cardW, in: content)

        let rightColW: CGFloat = 276
        let rightColX = cardW - insetX - rightColW

        let fnTip = L("支持占位符：{date} {time} {yyyy} {MM} {dd} {HH} {mm} {ss} {w} {h}（留空自动恢复默认）")
        addRowLabel(L("保存文件名模板"), y: 0, height: rowH, in: extCard, toolTip: fnTip)
        let fnPreview = NSTextField.msnipLabel(size: 11.5, color: GeekTheme.inkMuted, align: .right, mono: true, truncate: .byTruncatingMiddle)
        GeekTheme.placeCentered(fnPreview, x: 146, width: max(40, rightColX - 158), centerY: rowH * 0.5)
        fnPreview.autoresizingMask = [.width]
        extCard.addSubview(fnPreview)
        modeControls.extra.filenamePreviewLabel = fnPreview

        let fnField = NSTextField()
        let fnBox = GeekInputBox(frame: NSRect(x: rightColX, y: segY, width: rightColW, height: segH), field: fnField, placeholder: SaveFilenameTemplate.defaultTemplate, mono: true)
        fnBox.autoresizingMask = [.minXMargin]
        fnBox.hintToolTip = fnTip
        let fnDel = InlineGeekFieldDelegate(
            onChange: { [weak self] _ in self?.updateFilenamePreview() },
            onCommit: { [weak self] raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let val = trimmed.isEmpty ? SaveFilenameTemplate.defaultTemplate : trimmed
                self?.modeControls.extra.filenameField?.stringValue = val
                self?.updateFilenamePreview()
                self?.onAppConfigMutated? { $0.filenameTemplate = val }
            }
        )
        fnField.delegate = fnDel
        modeControls.extra.fieldDelegates.append(fnDel)
        modeControls.extra.filenameField = fnField
        extCard.addSubview(fnBox)

        extCard.addHairline(atY: rowH)
        let glowTip = L("拖动进度条精细调节贴图默认发光边（0% 为关闭，双击滑条复位 45%），与贴图 ⌥+滚轮实时双向同步")
        addRowLabel(L("贴图默认发光边"), y: rowH, height: rowH, in: extCard, toolTip: glowTip)
        let glowSlider = GeekProgressSlider(value: 0.45, defaultValue: 0.45, zeroLabel: L("关闭"))
        glowSlider.toolTip = glowTip
        glowSlider.frame = NSRect(x: rightColX, y: rowH + segY, width: rightColW, height: segH)
        glowSlider.autoresizingMask = [.minXMargin]
        glowSlider.onChange = { [weak self] v in self?.onPreviewPinGlow?(v) }
        glowSlider.onCommit = { [weak self] v in self?.onAppConfigMutated? { $0.pinGlowStrength = v } }
        modeControls.extra.pinGlowSlider = glowSlider
        extCard.addSubview(glowSlider)

        modeControls.extra.shelfTriggerSeg = addSegmentRow(
            L("顶部暂存架显示方式"), row: 2, width: rightColW, items: TopShelfTriggerMode.allCases.map(\.title),
            tip: L("悬停展开（推荐）：贴顶停留 0.55 秒或拖文件到顶边下拉，截图静默收录不自动弹窗打扰；快捷键切换：仅热键或右键菜单呼出；常驻显示：紧凑悬浮条常驻顶部"), in: extCard
        ) { [weak self] idx in
            let all = TopShelfTriggerMode.allCases
            guard all.indices.contains(idx) else { return }
            self?.modeControls.extra.shelfTriggerZoneSeg?.alphaValue = (all[idx] == .topEdgeHover) ? 1.0 : 0.55
            self?.onAppConfigMutated? { $0.topShelfTriggerMode = all[idx]; $0.topShelfHoverEnabled = (all[idx] != .manualOnly) }
        }

        modeControls.extra.shelfTriggerZoneSeg = addSegmentRow(
            L("顶部暂存架悬停热区"), row: 3, width: rightColW, items: TopShelfTriggerZone.allCases.map(\.title),
            tip: L("自动避让（推荐）：检测到灵动岛类 App 时自动改为顶边左右双翼触发，互不遮挡；顶边中央：仅顶边正中触发；避开灵动岛：始终在刘海/顶边两侧触发"), in: extCard
        ) { [weak self] idx in
            let all = TopShelfTriggerZone.allCases
            guard all.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.topShelfTriggerZone = all[idx] }
        }

        modeControls.extra.quickAccessModeSeg = addSegmentRow(
            L("右下角预览速览卡"), row: 4, width: rightColW, items: QuickAccessDisplayMode.allCases.map(\.title), selectedIndex: 1,
            tip: L("关闭：不弹预览卡；保存与录屏（推荐）：保存文件、录屏完成或一键全屏/重截后在屏幕右下角显示 3.5 秒速览卡，普通框选复制静默无打扰；全部截图：连普通框选与长图复制也弹出速览卡"), in: extCard
        ) { [weak self] idx in
            let all = QuickAccessDisplayMode.allCases
            guard all.indices.contains(idx) else { return }
            self?.onAppConfigMutated? { $0.quickAccessMode = all[idx]; $0.showQuickAccessOverlay = (all[idx] != .off) }
        }

        // Row 5 & 6: 一体化步进输入框（− | 数值 单位 | +），两行同宽且右边与全卡控件列严格对齐
        let stepperW: CGFloat = MSnipL10n.usesEnglish ? 156 : 138

        let histTip = L("最多保留的历史截图张数（0–200），设为 0 不保留并清空")
        modeControls.extra.historyLimitStepper = addGeneralNumericStepperRow(
            L("保留历史截图数量"),
            row: 5,
            width: stepperW,
            unit: L("张"),
            tip: histTip,
            inputHint: L("输入 0–200，回车或失焦保存"),
            minusLabel: L("减少历史截图数量"),
            plusLabel: L("增加历史截图数量"),
            in: extCard,
            onStep: { [weak self] delta in self?.stepHistoryLimit(delta) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().captureHistoryLimit ?? CaptureHistoryLimitPolicy.defaultLimit
                self?.applyHistoryLimit(CaptureHistoryLimitPolicy.parse(raw, fallback: fb))
            }
        )

        let toastTip = L("底部轻提示停留秒数（0–30），设为 0 仅静音日常提示，错误与权限提醒仍保留")
        modeControls.extra.toastDurationStepper = addGeneralNumericStepperRow(
            L("通知停留时间"),
            row: 6,
            width: stepperW,
            unit: L("秒"),
            tip: toastTip,
            inputHint: L("输入 0–30（支持小数如 1.5），回车或失焦保存"),
            minusLabel: L("减少通知停留时间"),
            plusLabel: L("增加通知停留时间"),
            in: extCard,
            onStep: { [weak self] delta in self?.stepToastDuration(delta) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().toastDurationSeconds ?? ToastDurationPolicy.defaultSeconds
                self?.applyToastDuration(ToastDurationPolicy.parse(raw, fallback: fb))
            }
        )

        // 3) 配置与诊断（2 行，4 枚按钮等宽排成严格 2×2 网格）
        let y2 = extCard.frame.maxY + sectionGap
        let bakCard = makeSettingsCard(title: L("配置与诊断"), rows: 2, y: y2, cardX: cardX, cardW: cardW, in: content)

        let exportBtn = GeekButton(title: L("导出配置"), style: .subtle)
        let importBtn = GeekButton(title: L("导入配置"), style: .subtle)
        let logBtn = GeekButton(title: L("打开日志"), style: .subtle)
        let diagBtn = GeekButton(title: L("复制诊断信息"), style: .subtle)
        let actionBtnW = [exportBtn, importBtn, logBtn, diagBtn].map { $0.widthFitting(atLeast: 102) }.max() ?? 102
        let rightBtnX = cardW - insetX - actionBtnW
        let leftBtnX = rightBtnX - 8 - actionBtnW

        let bakTip = L("导入/导出常规偏好、保存格式与快捷键配置（自动排除全部 API Key 保证密钥安全）")
        addRowLabel(L("备份与迁移配置"), y: 0, height: rowH, in: bakCard, toolTip: bakTip)
        @inline(never) func placeBakBtn(_ btn: GeekButton, x: CGFloat, y: CGFloat, tip: String? = nil, onClick: @escaping () -> Void) {
            btn.frame = NSRect(x: x, y: y, width: actionBtnW, height: segH)
            btn.autoresizingMask = [.minXMargin]
            if let tip { btn.toolTip = tip }
            btn.onClick = onClick
            bakCard.addSubview(btn)
        }
        placeBakBtn(exportBtn, x: leftBtnX, y: segY) { [weak self] in
            guard let self else { return }
            let cfg = self.appConfigProvider?() ?? AppConfig()
            self.withAutoCloseSuppressed { AppConfigPortability.exportConfigInteractive(cfg) }
        }
        placeBakBtn(importBtn, x: rightBtnX, y: segY) { [weak self] in
            guard let self else { return }
            let imported = self.withAutoCloseSuppressed { AppConfigPortability.importConfigInteractive() }
            guard let imported else { return }
            self.onAppConfigMutated? { $0 = imported }
            self.applyAppearanceMode(imported.appearanceMode, persist: false)
            self.applySurfaceStyle(imported.surfaceStyle, persist: false)
            self.refreshGeneralPageUI()
        }

        bakCard.addHairline(atY: rowH)
        let diagTip = L("复制系统版本、芯片架构、屏幕拓扑、权限状态、近期崩溃报告与最近运行日志到剪贴板，便于反馈问题（不含密钥、截图或识别内容；日志只存于本机 ~/Library/Application Support/Peekly/Logs）")
        addRowLabel(L("诊断信息与日志"), y: rowH, height: rowH, in: bakCard, toolTip: diagTip)
        placeBakBtn(logBtn, x: leftBtnX, y: rowH + segY, tip: L("在访达中显示本地运行日志 peekly.log")) { DiagnosticLogging.revealLogFile() }
        placeBakBtn(diagBtn, x: rightBtnX, y: rowH + segY) { [weak self] in
            ClipboardAndSave.copyText(AppConfigPortability.buildDiagnosticReport(config: self?.appConfigProvider?() ?? AppConfig()))
            ToastHUD.show(message: L("✓ 已复制诊断信息（含最近日志）到剪贴板"))
        }

        return bakCard.frame.maxY
    }

    private func updateFilenamePreview() {
        guard let template = modeControls.extra.filenameField?.stringValue else { return }
        let ext = (appConfigProvider?().exportImageFormat.resolvedForCurrentOS ?? .png).fileExtension
        let sample = SaveFilenameTemplate.render(template: template, pixelWidth: 1920, pixelHeight: 1080, fileExtension: ext)
        modeControls.extra.filenamePreviewLabel?.stringValue = L("例：%@", sample)
        modeControls.extra.filenamePreviewLabel?.toolTip = L("示例导出文件名：%@", sample)
    }

    func refreshRecordingControlsUI(with cfg: AppConfig) {
        let ro = cfg.recordingOptions
        modeControls.gifPresetSegment?.selectedIndex = ro.gifMaxLongSide <= 760 ? 0 : (ro.gifMaxLongSide >= 1080 ? 2 : 1)
        if let rIdx = MP4ResolutionPreset.allCases.firstIndex(of: ro.mp4Resolution) { modeControls.mp4ResSegment?.selectedIndex = rIdx }
        if let fIdx = MP4FrameRateMode.allCases.firstIndex(of: ro.mp4FPSMode) { modeControls.mp4FpsSegment?.selectedIndex = fIdx }
        modeControls.recordCursorSwitch?.isOn = ro.showsCursor
        modeControls.recordAudioSwitch?.isOn = ro.captureSystemAudio
        modeControls.recordMicSwitch?.isOn = ro.captureMicrophone
        modeControls.extra.filenameField?.stringValue = cfg.filenameTemplate
        updateFilenamePreview()
        modeControls.extra.pinGlowSlider?.value = cfg.pinGlowStrength
        if let sIdx = TopShelfTriggerMode.allCases.firstIndex(of: cfg.topShelfTriggerMode) { modeControls.extra.shelfTriggerSeg?.selectedIndex = sIdx }
        if let zIdx = TopShelfTriggerZone.allCases.firstIndex(of: cfg.topShelfTriggerZone) { modeControls.extra.shelfTriggerZoneSeg?.selectedIndex = zIdx }
        modeControls.extra.shelfTriggerZoneSeg?.alphaValue = (cfg.topShelfTriggerMode == .topEdgeHover) ? 1.0 : 0.55
        syncHistoryLimitControls(cfg.captureHistoryLimit)
        if let qIdx = QuickAccessDisplayMode.allCases.firstIndex(of: cfg.quickAccessMode) { modeControls.extra.quickAccessModeSeg?.selectedIndex = qIdx }
        syncToastDurationControls(cfg.toastDurationSeconds)
    }

    @inline(never) private func addGeneralNumericStepperRow(
        _ title: String,
        row: Int,
        width: CGFloat,
        unit: String,
        tip: String,
        inputHint: String,
        minusLabel: String,
        plusLabel: String,
        in card: GeekCardView,
        onStep: @escaping (Int) -> Void,
        onCommitRaw: @escaping (String) -> Void
    ) -> GeekNumericStepper {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let y = rowH * CGFloat(row)
        if row > 0 { card.addHairline(atY: y) }
        addRowLabel(title, y: y, height: rowH, in: card, toolTip: tip)

        let frame = NSRect(x: card.bounds.width - insetX - width, y: y + ctrlY, width: width, height: ctrlH)
        let stepper = GeekNumericStepper(frame: frame, unit: unit, minusLabel: minusLabel, plusLabel: plusLabel)
        stepper.autoresizingMask = [.minXMargin]
        stepper.toolTip = tip
        stepper.field.toolTip = inputHint
        stepper.onStep = onStep
        let del = InlineGeekFieldDelegate(onStep: onStep, onCommit: onCommitRaw)
        stepper.field.delegate = del
        modeControls.extra.fieldDelegates.append(del)
        card.addSubview(stepper)
        return stepper
    }

    private func stepHistoryLimit(_ delta: Int) {
        let fallback = appConfigProvider?().captureHistoryLimit ?? CaptureHistoryLimitPolicy.defaultLimit
        let base = modeControls.extra.historyLimitStepper.map { CaptureHistoryLimitPolicy.parse($0.field.stringValue, fallback: fallback) } ?? fallback
        applyHistoryLimit(CaptureHistoryLimitPolicy.stepped(from: base, delta: delta))
    }

    private func applyHistoryLimit(_ value: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(value)
        syncHistoryLimitControls(clamped)
        let current = appConfigProvider?().captureHistoryLimit
        guard current != clamped else { return }
        onAppConfigMutated? { $0.captureHistoryLimit = clamped }
    }

    private func syncHistoryLimitControls(_ value: Int) {
        let clamped = CaptureHistoryLimitPolicy.clamped(value)
        modeControls.extra.historyLimitStepper?.field.stringValue = "\(clamped)"
        modeControls.extra.historyLimitStepper?.canDecrement = clamped > CaptureHistoryLimitPolicy.validRange.lowerBound
        modeControls.extra.historyLimitStepper?.canIncrement = clamped < CaptureHistoryLimitPolicy.validRange.upperBound
    }

    private func stepToastDuration(_ delta: Int) {
        let fallback = appConfigProvider?().toastDurationSeconds ?? ToastDurationPolicy.defaultSeconds
        let base = modeControls.extra.toastDurationStepper.map { ToastDurationPolicy.parse($0.field.stringValue, fallback: fallback) } ?? fallback
        applyToastDuration(ToastDurationPolicy.stepped(from: base, delta: delta))
    }

    private func applyToastDuration(_ value: Double) {
        let clamped = ToastDurationPolicy.clamped(value)
        syncToastDurationControls(clamped)
        let current = appConfigProvider?().toastDurationSeconds
        if let current, abs(current - clamped) < 0.01 { return }
        onAppConfigMutated? { $0.toastDurationSeconds = clamped }
    }

    private func syncToastDurationControls(_ value: Double) {
        let clamped = ToastDurationPolicy.clamped(value)
        modeControls.extra.toastDurationStepper?.field.stringValue = ToastDurationPolicy.formatInput(clamped)
        modeControls.extra.toastDurationStepper?.canDecrement = clamped > ToastDurationPolicy.validRange.lowerBound + 0.01
        modeControls.extra.toastDurationStepper?.canIncrement = clamped < ToastDurationPolicy.validRange.upperBound - 0.01
    }
}
