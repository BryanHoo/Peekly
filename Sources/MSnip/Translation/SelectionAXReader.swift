import ApplicationServices
import Foundation
import MSnipCore

/// 在目标进程的辅助功能树里读选区。坐标用 Quartz 屏幕点（主屏左上为原点）。
/// 跨进程查询可能等到超时，放在非主执行器上运行，鼠标监听与悬浮窗仍能响应下一次手势。
enum SelectionAXReader {
    enum Result: Equatable {
        case text(String), unavailable, blocked
    }

    enum MenuItemProbe {
        case enabled(AXUIElement), disabled, unavailable

        var item: AXUIElement? {
            if case .enabled(let item) = self { return item }
            return nil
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
    private static let ancestryAttributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute,
                                             "AXContainsProtectedContent"] as CFArray
    private static let menuItemShortcutAttributes = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
                                                     kAXEnabledAttribute] as CFArray

    static func read(pid: pid_t, at point: CGPoint? = nil) async -> Result {
        guard pid > 0, AXIsProcessTrusted(), !Task.isCancelled else { return .blocked }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        // Chromium 收到应用级 AXRole 查询才按需建立网页 AX 树。只读角色即可，无需强开屏幕阅读器模式。
        _ = attribute(kAXRoleAttribute, of: app)
        let hit = point.flatMap { point -> AXUIElement? in
            var element: AXUIElement?
            guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success else { return nil }
            return element
        }
        var focused = asElement(attribute(kAXFocusedUIElementAttribute, of: app))
        if focused == nil, let systemFocus = asElement(attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())) {
            var owner: pid_t = 0
            if AXUIElementGetPid(systemFocus, &owner) == .success, owner == pid { focused = systemFocus }
        }

        // 命中的字块、承载选区的文档、焦点输入框可能是不同节点。先检查两条父链的密码保护，再取任何文字。
        // GPU/Metal 终端（如 Ghostty）对 hit 节点的批量查询可能超时或不支持，此时应跳出当前链继续检查 focused，而非直接放弃。
        var candidates: [(element: AXUIElement, role: String)] = []
        for leaf in [hit, focused] {
            var current = leaf
            for _ in 0..<12 {
                guard !Task.isCancelled else { return .blocked }
                guard let node = current, !candidates.contains(where: { CFEqual($0.element, node) }) else { break }
                AXUIElementSetMessagingTimeout(node, timeout)
                var values: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(node, ancestryAttributes, [], &values) == .success,
                      let attrs = values as? [AnyObject], attrs.count == 4 else { break }
                let role = attrs[0] as? String ?? ""
                if role == kAXSecureTextFieldSubrole || attrs[1] as? String == kAXSecureTextFieldSubrole
                    || (attrs[3] as? NSNumber)?.boolValue == true { return .blocked }
                if let hit, CFEqual(node, hit), SelectionGestureFilter.isIgnoredChromeRole(role) { return .blocked }
                if role == kAXWindowRole || role == kAXApplicationRole { break }
                candidates.append((node, role))
                if role == "AXWebArea" { break }
                current = asElement(attrs[2])
            }
        }
        for node in candidates {
            guard !Task.isCancelled else { return .blocked }
            if let text = selectedText(of: node.element, role: node.role) { return .text(text) }
        }
        return .unavailable
    }

    /// 读取目标进程前台窗口的几何矩形（用于校验拖选前后窗口未移动或缩放，排除标题栏拖拽与缩放分栏）
    static func focusedWindowFrame(pid: pid_t) -> CGRect? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let win = asElement(attribute(kAXFocusedWindowAttribute, of: app))
            ?? asElement(attribute(kAXMainWindowAttribute, of: app)) else { return nil }
        AXUIElementSetMessagingTimeout(win, timeout)
        guard let posVal = attribute(kAXPositionAttribute, of: win), CFGetTypeID(posVal) == AXValueGetTypeID(),
              let szVal = attribute(kAXSizeAttribute, of: win), CFGetTypeID(szVal) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(szVal as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    /// 鼠标位置下元素的 AX 角色（判断目标是不是本机的文字元素；远程桌面、虚拟机画面在本机只是像素，没有文字元素）
    static func elementRole(pid: pid_t, at point: CGPoint) -> String? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        AXUIElementSetMessagingTimeout(element, timeout)
        return attribute(kAXRoleAttribute, of: element) as? String
    }

    /// 键盘焦点所在元素的 AX 角色（快捷键取词与回填时按焦点判断，而不是鼠标位置）
    static func focusedElement(pid: pid_t) -> AXUIElement? {
        guard pid > 0, AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        var focused = asElement(attribute(kAXFocusedUIElementAttribute, of: app))
        if focused == nil, let systemFocus = asElement(attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide())) {
            var owner: pid_t = 0
            if AXUIElementGetPid(systemFocus, &owner) == .success, owner == pid { focused = systemFocus }
        }
        return focused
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
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let menuBar = asElement(attribute(kAXMenuBarAttribute, of: app)) else { return .unavailable }
        AXUIElementSetMessagingTimeout(menuBar, timeout)
        guard let topItems = attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement], topItems.count > 1 else {
            return .unavailable
        }
        // macOS 标准菜单栏顺序为 Apple(0) / 应用(1) / 文件(2) / 编辑(3)，优先查编辑位以在 1 次遍历内命中
        let probeOrder = [3, 2, 4, 1].filter { $0 < topItems.count }
        for idx in probeOrder {
            let barItem = topItems[idx]
            AXUIElementSetMessagingTimeout(barItem, timeout)
            guard let menus = attribute(kAXChildrenAttribute, of: barItem) as? [AXUIElement],
                  let menu = menus.first else { continue }
            AXUIElementSetMessagingTimeout(menu, timeout)
            guard let items = attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] else { continue }
            for item in items.prefix(40) {
                AXUIElementSetMessagingTimeout(item, timeout)
                var values: CFArray?
                guard AXUIElementCopyMultipleAttributeValues(item, menuItemShortcutAttributes, [], &values) == .success,
                      let attrs = values as? [AnyObject], attrs.count == 3 else { continue }
                guard let cmdChar = attrs[0] as? String, cmdChar.uppercased() == commandKey.uppercased() else { continue }
                // 0 (kAXMenuItemModifierNone) 表示只按 ⌘；排除 ⇧⌘ / ⌥⌘ / ⌃⌘ 组合（如「粘贴并匹配样式」）与不带 ⌘ 的项
                let mods = (attrs[1] as? NSNumber)?.uint32Value ?? 0
                guard mods == 0 else { continue }
                let enabled = (attrs[2] as? NSNumber)?.boolValue ?? true
                return enabled ? .enabled(item) : .disabled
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

    private static func selectedText(of node: AXUIElement, role: String) -> String? {
        // 网页的选区能横跨多个文字节点。先解文档的 text marker，再试控件自身的普通选区。
        // marker 原样交还给同一节点解码，无需依赖较新 SDK 中的 AXWebConstants.h 或解析不透明对象。
        if let markers = attribute("AXSelectedTextMarkerRange", of: node),
           let text = string(for: markers, attribute: "AXStringForTextMarkerRange", of: node) { return text }
        if let text = nonblank(attribute(kAXSelectedTextAttribute, of: node) as? String) { return text }
        guard let value = attribute(kAXSelectedTextRangeAttribute, of: node), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length > 0 else { return nil }
        if let text = string(for: value, attribute: kAXStringForRangeParameterizedAttribute, of: node) { return text }
        // 有些原生文本框只给 UTF-16 选区和 AXValue。只在有非空选区时取值并截出选中的部分。
        guard role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXStaticTextRole,
              let fullText = attribute(kAXValueAttribute, of: node) as? String else { return nil }
        return nonblank(SelectionGestureFilter.selectedSubstring(in: fullText, range: NSRange(location: range.location, length: range.length)))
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

    private static func string(for range: CFTypeRef, attribute: String, of node: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(node, attribute as CFString, range, &value) == .success else { return nil }
        return nonblank(value as? String)
    }

    private static func nonblank(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
