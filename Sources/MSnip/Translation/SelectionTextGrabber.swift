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
    }

    /// 等 `⌘C` 写入剪贴板的时长；超时后再观察 `lateCopyWatchSeconds`，迟到的写入也要把原剪贴板还原回去
    private nonisolated static let copyWaitSeconds: Double = 0.5
    private nonisolated static let lateCopyWatchSeconds: Double = 1.0

    /// 一次取词（含剪贴板还原）还没结束。期间再触发会让两次 `⌘C` 交错，后一次把前一次复制的选中文字当成「原剪贴板」还原回去
    private(set) static var isBusy = false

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
        switch await SelectionAXReader.read(pid: frontApp.processIdentifier) {
        case .blocked:
            return GrabResult(text: nil, sourceApp: frontApp, needsAccessibilityHint: false)
        case .text(let text):
            return GrabResult(text: text, sourceApp: frontApp, needsAccessibilityHint: false)
        case .unavailable:
            break
        }

        // 快捷键取词按键盘焦点判断：焦点不是文字元素（远程桌面、虚拟机画面）时不发 ⌘C，否则远端会被打出 `c` 替换掉选中的文字
        let pid = frontApp.processIdentifier
        let command = await planClipboardCommand(pid: pid, bundleID: frontApp.bundleIdentifier, commandKey: "C", pointer: nil)
        // 等待 AX 的期间用户可能已切换应用，复制只能发给本次请求的前台应用。
        guard currentExternalFrontmostApp()?.processIdentifier == pid else {
            return GrabResult(text: nil, sourceApp: nil, needsAccessibilityHint: false)
        }
        if command.plan == .skip {
            let blocked = command.menu != .disabled
            if blocked { MSnipLog.info(.translation, "Selection grab skipped synthetic ⌘C: focus is not a text element") }
            return GrabResult(text: nil, sourceApp: frontApp, needsAccessibilityHint: false, copyBlocked: blocked)
        }
        let copied = await copyViaControlledCommand(
            waitModifiers: false,
            menuItem: command.menuItem, allowKeystroke: command.plan != .menuPress
        )
        releaseOnReturn = !copied.watchingLateCopy
        return GrabResult(text: copied.text, sourceApp: frontApp, needsAccessibilityHint: false)
    }

    struct ClipboardCommand {
        let plan: SelectionGestureFilter.ClipboardCommandPlan
        let menu: SelectionGestureFilter.MenuCommandAvailability
        let menuItem: AXUIElement?
    }

    /// 在非主执行器上查找 `⌘<commandKey>` 菜单项，并读取目标元素的角色（`pointer` 为空时取键盘焦点），决定点菜单、发按键还是放弃
    static func planClipboardCommand(pid: pid_t, bundleID: String?, commandKey: String, pointer: CGPoint?) async -> ClipboardCommand {
        let (probe, role) = await Task.detached(priority: .userInitiated) { () -> (SelectionAXReader.MenuItemProbe, String?) in
            let probe = SelectionAXReader.probeMenuItem(pid: pid, commandKey: commandKey)
            let role = if let pointer { SelectionAXReader.elementRole(pid: pid, at: pointer) } else { SelectionAXReader.focusedElementRole(pid: pid) }
            return (probe, role)
        }.value
        let allowsKeystroke = SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: bundleID, targetRole: role)
        let plan = SelectionGestureFilter.clipboardCommandPlan(menu: probe.availability, allowsKeystroke: allowsKeystroke)
        return ClipboardCommand(plan: plan, menu: probe.availability, menuItem: probe.item)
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
                    pid: app.processIdentifier, bundleID: app.bundleIdentifier, commandKey: "V", pointer: nil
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
                    if let item = command.menuItem, SelectionAXReader.pressMenuItem(item) { break }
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
        guard let snapshot = beginBorrow(board) else { return .failure(.clipboardUnavailable) }
        var copiedCount: Int?
        defer { finishBorrow(snapshot, restoring: copiedCount) }

        func checkTarget() async -> InputReplacementFailure? {
            if let failure = await validate() { return failure }
            guard !Task.isCancelled else { return .focusChanged }
            return board.changeCount == snapshot.originalCount ? nil : .clipboardUnavailable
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
            if !changed {
                if expectedSelection != nil { return .failure(.selectionChanged) }
                continue
            }
            copiedCount = board.changeCount
            guard let text = board.string(forType: .string) else { return .failure(.emptyContent) }
            if let expectedSelection, !text.utf16.elementsEqual(expectedSelection.utf16) { return .failure(.selectionChanged) }
            return InputReplacementSnapshot.makeFromClipboard(text: text, replacesWholeInput: whole)
        }
        return .failure(.emptyContent)
    }

    /// 供悬浮译标在 AX 不透明应用中使用的紧凑无损取词（执行方式由 `planClipboardCommand` 按菜单项与鼠标下的元素决定）
    static func copySelectionForBubble(command: ClipboardCommand, waitModifiers: Bool) async -> String? {
        guard command.plan != .skip, reserve() else { return nil }
        let copied = await copyViaControlledCommand(
            waitModifiers: waitModifiers,
            waitSeconds: 0.16, lateWatchSeconds: 0.35,
            menuItem: command.menuItem, allowKeystroke: command.plan != .menuPress
        )
        if !copied.watchingLateCopy { isBusy = false }
        return copied.text
    }

    /// 划词兜底与悬浮译标共用受控复制通道；`watchingLateCopy` 为真时由迟到观察任务还原剪贴板并释放 `isBusy`。
    /// 给了 `menuItem` 时先点菜单项；`allowKeystroke` 为假时不发任何按键
    private static func copyViaControlledCommand(
        waitModifiers: Bool,
        waitSeconds: Double = copyWaitSeconds,
        lateWatchSeconds: Double = lateCopyWatchSeconds,
        menuItem: AXUIElement? = nil,
        allowKeystroke: Bool = true
    ) async -> (text: String?, watchingLateCopy: Bool) {
        let pb = NSPasteboard.general
        guard let snapshot = beginBorrow(pb) else { return (nil, false) }
        let beforeCount = snapshot.originalCount
        let pid = currentExternalFrontmostApp()?.processIdentifier
        func canSendKey() -> Bool {
            !Task.isCancelled && pid != nil && currentExternalFrontmostApp()?.processIdentifier == pid && pb.changeCount == beforeCount
        }
        if let menuItem {
            // 菜单项超时也可能已经执行，所以不看返回值，只看剪贴板有没有变化
            SelectionAXReader.pressMenuItem(menuItem)
            let menuWait = allowKeystroke ? min(0.12, waitSeconds) : waitSeconds
            if await waitForChange(of: pb, from: beforeCount, seconds: menuWait) {
                return (finishCopy(pb, snapshot: snapshot), false)
            }
        }
        guard allowKeystroke else {
            // 慢的应用可能在超时后才写入：继续观察一会儿，写入了就还原
            Task { @MainActor in
                let late = await waitForChange(of: pb, from: beforeCount, seconds: lateWatchSeconds)
                finishBorrow(snapshot, restoring: late ? pb.changeCount : nil)
                isBusy = false
            }
            return (nil, true)
        }
        if waitModifiers { await waitForPhysicalModifiersRelease() }
        guard canSendKey() else { finishBorrow(snapshot, restoring: nil); return (nil, false) }
        postSyntheticCommandKey(kVK_ANSI_C)

        if await waitForChange(of: pb, from: beforeCount, seconds: waitSeconds) {
            return (finishCopy(pb, snapshot: snapshot), false)
        }
        // 慢的应用（Electron / Java）可能在超时后才写入：继续观察一会儿，写入了就还原，不让它覆盖用户的剪贴板
        Task { @MainActor in
            let late = await waitForChange(of: pb, from: beforeCount, seconds: lateWatchSeconds)
            finishBorrow(snapshot, restoring: late ? pb.changeCount : nil)
            if late { MSnipLog.info(.translation, "Selection grab restored clipboard after a late ⌘C write") }
            isBusy = false
        }
        return (nil, true)
    }

    /// 读出刚复制到剪贴板的文字，并还原用户原来的剪贴板
    private static func finishCopy(_ pb: NSPasteboard, snapshot: TranslationPasteboard) -> String? {
        let count = pb.changeCount
        let grabbed = pb.string(forType: .string).flatMap { s in
            s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : s
        }
        finishBorrow(snapshot, restoring: count)
        return grabbed
    }

    private static func waitForChange(of pb: NSPasteboard, from count: Int, seconds: Double) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
            if pb.changeCount != count { return true }
        }
        return false
    }

    private static func beginBorrow(_ pb: NSPasteboard) -> TranslationPasteboard? {
        let manager = SmartClipboardProjectionManager.shared
        let owned = manager.beginTransientPasteboardBorrow()
        guard let snapshot = TranslationPasteboard(pb, owned: owned) else {
            manager.endTransientPasteboardBorrow(restoreOwnedProjection: false)
            return nil
        }
        return snapshot
    }

    private static func finishBorrow(_ snapshot: TranslationPasteboard, restoring count: Int?) {
        let restored = count.map { snapshot.restore(ifUnchangedSince: $0) } ?? false
        SmartClipboardProjectionManager.shared.endTransientPasteboardBorrow(restoreOwnedProjection: restored && snapshot.owned)
    }

    /// 每次异步等待后重新核验目标。全选会主动改变选区，第二次核验要验证选中的是完整原文。
    static func pasteTextLosslessly(
        _ text: String, selectAllFirst: Bool,
        validate: (_ afterSelectAll: Bool) async -> InputReplacementFailure?
    ) async -> InputReplacementFailure? {
        guard AXIsProcessTrusted(), reserve() else { return .unreadable }
        defer { isBusy = false }
        let pb = NSPasteboard.general
        guard let snapshot = beginBorrow(pb) else { return .clipboardUnavailable }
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
    private static func waitForPhysicalModifiersRelease(maxSeconds: Double = 0.25) async {
        let watched: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand]
        let deadline = ProcessInfo.processInfo.systemUptime + maxSeconds
        while !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            if CGEventSource.flagsState(.hidSystemState).intersection(watched).isEmpty { return }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    static func postSyntheticCommandKey(_ keyCode: Int) {
        let src = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(keyCode), keyDown: false) else {
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: EditorPasteMonitor.syntheticPasteTag)
        up.setIntegerValueField(.eventSourceUserData, value: EditorPasteMonitor.syntheticPasteTag)
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
    }
}
