import AppKit
import MSnipCore

/// 仅按来源应用标识在本机保存授权，不写入可导出的设置，也不记录窗口标题或选文。
@MainActor
final class SelectionAppRule {
    private let defaults: UserDefaults
    private let key: String

    init?(_ bundleID: String?, defaults: UserDefaults = .standard) {
        guard let id = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              SelectionGestureFilter.allowsClipboardBubbleFallback(forBundleID: id) else { return nil }
        self.defaults = defaults
        key = "Peekly.SelectionMenuCopy." + id
    }

    var enabled: Bool {
        get { defaults.object(forKey: key) as? Bool == true }
        set {
            if newValue { defaults.set(true, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }
}

extension TextTranslateWindowController {
    /// 绑定本次取词的来源。后续即使切换前台应用或复用固定小窗，也不能把授权给到其他应用。
    func configureSelectionRule(_ rule: SelectionAppRule?, name: String?, restoredMenuText: Bool) {
        selectionRule = nil
        guard let button = selectionRuleButton else { return }
        button.onClick = nil
        guard let rule, let name, !name.isEmpty, canEnableSelection?() == true,
              restoredMenuText || rule.enabled else { return }
        selectionRule = rule
        button.toolTip = L("管理 %@ 的增强划词", name)
        button.onClick = { [weak self, weak button] in
            guard let self, let button, self.selectionRule === rule, self.canEnableSelection?() == true else { return }
            let enabled = rule.enabled
            MSnipOptionPopover.shared.showSingleSelect(
                anchoredTo: button, dark: ResultWindowChrome.prefersDarkAppearance,
                headerTitle: L("%@ · 增强划词", name),
                headerSubtitle: L("临时复制的内容可能被剪贴板管理器记录。"),
                items: [
                    MSnipOptionItem(id: "read", title: L("仅读取选区"), isSelected: !enabled),
                    MSnipOptionItem(id: "menu", title: L("读不到选区时允许临时复制"), isSelected: enabled)
                ], minWidth: 250, maxWidth: 380,
                onDidClose: { [weak self] in self?.flushPendingAutoHeightIfNeeded() }
            ) { [weak self] _, item in
                guard let self, self.selectionRule === rule, self.canEnableSelection?() == true else { return }
                rule.enabled = item.id == "menu"
                self.syncSelectionRuleButton(name: name)
                self.relayoutContent()
            }
        }
        syncSelectionRuleButton(name: name)
    }

    private func syncSelectionRuleButton(name: String) {
        let enabled = selectionRule?.enabled == true
        selectionRuleButton.isToggledOn = enabled
        selectionRuleButton.title = enabled ? L("增强划词已开启") : L("增强划词…")
        selectionRuleButton.setAccessibilityLabel(L("%@ · %@", name, selectionRuleButton.title))
    }

    func refreshSelectionAvailability() {
        guard selectionRule != nil, canEnableSelection?() != true else { return }
        selectionRule = nil
        relayoutContent()
    }
}
