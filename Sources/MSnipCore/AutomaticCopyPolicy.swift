import Foundation

/// 划词工具在拖选或双击后合成的 ⌘C 会结束截图或覆盖剪贴板。
/// 合成事件也可能改变系统的按键状态，因此依据窗口收到的事件区分自动复制与键盘操作。
package struct AutomaticCopyPolicy {
    /// 划词工具通常先读辅助功能选区，失败后才发 `⌘C`，常见 0.1–0.6 秒，留出余量。
    private static let watchSeconds: TimeInterval = 1.0
    /// 工具合成的 ⌘ 与 C 几乎同时到达，人按住 ⌘ 再按 C 至少隔几十毫秒。
    private static let chordSeconds: TimeInterval = 0.04

    /// 最近一次拖拽或双击的结束时间。拖完马上又单击时不清除，前一次拖拽引来的 `⌘C` 可能还在路上。
    private var selectedAt: TimeInterval = -1
    private var isSelecting = false
    /// 窗口实际收到 ⌘ 按下事件的时间，只带 ⌘ 标记的合成 `⌘C` 不会产生这个事件。
    private var commandPressedAt: TimeInterval = -1
    /// 无论在松手前还是松手后按下键盘上的 ⌘，都要放行改键工具转发的 C。
    private var keyboardCommandHeld = false

    package init() {}

    package mutating func mouseDown(clickCount: Int) { isSelecting = clickCount >= 2 }

    package mutating func mouseDragged(at time: TimeInterval) {
        isSelecting = true
        selectedAt = time
    }

    package mutating func mouseUp(at time: TimeInterval) {
        if isSelecting { selectedAt = time }
        isSelecting = false
    }

    /// 来自键盘或鼠标的操作不带 ⌘，说明 ⌘ 已松开，即使松开时焦点在别的应用。
    package mutating func releaseKeyboardCommand() { keyboardCommandHeld = false; commandPressedAt = -1 }

    /// 合成按键会让系统误记 ⌘，随后按 Shift 等键也可能带上 ⌘ 标记，所以键盘状态只认 ⌘ 键本身。
    package mutating func modifiersChanged(command: Bool, isKeyboardCommandKey: Bool, at time: TimeInterval) {
        guard command else { commandPressedAt = -1; return }
        if commandPressedAt < 0 { commandPressedAt = time }
        if isKeyboardCommandKey { keyboardCommandHeld = true }
    }

    /// 只用于来自其他进程的 `⌘C`。键盘和虚拟键盘驱动（如 Karabiner）的事件没有来源进程，永远放行。
    package func isAutomaticCopy(at time: TimeInterval) -> Bool {
        guard !keyboardCommandHeld, (0..<Self.watchSeconds).contains(time - selectedAt) else { return false }
        return commandPressedAt < selectedAt || time - commandPressedAt < Self.chordSeconds
    }
}
