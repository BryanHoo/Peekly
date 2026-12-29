#if DEBUG
import AppKit
import MSnipCore

extension DebugSettingsSnapshot {
    private final class PickerPanel: NSPanel {
        var pointer = NSPoint.zero
        override var mouseLocationOutsideOfEventStream: NSPoint { pointer }
    }

    /// 只移动列表，不给各行补发鼠标进出事件。取图标左侧留白的透明度，核对实际画出的悬停底色。
    @MainActor
    static func auditProviderHover() -> [String] {
        guard let root = ProviderAddAndPresetPopover.shared.debugContentView,
              let filter = root.subviews.compactMap({ $0 as? GeekSegmentControl }).first,
              let scroll = root.subviews.compactMap({ $0 as? NSScrollView }).first,
              let table = scroll.documentView as? GeekClickableTableView else { return ["Picker: missing service list"] }
        let panel = PickerPanel(contentRect: root.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        panel.contentView = root
        defer { panel.contentView = nil }
        filter.selectedIndex = 2
        filter.onSelect?(2)
        root.layoutSubtreeIfNeeded()
        guard table.numberOfRows > 6 else { return ["Picker: missing cloud services"] }
        func highlights() -> [Int] {
            table.layoutSubtreeIfNeeded()
            return (2...6).filter { row in
                guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true),
                      let image = cell.bitmapImageRepForCachingDisplay(in: cell.bounds) else { return false }
                cell.cacheDisplay(in: cell.bounds, to: image)
                let x = Int(10 * CGFloat(image.pixelsWide) / cell.bounds.width)
                return (image.colorAt(x: x, y: image.pixelsHigh / 2)?.alphaComponent ?? 0) > 0
            }
        }
        func scrollTo(_ offset: CGFloat) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        let r = table.rect(ofRow: 2), step = table.rect(ofRow: 3).midY - r.midY
        panel.pointer = table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
        guard let move = NSEvent.mouseEvent(with: .mouseMoved, location: panel.pointer, modifierFlags: [], timestamp: 0,
            windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return ["Picker: missing mouse event"] }
        table.mouseMoved(with: move)
        guard highlights() == [2], table.view(atColumn: 0, row: 2, makeIfNecessary: false)?.acceptsFirstMouse(for: move) == true
        else { return ["Picker: pointer must highlight one service and allow the first click"] }
        scrollTo(step)
        guard highlights() == [3] else { return ["Picker: scrolling must transfer the highlight under a stationary pointer"] }
        panel.contentView = nil
        panel.contentView = root
        scrollTo(2 * step)
        guard highlights() == [4] else { return ["Picker: hover must follow scrolling after reattaching the list"] }
        scrollTo(0)
        guard highlights() == [2] else { return ["Picker: scrolling back must clear stale highlights"] }
        panel.pointer = table.convert(NSPoint(x: r.midX, y: -8), to: nil)
        scrollTo(2 * step)
        guard highlights().isEmpty, table.selectedRowIndexes.isEmpty else { return ["Picker: no hover behind the search area"] }
        return []
    }

    /// 与真实清单共用行视图、拖动预览和排序回调，数据全在内存里，不启动翻译或读写设置。
    @MainActor
    static func auditComparePopover(anchor: NSView, dir: URL, suffix: String) -> [String] {
        let previousMode = GeekTheme.currentMode
        defer { GeekTheme.currentMode = previousMode }
        var failures: [String] = []
        let cap = CompareEngineSelection.maxParallelCount
        for dark in [true, false] {
            GeekTheme.currentMode = dark ? .dark : .light
            var items = [
                MSnipOptionItem(id: "google", title: L("Google 翻译"), subtitle: L("免 Key"), isSelected: true),
                MSnipOptionItem(id: "llm", title: L("自定义中转"), subtitle: "LLM", isSelected: true),
                MSnipOptionItem(id: "apple", title: L("Apple 离线翻译"), subtitle: L("免费离线"), isSelected: true),
                MSnipOptionItem(id: "cloud", title: L("有道智云"), subtitle: L("云翻译")),
                MSnipOptionItem(id: "deepseek", title: "DeepSeek", subtitle: "LLM")
            ]
            var moves = 0, toggles = 0
            MSnipOptionPopover.shared.showMultiSelect(
                anchoredTo: anchor, dark: dark, headerTitle: L("多引擎并行对照"),
                headerSubtitle: L("勾选 2–%@ 个服务，拖动排序", cap),
                maxSelection: cap, itemsProvider: { items },
                footerProvider: { MSnipOptionFooterAction(title: L("切回单引擎模式"), symbol: "arrow.uturn.backward") },
                minWidth: 236, maxWidth: 344,
                onReorder: { from, to in
                    moves += 1
                    let moved = items.remove(at: from)
                    items.insert(moved, at: to)
                },
                onToggle: { _, _ in toggles += 1 }
            )
            guard let root = MSnipOptionPopover.shared.debugContentView,
                  let table = root.subviews.compactMap({ ($0 as? NSScrollView)?.documentView as? OptionPopoverTableView }).first
            else { return ["Compare: missing table"] }
            // AppKit 丢弃未上屏窗口的鼠标事件。用透明、非激活的离屏面板走完整命中和分发流程。
            let panel = NSPanel(contentRect: root.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.alphaValue = 0
            panel.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.minX).min() ?? 0) - root.bounds.width - 10, y: 0))
            panel.appearance = GeekTheme.windowAppearance
            panel.contentView = root
            panel.orderFront(nil)
            panel.makeFirstResponder(table)
            defer { table.cancelReorder(); panel.orderOut(nil); panel.contentView = nil }
            root.layoutSubtreeIfNeeded()
            table.layoutSubtreeIfNeeded()
            let name = suffix + "-pop-option-compare" + (dark ? "" : "-light")
            func snapshot(_ state: String) {
                writePNG(root, named: name + state, to: dir, background: GeekTheme.cardBg)
            }
            func mouse(_ type: NSEvent.EventType, row: Int, x: CGFloat, dy: CGFloat = 0) {
                let pt = NSPoint(x: x, y: table.rect(ofRow: row).midY + dy)
                guard let e = NSEvent.mouseEvent(with: type, location: table.convert(pt, to: nil), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                panel.sendEvent(e)
            }
            func key(_ code: UInt16) {
                let chars = code == 53 ? "\u{1b}" : (code == 126 ? "\u{f700}" : "\u{f701}")
                guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: code == 53 ? [] : .option,
                                               timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                               characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
                panel.sendEvent(e)
            }
            snapshot("")
            guard let first = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as? OptionRowView else {
                return ["Compare: missing first row"]
            }
            let grip = first.gripRect.midX
            let edge = first.gripRect.minX
            mouse(.leftMouseDown, row: 0, x: grip)
            mouse(.leftMouseUp, row: 0, x: grip)
            mouse(.leftMouseDown, row: 0, x: edge - 1)
            mouse(.leftMouseUp, row: 0, x: edge + 1)
            mouse(.leftMouseDown, row: 1, x: grip)
            mouse(.leftMouseDragged, row: 2, x: grip)
            mouse(.leftMouseDragged, row: 0, x: grip)
            mouse(.leftMouseDragged, row: 1, x: grip)
            mouse(.leftMouseUp, row: 1, x: grip)
            mouse(.leftMouseDown, row: 0, x: grip)
            mouse(.leftMouseDragged, row: 2, x: grip, dy: -9)
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            snapshot("-drag")
            if moves != 0 || toggles != 0 { failures.append("Compare: grip clicks and drag previews must not change selection") }
            mouse(.leftMouseUp, row: 2, x: grip, dy: -9)
            if moves != 1 || items.map(\.id) != ["llm", "apple", "google", "cloud", "deepseek"] {
                failures.append("Compare: dropping must commit exactly once at the previewed position")
            }
            snapshot("-drop")
            mouse(.leftMouseDown, row: 2, x: 50)
            mouse(.leftMouseDragged, row: 0, x: 50)
            key(53)
            mouse(.leftMouseUp, row: 0, x: 50)
            if moves != 1 || toggles != 0 { failures.append("Compare: Escape must cancel without toggling a service") }
            key(126)
            key(126)
            if moves != 3 || items[0].id != "google" { failures.append("Compare: Option-Up must follow the moved service") }
            let ax = table.accessibilityChildren() as? [NSAccessibilityElement] ?? []
            let actions = ax.first?.accessibilityCustomActions() ?? []
            if ax.count != items.count || actions.map(\.name) != [L("下移")] || actions.first?.handler?() != true || items[1].id != "google"
                || ax[3].accessibilityCustomActions()?.isEmpty == false {
                failures.append("Compare: VoiceOver should expose only valid moves")
            }
            // 手柄左侧已是行内容，不保留上移 / 下移按钮的隐形点击区。
            mouse(.leftMouseDown, row: 1, x: edge - 12)
            mouse(.leftMouseUp, row: 1, x: edge - 12)
            if toggles != 1 || moves != 4 { failures.append("Compare: simple clicks must still toggle exactly once") }
            mouse(.leftMouseDown, row: 0, x: 50)
            mouse(.leftMouseDragged, row: 4, x: 50)
            mouse(.leftMouseUp, row: 4, x: 50)
            if moves != 5 || toggles != 1 || items.map(\.id) != ["google", "apple", "llm", "cloud", "deepseek"] {
                failures.append("Compare: a drag past the selected group must stop at its last slot")
            }
            key(126)
            key(125)
            if moves != 7 || items[2].id != "llm" { failures.append("Compare: keyboard focus must follow the moved row") }
        }
        return failures
    }
}
#endif
