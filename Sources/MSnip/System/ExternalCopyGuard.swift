import AppKit
import Carbon
import MSnipCore

/// 在事件分发给窗口之前，统一丢弃别的划词工具松手后自动发来的 `⌘C`。截图、贴图、历史预览、图片编辑和拼图都把
/// `⌘C` 当作「复制图片」，新增窗口也自动受保护。焦点能自己复制文字时放行，不影响这些工具在 Peekly 的文字窗口里取词。
@MainActor
enum ExternalCopyGuard {
    private static var state = AutomaticCopyPolicy()

    /// 应用启动时调用一次，监听随应用存在。
    static func install() {
        _ = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .leftMouseDragged, .leftMouseUp, .flagsChanged, .keyDown
        ]) { event in
            let discard = MainActor.assumeIsolated {
                shouldDiscard(event, responder: (event.window ?? NSApp.keyWindow)?.firstResponder)
            }
            return discard ? nil : event
        }
    }

    static func shouldDiscard(_ event: NSEvent, responder: NSResponder?) -> Bool {
        // 合成事件可能没有时间戳。有时间戳时按发生时间判断，主线程排队不会造成误差。
        let stamp = event.timestamp, time = stamp > 0 ? stamp : ProcessInfo.processInfo.systemUptime
        // 真实键盘和鼠标没有来源进程。
        let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) ?? 0
        let command = event.modifierFlags.contains(.command)
        var policy = state
        defer { state = policy }
        if source == 0, !command { policy.releaseKeyboardCommand() }
        switch event.type {
        case .leftMouseDown: policy.mouseDown(clickCount: event.clickCount)
        case .leftMouseDragged: policy.mouseDragged(at: time)
        case .leftMouseUp: policy.mouseUp(at: time)
        case .flagsChanged:
            let code = Int(event.keyCode)
            policy.modifiersChanged(command: command, isKeyboardCommandKey: source == 0
                && (code == kVK_Command || code == kVK_RightCommand), at: time)
        case .keyDown:
            guard source > 0, source != Int64(getpid()), Int(event.keyCode) == kVK_ANSI_C,
                  event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
                  policy.isAutomaticCopy(at: time), !isOtherMouseButtonDown, !copiesText(responder) else { return false }
            MSnipLog.info(.ui, "Ignored automatic copy from another app after a mouse selection")
            return true
        default: break
        }
        return false
    }

    /// 改键工具常把侧键映射成 `⌘C`，并截走侧键事件，只有 HID 层还记得它正按着。
    private static var isOtherMouseButtonDown: Bool {
        for number in UInt32(2)...7 {
            if let button = CGMouseButton(rawValue: number), CGEventSource.buttonState(.hidSystemState, button: button) { return true }
        }
        return false
    }

    private static func copiesText(_ responder: NSResponder?) -> Bool {
        if let live = responder as? LiveTextImageView { return live.hasSelection }
        return responder?.responds(to: #selector(NSText.copy(_:))) == true
    }
}
