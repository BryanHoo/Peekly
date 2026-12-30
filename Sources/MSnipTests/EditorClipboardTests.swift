import AppKit
import MSnipCore

@MainActor
private final class MockClipboardProjectionDriver: ClipboardProjectionDriver {
    var frontmostPID: pid_t = 4242
    var changeCount: Int = 100
    var writtenModes: [ClipboardProjectionMode] = []
    var onWrite: ((ClipboardProjectionMode, Bool, ClipboardConsumptionProbe?) -> Void)?
    var failWrite = false
    var syntheticCommandVCount = 0
    var pendingProbes: [@MainActor (EditorFocusClassification) -> Void] = []
    var scheduledItems: [(delay: TimeInterval, work: DispatchWorkItem)] = []

    func isEditorFrontmost(pid: pid_t) -> Bool { pid == frontmostPID }
    func pasteboardChangeCount() -> Int { changeCount }

    func writeProjection(mode: ClipboardProjectionMode, transient: Bool, probe: ClipboardConsumptionProbe?) -> Int {
        changeCount += 1
        if failWrite { return -1 }
        writtenModes.append(mode)
        onWrite?(mode, transient, probe)
        return changeCount
    }

    func postSyntheticCommandV() { syntheticCommandVCount += 1 }

    func startAsyncFocusProbe(pid: pid_t, completion: @escaping @MainActor (EditorFocusClassification) -> Void) {
        pendingProbes.append(completion)
    }

    func scheduleDelay(_ seconds: TimeInterval, action: @escaping @MainActor () -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        scheduledItems.append((seconds, work))
        return work
    }

    func resolveLatestProbe(_ focus: EditorFocusClassification) {
        guard !pendingProbes.isEmpty else { return }
        let fn = pendingProbes.removeLast()
        fn(focus)
    }

    func fireNextTimer() {
        while !scheduledItems.isEmpty {
            let item = scheduledItems.removeFirst()
            if !item.work.isCancelled {
                item.work.perform()
                return
            }
        }
    }
}

@MainActor
func testAsyncEditorClipboardProjectionStateMachine(sampleImage: CGImage) {
    testClipboardHistoryReads(sampleImage)
    testClipboardPasteTiming(sampleImage)
    let editorPID: pid_t = 4242
    let editorBID = "com.google.antigravity"

    // 7cbde14、38ba245：菜单复制不会触发按键监听。无论发生在按键前、复核前或复核中，迟到的焦点结果都应作废。
    for phase in 0...2 {
        for focus in [EditorFocusClassification.terminal, .indeterminate, .nonTerminalInput] {
            let drv = MockClipboardProjectionDriver()
            let mgr = SmartClipboardProjectionManager(testDriver: drv)
            mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
            let version = drv.changeCount + 1
            if phase == 0 { drv.changeCount = version }
            mgr.driveEditorCommandV()
            if phase == 1 { drv.changeCount = version }
            drv.fireNextTimer()
            if phase == 2 { drv.changeCount = version }
            while !drv.pendingProbes.isEmpty { drv.resolveLatestProbe(focus) }
            check(drv.changeCount == version && drv.syntheticCommandVCount == 0, "焦点复核不能覆盖用户复制 \(phase) \(focus)")
        }
    }

    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        mgr.driveEditorCommandV()
        mgr.stopEditorMonitoring()
        drv.resolveLatestProbe(.terminal)
        drv.fireNextTimer()
        check(drv.syntheticCommandVCount == 0 && mgr.currentProjectionMode == .imageOnly && mgr.beginTransientPasteboardBorrow(),
              "撤销权限时应取消待补发的粘贴，保留剪贴板里的截图")
        mgr.endTransientPasteboardBorrow(restoreOwnedProjection: false)
        mgr.driveEditorFocusChanged()
        mgr.driveEditorCommandV()
        check(drv.pendingProbes.isEmpty, "停用后迟到的焦点和按键回调不能重启补贴")
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID)
        drv.resolveLatestProbe(.terminal)
        mgr.stopEditorMonitoring()
        check(mgr.currentProjectionMode == .imageOnly && mgr.beginTransientPasteboardBorrow(),
              "不能再监听焦点时要收回编辑器的临时路径，防止贴进代码区")
        mgr.endTransientPasteboardBorrow(restoreOwnedProjection: false)
    }

    // 1) 切进内置终端后在异步探测返回前立刻按 ⌘V：探测命中终端时应升格路径并补发 1 次合成 ⌘V，不吞首贴
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        check(mgr.currentProjectionMode == .imageOnly && drv.pendingProbes.count == 1, "切入编辑器应先投影纯净图像并启动异步探测")
        mgr.driveEditorCommandV()
        drv.resolveLatestProbe(.terminal)
        check(mgr.currentProjectionMode == .terminalImageAndPath && drv.syntheticCommandVCount == 1,
              "切进内置终端后立即按 ⌘V，后台探测命中终端应立刻补发一次合成 ⌘V")
        drv.fireNextTimer()
        check(drv.syntheticCommandVCount == 1, "已由异步探测补发的首次粘贴不应再被 120ms 兜底重复粘贴")
    }

    // 立即确认焦点和延迟复核两条路径都不能在写入失败后继续补粘贴。
    for delayed in [false, true] {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        if delayed { drv.resolveLatestProbe(.indeterminate) }
        mgr.driveEditorCommandV()
        if delayed { drv.fireNextTimer() }
        drv.failWrite = true
        drv.resolveLatestProbe(.terminal)
        check(drv.syntheticCommandVCount == 0 && mgr.currentProjectionMode == .imageOnly,
              "写入终端路径失败时不得补发 ⌘V 或继续持有路径投影")
    }

    // 2) 离开终端切回代码区：焦点变化瞬间应立即撤掉旧路径，避免立即按 ⌘V 把路径插进源码
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.terminal)
        check(mgr.currentProjectionMode == .terminalImageAndPath, "终端焦点确认后应处于路径投影模式")
        mgr.driveEditorFocusChanged()
        check(mgr.currentProjectionMode == .imageOnly, "离开终端收到焦点变更时应同步撤掉旧路径并回到纯净图像")
        mgr.driveEditorCommandV()
        drv.resolveLatestProbe(.nonTerminalInput)
        drv.fireNextTimer()
        check(mgr.currentProjectionMode == .imageOnly && drv.syntheticCommandVCount == 0,
              "切回代码区后即使立即按 ⌘V 也绝不应把截图路径插进源码")
    }

    // 3) 已确认处于普通输入框时按 ⌘V，若 120ms 后的后台 AX 复核超时（.indeterminate）绝不补贴路径
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.nonTerminalInput)
        mgr.driveEditorCommandV()
        drv.fireNextTimer()
        drv.resolveLatestProbe(.indeterminate)
        check(mgr.currentProjectionMode == .imageOnly && drv.syntheticCommandVCount == 0 && mgr.currentEditorFocus == .nonTerminalInput,
              "已确认普通输入框的 AX 复核超时应保持 .nonTerminalInput 且绝不补贴路径")
    }

    // 4) 120ms 兜底进入后台复核飞行途中，用户按 ⌘C / ⌘X 应立即取消该补粘贴复核
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.indeterminate)
        mgr.driveEditorCommandV()
        drv.fireNextTimer() // 120ms 计时器触发，发起飞行中的后台复核探测
        check(drv.pendingProbes.count == 1, "120ms 兜底应发起后台复核探测")
        mgr.driveEditorCopyOrCut()
        drv.resolveLatestProbe(.terminal)
        check(mgr.currentProjectionMode == .imageOnly && drv.syntheticCommandVCount == 0,
              "复制或剪切应立即取消正在飞行的补粘贴复核，绝不覆写剪贴板或补发 ⌘V")
    }

    // 5) 剪贴板借用打断正在飞行的路径回落复核时，归还后仍应恢复并完成路径回落
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.indeterminate)
        mgr.driveEditorCommandV()
        drv.fireNextTimer() // 120ms 兜底
        drv.resolveLatestProbe(.indeterminate) // 升格路径、补发 ⌘V 并挂起 220ms 回落
        check(mgr.currentProjectionMode == .terminalImageAndPath && drv.syntheticCommandVCount == 1, "不透明编辑器兜底应升格路径并挂起回落")
        drv.fireNextTimer() // 220ms 计时器触发，进入飞行中的回落复核探测
        check(drv.pendingProbes.count == 1, "220ms 回落计时器触发后应进入异步复核阶段")
        check(mgr.beginTransientPasteboardBorrow(), "借用剪贴板应识别当前归属权")
        check(mgr.endTransientPasteboardBorrow(restoreOwnedProjection: true), "借用结束须确认已恢复截图投影")
        drv.fireNextTimer() // 归还后重新调度的 220ms 回落计时器
        drv.resolveLatestProbe(.indeterminate)
        check(mgr.currentProjectionMode == .imageOnly, "剪贴板借用结束后应恢复未完成的路径回落并回到纯净图像")
        check(mgr.beginTransientPasteboardBorrow() && !mgr.endTransientPasteboardBorrow(restoreOwnedProjection: false),
              "未重挂投影时不能报告还原成功")
    }

    // 取词期间切换应用时，即使剪贴板版本已变化，也不能把终端路径覆盖到新内容上。
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        check(mgr.beginTransientPasteboardBorrow(), "取词前应持有截图")
        drv.changeCount += 1
        let userCopy = drv.changeCount
        mgr.driveEditorActivated(pid: 7, bundleID: "com.apple.Terminal")
        check(drv.changeCount == userCopy && !mgr.endTransientPasteboardBorrow(restoreOwnedProjection: false),
              "借用期间切换应用不得抢回用户刚复制的内容")
    }
}

/// 模拟历史工具：每次剪贴板内容有变化就读取图片，包括标成临时的项目。
/// 真实数据提供器只连接到独立剪贴板，计时器、前台进程和按键由测试驱动控制。
@MainActor
private func testClipboardHistoryReads(_ image: CGImage) {
    let board = NSPasteboard(name: .init("MSnipClipboardHistory-\(UUID().uuidString)"))
    defer { board.clearContents(); board.releaseGlobally() }
    let driver = MockClipboardProjectionDriver()
    driver.onWrite = { mode, transient, probe in
        ClipboardImagePromise.write(cgImage: image, scaleFactor: 2, to: board, mode: mode, transient: transient, probe: probe)
    }
    let manager = SmartClipboardProjectionManager(testDriver: driver)
    manager.driveEditorActivated(pid: driver.frontmostPID, bundleID: "com.anysphere.cursor", image: image)
    driver.resolveLatestProbe(.nonTerminalInput)
    let version = board.changeCount
    for type in [NSPasteboard.PasteboardType.png, .tiff] {
        check(board.data(forType: type) != nil, "历史工具应能读取承诺的图片格式")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        driver.fireNextTimer()
        check(board.changeCount == version && driver.writtenModes == [.imageOnly],
              "历史工具读取图片后不能重新写入同一张截图")
    }
    check(driver.syntheticCommandVCount == 0 && driver.scheduledItems.isEmpty, "读取图片不能触发按键或排队重写")

    // 历史工具已经预读过图片。用户实际粘贴时，只有明确的内置终端才能补贴。
    manager.driveEditorFocusChanged()
    manager.driveEditorCommandV()
    driver.resolveLatestProbe(.terminal)
    driver.fireNextTimer()
    check(manager.currentProjectionMode == .terminalImageAndPath && driver.syntheticCommandVCount == 1,
          "历史工具预读后，切到内置终端立即粘贴仍应补发且只补一次")
    manager.driveEditorFocusChanged()
    driver.resolveLatestProbe(.indeterminate)
    let beforePaste = board.changeCount
    _ = board.data(forType: .png)
    manager.driveEditorCommandV()
    driver.fireNextTimer()
    driver.resolveLatestProbe(.indeterminate)
    check(board.changeCount == beforePaste && driver.syntheticCommandVCount == 1,
          "图片已经兑现且焦点仍不明确时，不能误把路径贴进聊天框")

    manager.driveEditorFocusChanged()
    manager.driveEditorCommandV()
    _ = board.data(forType: .tiff)
    driver.resolveLatestProbe(.terminal)
    driver.fireNextTimer()
    check(driver.syntheticCommandVCount == 1, "粘贴后目标已取走图片，不能再补贴一次")

    manager.driveEditorActivated(pid: 0, bundleID: "org.example.browser", image: image)
    let plainVersion = board.changeCount
    _ = board.data(forType: .png)
    manager.driveEditorActivated(pid: driver.frontmostPID, bundleID: "com.microsoft.VSCode")
    driver.resolveLatestProbe(.nonTerminalInput)
    check(board.changeCount == plainVersion, "从普通应用切换到编辑器时仍是纯图片，无需重写剪贴板")
    manager.driveEditorActivated(pid: 0, bundleID: "com.apple.finder")
    check(manager.currentProjectionMode == .imageAndFileURL && board.types?.contains(.fileURL) == true,
          "切到访达时仍应提供文件")
    manager.driveEditorActivated(pid: 0, bundleID: "com.apple.Terminal")
    check(manager.currentProjectionMode == .terminalImageAndPath && board.types?.contains(.string) == true,
          "切到独立终端时仍应提供路径")
}

@MainActor
private func testClipboardPasteTiming(_ image: CGImage) {
    let board = NSPasteboard(name: .init("MSnipClipboardTiming-\(UUID().uuidString)"))
    defer { board.clearContents(); board.releaseGlobally() }
    let driver = MockClipboardProjectionDriver()
    driver.onWrite = { mode, transient, probe in
        ClipboardImagePromise.write(cgImage: image, scaleFactor: 2, to: board, mode: mode, transient: transient, probe: probe)
    }
    let manager = SmartClipboardProjectionManager(testDriver: driver)
    func copy() {
        manager.driveEditorActivated(pid: driver.frontmostPID, bundleID: "com.microsoft.VSCode", image: image)
    }

    // 粘贴目标先向系统取图，全局按键回调后到主线程。
    copy()
    let keyTime = DispatchTime.now().uptimeNanoseconds
    _ = board.data(forType: .png)
    manager.driveEditorCommandV(at: keyTime)
    driver.resolveLatestProbe(.terminal)
    driver.fireNextTimer()
    check(driver.syntheticCommandVCount == 0, "实际按键后已取图，不能因交付较晚而判为历史预读")

    copy()
    driver.resolveLatestProbe(.indeterminate)
    _ = board.data(forType: .png)
    manager.driveEditorCommandV()
    driver.fireNextTimer()
    driver.resolveLatestProbe(.terminal)
    check(driver.syntheticCommandVCount == 1, "预读后定时复核确认终端时也能贴路径")

    copy()
    driver.resolveLatestProbe(.indeterminate)
    manager.driveEditorCommandV()
    driver.fireNextTimer()
    _ = board.data(forType: .png)
    driver.resolveLatestProbe(.terminal)
    check(driver.syntheticCommandVCount == 1 && manager.currentProjectionMode == .imageOnly,
          "焦点复核期间读过图片，不再写入或补发")

    copy()
    driver.resolveLatestProbe(.nonTerminalInput)
    _ = board.data(forType: .png)
    check(manager.beginTransientPasteboardBorrow(), "预读后仍然持有剪贴板")
    manager.driveEditorCommandV()
    check(manager.endTransientPasteboardBorrow(restoreOwnedProjection: true), "借用后应还原图片")
    let version = board.changeCount
    _ = board.data(forType: .png)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    driver.fireNextTimer()
    check(board.changeCount == version && driver.pendingProbes.isEmpty && driver.syntheticCommandVCount == 1,
          "归还后再次预读不能重写，借用期间的按键也不能补发")

    check(manager.beginTransientPasteboardBorrow(), "后续借用应独立生效")
    copy()
    let replacement = board.changeCount
    check(!manager.endTransientPasteboardBorrow(restoreOwnedProjection: true) && board.changeCount == replacement,
          "借用期间新复制的截图不能被旧请求再次写入")
    manager.driveEditorCommandV()
    driver.failWrite = true
    driver.resolveLatestProbe(.terminal)
    driver.fireNextTimer()
    check(driver.syntheticCommandVCount == 1, "路径写入失败时不能补发粘贴")
}
