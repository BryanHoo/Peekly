import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 精确锁定于 58pt 顶栏中轴线的原生风交通灯按钮（红关闭 / 黄最小化 / 绿缩放）
final class GeekWindowCloseButton: NSView {
    enum Kind {
        case close
        case minimize
        case zoom
    }

    let kind: Kind
    private var hovered = false { didSet { if oldValue != hovered { syncTrafficLightGroupHover() } } }
    private var groupHovered = false { didSet { if oldValue != groupHovered { needsDisplay = true } } }
    nonisolated(unsafe) private var keyObservers: [NSObjectProtocol] = []
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    init(frame: NSRect, kind: Kind = .close) {
        self.kind = kind
        super.init(frame: frame)
    }

    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach { NotificationCenter.default.removeObserver($0) }
        keyObservers.removeAll()
        guard let win = window else { return }
        let nc = NotificationCenter.default
        keyObservers = [
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: win, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.needsDisplay = true }
            },
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: win, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.needsDisplay = true }
            }
        ]
    }

    deinit { keyObservers.forEach { NotificationCenter.default.removeObserver($0) } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea()
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { performWindowAction() }

    private func syncTrafficLightGroupHover() {
        needsDisplay = true
        guard let peers = superview?.subviews.compactMap({ $0 as? GeekWindowCloseButton }) else { return }
        let anyHover = peers.contains(where: \.hovered)
        for peer in peers { peer.groupHovered = anyHover }
    }

    func performWindowAction() {
        switch kind {
        case .close:    window?.close()
        case .minimize: window?.miniaturize(nil)
        case .zoom:     window?.zoom(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let d: CGFloat = 12.0
        let circle = CGRect(x: GeekTheme.snap(bounds.midX - d * 0.5), y: GeekTheme.snap(bounds.midY - d * 0.5), width: d, height: d)
        let showGlyph = hovered || groupHovered
        let active = (window?.isKeyWindow ?? true) || showGlyph
        let (activeFill, activeStroke, glyphColor): (NSColor, NSColor, NSColor) = {
            switch kind {
            case .close:
                return (
                    MSnipUITheme.rgba(0xFF5F57FF),
                    MSnipUITheme.rgba(0xE0443EA6),
                    MSnipUITheme.rgba(0x470A0AE0)
                )
            case .minimize:
                return (
                    MSnipUITheme.rgba(0xFEBC2EFF),
                    MSnipUITheme.rgba(0xDA9916A6),
                    MSnipUITheme.rgba(0x613D05E0)
                )
            case .zoom:
                return (
                    MSnipUITheme.rgba(0x28C840FF),
                    MSnipUITheme.rgba(0x15A42AA6),
                    MSnipUITheme.rgba(0x084712E0)
                )
            }
        }()

        ctx.saveGState()
        ctx.setFillColor((active ? activeFill : GeekTheme.inactiveDot).cgColor)
        ctx.fillEllipse(in: circle)
        if active {
            ctx.setStrokeColor(activeStroke.cgColor)
            ctx.setLineWidth(0.5)
            ctx.strokeEllipse(in: circle.insetBy(dx: 0.25, dy: 0.25))
        }
        if showGlyph {
            ctx.setStrokeColor(glyphColor.cgColor)
            ctx.setLineCap(.round)
            let cx = circle.midX, cy = circle.midY
            switch kind {
            case .close:
                let r: CGFloat = 2.6
                ctx.setLineWidth(1.35)
                ctx.move(to: CGPoint(x: cx - r, y: cy - r)); ctx.addLine(to: CGPoint(x: cx + r, y: cy + r))
                ctx.move(to: CGPoint(x: cx + r, y: cy - r)); ctx.addLine(to: CGPoint(x: cx - r, y: cy + r))
                ctx.strokePath()
            case .minimize:
                let r: CGFloat = 3.0
                ctx.setLineWidth(1.4)
                ctx.move(to: CGPoint(x: cx - r, y: cy)); ctx.addLine(to: CGPoint(x: cx + r, y: cy))
                ctx.strokePath()
            case .zoom:
                let r: CGFloat = 2.4
                ctx.setFillColor(glyphColor.cgColor)
                // 经典对角双向扩展小三角（右上 + 左下）
                ctx.move(to: CGPoint(x: cx - r + 0.6, y: cy - r))
                ctx.addLine(to: CGPoint(x: cx + r, y: cy - r))
                ctx.addLine(to: CGPoint(x: cx + r, y: cy + r - 0.6))
                ctx.closePath(); ctx.fillPath()
                ctx.move(to: CGPoint(x: cx + r - 0.6, y: cy + r))
                ctx.addLine(to: CGPoint(x: cx - r, y: cy + r))
                ctx.addLine(to: CGPoint(x: cx - r, y: cy - r + 0.6))
                ctx.closePath(); ctx.fillPath()
            }
        }
        ctx.restoreGState()
    }
}

/// 设置窗口的尺寸记忆与全页响应式缩放排版扩展
extension TranslationSettingsWindow {
    static let defaultWindowSize = NSSize(width: 840, height: 620)
    static let minWindowSize = NSSize(width: 620, height: 460)
    static let tabSymbols = ["slider.horizontal.3", "command", "text.viewfinder", "cpu"]
    static let savedSizeDefaultsKey = "Peekly.SettingsWindow.size"
    static let pinnedDefaultsKey = "Peekly.SettingsWindow.pinned"

    /// 宽窗保持 28pt 留白，缩窄至 620pt 时平滑收紧到 16pt，为内容腾出 24pt 呼吸空间
    static func adaptiveSidePad(for width: CGFloat) -> CGFloat {
        let t = min(1.0, max(0.0, (width - 620) / 140))
        return round(16 + 12 * t)
    }

    func resolvedInitialWindowSize(on screen: NSScreen?) -> NSSize {
        let base: NSSize = {
            if let raw = UserDefaults.standard.string(forKey: Self.savedSizeDefaultsKey) {
                let parsed = NSSizeFromString(raw)
                if parsed.width >= Self.minWindowSize.width, parsed.height >= Self.minWindowSize.height {
                    return parsed
                }
            }
            return Self.defaultWindowSize
        }()
        guard let vf = screen?.visibleFrame else { return base }
        let maxW = max(Self.minWindowSize.width, floor(vf.width - 32))
        let maxH = max(Self.minWindowSize.height, floor(vf.height - 32))
        return NSSize(
            width: round(min(max(Self.minWindowSize.width, base.width), maxW)),
            height: round(min(max(Self.minWindowSize.height, base.height), maxH))
        )
    }

    func saveCurrentWindowSize() {
        guard let size = window?.contentView?.bounds.size,
              size.width >= Self.minWindowSize.width,
              size.height >= Self.minWindowSize.height else { return }
        persistence.saveWindowSize(size)
    }

    static func pageFrame(for size: NSSize) -> NSRect {
        NSRect(x: 0, y: 58, width: size.width, height: size.height - 100)
    }

    func layoutSettingsWindow() {
        guard let root = window?.contentView else { return }
        let W = max(Self.minWindowSize.width, root.bounds.width)
        let H = max(Self.minWindowSize.height, root.bounds.height)

        topBarView?.frame = NSRect(x: 0, y: 0, width: W, height: 58)
        layoutTopBar(width: W)

        let bodyFrame = Self.pageFrame(for: NSSize(width: W, height: H))
        for page in loadedPages.values {
            if page.frame != bodyFrame { page.frame = bodyFrame }
        }
        footerBarView?.frame = NSRect(x: 0, y: H - 42, width: W, height: 42)
        layoutFooterBar(width: W)

        layoutGeneralPage(width: W)
        layoutTranslationPage()
        relayoutOCRLatexCards()
        syncShortcutsResizeMetrics()
    }

    func syncTopBarThemeButtonTitle(for width: CGFloat) {
        guard let themeBtn = modeControls.themeToggleBtn else { return }
        let dark = GeekTheme.isDark
        let label = dark ? L("明亮") : L("暗黑")
        let compactTheme = width < 780
        themeBtn.title = compactTheme ? "" : label
        themeBtn.setAccessibilityLabel(label)
    }

    func layoutTopBar(width W: CGFloat) {
        guard let pinBtn = topPinBtn,
              let githubBtn = topGithubBtn,
              let themeBtn = modeControls.themeToggleBtn,
              let tabSeg = tabSegment,
              let brand = brandTitleView else { return }

        let sidePad = Self.adaptiveSidePad(for: W)
        let compactTheme = W < 780
        let tightRight = W < 700
        let btnSize: CGFloat = tightRight ? 28 : 30
        let btnY: CGFloat = round((58 - btnSize) * 0.5)
        let btnGap: CGFloat = tightRight ? 6 : 8
        syncTopBarThemeButtonTitle(for: W)

        pinBtn.frame = NSRect(x: W - sidePad - btnSize, y: btnY, width: btnSize, height: btnSize)
        githubBtn.frame = NSRect(x: pinBtn.frame.minX - btnGap - btnSize, y: btnY, width: btnSize, height: btnSize)
        let themeW: CGFloat = compactTheme ? btnSize : 76
        themeBtn.frame = NSRect(x: githubBtn.frame.minX - btnGap - themeW, y: btnY, width: themeW, height: btnSize)

        brand.isCompactMode = W < 720
        let brandW = ceil(brand.brandContentMaxX) + 8
        brand.frame = NSRect(x: 76, y: 0, width: max(54, brandW), height: 58)

        let sideGap: CGFloat = tightRight ? 10 : 14
        let minLeft = ceil(brand.frame.minX + brand.brandContentMaxX) + sideGap
        let maxRight = themeBtn.frame.minX - sideGap
        let avail = max(200, maxRight - minLeft)
        tabSeg.symbols = Self.tabSymbols
        if tabSeg.proportionalFittingWidth > avail {
            tabSeg.symbols = nil
        }
        let fitW = tabSeg.fittingWidth
        let idealTabW: CGFloat = (fitW <= avail && fitW <= 432)
            ? min(432, max(fitW + 4, 396))
            : min(432, max(396, ceil(tabSeg.proportionalFittingWidth) + 28))
        let tabW = min(idealTabW, avail)
        let centeredX = round((W - tabW) * 0.5)
        let tabX: CGFloat = (maxRight - tabW >= minLeft)
            ? min(max(minLeft, centeredX), maxRight - tabW)
            : minLeft
        tabSeg.frame = NSRect(x: tabX, y: 12, width: tabW, height: 34)
    }

    func layoutFooterBar(width W: CGFloat) {
        let sidePad = Self.adaptiveSidePad(for: W)
        if let dirBtn = footerDirBtn {
            dirBtn.frame.origin.x = max(12, sidePad - 8)
        }
        if let tip = footerTipLabel {
            let tipW = max(176, ceil(tip.intrinsicContentSize.width) + 2)
            GeekTheme.placeCentered(tip, x: W - sidePad - tipW, width: tipW, centerY: 21.0)
        }
    }

    func layoutGeneralPage(width W: CGFloat) {
        guard let scroll = loadedPages[.general]?.subviews.first as? NSScrollView,
              let content = scroll.documentView else { return }
        let sidePad = Self.adaptiveSidePad(for: W)
        let cardW = max(480, W - sidePad * 2)
        for sub in content.subviews {
            if let card = sub as? GeekCardView {
                if abs(card.frame.minX - sidePad) > 0.5 || abs(card.frame.width - cardW) > 0.5 {
                    card.frame.origin.x = sidePad
                    card.frame.size.width = cardW
                }
            } else if let btn = sub as? GeekButton {
                btn.frame.origin.x = sidePad + cardW - 16 - btn.frame.width
            } else if let hdr = sub as? NSTextField {
                hdr.frame.origin.x = sidePad + 16
            }
        }
    }

    func layoutTranslationPage() {
        guard let page = loadedPages[.translation],
              let listCard = translationListCard,
              let detailCard = detailContainer else { return }
        let pageW = page.bounds.width
        let pageH = page.bounds.height
        let sidePad = Self.adaptiveSidePad(for: pageW)
        let cardW = pageW - sidePad * 2
        let gap: CGFloat = pageW < 700 ? 8 : 14

        // 宽窗保持 256pt 左侧栏；缩窄时平滑过渡到 154pt（隐藏列表状态徽标、删除缩为图标），优先保障右栏表单空间
        let usable = cardW - gap
        let listW: CGFloat
        if usable >= 770 {
            listW = 256
        } else if usable >= 690 {
            listW = round(196 + 60 * ((usable - 690) / 80))
        } else {
            listW = round(154 + 42 * max(0, (usable - 580) / 110))
        }

        let listH = max(180, pageH - 74)
        listCard.frame = NSRect(x: sidePad, y: 16, width: listW, height: listH)
        tableView?.sizeLastColumnToFit()
        tableView?.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? NSView)?.needsDisplay = true
        }

        let compactList = listW < 186
        let btnY = listCard.frame.maxY + 10
        if compactList {
            removeBtn?.title = ""
            removeBtn?.symbolName = "trash"
            removeBtn?.toolTip = L("删除")
            removeBtn?.setAccessibilityLabel(L("删除"))
            removeBtn?.frame = NSRect(x: sidePad + listW - 32, y: btnY, width: 32, height: 32)
            addBtn?.frame = NSRect(x: sidePad, y: btnY, width: max(80, listW - 38), height: 32)
        } else {
            removeBtn?.title = L("删除")
            removeBtn?.symbolName = nil
            removeBtn?.toolTip = nil
            let remW = removeBtn?.widthFitting(atLeast: 66) ?? 70
            removeBtn?.frame = NSRect(x: sidePad + listW - remW, y: btnY, width: remW, height: 32)
            addBtn?.frame = NSRect(x: sidePad, y: btnY, width: max(90, listW - remW - 8), height: 32)
        }

        let detailX = sidePad + listW + gap
        let detailW = max(360, cardW - listW - gap)
        detailCard.frame = NSRect(x: detailX, y: 16, width: detailW, height: max(220, pageH - 32))
        syncTranslationDetailDynamicWidths()
    }

    func syncTranslationDetailDynamicWidths() {
        guard let scroll = formScrollView, let content = formContentView else { return }
        let contentW = scroll.contentSize.width
        let minH = scroll.contentSize.height
        if content.frame.height < minH || abs(content.frame.width - contentW) > 0.5 {
            content.frame = NSRect(x: 0, y: 0, width: contentW, height: max(minH, content.frame.height))
        }

        let compact = contentW < 470
        let capX: CGFloat = compact ? 6 : 12
        let capW: CGFloat = compact ? 68 : 72
        let ctrlX: CGFloat = compact ? 81 : 96
        let rightPad: CGFloat = compact ? 11 : 18
        let fullW = max(180, contentW - ctrlX - rightPad)

        // 详情卡顶栏与底栏随窄窗边距收齐
        if let defBtn = setDefaultBtn {
            let btnW = defBtn.widthFitting(atLeast: 92)
            defBtn.frame = NSRect(x: contentW - rightPad - btnW, y: 15, width: btnW, height: 30)
            let hdrW = max(80, (defBtn.isHidden ? contentW - rightPad : defBtn.frame.minX - 10) - rightPad)
            detailHeaderTitle?.frame.origin.x = rightPad
            detailHeaderTitle?.frame.size.width = hdrW
            detailHeaderSubtitle?.frame.origin.x = rightPad
            detailHeaderSubtitle?.frame.size.width = hdrW
        }
        if let tBtn = testBtn, let tStatus = testStatusLabel {
            let tW = tBtn.widthFitting(atLeast: 112)
            tBtn.frame = NSRect(x: rightPad, y: tBtn.frame.minY, width: tW, height: 30)
            tStatus.frame.origin.x = tBtn.frame.maxX + 10
            tStatus.frame.size.width = max(60, contentW - tStatus.frame.minX - rightPad)
        }

        // 统一收齐所有行的左侧标签与单输入框行
        let allRows = [llmProtocolRow, presetRowView, appIdRow, apiKeyRow, endpointRow, modelRow, nameRow, kindRow, extra1Row, extra2Row].compactMap { $0 }
        for row in allRows {
            if abs(row.frame.width - contentW) > 0.5 { row.frame.size.width = contentW }
            for sub in row.subviews {
                if let lbl = sub as? NSTextField, !lbl.isEditable {
                    lbl.frame.origin.x = capX
                    lbl.frame.size.width = capW
                }
            }
        }
        for row in [appIdRow, endpointRow, nameRow, extra1Row, extra2Row].compactMap({ $0 }) {
            for sub in row.subviews {
                if let box = sub as? GeekInputBox {
                    box.frame = NSRect(x: ctrlX, y: 4, width: fullW, height: 30)
                }
            }
        }
        llmProtocolPill?.frame = NSRect(x: ctrlX, y: 4, width: fullW, height: 30)
        kindPill?.frame = NSRect(x: ctrlX, y: 4, width: fullW, height: 30)

        if let gc = guideCard {
            gc.frame.origin.x = rightPad
            gc.frame.size.width = max(180, contentW - rightPad * 2)
            let getW = getKeyBtn?.widthFitting(atLeast: 88) ?? 88
            getKeyBtn?.frame = NSRect(x: gc.bounds.width - 8 - getW, y: 7, width: getW, height: 28)
            let hasLink = !(getKeyBtn?.isHidden ?? true)
            guideLabel?.frame.size.width = hasLink
                ? max(80, (getKeyBtn?.frame.minX ?? gc.bounds.width) - 22)
                : max(80, gc.bounds.width - 28)
        }
        if let nc = nativeCardBox {
            nc.frame.origin.x = rightPad
            nc.frame.size.width = max(180, contentW - rightPad * 2)
            nativeInfoLabel?.frame.size.width = max(120, nc.bounds.width - 32)
        }
        let gap: CGFloat = compact ? 4 : 6
        let hasPresetAction = !(presetRowView?.isHidden ?? true) && !(presetGetKeyBtn?.isHidden ?? true)
        let hasModelActions = !(modelRow?.isHidden ?? true) && !(fetchModelsBtn?.isHidden ?? true)

        if let pasteBtn = pasteKeyBtn {
            if compact {
                pasteBtn.title = ""
                pasteBtn.symbolName = "doc.on.clipboard"
                pasteBtn.setAccessibilityLabel(L("粘贴"))
            } else {
                pasteBtn.title = L("粘贴")
                pasteBtn.symbolName = nil
            }
        }
        if let fetchBtn = fetchModelsBtn {
            fetchBtn.title = compact ? "" : L("拉取")
            fetchBtn.symbolName = "arrow.clockwise"
            if compact { fetchBtn.setAccessibilityLabel(L("拉取")) }
        }

        let iconBtnW: CGFloat = compact ? 28 : 32
        let getBaseW = presetGetKeyBtn?.widthFitting(atLeast: 88) ?? 88
        let pasteBaseW: CGFloat = compact ? 28 : (pasteKeyBtn?.widthFitting(atLeast: 50) ?? 50)
        let fetchBaseW: CGFloat = compact ? 28 : (fetchModelsBtn?.widthFitting(atLeast: 68) ?? 68)
        let sharedAccessoryW: CGFloat? = compact ? nil : max(
            hasPresetAction ? getBaseW : 0,
            pasteBaseW + gap + iconBtnW,
            hasModelActions ? (iconBtnW + gap + fetchBaseW) : 0
        )

        if let pill = llmPresetPill {
            let hasLLMLink = !(presetGetKeyBtn?.isHidden ?? true)
            let getW = sharedAccessoryW ?? getBaseW
            presetGetKeyBtn?.frame = NSRect(x: contentW - rightPad - getW, y: 4, width: getW, height: 30)
            pill.frame = NSRect(x: ctrlX, y: 4, width: hasLLMLink ? max(80, fullW - getW - gap) : fullW, height: 30)
        }
        if let secBox = apiKeySecureBox, let plainBox = apiKeyPlainBox,
           let pasteBtn = pasteKeyBtn, let eyeBtn = eyeToggleBtn {
            let accW = sharedAccessoryW ?? (pasteBaseW + gap + iconBtnW)
            let pasteW = compact ? 28 : max(pasteBaseW, accW - gap - iconBtnW)
            let keyW = max(120, fullW - pasteW - iconBtnW - gap * 2)
            secBox.frame = NSRect(x: ctrlX, y: 4, width: keyW, height: 30)
            plainBox.frame = NSRect(x: ctrlX, y: 4, width: keyW, height: 30)
            pasteBtn.frame = NSRect(x: ctrlX + keyW + gap, y: 4, width: pasteW, height: 30)
            eyeBtn.frame = NSRect(x: pasteBtn.frame.maxX + gap, y: 4, width: iconBtnW, height: 30)
        }
        if let mBox = modelInputBox, let pickBtn = pickCachedModelBtn, let fetchBtn = fetchModelsBtn {
            let showActions = !fetchBtn.isHidden
            let accW = sharedAccessoryW ?? (iconBtnW + gap + fetchBaseW)
            let fetchW = compact ? 28 : max(fetchBaseW, accW - gap - iconBtnW)
            let nextW = showActions ? max(120, fullW - iconBtnW - fetchW - gap * 2) : fullW
            mBox.frame = NSRect(x: ctrlX, y: 4, width: nextW, height: 30)
            pickBtn.frame = NSRect(x: mBox.frame.maxX + gap, y: 4, width: iconBtnW, height: 30)
            fetchBtn.frame = NSRect(x: pickBtn.frame.maxX + gap, y: 4, width: fetchW, height: 30)
        }
        if let advBtn = advancedToggleBtn {
            let advX: CGFloat = compact ? 76 : 88
            advBtn.frame.origin.x = advX
            advBtn.frame.size.width = max(120, contentW - advX - rightPad)
        }
    }

    func syncShortcutsResizeMetrics() {
        guard let page = loadedPages[.shortcuts] else { return }
        let pageW = page.bounds.width
        let sidePad = Self.adaptiveSidePad(for: pageW)
        let cardW = max(480, pageW - sidePad * 2)

        // 1) 顶栏卡片自适应：左右内边距 16pt 与下方开关/键帽对齐；窄窗压缩模式分段并按需隐去「快捷预设」前导词
        if let topStrip = shortcutAudit.topStrip {
            let stripPad: CGFloat = 16
            topStrip.frame = NSRect(x: sidePad, y: 16, width: cardW, height: 48)
            let resetW = resetShortcutsBtn.widthFitting(atLeast: 76)
            resetShortcutsBtn.frame = NSRect(x: cardW - stripPad - resetW, y: 8, width: resetW, height: 32)

            let segMin = max(214, shortcutModeSegment.proportionalFittingWidth + 10)
            let segW: CGFloat = cardW >= 680 ? 268 : min(268, segMin)
            shortcutModeSegment.frame = NSRect(x: stripPad, y: 8, width: segW, height: 32)

            let isGlobal = (shortcutSubMode == 0)
            presetPill.isHidden = !isGlobal
            if isGlobal {
                let avail = max(140, resetShortcutsBtn.frame.minX - 8 - (shortcutModeSegment.frame.maxX + 10))
                let lblW = (presetLabel.map { ceil($0.intrinsicContentSize.width) + 4 }) ?? 56
                let showLbl = avail >= lblW + 8 + 196
                presetLabel?.isHidden = !showLbl
                let pillMax = showLbl ? (avail - lblW - 8) : avail
                let pillW = min(236, max(150, pillMax))
                presetPill.frame = NSRect(x: resetShortcutsBtn.frame.minX - 8 - pillW, y: 9, width: pillW, height: 30)
                if showLbl, let lbl = presetLabel {
                    GeekTheme.placeCentered(lbl, x: presetPill.frame.minX - 8 - lblW, width: lblW, centerY: 24.0)
                }
            } else {
                presetLabel?.isHidden = true
            }
        }

        // 2) 全局热键子页：顶部总开关与优先接管卡片 → 录入提示/冲突体检行 → 分组快捷键列表卡，整区自然滚动
        if let box = globalShortcutsBox,
           let scroll = shortcutAudit.globalScrollView,
           let content = shortcutAudit.globalScrollContent {
            scroll.frame = box.bounds
            let contentW = scroll.contentSize.width
            let advBottom = layoutHotKeyAdvancedCard(cardX: sidePad, cardW: cardW, topY: 2)
            let hintY = advBottom + 14
            if let btn = shortcutAudit.auditButton {
                let btnW = max(96, btn.fittingWidth + 8)
                btn.frame = NSRect(x: sidePad + cardW - btnW, y: hintY, width: btnW, height: 26)
                if let hint = hotKeyHintLabel {
                    let hintX = sidePad + 16
                    GeekTheme.placeCentered(hint, x: hintX, width: max(100, btn.frame.minX - 8 - hintX), centerY: hintY + 13.0)
                }
            }
            let listH = shortcutAudit.globalListCard?.frame.height ?? 584
            let listTop = hintY + 30
            if let listCard = shortcutAudit.globalListCard {
                listCard.frame = NSRect(x: sidePad, y: listTop, width: cardW, height: listH)
            }
            content.frame = NSRect(x: 0, y: 0, width: contentW, height: listTop + listH + 20)
        }

        // 3) 截图内单键子页：提示条与列表卡片对齐 sidePad
        if let box = canvasShortcutsBox {
            if let hint = canvasKeyHintLabel {
                hint.frame.origin.x = sidePad + 16
                hint.frame.size.width = max(160, cardW - 32)
            }
            if let listCard = shortcutAudit.canvasListCard {
                listCard.frame = NSRect(x: sidePad, y: 32, width: cardW, height: max(140, box.bounds.height - 48))
            }
        }
    }

    // MARK: - 置顶固定与点击外部自动关闭

    func togglePin() {
        isPinned.toggle()
        UserDefaults.standard.set(isPinned, forKey: Self.pinnedDefaultsKey)
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        syncPinButtonAndWindowLevel()
    }

    func syncPinButtonAndWindowLevel() {
        if let btn = topPinBtn {
            btn.symbolName = isPinned ? "pin.fill" : "pin"
            btn.style = isPinned ? .accent : .subtle
            btn.toolTip = isPinned
                ? L("当前已固定置顶（点击取消固定，失焦后自动收起）")
                : L("固定在屏幕上（当前失焦自动收起，点击钉住保持显示）")
            btn.setAccessibilityLabel(isPinned ? L("取消置顶") : L("置顶窗口"))
            btn.needsDisplay = true
        }
        if let win = window {
            win.hidesOnDeactivate = false
            if isPinned {
                win.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
                win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            } else {
                win.level = .normal
                win.collectionBehavior = [.moveToActiveSpace]
            }
        }
    }

    var hasOpenPopover: Bool {
        MSnipOptionPopover.shared.isShown
            || LanguagePickerPopover.shared.isShown
            || HotKeyConflictPopover.shared.isShown
            || ProviderAddAndPresetPopover.shared.isShown
    }

    func beginShowingAutoCloseGrace(duration: TimeInterval = 0.18) {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        isSuppressingAutoClose = true
        autoCloseGraceToken &+= 1
        let token = autoCloseGraceToken
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.autoCloseGraceToken == token else { return }
            self.isSuppressingAutoClose = false
        }
    }

    func withAutoCloseSuppressed<T>(_ body: () -> T) -> T {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        autoCloseGraceToken &+= 1
        isSuppressingAutoClose = true
        let result = body()
        if let win = window, win.isVisible, !win.isMiniaturized {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
        }
        beginShowingAutoCloseGrace(duration: 0.18)
        return result
    }

    func withAutoCloseSuppressed<T>(_ body: () async -> T) async -> T {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        autoCloseGraceToken &+= 1
        isSuppressingAutoClose = true
        let result = await body()
        if let win = window, win.isVisible, !win.isMiniaturized {
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
        }
        beginShowingAutoCloseGrace(duration: 0.18)
        return result
    }

    func installOutsideClickDismissMonitors() {
        if activationObserver == nil {
            activationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.scheduleAutoCloseIfInactive() }
            }
        }
        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, !self.isPinned, let win = self.window, win.isVisible, !win.isMiniaturized,
                          !self.isSuppressingAutoClose, win.attachedSheet == nil, NSApp.modalWindow == nil,
                          !win.frame.contains(NSEvent.mouseLocation) else { return }
                    if self.hasOpenPopover {
                        self.scheduleAutoCloseIfInactive(delay: 0.06)
                    } else {
                        win.close()
                    }
                }
            }
        }
        if localOutsideClickMonitor == nil {
            localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, !self.isPinned, let win = self.window, win.isVisible, !win.isMiniaturized,
                      !self.isSuppressingAutoClose, win.attachedSheet == nil, NSApp.modalWindow == nil,
                      !self.hasOpenPopover,
                      let targetWin = event.window,
                      targetWin !== win,
                      targetWin.parent !== win,
                      targetWin.sheetParent !== win,
                      targetWin.level.rawValue < NSWindow.Level.popUpMenu.rawValue else {
                    return event
                }
                win.close()
                return event
            }
        }
    }

    func removeOutsideClickDismissMonitors() {
        pendingAutoCloseWork?.cancel(); pendingAutoCloseWork = nil
        if let obs = activationObserver { NotificationCenter.default.removeObserver(obs); activationObserver = nil }
        if let mon = outsideClickMonitor { NSEvent.removeMonitor(mon); outsideClickMonitor = nil }
        if let mon = localOutsideClickMonitor { NSEvent.removeMonitor(mon); localOutsideClickMonitor = nil }
    }

    func scheduleAutoCloseIfInactive(delay: TimeInterval = 0.08) {
        guard !isPinned, !isSuppressingAutoClose,
              let win = window, win.isVisible, !win.isMiniaturized else { return }
        pendingAutoCloseWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPinned, !self.isSuppressingAutoClose,
                      let win = self.window, win.isVisible, !win.isMiniaturized, !win.isKeyWindow,
                      win.attachedSheet == nil,
                      NSApp.modalWindow == nil,
                      !self.hasOpenPopover,
                      NSApp.keyWindow == nil else { return }
                win.close()
            }
        }
        pendingAutoCloseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}
