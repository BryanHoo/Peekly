import AppKit
import Carbon
import CoreGraphics
import Foundation
import MSnipCore

/// 双模全局快捷键管理器：
/// - 常规模式：零权限、零开销的 Carbon `RegisterEventHotKey`；
/// - 强制优先接管模式（按需开启、一键无副作用关闭）：`CGEventTap` 头部优先拦截，压过冲突应用与系统热键；未授辅助功能时自动回退 Carbon。
final class HotKeyManager {
    private static let signature: OSType = 0x4D53_4E50 // 'MSNP'

    var onTrigger: ((GlobalHotKeyAction) -> Void)?
    private(set) var isPriorityTapActive: Bool = false
    private(set) var failedActions: [GlobalHotKeyAction] = []

    // ID 0 留给暂存架的临时空格键，悬停结束立即归还，避免抢走前台应用的键盘焦点。
    private var previewKey: EventHotKeyRef?
    var onShelfPreview: (() -> Void)?

    @MainActor func setShelfPreviewEnabled(_ enabled: Bool) {
        let enabled = enabled && !InputEventAccess.shared.applicationReplaced
        if !enabled, let key = previewKey {
            UnregisterEventHotKey(key)
            previewKey = nil
        } else if enabled && previewKey == nil {
            let id = EventHotKeyID(signature: Self.signature, id: 0)
            RegisterEventHotKey(UInt32(kVK_Space), 0, id, GetApplicationEventTarget(), 0, &previewKey)
        }
    }

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private let priorityTap = InputEventTap(.hotKey)
    private var lastPriority = false
    var isTapSuspended: Bool { priorityTap.isSuspended }
    var onTapFallback: (@MainActor () -> Void)?

    init() {
        installCarbonHandler()
    }

    deinit {
        if let previewKey { UnregisterEventHotKey(previewKey) }
        unregisterAll()
        if let ref = eventHandlerRef {
            RemoveEventHandler(ref)
        }
    }

    /// 根据当前配置注册或卸载全部已启用的全局热键
    @MainActor func apply(config: AppConfig, allowTap: Bool = true) {
        unregisterAll()
        // 权限通知与设置刷新不能解除用户停用。用户重新打开总开关或优先接管时才重试。
        if !config.hotKeysEnabled || (config.forcePriorityHotKeys && !lastPriority) {
            priorityTap.resetSuspension()
        }
        lastPriority = config.forcePriorityHotKeys
        guard config.hotKeysEnabled, !InputEventAccess.shared.applicationReplaced else { return }

        if config.forcePriorityHotKeys && allowTap {
            var map: [KeyCombo: GlobalHotKeyAction] = [:]
            for action in GlobalHotKeyAction.allCases {
                if let combo = config.activeCombo(for: action) { map[combo] = action }
            }
            // 不拦截系统强制退出。监听失效时直接使用 Carbon，避免在同一回调中反复抢占。
            map.removeValue(forKey: KeyCombo(keyCode: UInt32(kVK_Escape), carbonModifiers: UInt32(optionKey | cmdKey)))
            let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
            if !map.isEmpty && priorityTap.start(mask: mask, onFallback: { [weak self] in
                self?.apply(config: config, allowTap: false)
                self?.onTapFallback?()
            }, handle: { [weak self] type, event in
                guard let self, type == .keyDown, let action = map[Self.combo(for: event)] else { return false }
                // 长按时消费重复事件，只在首次按下时交付动作。
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    self.priorityTap.enqueueIfCurrent { [weak self] in self?.onTrigger?(action) }
                }
                return true
            }) {
                isPriorityTapActive = true
                return
            }
            MSnipLog.warning(.hotkey, "Priority event tap unavailable; using Carbon hotkeys")
        }

        for (index, action) in GlobalHotKeyAction.allCases.enumerated() {
            guard let combo = config.activeCombo(for: action) else { continue }
            let hotKeyID = UInt32(index + 1)
            let eventID = EventHotKeyID(signature: Self.signature, id: hotKeyID)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                combo.keyCode,
                combo.carbonModifiers,
                eventID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[hotKeyID] = ref
            } else {
                if !failedActions.contains(action) { failedActions.append(action) }
                MSnipLog.warning(.hotkey, "RegisterEventHotKey failed action=\(action.rawValue) combo=\(combo.displayString) status=\(status)")
            }
        }
    }

    func unregisterAll() {
        priorityTap.stop()
        isPriorityTapActive = false
        failedActions.removeAll()
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
    }

    private func installCarbonHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == HotKeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                if hotKeyID.id == 0 {
                    DispatchQueue.main.async {
                        if manager.previewKey != nil { manager.onShelfPreview?() }
                    }
                    return noErr
                }
                let idx = Int(hotKeyID.id) - 1
                let actions = GlobalHotKeyAction.allCases
                guard actions.indices.contains(idx) else {
                    return OSStatus(eventNotHandledErr)
                }
                let action = actions[idx]
                DispatchQueue.main.async {
                    if manager.hotKeyRefs[UInt32(idx + 1)] != nil { manager.onTrigger?(action) }
                }
                return noErr
            },
            1,
            &eventType,
            userData,
            &eventHandlerRef
        )
    }

    private static func combo(for event: CGEvent) -> KeyCombo {
        let keyCode = UInt32(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        var carbonMods: UInt32 = 0
        if flags.contains(.maskControl)   { carbonMods |= UInt32(controlKey) }
        if flags.contains(.maskAlternate) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.maskShift)     { carbonMods |= UInt32(shiftKey) }
        if flags.contains(.maskCommand)   { carbonMods |= UInt32(cmdKey) }

        return KeyCombo(keyCode: keyCode, carbonModifiers: carbonMods)
    }
}
