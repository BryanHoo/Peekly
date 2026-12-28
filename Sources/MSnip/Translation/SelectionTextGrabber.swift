import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation
import MSnipCore

/// 划词取词与译文回填引擎：
/// - 第一层：零剪贴板污染的辅助功能 API（`kAXSelectedTextAttribute` 与参数化选区范围）直接读取选中文本；
/// - 第二层：针对不完整暴露 AX 选区的浏览器 / Electron / PDF，暂存剪贴板后点应用菜单「拷贝」并无损还原原剪贴板
///   （若剪贴板正归 `SmartClipboardProjectionManager` 延迟截图所有，直接走借用重挂通道，不触发整图 PNG 编码）；
///   只有目标是文字元素或已知终端 / 编辑器时才改发带内部标记的 `⌘C` / `⌘V`：远程桌面、虚拟机会把合成按键转发成裸字符（#27）；
/// - 安全护栏：跳过密码输入框（`AXSecureTextField`）及密码管理器进程，日志只记方式与状态，绝不记录文本内容。
@MainActor
enum SelectionTextGrabber {
    struct GrabResult {
        let text: String?
        let sourceApp: NSRunningApplication?
        let needsAccessibilityHint: Bool
        /// 读不到选区，且目标不是文字元素（远程桌面、虚拟机画面），没有发 `⌘C`
        var copyBlocked = false
        var restoredMenuText = false
    }

    /// 等 `⌘C` 写入剪贴板的时长；超时后再观察 `lateCopyWatchSeconds`，迟到的写入也要把原剪贴板还原回去
    private nonisolated static let copyWaitSeconds: Double = 0.5
    private nonisolated static let lateCopyWatchSeconds: Double = 1.0

    /// 一次取词（含剪贴板还原）还没结束。期间再触发会让两次 `⌘C` 交错，后一次把前一次复制的选中文字当成「原剪贴板」还原回去
    private(set) static var isBusy = false
    private static var copyMonitors: [Any] = []
    private static var otherCopyRequested = false

    /// 取词前先占位，返回 false 表示上一次还没结束，这次触发应忽略
    static func reserve() -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        return true
    }

    static func currentExternalFrontmostApp() -> NSRunningApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return app
    }

    /// 调用前须 `reserve()` 成功；返回时占位已释放，或交给迟到写入的观察任务释放
    static func grabSelection(preferredFrontApp: NSRunningApplication? = nil) async -> GrabResult {
        var releaseOnReturn = true
        defer { if releaseOnReturn { isBusy = false } }
        let frontApp = preferredFrontApp ?? currentExternalFrontmostApp()
        guard AXIsProcessTrusted() else {
            return GrabResult(text: nil, sourceApp: frontApp, needsAccessibilityHint: frontApp != nil)
        }
        if TextTranslationPipeline.isSensitiveBundleID(frontApp?.bundleIdentifier) {
            MSnipLog.info(.translation, "Selection grab skipped for sensitive app")
            return GrabResult(text: nil, sourceApp: frontApp, needsAccessibilityHint: false)
        }

        // 第 1 层：直接通过 AX 读取选中文本（不触碰剪贴板）
        guard let frontApp else { return GrabResult(text: nil, sourceApp: nil, needsAccessibilityHint: false) }
        let probe = await SelectionAXReader.read(
            pid: frontApp.processIdentifier, trimTrailingLineSpaces: ClipboardTerminalAdapter.isTerminalBundleID(frontApp.bundleIdentifier)
        )
        switch probe.selection {
        case .blocked:
            return GrabResult(text: nil, sourceApp: frontApp, needsAccessibilityHint: false)
        case .text(let text, _, _):
            return GrabResult(text: text, sourceApp: frontApp, needsAccessibilityHint: false)
        case .empty, .unavailable:
            break
        }

        // 快捷键取词按键盘焦点判断：焦点不是文字元素（远程桌面、虚拟机画面）时不发 ⌘C，否则远端会被打出 `c` 替换掉选中的文字
        let pid = frontApp.processIdentifier
        let command = await planClipboardCommand(pid: pid, bundleID: frontApp.bundleIdentifier, commandKey: "C")
        // 等待 AX 的期间用户可能已切换应用，复制只能发给本次请求的前台应用。
        guard currentExternalFrontmostApp()?.processIdentifier == pid else {
            return GrabResult(text: nil, sourceApp: nil, needsAccessibilityHint: false)
        }
        if command.plan == .skip {
            let blocked = command.menu.availability != .disabled
            if blocked { MSnipLog.info(.translation, "Selection grab skipped synthetic ⌘C: focus is not a text element") }
            return GrabResult(text: nil, sourceApp: frontApp, needsAccessibilityHint: false, copyBlocked: blocked)
        }
        let copied = await copyViaControlledCommand(command, target: frontApp)
        releaseOnReturn = !copied.watchingLateCopy
        return GrabResult(text: copied.text, sourceApp: frontApp, needsAccessibilityHint: false,
                          restoredMenuText: copied.restoredMenuText && probe.permitsMenuCopy)
    }

    private struct ClipboardCommand {
        let plan: SelectionGestureFilter.ClipboardCommandPlan
        let menu: SelectionAXReader.MenuItemProbe
    }

    /// 仅在用户主动取词或回填时，按键盘焦点判断能否合成按键。
    private static func planClipboardCommand(pid: pid_t, bundleID: String?, commandKey: String) async -> ClipboardCommand {
        let (probe, role) = await Task.detached(priority: .userInitiated) { () -> (SelectionAXReader.MenuItemProbe, String?) in
            let probe = SelectionAXReader.probeMenuItem(pid: pid, commandKey: commandKey)
            return (probe, SelectionAXReader.focusedElementRole(pid: pid))
        }.value
        let allowsKeystroke = SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: bundleID, targetRole: role)
        let plan = SelectionGestureFilter.clipboardCommandPlan(menu: probe.availability, allowsKeystroke: allowsKeystroke)
        return ClipboardCommand(plan: plan, menu: probe)
    }

    /// 将译文回填到呼出前的前台应用选区/光标处：写入剪贴板 → 激活原应用 → 点它的「粘贴」菜单项；
    /// 没有菜单项时只对文字元素或终端 / 编辑器发带标记的 `⌘V`，其余情况（远程桌面、虚拟机）提示用户手动粘贴
    @discardableResult
    static func pasteBack(text: String, to targetApp: NSRunningApplication?, onCompleted: (() -> Void)? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let app = targetApp, !app.isTerminated, AXIsProcessTrusted() else {
            return false
        }
        ClipboardAndSave.copyText(text)
        let count = NSPasteboard.general.changeCount
        let pid = app.processIdentifier
        let originalFocus = Task.detached(priority: .userInitiated) { SelectionAXReader.focusedElement(pid: pid) }
        app.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
            Task { @MainActor in
                let command = await planClipboardCommand(
                    pid: app.processIdentifier, bundleID: app.bundleIdentifier, commandKey: "V"
                )
                defer { onCompleted?() }
                // 激活应用和查找菜单都可能超时。用户切换了窗口或重新复制后，不再模拟粘贴。
                let focus = await originalFocus.value
                let current = await Task.detached(priority: .userInitiated) { SelectionAXReader.focusedElement(pid: pid) }.value
                guard NSPasteboard.general.changeCount == count else { return }
                guard !Task.isCancelled, currentExternalFrontmostApp()?.processIdentifier == pid,
                      let focus, let current, CFEqual(focus, current) else { showManualPasteHint(); return }
                switch command.plan {
                case .menuPress, .menuPressThenKey:
                    // 点菜单无法从剪贴板确认是否贴上；超时也可能已经贴上，所以不再补发 ⌘V，以免贴两遍
                    if let item = command.menu.item, SelectionAXReader.pressMenuItem(item) { break }
                    showManualPasteHint()
                case .keyOnly:
                    EditorPasteMonitor.postSyntheticCommandV()
                case .skip:
                    MSnipLog.info(.translation, "Paste back skipped synthetic ⌘V: no paste menu item and focus is not a text element")
                    showManualPasteHint()
                }
            }
        }
        return true
    }

    private static func showManualPasteHint() {
        ToastHUD.show(message: L("译文已复制"), subtitle: L("这里不能自动贴回，请手动粘贴"), essential: true)
    }

    // MARK: - Tier 2: Controlled ⌘C Fallback & Lossless Pasteboard Restore

    /// 选区与全选共用一次占位和快照。回填前只复核仍被选中的原文，绝不重新全选用户后来输入的内容。
    static func copyFromFocusedInput(
        board: NSPasteboard = .general,
        sendKey: @MainActor (Int) -> Void = postSyntheticCommandKey,
        expectedSelection: String? = nil,
        validate: () async -> InputReplacementFailure?
    ) async -> Result<InputReplacementSnapshot, InputReplacementFailure> {
        guard reserve() else { return .failure(.unreadable) }
        defer { isBusy = false }
        let bundleID = currentExternalFrontmostApp()?.bundleIdentifier
        guard let snapshot = beginBorrow(board) else { return .failure(.clipboardUnavailable) }
        var copiedCount: Int?
        defer { finishBorrow(snapshot, restoring: copiedCount) }

        func checkTarget() async -> InputReplacementFailure? {
            if let failure = await validate() { return failure }
            guard !Task.isCancelled else { return .focusChanged }
            return !otherCopyRequested && board.changeCount == snapshot.originalCount ? nil : .clipboardUnavailable
        }
        for whole in [false, true] {
            await waitForPhysicalModifiersRelease()
            if let failure = await checkTarget() { return .failure(failure) }
            if whole {
                sendKey(kVK_ANSI_A)
                try? await Task.sleep(nanoseconds: 55_000_000)
                if let failure = await checkTarget() { return .failure(failure) }
            }
            sendKey(kVK_ANSI_C)
            // 复制已发出，即使上层取消也要等迟到写入并恢复；不能把慢应用的选区当成整段。
            let changed = await Task { @MainActor in
                await waitForChange(of: board, from: snapshot.originalCount, seconds: copyWaitSeconds + lateCopyWatchSeconds)
            }.value
            guard !otherCopyRequested else { return .failure(.clipboardUnavailable) }
            if !changed {
                if expectedSelection != nil { return .failure(.selectionChanged) }
                continue
            }
            guard let copy = TranslationPasteboard.readCopy(on: board, after: snapshot.originalCount, from: bundleID)
            else { return .failure(.clipboardUnavailable) }
            copiedCount = copy.count
            guard let text = copy.text else { return .failure(.emptyContent) }
            if let expectedSelection, !text.utf16.elementsEqual(expectedSelection.utf16) { return .failure(.selectionChanged) }
            return InputReplacementSnapshot.makeFromClipboard(text: text, replacesWholeInput: whole)
        }
        return .failure(.emptyContent)
    }

    /// 自动取词只点一次已核验的拷贝菜单。查询期间可能切换窗口，复制前后都要复核原目标。
    static func copySelectionForBubble(menu: SelectionAXReader.MenuItemProbe, pid: pid_t, pointer: CGPoint,
                                       probe: SelectionAXReader.Probe, before: Int) async -> String? {
        guard menu.verified, probe.permitsMenuCopy, NSPasteboard.general.changeCount == before, reserve() else { return nil }
        var releaseOnReturn = true
        defer { if releaseOnReturn { isBusy = false } }
        let current = await SelectionAXReader.recheckBeforeCopy(pid: pid, at: pointer, probe: probe, forMenu: true)
        guard !Task.isCancelled, let app = currentExternalFrontmostApp(), app.processIdentifier == pid,
              let rule = SelectionAppRule(app.bundleIdentifier), rule.enabled else { return nil }
        if case .text(let text, _, _) = current { return text }
        guard current == .unavailable else { return nil }
        let command = ClipboardCommand(plan: .menuPress, menu: menu)
        let copied = await copyViaControlledCommand(command, target: app, expectedCount: before)
        releaseOnReturn = !copied.watchingLateCopy
        guard copied.restoredMenuText, let text = copied.text, !Task.isCancelled else { return nil }
        let after = await SelectionAXReader.recheckBeforeCopy(pid: pid, at: pointer, probe: probe, forMenu: true)
        guard !Task.isCancelled, app.isActive, rule.enabled else { return nil }
        return after.textAfterMenuCopy(text)
    }

    struct CopyOutcome {
        var text: String?
        var restoredMenuText = false
        var watchingLateCopy = false
    }

    /// 自动划词只能借用按下鼠标时的剪贴板。菜单超时也可能已执行，自动取词不再补发第二次复制。
    private static func copyViaControlledCommand(
        _ command: ClipboardCommand, target: NSRunningApplication, expectedCount: Int? = nil
    ) async -> CopyOutcome {
        let pb = NSPasteboard.general
        let automatic = expectedCount != nil
        let wait = automatic ? 0.16 : copyWaitSeconds
        let lateWatch = automatic ? 0.35 : lateCopyWatchSeconds
        guard !Task.isCancelled, target.isActive, expectedCount == nil || pb.changeCount == expectedCount,
              let snapshot = beginBorrow(pb) else { return CopyOutcome() }
        let before = snapshot.originalCount
        func canSend() -> Bool {
            !Task.isCancelled && !otherCopyRequested && target.isActive && pb.changeCount == before
                && (expectedCount == nil || expectedCount == before)
        }
        func finish(menuPressed: Bool) -> CopyOutcome {
            let result = finishCopy(snapshot, from: target.bundleIdentifier, menuPressed: menuPressed)
            return target.isActive && !Task.isCancelled ? result : CopyOutcome()
        }
        var sent = false
        let allowKey = !automatic && (command.plan == .keyOnly || command.plan == .menuPressThenKey)
        if let menu = command.menu.item, canSend() {
            let pressed = SelectionAXReader.pressMenuItem(menu)
            sent = true
            if await waitForChange(of: pb, from: before, seconds: allowKey ? 0.12 : wait) {
                return finish(menuPressed: pressed && command.menu.verified)
            }
        }
        if allowKey, canSend(), postSyntheticCommandKey(kVK_ANSI_C, to: target.processIdentifier) {
            sent = true
            if await waitForChange(of: pb, from: before, seconds: wait) {
                return finish(menuPressed: false)
            }
        }
        guard sent, !otherCopyRequested else {
            finishBorrow(snapshot, restoring: nil)
            return CopyOutcome()
        }
        watchLateCopy(snapshot, from: target.bundleIdentifier, seconds: lateWatch + (Task.isCancelled ? wait : 0))
        return CopyOutcome(watchingLateCopy: true)
    }

    /// 主动取词仍允许键盘兜底。只有可核验的菜单复制、单项普通文字和成功还原，才可用来开启增强划词。
    static func finishCopy(_ snapshot: TranslationPasteboard, from bundleID: String?, menuPressed: Bool) -> CopyOutcome {
        let copy = otherCopyRequested ? nil : TranslationPasteboard.readCopy(
            on: snapshot.board, after: snapshot.originalCount, from: bundleID
        )
        let types = snapshot.board.types ?? []
        let ordinary = !types.contains(.pdf) && !types.contains(.init("public.tab-separated-values-text"))
        let restored = finishBorrow(snapshot, restoring: copy?.count)
        guard let text = copy?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return CopyOutcome() }
        return CopyOutcome(text: text, restoredMenuText: menuPressed && ordinary && restored
                           && SelectionGestureFilter.isValidBubbleSelection(text))
    }

    /// 滚动、点击或切换应用会取消悬浮译标，却撤不回已发出的拷贝。独立任务接管占位，等写入并归还剪贴板。
    static func watchLateCopy(_ snapshot: TranslationPasteboard, from bundleID: String?, seconds: Double) {
        Task { @MainActor in
            if await waitForChange(of: snapshot.board, from: snapshot.originalCount, seconds: seconds) {
                _ = finishCopy(snapshot, from: bundleID, menuPressed: false)
            } else {
                finishBorrow(snapshot, restoring: nil)
            }
            isBusy = false
        }
    }

    private static func waitForChange(of pb: NSPasteboard, from count: Int, seconds: Double) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !Task.isCancelled && !otherCopyRequested {
            // clearContents 和填入数据可能跨过一次轮询，不能提前消费空剪贴板。
            if pb.changeCount != count, pb.types?.isEmpty == false { return true }
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return false
    }

    /// 监听与借用同生共灭。即使译标已经关闭，用户接着复制或剪切也应立即让出剪贴板。
    private static func noteCopy(_ event: NSEvent) {
        guard event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
              Int(event.keyCode) == kVK_ANSI_C || Int(event.keyCode) == kVK_ANSI_X,
              event.cgEvent?.getIntegerValueField(.eventSourceUserData) != EditorPasteMonitor.syntheticPasteTag else { return }
        otherCopyRequested = true
    }

    private static func beginBorrow(_ pb: NSPasteboard, copying: Bool = true) -> TranslationPasteboard? {
        otherCopyRequested = false
        guard pb.name == .general else { return TranslationPasteboard(pb, owned: false) }
        let manager = SmartClipboardProjectionManager.shared
        let owned = manager.beginTransientPasteboardBorrow()
        guard let snapshot = TranslationPasteboard(pb, owned: owned) else {
            manager.endTransientPasteboardBorrow(restoreOwnedProjection: false)
            return nil
        }
        if copying {
            let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated { noteCopy(event) }
            }
            let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated { noteCopy(event) }
                return event
            }
            copyMonitors = [global, local].compactMap { $0 }
        }
        return snapshot
    }

    @discardableResult
    private static func finishBorrow(_ snapshot: TranslationPasteboard, restoring count: Int?) -> Bool {
        for monitor in copyMonitors { NSEvent.removeMonitor(monitor) }
        copyMonitors.removeAll()
        let restored = count.map { snapshot.restore(ifUnchangedSince: $0) } ?? false
        if snapshot.board.name == .general {
            let reattached = SmartClipboardProjectionManager.shared.endTransientPasteboardBorrow(restoreOwnedProjection: restored && snapshot.owned)
            if snapshot.owned { return reattached }
        }
        return restored
    }

    /// 每次异步等待后重新核验目标。全选会主动改变选区，第二次核验要验证选中的是完整原文。
    static func pasteTextLosslessly(
        _ text: String, selectAllFirst: Bool,
        validate: (_ afterSelectAll: Bool) async -> InputReplacementFailure?
    ) async -> InputReplacementFailure? {
        guard AXIsProcessTrusted(), reserve() else { return .unreadable }
        defer { isBusy = false }
        let pb = NSPasteboard.general
        guard let snapshot = beginBorrow(pb, copying: false) else { return .clipboardUnavailable }
        var written: Int?
        defer { finishBorrow(snapshot, restoring: written) }

        await waitForPhysicalModifiersRelease()
        if let failure = await validate(false) { return failure }
        guard !Task.isCancelled, pb.changeCount == snapshot.originalCount else { return .clipboardUnavailable }
        if selectAllFirst {
            postSyntheticCommandKey(kVK_ANSI_A)
            try? await Task.sleep(nanoseconds: 55_000_000)
            if let failure = await validate(true) { return failure }
        }
        guard !Task.isCancelled, let count = snapshot.writeTranslation(text) else { return .clipboardUnavailable }
        written = count
        EditorPasteMonitor.postSyntheticCommandV()
        // 留足时间让 Electron / Chromium 异步读取；用户期间新复制的内容优先。
        try? await Task.sleep(nanoseconds: 180_000_000)
        return nil
    }

    /// 等待用户松开触发快捷键时按住的物理修饰键（如 `⇧⌥`），避免快速离线译完时与合成 `⌘A / ⌘V` 叠加成 `⇧⌥⌘V`
    private static func waitForPhysicalModifiersRelease() async {
        let watched: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand]
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            if CGEventSource.flagsState(.hidSystemState).intersection(watched).isEmpty { return }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    static func postSyntheticCommandKey(_ keyCode: Int) {
        _ = postSyntheticCommandKey(keyCode, to: nil)
    }

    private static func postSyntheticCommandKey(_ keyCode: Int, to pid: pid_t?) -> Bool {
        let src = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
            return false
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: EditorPasteMonitor.syntheticPasteTag)
        up.setIntegerValueField(.eventSourceUserData, value: EditorPasteMonitor.syntheticPasteTag)
        if let pid {
            down.postToPid(pid)
            up.postToPid(pid)
        } else {
            down.post(tap: .cgSessionEventTap)
            up.post(tap: .cgSessionEventTap)
        }
        return true
    }
}
