import AppKit

/// 第三方输入法（OpenVanilla 实测层级 102）在自己的进程里按 kCGPopUpMenuWindowLevel 附近的层级画候选窗；
/// 编辑文字期间面板降到它下方一级，仍高于菜单栏与 Dock，编辑结束恢复原层级，否则候选窗被遮住。
class InputMethodAwarePanel: NSPanel {
    private var levelBeforeTextEditing: NSWindow.Level?

    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        let belowCandidateWindows = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue - 1)
        if firstResponder is NSText {
            if level > belowCandidateWindows {
                levelBeforeTextEditing = level
                level = belowCandidateWindows
            }
        } else if let saved = levelBeforeTextEditing {
            levelBeforeTextEditing = nil
            level = saved
        }
        return accepted
    }
}
