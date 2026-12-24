import AppKit
import Foundation
import MSnipCore

/// 统一「识字与翻译」设置页控件盒：一站式管理文字识别 (OCR)、LaTeX 公式识别与截图翻译偏好
@MainActor
final class OCRLatexSettingsControls {
    var scrollView: NSScrollView?
    var contentView: GeekFlippedView?

    // 1) 文字识别 (OCR)
    var ocrHeaderLabel: NSTextField?; var ocrCard: GeekCardView?
    var ocrEnginePill: GeekDropdownPill?
    var ocrModeRow: GeekFlippedView?; var ocrModeSegment: GeekSegmentControl?
    var ocrAutoRulesExpanded = false
    var ocrAutoRulesToggleRow: GeekFlippedView?; var ocrAutoRulesToggleBtn: GeekButton?
    var ocrAutoLinesRow: GeekFlippedView?; var ocrAutoLinesSeg: GeekSegmentControl?; var ocrAutoLinesField: NSTextField?
    var ocrAutoCharsRow: GeekFlippedView?; var ocrAutoCharsSeg: GeekSegmentControl?; var ocrAutoCharsField: NSTextField?
    var ocrAutoTableRow: GeekFlippedView?; var ocrAutoTableSwitch: GeekToggleSwitch?
    var ocrAutoLargeRegionRow: GeekFlippedView?; var ocrAutoLargeRegionSwitch: GeekToggleSwitch?
    var currentPresentation: OCRDefaultPresentation = .auto
    var inlineFieldDelegates: [InlineGeekFieldDelegate] = []
    var ocrVisionModelRow: GeekFlippedView?; var ocrVisionModelBox: GeekInputBox?; var ocrVisionModelField: NSTextField?
    var ocrVisionPickBtn: GeekButton?
    var baiduKeyRow: GeekFlippedView?; var baiduKeyField: NSTextField?
    var baiduSecretRow: GeekFlippedView?; var baiduSecretField: NSSecureTextField?
    var tencentIDRow: GeekFlippedView?; var tencentIDField: NSTextField?
    var tencentKeyRow: GeekFlippedView?; var tencentKeyField: NSSecureTextField?
    var tencentRegionRow: GeekFlippedView?; var tencentRegionField: NSTextField?
    var youdaoIDRow: GeekFlippedView?; var youdaoIDField: NSTextField?
    var youdaoSecretRow: GeekFlippedView?; var youdaoSecretField: NSSecureTextField?
    var customURLRow: GeekFlippedView?; var customURLField: NSTextField?
    var customHeadersRow: GeekFlippedView?; var customHeadersField: NSTextField?
    var customBodyRow: GeekFlippedView?; var customBodyField: NSTextField?
    var customPathRow: GeekFlippedView?; var customPathField: NSTextField?
    var ocrTestRow: GeekFlippedView?; var ocrTestBtn: GeekButton?; var ocrTestStatusLabel: NSTextField?
    var ocrTestTask: Task<Void, Never>?

    // 2) LaTeX 公式识别
    var latexHeaderLabel: NSTextField?; var latexCard: GeekCardView?
    var latexEnginePill: GeekDropdownPill?
    var latexVisionModelRow: GeekFlippedView?; var latexVisionModelBox: GeekInputBox?; var latexVisionModelField: NSTextField?
    var latexVisionPickBtn: GeekButton?
    var simpleTexRow: GeekFlippedView?; var simpleTexTokenField: NSSecureTextField?
    var mathpixIDRow: GeekFlippedView?; var mathpixIDField: NSTextField?
    var mathpixKeyRow: GeekFlippedView?; var mathpixKeyField: NSSecureTextField?
    var offlineHintRow: GeekFlippedView?
    var latexWrapRow: GeekFlippedView?; var latexWrapSegment: GeekSegmentControl?
    var latexTestRow: GeekFlippedView?; var latexTestBtn: GeekButton?; var latexTestStatusLabel: NSTextField?
    var latexTestTask: Task<Void, Never>?

    // 3) 翻译（聚合截图翻译 + 划词与词典偏好）
    var transHeaderLabel: NSTextField?; var transCard: GeekCardView?
    var transModeSegment: GeekSegmentControl?
    var textPlacementSegment: GeekSegmentControl?
    var transEnginePill: GeekDropdownPill?
    var textTransHotKeyBtn: GeekButton?
    var selectionBubbleSwitch: GeekToggleSwitch?; var selectionAXHintRow: GeekFlippedView?
    var textAutoMergeRow: GeekFlippedView?; var textAutoMergeSwitch: GeekToggleSwitch?
    var textDictRow: GeekFlippedView?; var textDictSwitch: GeekToggleSwitch?

    var ocrConfig = OCRRecognitionConfig()
    var latexConfig = LatexRecognitionConfig()
    var hasLoadedConfigs = false
    var savedOCR: OCRRecognitionConfig?
    var savedLatex: LatexRecognitionConfig?
    var visionProfiles: [TranslationProviderProfile] = []
    var translationProfiles: [TranslationProviderProfile] = []
}

/// 主设置窗第 3 标签「识字与翻译」：Card 1 文字识别 (OCR) 构建与动态表单行工厂
extension TranslationSettingsWindow {
    func buildOCRAndLatexPage(in page: GeekFlippedView) {
        let cardX: CGFloat = 28, cardW = page.bounds.width - 56, insetX: CGFloat = 16, headerX = cardX + insetX
        let rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let ctrlW: CGFloat = 276, ctrlX = cardW - insetX - ctrlW

        let scroll = NSScrollView(frame: page.bounds)
        scroll.autoresizingMask = [.width, .height]
        configureVerticalScroll(scroll)
        let content = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: scroll.contentSize.width, height: 780))
        content.autoresizingMask = [.width]
        scroll.documentView = content; page.addSubview(scroll)
        ocrLatex.scrollView = scroll; ocrLatex.contentView = content

        // 2) 文字识别 (OCR) —— 按所选引擎动态联动展开对应接口/厂商凭据/通用 HTTP 适配项
        let ocrHdr = NSTextField.msnipLabel(L("文字识别 (OCR)"), size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        GeekTheme.placeCentered(ocrHdr, x: headerX, width: 180, centerY: 0)
        content.addSubview(ocrHdr); ocrLatex.ocrHeaderLabel = ocrHdr
        let ocrCard = GeekCardView(frame: NSRect(x: cardX, y: 0, width: cardW, height: rowH * 3))
        ocrCard.autoresizingMask = [.width]
        content.addSubview(ocrCard); ocrLatex.ocrCard = ocrCard

        let engTip = L("支持 Apple 离线 Vision、视觉大模型、百度/腾讯/有道云 OCR 及自定义 HTTP 通用接口；切换后自动展开对应配置")
        addRowLabel(L("默认识字引擎"), y: 0, height: rowH, in: ocrCard, toolTip: engTip)
        let ocrEngPill = GeekDropdownPill(symbol: "text.viewfinder", items: [])
        ocrEngPill.helpText = engTip; ocrEngPill.frame = NSRect(x: ctrlX, y: ctrlY, width: ctrlW, height: ctrlH)
        ocrEngPill.autoresizingMask = [.minXMargin]
        ocrEngPill.onCustomClick = { [weak self] anchor in self?.presentOCREngineMenu(anchoredTo: anchor) }
        ocrCard.addSubview(ocrEngPill); ocrLatex.ocrEnginePill = ocrEngPill

        // 视觉大模型覆写行（一级下拉已直接选中对应大模型服务，这里仅按需覆盖视觉模型名）
        (ocrLatex.ocrVisionModelRow, ocrLatex.ocrVisionModelBox, ocrLatex.ocrVisionModelField, ocrLatex.ocrVisionPickBtn) = makeVisionModelDynRow(
            L("视觉模型名"), placeholder: L("选填，留空沿用接口默认模型"),
            tip: L("可单独指定视觉专用模型（如 gpt-4o-mini / gemini-2.5-flash / qwen-vl-plus），也可点右侧下拉直接选择"),
            target: .ocr, cardW: cardW, ctrlX: ctrlX, ctrlW: ctrlW, in: ocrCard
        )

        // 百度智能云 OCR 行
        (ocrLatex.baiduKeyRow, ocrLatex.baiduKeyField) = makeTextDynRow(
            "API Key", placeholder: L("粘贴百度智能云 OCR API Key"),
            tip: L("百度智能云通用文字识别（高精度版），每月含免费调用额度"),
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.baiduSecretRow, ocrLatex.baiduSecretField) = makeSecretDynRow(
            "Secret Key", placeholder: L("粘贴百度智能云 Secret Key"),
            consoleURL: "https://console.bce.baidu.com/ai/#/ai/ocr/overview/index",
            cardW: cardW, in: ocrCard
        )

        // 腾讯云 OCR 行
        (ocrLatex.tencentIDRow, ocrLatex.tencentIDField) = makeTextDynRow(
            "SecretId", placeholder: L("粘贴腾讯云 API 密钥 SecretId"),
            tip: L("使用腾讯云 GeneralAccurateOCR（TC3-HMAC-SHA256 签名直连）"),
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.tencentKeyRow, ocrLatex.tencentKeyField) = makeSecretDynRow(
            "SecretKey", placeholder: L("粘贴腾讯云 SecretKey"),
            consoleURL: "https://console.cloud.tencent.com/ocr",
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.tencentRegionRow, ocrLatex.tencentRegionField) = makeTextDynRow(
            L("服务地域"), placeholder: L("默认 ap-guangzhou（如 ap-shanghai / ap-beijing）"),
            cardW: cardW, in: ocrCard
        )

        // 有道智云 OCR 行
        (ocrLatex.youdaoIDRow, ocrLatex.youdaoIDField) = makeTextDynRow(
            L("应用 ID"), placeholder: L("粘贴有道智云应用 ID (appKey)"),
            tip: L("有道智云通用文字识别（V3 SHA256 签名）"),
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.youdaoSecretRow, ocrLatex.youdaoSecretField) = makeSecretDynRow(
            L("应用密钥"), placeholder: L("粘贴有道智云应用密钥"),
            consoleURL: "https://ai.youdao.com/console/",
            cardW: cardW, in: ocrCard
        )

        // 通用自定义 HTTP OCR 适配器行
        (ocrLatex.customURLRow, ocrLatex.customURLField) = makeTextDynRow(
            L("接口 URL"), placeholder: L("如 http://127.0.0.1:1224/api/ocr"),
            tip: L("兼容 Umi-OCR、PaddleOCR、RapidOCR、阿里云或任意自建 HTTP OCR 接口"),
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.customHeadersRow, ocrLatex.customHeadersField) = makeTextDynRow(
            L("请求头 JSON"), placeholder: "{\"Content-Type\":\"application/json\"}",
            tip: L("可选自定义请求头（JSON 对象），如 Authorization / X-API-Key"),
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.customBodyRow, ocrLatex.customBodyField) = makeTextDynRow(
            L("Body 模版"), placeholder: "{\"base64\":\"{{image_base64}}\"}",
            tip: L("支持占位符：{{image_base64}}（纯 PNG Base64）或 {{image_data_uri}}（含 data:image/png;base64, 前缀）"),
            cardW: cardW, in: ocrCard
        )
        (ocrLatex.customPathRow, ocrLatex.customPathField) = makeTextDynRow(
            L("JSON 路径"), placeholder: L("如 data.*.text 或 words_result.*.words"),
            tip: L("点分路径提取文字，支持 * 数组通配符（自动按行拼接所有匹配项）"),
            cardW: cardW, in: ocrCard
        )

        let ocrTip = L("自动：小块区域直接复制；大区域、长截图或识别出大量文字时打开双栏对照。静默直拷：关闭截图并复制，不打开双栏。双栏面板：总是打开双栏对照窗。截图、长截图、贴图、速览卡与暂存架的识字都按这里执行，按住 ⌥ 点击可换成另一种")
        let modeRow = makeOCRLatexDynRow(L("默认展示方式"), cardW: cardW, in: ocrCard, tip: ocrTip)
        let modeSeg = GeekSegmentControl(items: OCRDefaultPresentation.allCases.map(\.title), selectedIndex: 0)
        modeSeg.toolTip = ocrTip; modeSeg.frame = NSRect(x: ctrlX, y: ctrlY, width: ctrlW, height: ctrlH)
        modeSeg.autoresizingMask = [.minXMargin]
        modeSeg.onSelect = { [weak self] idx in
            let all = OCRDefaultPresentation.allCases
            guard all.indices.contains(idx) else { return }
            self?.ocrLatex.currentPresentation = all[idx]
            self?.onAppConfigMutated? { $0.ocrPresentation = all[idx]; $0.ocrAutoOpenDualPane = (all[idx] == .dualPane) }
            self?.relayoutOCRLatexCards()
        }
        modeRow.addSubview(modeSeg); ocrLatex.ocrModeSegment = modeSeg; ocrLatex.ocrModeRow = modeRow

        // 「自动」模式下默认折叠为一行摘要，点击后再展开四项细粒度判定阈值
        let rulesRow = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: cardW, height: 38))
        rulesRow.autoresizingMask = [.width]
        let rulesDiv = GeekSurfaceView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: 1), fill: GeekTheme.divider)
        rulesDiv.autoresizingMask = [.width]
        rulesRow.addSubview(rulesDiv)
        let rulesBtn = GeekButton(title: "", symbol: "chevron.right", style: .ghost)
        rulesBtn.contentAlignment = .left
        rulesBtn.frame = NSRect(x: 10, y: 5, width: cardW - 24, height: 28)
        rulesBtn.autoresizingMask = [.width]
        rulesBtn.onClick = { [weak self] in
            guard let self else { return }
            self.ocrLatex.ocrAutoRulesExpanded.toggle()
            self.syncOCRAutoRulesToggle(with: self.appConfigProvider?().ocrAutoPolicy ?? .defaultPolicy)
            self.relayoutOCRLatexCards()
        }
        rulesRow.addSubview(rulesBtn); ocrCard.addSubview(rulesRow)
        ocrLatex.ocrAutoRulesToggleRow = rulesRow; ocrLatex.ocrAutoRulesToggleBtn = rulesBtn

        // 仅在「自动」模式且展开时显示的四项触发规则（行数阈值、字数阈值、表格、大区域/长图）
        (ocrLatex.ocrAutoLinesRow, ocrLatex.ocrAutoLinesSeg, ocrLatex.ocrAutoLinesField) = makeAutoThresholdDynRow(
            L("超过行数打开双栏"),
            presets: OCRAutoOpenPolicy.lineQuickPresets,
            unit: L("行"),
            tip: L("自动模式下，识别出的非空行数超过该值时自动打开双栏对照；选「不限」或留空则不按行数触发"),
            inputHint: L("输入 0–200 的整数行数（0 或留空为不限），回车或失焦自动保存"),
            inputA11yLabel: L("自定义双栏行数阈值"),
            cardW: cardW, in: ocrCard,
            onPick: { [weak self] val in self?.applyOCRAutoLines(val) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().ocrAutoPolicy.maxSilentLines ?? OCRAutoOpenPolicy.defaultMaxSilentLines
                self?.applyOCRAutoLines(OCRAutoOpenPolicy.parseLimit(raw, range: OCRAutoOpenPolicy.lineLimitRange, fallback: fb))
            }
        )
        (ocrLatex.ocrAutoCharsRow, ocrLatex.ocrAutoCharsSeg, ocrLatex.ocrAutoCharsField) = makeAutoThresholdDynRow(
            L("超过字数打开双栏"),
            presets: OCRAutoOpenPolicy.charQuickPresets,
            unit: L("字"),
            tip: L("自动模式下，识别出的有效字数（不含空白）超过该值时自动打开双栏对照；选「不限」或留空则不按字数触发"),
            inputHint: L("输入 0–10000 的整数字数（0 或留空为不限），回车或失焦自动保存"),
            inputA11yLabel: L("自定义双栏字数阈值"),
            cardW: cardW, in: ocrCard,
            onPick: { [weak self] val in self?.applyOCRAutoChars(val) },
            onCommitRaw: { [weak self] raw in
                let fb = self?.appConfigProvider?().ocrAutoPolicy.maxSilentChars ?? OCRAutoOpenPolicy.defaultMaxSilentChars
                self?.applyOCRAutoChars(OCRAutoOpenPolicy.parseLimit(raw, range: OCRAutoOpenPolicy.charLimitRange, fallback: fb))
            }
        )
        (ocrLatex.ocrAutoTableRow, ocrLatex.ocrAutoTableSwitch) = addDynSwitchRow(
            L("识别出表格时打开双栏"), cardW: cardW,
            tip: L("自动模式下，离线识字检测到表格结构时自动打开双栏对照（支持一键导出 TSV / Markdown）"),
            in: ocrCard
        ) { [weak self] on in
            self?.onAppConfigMutated? { $0.ocrAutoPolicy.openOnTable = on }
            if let p = self?.appConfigProvider?().ocrAutoPolicy { self?.syncOCRAutoRulesToggle(with: p) }
        }

        (ocrLatex.ocrAutoLargeRegionRow, ocrLatex.ocrAutoLargeRegionSwitch) = addDynSwitchRow(
            L("大区域或长截图直接双栏"), cardW: cardW,
            tip: L("自动模式下，选区高度超过 400 点、面积超过屏幕 1/3 或滚动长截图时，直接打开双栏对照；关闭后先静默识别，再按上方行数/字数规则决定是否打开"),
            in: ocrCard
        ) { [weak self] on in
            self?.onAppConfigMutated? { $0.ocrAutoPolicy.openOnLargeRegion = on }
            if let p = self?.appConfigProvider?().ocrAutoPolicy { self?.syncOCRAutoRulesToggle(with: p) }
        }

        (ocrLatex.ocrTestRow, ocrLatex.ocrTestBtn, ocrLatex.ocrTestStatusLabel) = makeTestDynRow(
            title: L("测试识字"), cardW: cardW, in: ocrCard
        ) { [weak self] in self?.onTestOCRClicked() }

        buildLatexAndTranslateSections(in: content, cardX: cardX, cardW: cardW, headerX: headerX, ctrlX: ctrlX, ctrlW: ctrlW)
        syncOCRAutoPolicyControls(with: .defaultPolicy)
    }

    @inline(never) func makeTestDynRow(title: String, cardW: CGFloat, in card: GeekCardView, action: @escaping () -> Void) -> (GeekFlippedView, GeekButton, NSTextField) {
        let insetX: CGFloat = 16, rowH: CGFloat = 44
        let row = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: cardW, height: rowH))
        row.autoresizingMask = [.width]
        let div = GeekSurfaceView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: 1), fill: GeekTheme.divider)
        div.autoresizingMask = [.width]
        row.addSubview(div)
        let btn = GeekButton(title: title, symbol: "bolt.horizontal", style: .subtle)
        let btnW = btn.widthFitting(atLeast: 102)
        btn.frame = NSRect(x: insetX, y: 8, width: btnW, height: 28)
        btn.onClick = action; row.addSubview(btn)
        let lbl = NSTextField.msnipLabel(size: 11.5, weight: .medium, color: GeekTheme.inkSecondary, mono: true, truncate: .byTruncatingTail)
        GeekTheme.placeCentered(lbl, x: insetX + btnW + 10, width: cardW - insetX * 2 - btnW - 10, centerY: rowH * 0.5)
        lbl.autoresizingMask = [.width]
        row.addSubview(lbl); card.addSubview(row)
        return (row, btn, lbl)
    }

    @inline(never) func makeOCRLatexDynRow(_ label: String, cardW: CGFloat, in card: GeekCardView, tip: String? = nil) -> GeekFlippedView {
        let insetX: CGFloat = 16, rowH: CGFloat = 44
        let row = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: cardW, height: rowH))
        row.autoresizingMask = [.width]
        let div = GeekSurfaceView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: 1), fill: GeekTheme.divider)
        div.autoresizingMask = [.width]
        row.addSubview(div)
        let lbl = NSTextField.msnipLabel(label, size: 13.5, color: GeekTheme.inkPrimary); lbl.sizeToFit(); lbl.toolTip = tip
        GeekTheme.placeCentered(lbl, x: 16, width: lbl.frame.width + 6, centerY: rowH * 0.5)
        row.addSubview(lbl); card.addSubview(row)
        return row
    }

    @inline(never) private func makeAutoThresholdDynRow(
        _ label: String,
        presets: [Int],
        unit: String,
        tip: String,
        inputHint: String,
        inputA11yLabel: String,
        cardW: CGFloat,
        in card: GeekCardView,
        onPick: @escaping (Int) -> Void,
        onCommitRaw: @escaping (String) -> Void
    ) -> (GeekFlippedView, GeekSegmentControl, NSTextField) {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8
        let unitW: CGFloat = MSnipL10n.usesEnglish ? 38 : 18, inputW: CGFloat = 58
        let totalW: CGFloat = 276, presetW = totalW - 8 - inputW - 4 - unitW
        let startX = cardW - insetX - totalW
        let row = makeOCRLatexDynRow(label, cardW: cardW, in: card, tip: tip)

        let seg = GeekSegmentControl(items: presets.map { $0 == 0 ? L("不限") : "\($0)" }, selectedIndex: 0, mono: true)
        seg.toolTip = tip
        seg.frame = NSRect(x: startX, y: ctrlY, width: presetW, height: ctrlH)
        seg.autoresizingMask = [.minXMargin]
        seg.onSelect = { idx in guard presets.indices.contains(idx) else { return }; onPick(presets[idx]) }
        row.addSubview(seg)

        let field = NSTextField()
        let box = GeekInputBox(frame: NSRect(x: seg.frame.maxX + 8, y: ctrlY, width: inputW, height: ctrlH), field: field, placeholder: L("不限"), mono: true)
        box.autoresizingMask = [.minXMargin]
        field.alignment = .center
        field.setAccessibilityLabel(inputA11yLabel)
        box.hintToolTip = inputHint
        let del = InlineGeekFieldDelegate(onCommit: onCommitRaw)
        field.delegate = del
        ocrLatex.inlineFieldDelegates.append(del)
        row.addSubview(box)

        let unitLbl = NSTextField.msnipLabel(unit, size: 12.5, color: GeekTheme.inkSecondary, align: .right)
        GeekTheme.placeCentered(unitLbl, x: box.frame.maxX + 4, width: unitW, centerY: rowH * 0.5)
        unitLbl.autoresizingMask = [.minXMargin]
        row.addSubview(unitLbl)
        return (row, seg, field)
    }

    private func applyOCRAutoLines(_ value: Int) {
        let clamped = OCRAutoOpenPolicy.clampedLines(value)
        ocrLatex.ocrAutoLinesField?.stringValue = clamped > 0 ? "\(clamped)" : ""
        ocrLatex.ocrAutoLinesSeg?.selectedIndex = OCRAutoOpenPolicy.lineQuickPresets.firstIndex(of: clamped) ?? -1
        onAppConfigMutated? { $0.ocrAutoPolicy.maxSilentLines = clamped }
        if let p = appConfigProvider?().ocrAutoPolicy { syncOCRAutoRulesToggle(with: p) }
    }

    private func applyOCRAutoChars(_ value: Int) {
        let clamped = OCRAutoOpenPolicy.clampedChars(value)
        ocrLatex.ocrAutoCharsField?.stringValue = clamped > 0 ? "\(clamped)" : ""
        ocrLatex.ocrAutoCharsSeg?.selectedIndex = OCRAutoOpenPolicy.charQuickPresets.firstIndex(of: clamped) ?? -1
        onAppConfigMutated? { $0.ocrAutoPolicy.maxSilentChars = clamped }
        if let p = appConfigProvider?().ocrAutoPolicy { syncOCRAutoRulesToggle(with: p) }
    }

    private func syncOCRAutoPolicyControls(with policy: OCRAutoOpenPolicy) {
        ocrLatex.ocrAutoLinesField?.stringValue = policy.maxSilentLines > 0 ? "\(policy.maxSilentLines)" : ""
        ocrLatex.ocrAutoLinesSeg?.selectedIndex = OCRAutoOpenPolicy.lineQuickPresets.firstIndex(of: policy.maxSilentLines) ?? -1
        ocrLatex.ocrAutoCharsField?.stringValue = policy.maxSilentChars > 0 ? "\(policy.maxSilentChars)" : ""
        ocrLatex.ocrAutoCharsSeg?.selectedIndex = OCRAutoOpenPolicy.charQuickPresets.firstIndex(of: policy.maxSilentChars) ?? -1
        ocrLatex.ocrAutoTableSwitch?.isOn = policy.openOnTable
        ocrLatex.ocrAutoLargeRegionSwitch?.isOn = policy.openOnLargeRegion
        syncOCRAutoRulesToggle(with: policy)
    }

    func syncOCRAutoRulesToggle(with policy: OCRAutoOpenPolicy) {
        guard let btn = ocrLatex.ocrAutoRulesToggleBtn else { return }
        btn.symbolName = ocrLatex.ocrAutoRulesExpanded ? "chevron.down" : "chevron.right"
        if ocrLatex.ocrAutoRulesExpanded {
            btn.title = L("收起自动双栏规则")
        } else {
            var parts: [String] = []
            if policy.maxSilentLines > 0 { parts.append(L(">%@行", policy.maxSilentLines)) }
            if policy.maxSilentChars > 0 { parts.append(L(">%@字", policy.maxSilentChars)) }
            if policy.openOnTable { parts.append(L("表格")) }
            if policy.openOnLargeRegion { parts.append(L("大区域")) }
            let summary = parts.isEmpty ? L("均静默直拷") : parts.joined(separator: " · ")
            btn.title = L("自动双栏规则（%@）", summary)
        }
        btn.toolTip = btn.title
    }

    @inline(never) func makeVisionModelDynRow(
        _ label: String, placeholder: String, tip: String? = nil, target: VisionModelTarget,
        cardW: CGFloat, ctrlX: CGFloat, ctrlW: CGFloat, in card: GeekCardView
    ) -> (GeekFlippedView, GeekInputBox, NSTextField, GeekButton) {
        let row = makeOCRLatexDynRow(label, cardW: cardW, in: card, tip: tip)
        let tf = NSTextField(); tf.delegate = self
        let pickW: CGFloat = 32, gap: CGFloat = 6
        let boxW = ctrlW - pickW - gap
        let box = GeekInputBox(frame: NSRect(x: ctrlX, y: 8, width: boxW, height: 28), field: tf, placeholder: placeholder, mono: true)
        box.autoresizingMask = [.minXMargin]
        row.addSubview(box)

        let pickBtn = GeekButton(title: "", symbol: "chevron.down", style: .subtle)
        pickBtn.setAccessibilityLabel(L("选择已拉取的模型"))
        pickBtn.frame = NSRect(x: box.frame.maxX + gap, y: 8, width: pickW, height: 28)
        pickBtn.autoresizingMask = [.minXMargin]
        pickBtn.onClick = { [weak self] in self?.onPickVisionModelClicked(for: target) }
        row.addSubview(pickBtn)
        return (row, box, tf, pickBtn)
    }

    // 凭据行右侧还要放「粘贴」「获取」。给示例和英文占位提示留足宽度，仍与其他控件右对齐。
    private static let recognitionInputWidth: CGFloat = 396

    @inline(never) func makeTextDynRow(
        _ label: String, placeholder: String, mono: Bool = true, tip: String? = nil,
        cardW: CGFloat, in card: GeekCardView
    ) -> (GeekFlippedView, NSTextField) {
        let row = makeOCRLatexDynRow(label, cardW: cardW, in: card, tip: tip)
        let tf = NSTextField(); tf.delegate = self
        let ctrlW = Self.recognitionInputWidth, ctrlX = cardW - 16 - ctrlW
        let box = GeekInputBox(frame: NSRect(x: ctrlX, y: 8, width: ctrlW, height: 28), field: tf, placeholder: placeholder, mono: mono)
        box.autoresizingMask = [.minXMargin]
        row.addSubview(box)
        return (row, tf)
    }

    @inline(never) func makeSecretDynRow(
        _ label: String, placeholder: String, consoleURL: String?, tip: String? = nil,
        cardW: CGFloat, in card: GeekCardView
    ) -> (GeekFlippedView, NSSecureTextField) {
        let insetX: CGFloat = 16, ctrlY: CGFloat = 8, ctrlH: CGFloat = 28
        let row = makeOCRLatexDynRow(label, cardW: cardW, in: card, tip: tip)
        let sf = NSSecureTextField(); sf.delegate = self
        let ctrlW = Self.recognitionInputWidth, ctrlX = cardW - insetX - ctrlW
        let hasGet = (consoleURL != nil)
        let boxW = hasGet ? (ctrlW - 132) : (ctrlW - 56)
        let box = GeekInputBox(frame: NSRect(x: ctrlX, y: ctrlY, width: boxW, height: ctrlH), field: sf, placeholder: placeholder, mono: true)
        box.autoresizingMask = [.minXMargin]
        row.addSubview(box)

        let pasteBtn = GeekButton(title: L("粘贴"), style: .subtle)
        pasteBtn.frame = NSRect(x: ctrlX + boxW + 6, y: ctrlY, width: 50, height: ctrlH)
        pasteBtn.autoresizingMask = [.minXMargin]
        pasteBtn.onClick = { [weak self] in
            if let s = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                sf.stringValue = s; self?.commitOCRAndLatexEdits(); self?.saveOCRAndLatexConfigs()
            }
        }
        row.addSubview(pasteBtn)

        if let urlStr = consoleURL {
            let getBtn = GeekButton(title: L("获取"), symbol: "arrow.up.right", style: .accent)
            getBtn.frame = NSRect(x: cardW - insetX - 70, y: ctrlY, width: 70, height: ctrlH)
            getBtn.autoresizingMask = [.minXMargin]
            getBtn.onClick = { if let u = URL(string: urlStr) { NSWorkspace.shared.open(u) } }
            row.addSubview(getBtn)
        }
        return (row, sf)
    }
}

// MARK: - OCR 与公式引擎动态表单刷新

/// 主设置窗第 3 标签「识字与翻译」：Card 2 LaTeX 公式识别、Card 3 截图翻译偏好、动态折叠布局与持久化同步
extension TranslationSettingsWindow {
    func buildLatexAndTranslateSections(
        in content: GeekFlippedView, cardX: CGFloat, cardW: CGFloat, headerX: CGFloat,
        ctrlX: CGFloat, ctrlW: CGFloat
    ) {
        let insetX: CGFloat = 16, rowH: CGFloat = 44, ctrlH: CGFloat = 28, ctrlY: CGFloat = 8

        // 2) LaTeX 公式识别（按所选引擎动态展开对应接口/凭据行）
        let lxHdr = NSTextField.msnipLabel(L("LaTeX 公式识别"), size: 12.0, weight: .semibold, color: GeekTheme.inkSecondary)
        GeekTheme.placeCentered(lxHdr, x: headerX, width: 180, centerY: 0)
        content.addSubview(lxHdr); ocrLatex.latexHeaderLabel = lxHdr

        let lxCard = GeekCardView(frame: NSRect(x: cardX, y: 0, width: cardW, height: rowH * 4))
        lxCard.autoresizingMask = [.width]
        content.addSubview(lxCard); ocrLatex.latexCard = lxCard

        addRowLabel(L("公式识别引擎"), y: 0, height: rowH, in: lxCard)
        let lxEngPill = GeekDropdownPill(symbol: "function", items: [])
        lxEngPill.frame = NSRect(x: ctrlX, y: ctrlY, width: ctrlW, height: ctrlH)
        lxEngPill.autoresizingMask = [.minXMargin]
        lxEngPill.onCustomClick = { [weak self] anchor in self?.presentLatexEngineMenu(anchoredTo: anchor) }
        ocrLatex.latexEnginePill = lxEngPill; lxCard.addSubview(lxEngPill)

        (ocrLatex.latexVisionModelRow, ocrLatex.latexVisionModelBox, ocrLatex.latexVisionModelField, ocrLatex.latexVisionPickBtn) = makeVisionModelDynRow(
            L("视觉模型名"), placeholder: L("选填，留空沿用接口默认模型"),
            tip: L("可单独指定视觉专用模型（如 gpt-4o-mini / gemini-2.5-flash / qwen-vl-plus），也可点右侧下拉直接选择"),
            target: .latex, cardW: cardW, ctrlX: ctrlX, ctrlW: ctrlW, in: lxCard
        )
        (ocrLatex.simpleTexRow, ocrLatex.simpleTexTokenField) = makeSecretDynRow(
            L("UAT 令牌"), placeholder: L("粘贴 SimpleTex UAT Token"), consoleURL: "https://simpletex.cn",
            tip: L("SimpleTex 专攻印刷体与手写数学公式，国内直连极快且每月自带免费额度"),
            cardW: cardW, in: lxCard
        )
        (ocrLatex.mathpixIDRow, ocrLatex.mathpixIDField) = makeTextDynRow(
            "App ID", placeholder: L("粘贴 Mathpix app_id"), cardW: cardW, in: lxCard
        )
        (ocrLatex.mathpixKeyRow, ocrLatex.mathpixKeyField) = makeSecretDynRow(
            "App Key", placeholder: L("粘贴 Mathpix app_key"), consoleURL: "https://console.mathpix.com",
            cardW: cardW, in: lxCard
        )

        let offRow = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: cardW, height: 38))
        offRow.autoresizingMask = [.width]
        let offDiv = GeekSurfaceView(frame: NSRect(x: insetX, y: 0, width: cardW - insetX * 2, height: 1), fill: GeekTheme.divider)
        offDiv.autoresizingMask = [.width]
        offRow.addSubview(offDiv)
        let offLbl = NSTextField.msnipLabel(L("完全离线运行（基于 Apple Vision + 数学符号转换），无需联网，适合基础行内公式"), size: 12.0, color: GeekTheme.inkSecondary, truncate: .byTruncatingTail)
        offLbl.toolTip = offLbl.stringValue
        GeekTheme.placeCentered(offLbl, x: insetX, width: cardW - insetX * 2, centerY: 19)
        offLbl.autoresizingMask = [.width]
        offRow.addSubview(offLbl); lxCard.addSubview(offRow); ocrLatex.offlineHintRow = offRow

        let wrapRow = makeOCRLatexDynRow(L("默认复制格式"), cardW: cardW, in: lxCard)
        let wrapSeg = GeekSegmentControl(items: LatexWrapFormat.allCases.map(\.shortTitle), selectedIndex: 2)
        wrapSeg.fontSize = 11.5
        wrapSeg.frame = NSRect(x: ctrlX, y: ctrlY, width: ctrlW, height: ctrlH)
        wrapSeg.autoresizingMask = [.minXMargin]
        wrapSeg.onSelect = { [weak self] idx in
            guard let self, LatexWrapFormat.allCases.indices.contains(idx) else { return }
            self.ocrLatex.latexConfig.preferredWrap = LatexWrapFormat.allCases[idx]; self.saveOCRAndLatexConfigs()
        }
        wrapRow.addSubview(wrapSeg); ocrLatex.latexWrapSegment = wrapSeg; ocrLatex.latexWrapRow = wrapRow

        (ocrLatex.latexTestRow, ocrLatex.latexTestBtn, ocrLatex.latexTestStatusLabel) = makeTestDynRow(
            title: L("测试公式"), cardW: cardW, in: lxCard
        ) { [weak self] in self?.onTestLatexClicked() }

        buildTranslateAndSelectionSections(
            in: content, cardX: cardX, cardW: cardW, headerX: headerX
        )
    }

    func refreshOCRAndLatexUI() {
        guard activeTab == .ocrAndLatex, ocrLatex.ocrEnginePill != nil else { return }
        let appCfg = appConfigProvider?() ?? AppConfig()
        reloadRecognitionConfigs()

        ocrLatex.currentPresentation = appCfg.ocrPresentation
        if let oIdx = OCRDefaultPresentation.allCases.firstIndex(of: appCfg.ocrPresentation) { ocrLatex.ocrModeSegment?.selectedIndex = oIdx }
        syncOCRAutoPolicyControls(with: appCfg.ocrAutoPolicy)
        ocrLatex.selectionBubbleSwitch?.isOn = appCfg.selectionBubbleEnabled
        if let pIdx = TextTranslateWindowPlacement.allCases.firstIndex(of: appCfg.textTranslatePlacement) {
            ocrLatex.textPlacementSegment?.selectedIndex = pIdx
        }
        ocrLatex.textAutoMergeSwitch?.isOn = draft.autoMergeLineBreaks
        ocrLatex.textDictSwitch?.isOn = appCfg.textTranslateShowDictionary
        refreshTextTranslateHotKeyBadge()

        ocrLatex.ocrVisionModelField?.stringValue = ocrLatex.ocrConfig.visionModelOverride
        ocrLatex.baiduKeyField?.stringValue = ocrLatex.ocrConfig.baiduAPIKey
        ocrLatex.baiduSecretField?.stringValue = ocrLatex.ocrConfig.baiduSecretKey
        ocrLatex.tencentIDField?.stringValue = ocrLatex.ocrConfig.tencentSecretID
        ocrLatex.tencentKeyField?.stringValue = ocrLatex.ocrConfig.tencentSecretKey
        ocrLatex.tencentRegionField?.stringValue = ocrLatex.ocrConfig.tencentRegion
        ocrLatex.youdaoIDField?.stringValue = ocrLatex.ocrConfig.youdaoAppKey
        ocrLatex.youdaoSecretField?.stringValue = ocrLatex.ocrConfig.youdaoAppSecret
        ocrLatex.customURLField?.stringValue = ocrLatex.ocrConfig.customEndpoint
        ocrLatex.customHeadersField?.stringValue = ocrLatex.ocrConfig.customHeadersJSON
        ocrLatex.customBodyField?.stringValue = ocrLatex.ocrConfig.customBodyTemplate
        ocrLatex.customPathField?.stringValue = ocrLatex.ocrConfig.customResponsePath

        ocrLatex.latexVisionModelField?.stringValue = ocrLatex.latexConfig.visionModelOverride
        ocrLatex.simpleTexTokenField?.stringValue = ocrLatex.latexConfig.simpleTexToken
        ocrLatex.mathpixIDField?.stringValue = ocrLatex.latexConfig.mathpixAppID
        ocrLatex.mathpixKeyField?.stringValue = ocrLatex.latexConfig.mathpixAppKey
        ocrLatex.latexWrapSegment?.selectedIndex = LatexWrapFormat.allCases.firstIndex(of: ocrLatex.latexConfig.preferredWrap) ?? 2

        refreshTopBarPopups()
        relayoutOCRLatexCards()
    }

    func relayoutOCRLatexCards() {
        guard let trCard = ocrLatex.transCard, let ocrCard = ocrLatex.ocrCard, let lxCard = ocrLatex.latexCard else { return }
        syncOCRLatexEnginePills()

        let viewW = ocrLatex.scrollView?.bounds.width ?? Self.defaultWindowSize.width
        let cardX = Self.adaptiveSidePad(for: viewW)
        let cardW = max(480, viewW - cardX * 2)
        let headerX = cardX + 16
        for card in [trCard, ocrCard, lxCard] {
            if abs(card.frame.minX - cardX) > 0.5 || abs(card.frame.width - cardW) > 0.5 {
                card.frame.origin.x = cardX
                card.frame.size.width = cardW
            }
        }

        // 1) 翻译（含划词与词典偏好，排第一）
        let trBottom = layoutTranslateSection(topY: 18)

        // 2) 文字识别 (OCR)（排第二，按引擎动态展开）
        let ocrHeaderY = trBottom + 20
        if let hdr = ocrLatex.ocrHeaderLabel { GeekTheme.placeCentered(hdr, x: headerX, width: 180, centerY: ocrHeaderY + 8.0) }
        ocrCard.frame.origin.y = ocrHeaderY + 24

        let isAuto = (ocrLatex.currentPresentation == .auto)
        let showAutoDetails = isAuto && ocrLatex.ocrAutoRulesExpanded
        let ok = ocrLatex.ocrConfig.engineKind
        let ocrRows: [(GeekFlippedView?, Bool)] = [
            (ocrLatex.ocrVisionModelRow, ok == .visionLLM),
            (ocrLatex.baiduKeyRow, ok == .baiduOCR), (ocrLatex.baiduSecretRow, ok == .baiduOCR),
            (ocrLatex.tencentIDRow, ok == .tencentOCR), (ocrLatex.tencentKeyRow, ok == .tencentOCR), (ocrLatex.tencentRegionRow, ok == .tencentOCR),
            (ocrLatex.youdaoIDRow, ok == .youdaoOCR), (ocrLatex.youdaoSecretRow, ok == .youdaoOCR),
            (ocrLatex.customURLRow, ok == .customHTTP), (ocrLatex.customHeadersRow, ok == .customHTTP),
            (ocrLatex.customBodyRow, ok == .customHTTP), (ocrLatex.customPathRow, ok == .customHTTP),
            (ocrLatex.ocrModeRow, true),
            (ocrLatex.ocrAutoRulesToggleRow, isAuto),
            (ocrLatex.ocrAutoLinesRow, showAutoDetails),
            (ocrLatex.ocrAutoCharsRow, showAutoDetails),
            (ocrLatex.ocrAutoTableRow, showAutoDetails),
            (ocrLatex.ocrAutoLargeRegionRow, showAutoDetails),
            (ocrLatex.ocrTestRow, ok != .appleVision)
        ]
        var ocrY: CGFloat = 44
        for (row, vis) in ocrRows {
            row?.isHidden = !vis
            if vis, let r = row { r.frame.origin.y = ocrY; ocrY += r.frame.height }
        }
        ocrCard.frame.size.height = ocrY

        // 3) LaTeX 公式识别（排最后，按引擎动态展开）
        let lxHeaderY = ocrCard.frame.maxY + 20
        if let hdr = ocrLatex.latexHeaderLabel { GeekTheme.placeCentered(hdr, x: headerX, width: 180, centerY: lxHeaderY + 8.0) }
        lxCard.frame.origin.y = lxHeaderY + 24

        let lk = ocrLatex.latexConfig.engineKind
        let latexRows: [(GeekFlippedView?, Bool)] = [
            (ocrLatex.latexVisionModelRow, lk == .autoVisionLLM),
            (ocrLatex.simpleTexRow, lk == .simpleTex), (ocrLatex.mathpixIDRow, lk == .mathpix),
            (ocrLatex.mathpixKeyRow, lk == .mathpix), (ocrLatex.offlineHintRow, lk == .offlineBasic),
            (ocrLatex.latexWrapRow, true), (ocrLatex.latexTestRow, lk != .offlineBasic)
        ]
        var cy: CGFloat = 44
        for (row, vis) in latexRows {
            row?.isHidden = !vis
            if vis, let r = row { r.frame.origin.y = cy; cy += r.frame.height }
        }
        lxCard.frame.size.height = cy

        if let content = ocrLatex.contentView {
            content.frame.size.height = max(ocrLatex.scrollView?.bounds.height ?? 500, lxCard.frame.maxY + 24)
        }
    }

    func commitOCRAndLatexEdits() {
        guard ocrLatex.ocrEnginePill != nil else { return }
        func apply(_ field: NSTextField?, to value: inout String) {
            guard let text = field?.stringValue, text != value else { return }
            value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        apply(ocrLatex.ocrVisionModelField, to: &ocrLatex.ocrConfig.visionModelOverride)
        apply(ocrLatex.baiduKeyField, to: &ocrLatex.ocrConfig.baiduAPIKey)
        apply(ocrLatex.baiduSecretField, to: &ocrLatex.ocrConfig.baiduSecretKey)
        apply(ocrLatex.tencentIDField, to: &ocrLatex.ocrConfig.tencentSecretID)
        apply(ocrLatex.tencentKeyField, to: &ocrLatex.ocrConfig.tencentSecretKey)
        apply(ocrLatex.tencentRegionField, to: &ocrLatex.ocrConfig.tencentRegion)
        apply(ocrLatex.youdaoIDField, to: &ocrLatex.ocrConfig.youdaoAppKey)
        apply(ocrLatex.youdaoSecretField, to: &ocrLatex.ocrConfig.youdaoAppSecret)
        apply(ocrLatex.customURLField, to: &ocrLatex.ocrConfig.customEndpoint)
        apply(ocrLatex.customHeadersField, to: &ocrLatex.ocrConfig.customHeadersJSON)
        apply(ocrLatex.customBodyField, to: &ocrLatex.ocrConfig.customBodyTemplate)
        apply(ocrLatex.customPathField, to: &ocrLatex.ocrConfig.customResponsePath)
        apply(ocrLatex.latexVisionModelField, to: &ocrLatex.latexConfig.visionModelOverride)
        apply(ocrLatex.simpleTexTokenField, to: &ocrLatex.latexConfig.simpleTexToken)
        apply(ocrLatex.mathpixIDField, to: &ocrLatex.latexConfig.mathpixAppID)
        apply(ocrLatex.mathpixKeyField, to: &ocrLatex.latexConfig.mathpixAppKey)
    }

    func reloadRecognitionConfigs() {
        // 用户在其他窗口也可以修改偏好。只刷新已保存的域，保留上次写入失败的草稿。
        if !ocrLatex.hasLoadedConfigs || ocrLatex.ocrConfig == ocrLatex.savedOCR {
            ocrLatex.ocrConfig = persistence.loadOCR()
            ocrLatex.savedOCR = ocrLatex.ocrConfig
        }
        if !ocrLatex.hasLoadedConfigs || ocrLatex.latexConfig == ocrLatex.savedLatex {
            ocrLatex.latexConfig = persistence.loadLatex()
            ocrLatex.savedLatex = ocrLatex.latexConfig
        }
        ocrLatex.hasLoadedConfigs = true
    }

    func saveOCRAndLatexConfigs(notifyForTranslation: Bool = false) {
        guard ocrLatex.hasLoadedConfigs else { return }
        let useKC = draft.preferKeychainStorage
        var changed = notifyForTranslation
        if ocrLatex.ocrConfig != ocrLatex.savedOCR, persistence.saveOCR(ocrLatex.ocrConfig, useKC, ocrLatex.savedOCR) {
            ocrLatex.savedOCR = ocrLatex.ocrConfig
            changed = true
        }
        if ocrLatex.latexConfig != ocrLatex.savedLatex, persistence.saveLatex(ocrLatex.latexConfig, useKC, ocrLatex.savedLatex) {
            ocrLatex.savedLatex = ocrLatex.latexConfig
            changed = true
        }
        refreshSaveStatus()
        if changed { persistence.notify() }
    }

    func onTestOCRClicked() { runRecognitionTest(isOCR: true) }
    func onTestLatexClicked() { runRecognitionTest(isOCR: false) }

    @inline(never)
    private func runRecognitionTest(isOCR: Bool) {
        commitOCRAndLatexEdits(); saveOCRAndLatexConfigs()
        let activeID = draft.activeProfileID
        let profiles = draft.profiles.filter { $0.isEnabled && $0.kind.isLLMProtocol }
        let btn = isOCR ? ocrLatex.ocrTestBtn : ocrLatex.latexTestBtn
        let status = isOCR ? ocrLatex.ocrTestStatusLabel : ocrLatex.latexTestStatusLabel
        let ocrCfg = ocrLatex.ocrConfig, latexCfg = ocrLatex.latexConfig
        let name = isOCR ? ocrCfg.engineKind.shortName : latexCfg.engineKind.shortName
        btn?.isEnabled = false
        status?.setTextWithTooltip(L("正在探测「%@」…", name), color: GeekTheme.inkSecondary)
        (isOCR ? ocrLatex.ocrTestTask : ocrLatex.latexTestTask)?.cancel()
        let task = Task { @MainActor [weak btn, weak status] in
            let res = isOCR
                ? await OCRLatexTestService.testOCR(config: ocrCfg, activeProfileID: activeID, profiles: profiles)
                : await OCRLatexTestService.testLatex(config: latexCfg, activeProfileID: activeID, profiles: profiles)
            guard !Task.isCancelled else { return }
            btn?.isEnabled = true
            status?.setTextWithTooltip(res.message, color: res.ok ? GeekTheme.emerald : GeekTheme.amber)
        }
        if isOCR { ocrLatex.ocrTestTask = task } else { ocrLatex.latexTestTask = task }
    }
}
