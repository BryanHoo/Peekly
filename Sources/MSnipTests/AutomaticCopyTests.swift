import CoreGraphics
import Foundation
import MSnipCore

func testAutomaticCopyPolicy() {
    /// 9 秒按下、10 秒松手的一次操作，`drag` 为空表示没有拖动。
    func after(drag: TimeInterval? = 9.9, clicks: Int = 1, _ more: (inout AutomaticCopyPolicy) -> Void = { _ in }) -> AutomaticCopyPolicy {
        var policy = AutomaticCopyPolicy()
        policy.mouseDown(clickCount: clicks)
        if let drag { policy.mouseDragged(at: drag) }
        policy.mouseUp(at: 10)
        more(&policy)
        return policy
    }
    for delay in [0, 0.008, 0.249, 0.25, 0.4, 0.6, 0.8, 0.99] {
        check(after().isAutomaticCopy(at: 10 + delay), "拖拽松手 \(delay) 秒后，划词工具发来的 ⌘C 应丢弃")
    }
    check(!after().isAutomaticCopy(at: 11) && !after().isAutomaticCopy(at: 60), "松手 1 秒后恢复接受其他应用发来的复制")
    check(!AutomaticCopyPolicy().isAutomaticCopy(at: 5), "没有操作过鼠标时不拦截")
    check(!after(drag: nil).isAutomaticCopy(at: 10.3), "普通单击不会触发划词")
    check(after(drag: nil, clicks: 2).isAutomaticCopy(at: 10.3), "快速点两下也会触发划词")
    check(after { $0.mouseDown(clickCount: 1); $0.mouseUp(at: 10.25) }.isAutomaticCopy(at: 10.35), "拖完马上点工具栏，迟到的 ⌘C 仍应丢弃")
    check(!after { $0.mouseDown(clickCount: 1); $0.mouseUp(at: 10.9) }.isAutomaticCopy(at: 11.1), "之后的单击不能延长上一次拖拽的保护时间")
    check(after { $0.mouseDown(clickCount: 1); $0.mouseDragged(at: 12) }.isAutomaticCopy(at: 12.01), "拖拽途中也应丢弃")

    func command(_ time: TimeInterval, keyboard: Bool = false) -> (inout AutomaticCopyPolicy) -> Void {
        { $0.modifiersChanged(command: true, isKeyboardCommandKey: keyboard, at: time) }
    }
    check(!after(command(10.4)).isAutomaticCopy(at: 10.5), "远程控制或改键工具里有人按住 ⌘ 再按 C，应立即生效")
    check(!after { command(10.4)(&$0); command(10.49)(&$0) }.isAutomaticCopy(at: 10.5), "按住 ⌘ 时再按其他修饰键，仍从 ⌘ 按下时算起")
    check(after(command(10.495)).isAutomaticCopy(at: 10.5), "工具连同 ⌘ 一起合成时仍应丢弃")
    check(after(command(9.2)).isAutomaticCopy(at: 10.5), "松手前遗留的 ⌘ 状态不能证明是用户在复制")
    check(after { command(10.4)(&$0); $0.modifiersChanged(command: false, isKeyboardCommandKey: false, at: 10.45) }
        .isAutomaticCopy(at: 10.5), "⌘ 已松开后应恢复拦截")
    check(!after(command(9.2, keyboard: true)).isAutomaticCopy(at: 10.01), "键盘上的 ⌘ 正按着时，改键工具转发的 C 应立即生效")
    check(!after {
        command(9.2, keyboard: true)(&$0)
        $0.modifiersChanged(command: false, isKeyboardCommandKey: false, at: 10)
    }.isAutomaticCopy(at: 10.01), "外部工具合成的修饰键释放不能清除物理 ⌘")
    check(after { command(9.2, keyboard: true)(&$0); $0.releaseKeyboardCommand() }.isAutomaticCopy(at: 10.01), "键盘上的 ⌘ 松开后应恢复拦截")
}

func testSelectionTrigger() {
    typealias Read = SelectionReading
    let word = Read.text("划词", range: NSRange(location: 0, length: 2))
    let next = Read.text("划词", range: NSRange(location: 8, length: 2))
    func step(_ before: Read, _ after: Read, clicks: Int = 1, final: Bool = true,
              differentElement: Bool = false) -> SelectionBubbleStep {
        var inspection = SelectionBubbleInspection(before: before, clickCount: clicks)
        return inspection.step(after, differentElement: differentElement, final: final,
                               menuCopyAllowed: true, terminalCopyAvailable: false)
    }
    check(step(.empty, word, final: false) == .show, "新选中的短词第一次读到就展示")
    check(step(word, next) == .show, "同一单词出现在不同范围也要触发")
    check(step(word, word, differentElement: true) == .show, "不同文本框同一范围的相同文字也要触发")
    let firstLine = CGRect(x: 90, y: 300, width: 40, height: 18)
    let secondLine = firstLine.offsetBy(dx: 0, dy: 22)
    check(step(.text("x", bounds: firstLine), .text("x", bounds: secondLine)) == .show, "网页只返回字框时能区分同词")
    check(step(word, word, final: false) == .retry && step(word, word) == .stop, "旧选区重试后不应模拟复制")
    check(step(word, word, clicks: 2) == .show && step(word, word, clicks: 3) == .show, "双击三击允许重新选中原词")
    check(step(.blocked, word) == .stop && step(word, .blocked, final: false) == .stop, "任一端命中受保护控件都停止")
    check(step(word, .empty, final: false) == .retry && step(word, .empty) == .stop, "明确无选区不得触发复制")
    check(step(word, .unavailable) == .stop, "按下时已有选区，松手后选区消失不能触发复制")
    check(Read.empty.textAfterMenuCopy("旧") == nil && Read.blocked.textAfterMenuCopy("旧") == nil,
          "菜单返回时选区已清空或受到保护，不显示复制结果")
    check(word.textAfterMenuCopy("旧") == "划词" && Read.unavailable.textAfterMenuCopy("副本") == "副本",
          "拷贝后复核优先采用原生选区，仍不可读时才用副本")
    check(step(.unavailable, .unavailable, final: false) == .retry && step(.unavailable, .unavailable) == .copyFromMenu,
          "辅助功能确实不可用才允许进一步判断剪贴板")
    func inspect(_ reads: [Read], before: Read = .empty, clicks: Int = 1,
                 menu: Bool = true, terminalCopy: Bool = false) -> [SelectionBubbleStep] {
        var inspection = SelectionBubbleInspection(before: before, clickCount: clicks)
        var steps: [SelectionBubbleStep] = []
        for (delay, read) in zip(SelectionBubbleInspection.delaysMS, reads) {
            let result = inspection.step(read, differentElement: false, final: delay == SelectionBubbleInspection.delaysMS.last,
                                         menuCopyAllowed: menu, terminalCopyAvailable: terminalCopy)
            steps.append(result)
            if result != .retry { break }
        }
        return steps
    }
    let missing = [Read.unavailable, .unavailable, .unavailable]
    for clicks in 1...3 {
        check(inspect(missing, clicks: clicks) == [.retry, .retry, .copyFromMenu], "三次原生取词均不可用才可尝试菜单")
        check(inspect(missing, clicks: clicks, menu: false).last == .stop, "无法核实目标时禁止复制")
        check(inspect(missing, clicks: clicks, terminalCopy: true).last == .terminalCopy, "终端已复制就不再点菜单")
        check(inspect(missing, before: word, clicks: clicks).last == .stop, "原选区消失时不得再次复制")
    }
    for i in missing.indices {
        var reads = missing
        reads[i] = .empty
        check(inspect(reads).last == .stop, "任一次明确空选区都禁止主动复制")
        check(inspect(reads, terminalCopy: true).last == .terminalCopy, "自绘终端可接受本次自动复制")
        reads[i] = .blocked
        check(inspect(reads, terminalCopy: true).last == .stop, "受保护的选区必须立即停止")
    }
    check(inspect([.empty, word], terminalCopy: true) == [.retry, .show]
          && inspect([.unavailable, .empty, word], terminalCopy: true) == [.retry, .retry, .show],
          "即使终端已经复制，仍优先采用迟到的原生选区")
    check(inspect([word, .unavailable, .empty], before: word, terminalCopy: true) == [.retry, .retry, .stop],
          "旧选区消失不能认领自动复制")
    check(SelectionGestureFilter.shouldInspect(dragDistance: 80, durationSeconds: 15, clickCount: 1, hasDisqualifyingModifiers: false)
          && SelectionGestureFilter.isValidBubbleSelection(String(repeating: "字", count: 16_000)), "终端长选区允许较慢的拖选")
    check(SelectionGestureFilter.trimmingTrailingLineSpaces(in: "  中文  \r\n\tcode\t\n  ✅  ") == "  中文\r\n\tcode\n  ✅",
          "终端清理行尾补白时应保留缩进和原有换行")
}
