import AppKit
import ApplicationServices
import Carbon
import Foundation
import MSnipCore

/// 在目标进程的辅助功能树里读选区。坐标用 Quartz 屏幕点（主屏左上为原点）。
/// 跨进程查询可能等到超时，放在非主执行器上运行，鼠标监听与悬浮窗仍能响应下一次手势。
enum SelectionAXReader {
    /// 跨执行器只传递不可变身份，外部不能通过身份对象读写 AX 属性或修改超时。
    struct Identity: @unchecked Sendable, Equatable {
        private let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
        static func == (lhs: Self, rhs: Self) -> Bool { CFEqual(lhs.element, rhs.element) }
    }

    struct Probe: Sendable {
        var selection: SelectionReading = .unavailable
        var window: Identity?
        var frame: CGRect?
        var element: Identity?
        var trimTrailingLineSpaces = false
        var permitsMenuCopy = false
        /// 仅用于明确不支持按位置查询控件的自绘窗口。手势期间不允许切换核验方式或窗口编号。
        var menuWindowID: CGWindowID?

        func sameWindow(as other: Probe) -> Bool {
            if let window, let previous = other.window, window != previous { return false }
            return !SelectionGestureFilter.didWindowGeometryChange(before: other.frame, after: frame)
        }

        func differentElement(from other: Probe) -> Bool {
            guard let element, let previous = other.element else { return false }
            return element != previous
        }
    }

    enum MenuItemProbe {
        case enabled(AXUIElement, verified: Bool), disabled, unavailable

        var item: AXUIElement? {
            if case .enabled(let item, _) = self { return item }
            return nil
        }

        var verified: Bool {
            if case .enabled(_, true) = self { return true }
            return false
        }

        var availability: SelectionGestureFilter.MenuCommandAvailability {
            switch self {
            case .enabled:     return .enabled
            case .disabled:    return .disabled
            case .unavailable: return .unavailable
            }
        }
    }

    private static let timeout: Float = 0.06

    private static func application(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    private static func focusedElement(in app: AXUIElement, pid: pid_t) -> AXUIElement? {
        if let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: app)) { return focus }
        var owner: pid_t = 0
        guard let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())),
              AXUIElementGetPid(focus, &owner) == .success, owner == pid else { return nil }
        return focus
    }

    /// 仅在应用未实现命中查询时才向 WindowServer 取窗口列表。超时、空命中和其他错误均不放宽。
    static func menuWindowID(at point: CGPoint, pid: pid_t, frame: CGRect, status: AXError, secure: Bool,
                             windows: @autoclosure () -> [[String: Any]]?) -> CGWindowID? {
        guard status == .notImplemented, !secure, frame.contains(point), let windows = windows() else { return nil }
        var found: CGWindowID?
        // 列表按从前到后排列。遮挡层即使属于同一进程，也不能跳过去点后面的窗口。
        for row in windows {
            if (row[kCGWindowAlpha as String] as? Double) == 0 { continue }
            guard let data = row[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: data) else { return nil }
            guard rect.contains(point) else { continue }
            let owner = row[kCGWindowOwnerPID as String] as? pid_t
            let layer = row[kCGWindowLayer as String] as? Int
            let matches = owner == pid && !SelectionGestureFilter.didWindowGeometryChange(before: frame, after: rect)
            if found != nil {
                // 同一应用有两个重合的窗口，无法靠边界确定哪个是焦点窗口。
                if matches { return nil }
                continue
            }
            // 程序坞有一个覆盖整个显示器的透明层。只跳过该层，实际的程序坞或第三方浮窗仍挡住落点。
            if layer == Int(kCGDockWindowLevel), let owner,
               NSRunningApplication(processIdentifier: owner)?.bundleIdentifier == "com.apple.dock" {
                var display: CGDirectDisplayID = 0, count: UInt32 = 0
                if CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 1,
                   CGDisplayBounds(display) == rect { continue }
            }
            guard matches, layer == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID else { return nil }
            found = id
        }
        return found
    }

    private static func attributes(_ keys: CFArray, of element: AXUIElement) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
              let attributes = values as? [AnyObject], attributes.count == CFArrayGetCount(keys) else { return nil }
        return attributes
    }

    static func read(pid: pid_t, at point: CGPoint? = nil, preflight: Bool = false,
                     trimTrailingLineSpaces: Bool = false, checkMenuWindow: Bool = false) async -> Probe {
        inspect(pid: pid, at: point, preflight: preflight, trimTrailingLineSpaces: trimTrailingLineSpaces,
                checkMenuWindow: checkMenuWindow, verifiedHit: nil)
    }

    private static func inspect(pid: pid_t, at point: CGPoint?, preflight: Bool, trimTrailingLineSpaces: Bool,
                                checkMenuWindow: Bool, verifiedHit: AXUIElement?) -> Probe {
        let blocked = Probe(selection: .blocked)
        guard pid > 0, AXIsProcessTrusted(), !Task.isCancelled else { return blocked }
        let app = application(pid)
        var probe = Probe()
        probe.trimTrailingLineSpaces = trimTrailingLineSpaces
        let window = point == nil ? nil : focusedWindow(of: app)
        if let window {
            probe.window = Identity(window)
            probe.frame = windowFrame(window)
        }
        guard !Task.isCancelled else { return blocked }
        // Chromium 收到应用级 AXRole 查询才按需建立网页 AX 树。只读角色即可，无需强开屏幕阅读器模式。
        _ = attribute(kAXRoleAttribute, of: app)
        var hit: AXUIElement?
        if let point {
            let status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            if status != .success { hit = nil }
            // 微信等自绘窗口提供标准菜单和焦点窗口，但没有实现 AX 命中查询。
            if checkMenuWindow, hit == nil, let frame = probe.frame {
                probe.menuWindowID = menuWindowID(
                    at: point, pid: pid, frame: frame, status: status, secure: IsSecureEventInputEnabled(),
                    windows: CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                        kCGNullWindowID) as? [[String: Any]]
                )
                // 系统若仍能提供命中控件，照常沿它的父链检查密码框、表格和保护标记。
                if probe.menuWindowID != nil { hit = verifiedHit }
            }
        }
        let focused = focusedElement(in: app, pid: pid)
        // 有些自绘正文没有焦点元素，但仍有可辨认的窗口和标准菜单。
        probe.permitsMenuCopy = point == nil ? (focused != nil || focusedWindow(of: app) != nil)
                                             : (probe.window != nil && (hit != nil || probe.menuWindowID != nil))

        // 命中的字块、承载选区的文档、焦点输入框可能是不同节点。先检查两条父链的密码保护，再取任何文字。
        // GPU/Metal 终端（如 Ghostty）对 hit 节点的批量查询可能超时或不支持，此时应跳出当前链继续检查 focused，而非直接放弃。
        let ancestryAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute,
                                  "AXContainsProtectedContent"] as CFArray
        var candidates: [(element: AXUIElement, role: String)] = []
        var hitChrome = false
        let fallbackWindow = probe.menuWindowID == nil ? nil : window
        for (isHitLeaf, leaf) in [(true, hit), (false, focused ?? fallbackWindow)] {
            var current = leaf
            for _ in 0..<12 {
                guard !Task.isCancelled else { return blocked }
                guard let node = current, !candidates.contains(where: { CFEqual($0.element, node) }) else { break }
                AXUIElementSetMessagingTimeout(node, timeout)
                guard let attrs = attributes(ancestryAttributes, of: node) else {
                    probe.permitsMenuCopy = false
                    break
                }
                let role = attrs[0] as? String ?? ""
                // 可以继续取原生选文，但不能把框选单元格或拖动同一进程的浮窗当成复制文字。
                if role.isEmpty || role == kAXCellRole || (role == kAXWindowRole && Identity(node) != probe.window) {
                    probe.permitsMenuCopy = false
                }
                if role == kAXSecureTextFieldSubrole || attrs[1] as? String == kAXSecureTextFieldSubrole
                    || (attrs[3] as? NSNumber)?.boolValue == true { return blocked }
                let chrome = (isHitLeaf && candidates.isEmpty && SelectionGestureFilter.isIgnoredChromeRole(role))
                    || (point != nil && (role == kAXScrollBarRole || role == kAXSplitterRole || role == kAXSliderRole))
                if chrome {
                    // 按下命中滚动条/标签栏等控件立即拦截；正文起拖松手略微越界时仍检查焦点正文 AX 选区，但禁止剪贴板兜底。
                    if preflight || !isHitLeaf { return blocked }
                    candidates.removeAll()
                    hitChrome = true
                    break
                }
                if role == kAXWindowRole || role == kAXApplicationRole { break }
                candidates.append((node, role))
                if role == "AXWebArea" { break }
                current = asElement(attrs[2])
            }
        }
        for node in candidates {
            guard !Task.isCancelled else { return blocked }
            let reading = selectedText(
                of: node.element, role: node.role, needBounds: point != nil,
                trimTrailingLineSpaces: trimTrailingLineSpaces
            )
            if case .text = reading {
                probe.selection = reading
                probe.element = Identity(node.element)
                return probe
            }
            // 网页、终端等常有空的子节点。只认正在操作的输入框确实报告了空选区。
            if case .empty = reading, let focused, CFEqual(node.element, focused),
               hit.map({ CFEqual(node.element, $0) }) ?? (probe.menuWindowID != nil) { probe.selection = .empty }
        }
        return hitChrome ? blocked : probe
    }

    private static func focusedWindow(of app: AXUIElement) -> AXUIElement? {
        guard let win = asElement(attribute(kAXFocusedWindowAttribute, of: app))
            ?? asElement(attribute(kAXMainWindowAttribute, of: app)) else { return nil }
        AXUIElementSetMessagingTimeout(win, timeout)
        return win
    }

    /// 读取目标进程前台窗口的几何矩形（用于校验拖选前后窗口未移动或缩放，排除标题栏拖拽与缩放分栏）
    private static func windowFrame(_ win: AXUIElement) -> CGRect? {
        let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray
        guard let attrs = attributes(frameAttributes, of: win),
              CFGetTypeID(attrs[0]) == AXValueGetTypeID(), CFGetTypeID(attrs[1]) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(attrs[0] as! AXValue, .cgPoint, &origin),
              AXValueGetValue(attrs[1] as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func isTerminal(pid: pid_t, bundleID: String?) async -> Bool {
        ClipboardTerminalAdapter.isTerminalBundleID(bundleID)
            || (ClipboardTerminalAdapter.isEditorBundleID(bundleID)
                && EditorTerminalFocusDetector.detectFocusedTarget(pid: pid) == .terminal)
    }

    /// 非激活浮层不会改变 frontmostApplication。接受终端写入或点菜单前复核命中和焦点的归属。
    static func recheckBeforeCopy(pid: pid_t, at point: CGPoint, probe: Probe, forMenu: Bool = false) async -> SelectionReading {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return .blocked }
        if forMenu && IsSecureEventInputEnabled() { return .blocked }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, timeout)
        var hit: AXUIElement?
        let hitStatus = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        let focus = asElement(attribute(kAXFocusedUIElementAttribute, of: system))
        let windowOnly = forMenu && probe.menuWindowID != nil
        guard hit != nil || (!forMenu && focus != nil)
            || (windowOnly && (hitStatus == .notImplemented || hitStatus == .noValue)) else { return .blocked }
        for case let element? in [hit, focus] {
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return .blocked }
            // 同一进程的非激活浮窗也可能盖在正文上。菜单命令只作用于焦点窗口。
            if forMenu {
                AXUIElementSetMessagingTimeout(element, timeout)
                let window = asElement(attribute(kAXWindowAttribute, of: element))
                    ?? (attribute(kAXRoleAttribute, of: element) as? String == kAXWindowRole ? element : nil)
                if let window, Identity(window) != probe.window { return .blocked }
            }
        }
        // 等待期间可能切换了同一应用的窗口或焦点。
        let current = inspect(pid: pid, at: point, preflight: false, trimTrailingLineSpaces: probe.trimTrailingLineSpaces,
                              checkMenuWindow: windowOnly, verifiedHit: hit)
        guard current.sameWindow(as: probe), probe.window == nil || current.window != nil else { return .blocked }
        if forMenu && (!current.permitsMenuCopy || current.menuWindowID != probe.menuWindowID) { return .blocked }
        return current.selection
    }

    /// 键盘焦点所在元素的 AX 角色（快捷键取词与回填时按焦点判断，而不是鼠标位置）
    static func focusedElement(pid: pid_t) -> AXUIElement? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        return focusedElement(in: application(pid), pid: pid)
    }

    static func focusedElementRole(pid: pid_t) -> String? {
        guard let focused = focusedElement(pid: pid) else { return nil }
        AXUIElementSetMessagingTimeout(focused, timeout)
        return attribute(kAXRoleAttribute, of: focused) as? String
    }

    /// 只扫描顶栏前几个菜单的一级项，查找快捷键为 `⌘<key>`（不带其他修饰键）的标准菜单项，如「拷贝」`C`、「粘贴」`V`。
    /// 优先第 3 位「编辑」，跳过书签 / 历史这类大菜单；跨进程查询，放在非主执行器上调用
    static func probeMenuItem(pid: pid_t, commandKey: String) -> MenuItemProbe {
        guard pid > 0, AXIsProcessTrusted() else { return .unavailable }
        guard let menuBar = asElement(attribute(kAXMenuBarAttribute, of: application(pid))) else { return .unavailable }
        AXUIElementSetMessagingTimeout(menuBar, timeout)
        guard let topItems = attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement], topItems.count > 1 else {
            return .unavailable
        }
        // macOS 标准菜单栏顺序为 Apple(0) / 应用(1) / 文件(2) / 编辑(3)，优先查编辑位以在 1 次遍历内命中
        let menuItemShortcutAttributes = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
        let probeOrder = [3, 2, 4, 1].filter { $0 < topItems.count }
        for idx in probeOrder {
            if Task.isCancelled { return .unavailable }
            let barItem = topItems[idx]
            AXUIElementSetMessagingTimeout(barItem, timeout)
            guard let menus = attribute(kAXChildrenAttribute, of: barItem) as? [AXUIElement],
                  let menu = menus.first else { continue }
            AXUIElementSetMessagingTimeout(menu, timeout)
            guard let items = attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] else { continue }
            for item in items.prefix(40) {
                if Task.isCancelled { return .unavailable }
                AXUIElementSetMessagingTimeout(item, timeout)
                guard let attrs = attributes(menuItemShortcutAttributes, of: item) else { continue }
                guard let cmdChar = attrs[0] as? String, cmdChar.uppercased() == commandKey.uppercased() else { continue }
                // 0 (kAXMenuItemModifierNone) 表示只按 ⌘；排除 ⇧⌘ / ⌥⌘ / ⌃⌘ 组合（如「粘贴并匹配样式」）与不带 ⌘ 的项
                let mods = (attrs[1] as? NSNumber)?.uint32Value
                guard mods == nil || mods == 0 else { continue }
                let enabled = (attrs[2] as? NSNumber)?.boolValue
                // 主动操作仍兼容属性不全的菜单。自动划词只接受明确启用且仅含 ⌘ 的菜单项。
                return enabled == false ? .disabled : .enabled(item, verified: mods == 0 && enabled == true)
            }
        }
        return .unavailable
    }

    /// 不发键盘事件，直接触发目标应用的菜单项（如「拷贝」「粘贴」）
    @discardableResult
    static func pressMenuItem(_ item: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(item, timeout)
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
    }

    private static func selectedText(of node: AXUIElement, role: String, needBounds: Bool,
                                     trimTrailingLineSpaces: Bool) -> SelectionReading {
        func clean(_ raw: String?) -> String? {
            guard let raw else { return nil }
            return nonblank(trimTrailingLineSpaces ? SelectionGestureFilter.trimmingTrailingLineSpaces(in: raw) : raw)
        }
        // 选中文字、范围和网页 marker 一次读取，减少跨进程往返。部分应用只支持单项查询。
        let selectionAttributes = ["AXSelectedTextMarkerRange", kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute] as CFArray
        let batch = attributes(selectionAttributes, of: node)
        func read(_ index: Int, _ name: String) -> CFTypeRef? {
            guard let batch else { return attribute(name, of: node) }
            let value = batch[index]
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
        // 网页跨节点的选区以文档 marker 为准。只交回原节点查询，不自行解码。
        if let selected = read(0, "AXSelectedTextMarkerRange"),
           let text = clean(parameterized("AXStringForTextMarkerRange", selected, of: node) as? String) {
            let rect = needBounds ? bounds(for: selected, attribute: "AXBoundsForTextMarkerRange", of: node) : nil
            return .text(text, bounds: rect)
        }
        let selected = read(1, kAXSelectedTextAttribute) as? String
        var text = clean(selected)
        var range = CFRange()
        guard let value = read(2, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0 else {
            if let text { return .text(text) }
            return .unavailable
        }
        if range.length <= 0 {
            if let text { return .text(text) }
            return selected == "" && (role == kAXTextAreaRole || role == kAXTextFieldRole) ? .empty : .unavailable
        }

        let span = NSRange(location: range.location, length: range.length)
        if text == nil { text = clean(parameterized(kAXStringForRangeParameterizedAttribute, value, of: node) as? String) }
        // 仅在有非空选区的原生文本框中才允许取全文并按 UTF-16 范围截取。
        if text == nil, SelectionGestureFilter.isTextElementRole(role),
           let full = attribute(kAXValueAttribute, of: node) as? String {
            text = clean(SelectionGestureFilter.selectedSubstring(in: full, range: span))
        }
        guard let text else { return .unavailable }
        let rect = needBounds ? bounds(for: value, attribute: kAXBoundsForRangeParameterizedAttribute, of: node) : nil
        return .text(text, range: span, bounds: rect)
    }

    private static func bounds(for range: CFTypeRef, attribute: String, of node: AXUIElement) -> CGRect? {
        var rect = CGRect.zero
        guard let value = parameterized(attribute, range, of: node), CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isEmpty, !rect.isInfinite else { return nil }
        return rect
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func asElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func parameterized(_ name: String, _ parameter: CFTypeRef, of node: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(node, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    private static func nonblank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
