import AppKit
import Foundation
import MSnipCore

/// Google 翻译级可搜索全语种 + 自由自定义目标语言选择器弹窗（适配深色极客设置窗与浅色双栏对照窗）
@MainActor
final class LanguagePickerPopover: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    static let shared = LanguagePickerPopover()

    /// 目标模式：`offersFollowDefault` 时首行为「跟随默认目标语言」，选中它回调 nil
    private enum PickerMode {
        case target(current: TranslationTargetLang?, offersFollowDefault: Bool, onPick: (TranslationTargetLang?) -> Void)
        case source(current: TranslationSourceLang, onPick: (TranslationSourceLang) -> Void)
    }

    /// 「跟随默认目标语言」行的内部取值：以 NUL 开头，不会与语种代码或 `custom:` 自定义值撞车
    private static let followDefaultRaw = "\u{0}follow default"

    private enum RowItem {
        case header(String)
        case option(rawValue: String, title: String, subtitle: String?, isCustomAction: Bool)
    }

    private let popover = NSPopover()

    #if DEBUG
    /// 仅 Debug 离屏渲染：已构建好的弹窗内容视图
    var debugContentView: NSView? { popover.contentViewController?.view }

    func debugPickReverse() -> Bool {
        let title = TranslationTargetLang.reverseLastSource.displayName
        guard let index = rows.firstIndex(where: {
            if case .option(_, let name, _, _) = $0 { return name == title }
            return false
        }) else { return false }
        commitRow(at: index)
        return true
    }
    #endif
    private var searchField: NSTextField!
    private var tableView: NSTableView!
    private var rows: [RowItem] = []
    private var mode: PickerMode = .target(current: .autoZhEn, offersFollowDefault: false, onPick: { _ in })
    private var isDark = true

    private override init() {
        super.init()
        popover.behavior = .transient
        popover.animates = true
    }

    var isShown: Bool { popover.isShown }

    func closeIfShown() {
        if popover.isShown { popover.performClose(nil) }
    }

    func show(
        anchoredTo anchorView: NSView,
        current: TranslationTargetLang,
        dark: Bool,
        onPick: @escaping (TranslationTargetLang) -> Void
    ) {
        let mode = PickerMode.target(current: current, offersFollowDefault: false) { picked in
            if let picked { onPick(picked) }
        }
        present(anchoredTo: anchorView, mode: mode, dark: dark)
    }

    /// 「翻译并原地替换」目标语言：current 为 nil 表示跟随默认目标语言，选中首行回调 nil
    func showReplaceTarget(
        anchoredTo anchorView: NSView,
        current: TranslationTargetLang?,
        dark: Bool,
        onPick: @escaping (TranslationTargetLang?) -> Void
    ) {
        present(anchoredTo: anchorView, mode: .target(current: current, offersFollowDefault: true, onPick: onPick), dark: dark)
    }

    func showSource(
        anchoredTo anchorView: NSView,
        current: TranslationSourceLang,
        dark: Bool,
        onPick: @escaping (TranslationSourceLang) -> Void
    ) {
        present(anchoredTo: anchorView, mode: .source(current: current, onPick: onPick), dark: dark)
    }

    private func present(anchoredTo anchorView: NSView, mode: PickerMode, dark: Bool) {
        if popover.isShown { popover.performClose(nil) }
        self.mode = mode
        self.isDark = dark

        let isSourceMode: Bool
        switch mode {
        case .source: isSourceMode = true
        case .target: isSourceMode = false
        }

        let W: CGFloat = 348, H: CGFloat = 400
        let vc = NSViewController()
        let root = GeekFlippedView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        root.wantsLayer = true
        root.layer?.backgroundColor = GeekTheme.usesGlassSurface
            ? NSColor.clear.cgColor
            : ResultTheme.cgColor(dark ? GeekTheme.cardBg : MSnipUITheme.cardSolid, dark: dark)
        vc.view = root
        popover.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        popover.contentSize = NSSize(width: W, height: H)
        popover.contentViewController = vc

        let searchBox = GeekFlippedView(frame: NSRect(x: 12, y: 12, width: W - 24, height: 34))
        searchBox.wantsLayer = true
        searchBox.layer?.backgroundColor = ResultTheme.cgColor(dark ? GeekTheme.inputBg : MSnipUITheme.subtleFill, dark: dark)
        searchBox.layer?.cornerRadius = 8.0
        searchBox.layer?.cornerCurve = .continuous
        searchBox.layer?.borderWidth = 1.0
        searchBox.layer?.borderColor = ResultTheme.cgColor(dark ? GeekTheme.borderStrong : MSnipUITheme.borderStrong, dark: dark)
        root.addSubview(searchBox)

        let iconView = GeekCustomDrawView.symbol("magnifyingglass", tint: dark ? GeekTheme.inkSecondary : MSnipUITheme.inkSecondary)
        iconView.frame = NSRect(x: 10, y: 0, width: 16, height: 34)
        searchBox.addSubview(iconView)

        let sf = NSTextField()
        sf.isBordered = false
        sf.drawsBackground = false
        sf.focusRingType = .none
        let sfFont = NSFont.systemFont(ofSize: 13.0, weight: .regular)
        sf.font = sfFont
        sf.textColor = dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary
        sf.placeholderAttributedString = NSAttributedString(
            string: isSourceMode ? L("搜索源语种（中英文或语种代码）…") : L("搜索全语种，或输入自定义语言回车…"),
            attributes: [.font: sfFont, .foregroundColor: dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted]
        )
        sf.cell?.isScrollable = true
        sf.cell?.wraps = false
        GeekTheme.placeCentered(sf, x: 30, width: searchBox.bounds.width - 40, centerY: 17.0)
        sf.delegate = self
        searchBox.addSubview(sf)
        self.searchField = sf

        let tipLbl = NSTextField(labelWithString: isSourceMode
            ? L("手动指定源语种可避免短词或小语种误判")
            : L("支持中英文与代码搜索 · 可直接输入粤语口语、文言文等"))
        tipLbl.font = .systemFont(ofSize: 11.0, weight: .regular)
        tipLbl.textColor = dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted
        tipLbl.lineBreakMode = .byTruncatingTail
        GeekTheme.placeCentered(tipLbl, x: 14, width: W - 28, centerY: 58.0)
        root.addSubview(tipLbl)

        let scroll = NSScrollView(frame: NSRect(x: 6, y: 72, width: W - 12, height: H - 80))
        scroll.configureOverlayScroll()

        let tv = GeekClickableTableView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        tv.style = .plain
        tv.headerView = nil
        tv.backgroundColor = .clear
        tv.intercellSpacing = NSSize(width: 0, height: 1)
        tv.selectionHighlightStyle = .none
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("LangCol"))
        col.width = scroll.contentSize.width
        tv.addTableColumn(col)
        tv.dataSource = self
        tv.delegate = self
        tv.onRowClicked = { [weak self] row in self?.commitRow(at: row) }
        scroll.documentView = tv
        root.addSubview(scroll)
        self.tableView = tv

        rebuildRows(query: "")
        #if DEBUG
        if DebugSettingsSnapshot.suppressPopoverPresentation { return }
        #endif
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .maxY)
        sf.window?.makeFirstResponder(sf)
    }

    private func rebuildRows(query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var built: [RowItem] = []

        switch mode {
        case .target(let currentLang, let offersFollowDefault, _):
            if offersFollowDefault {
                if q.isEmpty {
                    built.append(.option(rawValue: Self.followDefaultRaw, title: L("跟随默认目标语言"), subtitle: L("与「默认目标语言」保持一致"), isCustomAction: false))
                }
                if q.isEmpty || L("按上次译文反译").localizedCaseInsensitiveContains(q) {
                    built.append(.option(rawValue: TranslationTargetLang.reverseLastSource.rawValue, title: L("按上次译文反译"), subtitle: L("例：刚译日→中，自动中→日"), isCustomAction: false))
                }
            }
            if q.isEmpty {
                built.append(.option(rawValue: TranslationTargetLang.autoZhEn.rawValue, title: L("自动互译（外→中 / 中→英）"), subtitle: L("智能识别原文语种"), isCustomAction: false))
                if let currentLang, let custom = currentLang.customText {
                    built.append(.option(rawValue: currentLang.rawValue, title: L("自定义：%@", custom), subtitle: L("当前自定义目标"), isCustomAction: false))
                }
                built.append(.header(L("常用语种")))
                for e in TranslationLanguageCatalog.allEntries where e.isCommon {
                    built.append(.option(rawValue: e.code, title: e.localizedName, subtitle: e.nativeName == e.localizedName ? e.code : e.nativeName, isCustomAction: false))
                }
                built.append(.header(L("全部世界语种 (%@)", TranslationLanguageCatalog.allEntries.count)))
                for e in TranslationLanguageCatalog.allEntries where !e.isCommon {
                    built.append(.option(rawValue: e.code, title: e.localizedName, subtitle: e.nativeName.isEmpty || e.nativeName == e.localizedName ? e.code : e.nativeName, isCustomAction: false))
                }
            } else {
                let matched = TranslationLanguageCatalog.allEntries.filter { $0.matches(q) }
                for e in matched {
                    built.append(.option(rawValue: e.code, title: e.localizedName, subtitle: "\(MSnipL10n.usesEnglish ? e.zhName : e.enName) · \(e.code)", isCustomAction: false))
                }
                built.append(.option(rawValue: "custom:\(q)", title: L("使用自定义目标：「%@」", q), subtitle: L("按 ↩ 回车或点击直接生效"), isCustomAction: true))
            }

        case .source:
            if q.isEmpty {
                built.append(.option(rawValue: TranslationSourceLang.auto.rawValue, title: L("自动检测"), subtitle: L("智能识别原文语种"), isCustomAction: false))
                built.append(.header(L("常用语种")))
                for e in TranslationLanguageCatalog.allEntries where e.isCommon {
                    built.append(.option(rawValue: e.code, title: e.localizedName, subtitle: e.nativeName == e.localizedName ? e.code : e.nativeName, isCustomAction: false))
                }
                built.append(.header(L("全部世界语种 (%@)", TranslationLanguageCatalog.allEntries.count)))
                for e in TranslationLanguageCatalog.allEntries where !e.isCommon {
                    built.append(.option(rawValue: e.code, title: e.localizedName, subtitle: e.nativeName.isEmpty || e.nativeName == e.localizedName ? e.code : e.nativeName, isCustomAction: false))
                }
            } else {
                let low = q.lowercased()
                if "auto".contains(low) || "自动".contains(low) || "detect".contains(low) {
                    built.append(.option(rawValue: TranslationSourceLang.auto.rawValue, title: L("自动检测"), subtitle: L("智能识别原文语种"), isCustomAction: false))
                }
                let matched = TranslationLanguageCatalog.allEntries.filter { $0.matches(q) }
                for e in matched {
                    built.append(.option(rawValue: e.code, title: e.localizedName, subtitle: "\(MSnipL10n.usesEnglish ? e.zhName : e.enName) · \(e.code)", isCustomAction: false))
                }
            }
        }
        rows = built
        tableView?.reloadData()
    }

    func controlTextDidChange(_ obj: Notification) {
        rebuildRows(query: searchField.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return false }
            let firstStandard = rows.compactMap { item -> String? in
                if case .option(let raw, _, _, let isCustom) = item, !isCustom { return raw }
                return nil
            }.first
            switch mode {
            case .target:
                if let firstStandard, rows.count == 2 {
                    finish(rawValue: firstStandard)
                } else {
                    finish(rawValue: "custom:\(q)")
                }
            case .source:
                if let firstStandard { finish(rawValue: firstStandard) }
            }
            return true
        }
        return false
    }

    private func commitRow(at row: Int) {
        guard rows.indices.contains(row) else { return }
        if case .option(let raw, _, _, _) = rows[row] {
            finish(rawValue: raw)
        }
    }

    private func finish(rawValue: String) {
        let currentMode = mode
        popover.performClose(nil)
        switch currentMode {
        case .target(_, _, let onPick):
            onPick(rawValue == Self.followDefaultRaw ? nil : TranslationTargetLang(rawValue: rawValue))
        case .source(_, let onPick):
            onPick(TranslationSourceLang(rawValue: rawValue))
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 26 }
        return 32
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case .header(let title):
            return GeekCustomDrawView.listHeader(title, color: isDark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted, insetX: 16, topPad: 2)

        case .option(let raw, let title, let sub, let isCustomAct):
            let currentRaw: String
            switch mode {
            case .target(let lang, _, _): currentRaw = lang?.rawValue ?? Self.followDefaultRaw
            case .source(let lang, _): currentRaw = lang.rawValue
            }
            let selected = (!isCustomAct && raw == currentRaw)
            return LangRowView(title: title, subtitle: sub, selected: selected, highlightAccent: isCustomAct, dark: isDark)
        }
    }
}

private final class LangRowView: NSView {
    let title: String; let subtitle: String?; let selected: Bool; let highlightAccent: Bool; let dark: Bool
    private var hovered = false { didSet { if oldValue != hovered { needsDisplay = true } } }
    override var isFlipped: Bool { true }

    init(title: String, subtitle: String?, selected: Bool, highlightAccent: Bool, dark: Bool) {
        self.title = title; self.subtitle = subtitle; self.selected = selected; self.highlightAccent = highlightAccent; self.dark = dark
        super.init(frame: .zero)
        self.toolTip = subtitle.map { "\($0.isEmpty ? title : "\(title) · \($0)")" } ?? title
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    @available(*, unavailable) required convenience init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.insetBy(dx: 6, dy: 1.5)
        if selected || hovered || highlightAccent {
            let p = CGPath(roundedRect: r, cornerWidth: 7.0, cornerHeight: 7.0, transform: nil)
            let fill: NSColor = selected
                ? (dark ? GeekTheme.accentSoft : MSnipUITheme.activeSoftFill)
                : (hovered ? (dark ? GeekTheme.controlHover : MSnipUITheme.hoverFill) : (dark ? NSColor(white: 1, alpha: 0.03) : MSnipUITheme.subtleFill))
            ctx.setFillColor(fill.cgColor); ctx.addPath(p); ctx.fillPath()
        }
        let accent = dark ? GeekTheme.accent : MSnipUITheme.accent
        let fg = (selected || highlightAccent) ? accent : (dark ? GeekTheme.inkPrimary : MSnipUITheme.inkPrimary)
        if selected {
            GeekTheme.drawSymbol("checkmark", pointSize: 11.5, weight: .bold, in: CGRect(x: 14, y: 0, width: 14, height: bounds.height), alpha: 1.0, tint: accent)
        } else if highlightAccent {
            GeekTheme.drawSymbol("sparkles", pointSize: 11.5, weight: .semibold, in: CGRect(x: 14, y: 0, width: 14, height: bounds.height), alpha: 1.0, tint: accent)
        }
        let leftX: CGFloat = (selected || highlightAccent) ? 32 : 16
        let titleFont = NSFont.systemFont(ofSize: 12.5, weight: (selected || highlightAccent) ? .semibold : .medium)
        var maxTitleRight = bounds.width - 16
        if let sub = subtitle, !sub.isEmpty {
            let subFont = NSFont.systemFont(ofSize: 11.0, weight: .regular)
            let subW = GeekTheme.measureTextWidth(sub, font: subFont)
            let titleW = GeekTheme.measureTextWidth(title, font: titleFont)
            if leftX + min(titleW, 180) + 12 + subW <= bounds.width - 14 {
                GeekTheme.drawText(sub, in: CGRect(x: bounds.width - subW - 16, y: 0, width: subW + 2, height: bounds.height), font: subFont, color: dark ? GeekTheme.inkMuted : MSnipUITheme.inkMuted, align: .right)
                maxTitleRight = bounds.width - subW - 24
            }
        }
        GeekTheme.drawText(title, in: CGRect(x: leftX, y: 0, width: max(40, maxTitleRight - leftX), height: bounds.height), font: titleFont, color: fg)
    }
}
