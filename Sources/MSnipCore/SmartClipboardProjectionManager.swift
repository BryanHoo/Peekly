import AppKit
import CoreGraphics
import Foundation

/// 供单元测试注入可控的焦点探测、剪贴板与计时器替身；生产环境为 `nil` 直接走真实系统实现
@MainActor
public protocol ClipboardProjectionDriver: AnyObject {
    func isEditorFrontmost(pid: pid_t) -> Bool
    func pasteboardChangeCount() -> Int
    func writeProjection(mode: ClipboardProjectionMode, transient: Bool, probe: ClipboardConsumptionProbe?) -> Int
    func postSyntheticCommandV()
    func startAsyncFocusProbe(pid: pid_t, completion: @escaping @MainActor (EditorFocusClassification) -> Void)
    func scheduleDelay(_ seconds: TimeInterval, action: @escaping @MainActor () -> Void) -> DispatchWorkItem
}

/// 主线程三层无感剪贴板动态投影控制器：
/// - 第 1 层（App 级，零权限）：独立终端自动附带临时 PNG 路径，访达自动附带文件 URL，普通应用保持纯净图像；
/// - 第 2a 层（编辑器 AX 焦点级）：仅当剪贴板归 MSnip 截图所有且前台是编辑器/IDE 时，在专用后台队列异步探测焦点切换，
///   命中内置终端立即投影路径，切回 AI 聊天框/Markdown/代码区立即还原纯净图像（主线程零 AX IPC，杜绝与剪贴板 Promise 互锁）；
/// - 第 2b 层（不透明 Electron/GPUI 编辑器消费探针）：以纯净图像优先粘贴，AI 聊天框/Markdown 消费 PNG 后零干扰结束；
///   内置终端忽略 PNG（120ms 未消费）时异步复核焦点后升格路径并补发一次带标记 `⌘V`，随后 220ms 自动回落纯净图像；
/// - 一旦用户在任意应用复制新内容（`changeCount` 变化），立即释放图像引用并销毁所有监听句柄，严格保持零驻留。
@MainActor
public final class SmartClipboardProjectionManager {
    public static let shared = SmartClipboardProjectionManager()

    private static let axProbeQueue = DispatchQueue(
        label: "top.xy.msnip.editor-focus-probe",
        qos: .userInteractive
    )

    private final class ProbeGeneration: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UInt64 = 0

        @discardableResult
        func advance() -> UInt64 {
            lock.withLock {
                value &+= 1
                return value
            }
        }

        func isCurrent(_ token: UInt64) -> Bool {
            lock.withLock { value == token }
        }
    }

    public var filenameTemplate: String = SaveFilenameTemplate.defaultTemplate

    public var isAdaptiveEnabled: Bool = true {
        didSet {
            if !isAdaptiveEnabled {
                cancelPendingTasks(); editorMonitor.stop()
                activeEditorPID = 0; activeEditorFocus = .indeterminate
                reprojectIfStillOwned(forApp: nil)
            } else if trackedBacking != nil {
                reprojectIfStillOwned(forApp: NSWorkspace.shared.frontmostApplication)
            }
        }
    }

    private struct PendingPasteRequest {
        let id: UInt64
        let targetPID: pid_t
        let probe: ClipboardConsumptionProbe
        let expectedCount: Int
        let priorFocus: EditorFocusClassification
    }

    private let editorMonitor = EditorPasteMonitor()
    private weak var testDriver: ClipboardProjectionDriver?
    private var trackedBacking: ClipboardImageBacking?
    private var trackedFileBox: ClipboardFileBox?
    private var trackedChangeCount: Int = -1
    private var isInternalReproject = false
    private var transientBorrowDepth = 0
    /// 借用剪贴板时被暂停的计时器，归还时恢复（撤回终端路径模式、刷新探针）
    private var resumeAfterBorrow: (revertPID: pid_t?, refreshProbe: Bool)?
    private var lastMode: ClipboardProjectionMode = .imageOnly
    private var isForcedPathMode = false
    private var activeEditorPID: pid_t = 0
    private var activeEditorFocus: EditorFocusClassification = .indeterminate
    private var currentProbe: ClipboardConsumptionProbe?
    private var pendingPasteFallback: DispatchWorkItem?
    private var pendingPasteRequest: PendingPasteRequest?
    private var nextPasteRequestSeq: UInt64 = 0
    private var isFallbackProbeInFlight = false
    private var pendingRevertWork: DispatchWorkItem?
    private var pendingRevertPID: pid_t?
    private var isRevertProbeInFlight = false
    private var pendingProbeRefresh: DispatchWorkItem?
    private var pendingOwnershipCheck: DispatchWorkItem?
    private let focusProbeGeneration = ProbeGeneration()
    private var observerRegistered = false

    private init() {}

    /// 供自动化测试构造独立实例（不注册全局通知与事件监听，不读写系统剪贴板）
    public init(testDriver: ClipboardProjectionDriver) {
        self.testDriver = testDriver
    }

    public var currentProjectionMode: ClipboardProjectionMode { lastMode }
    public var currentEditorFocus: EditorFocusClassification { activeEditorFocus }

    /// 供测试驱动模拟焦点切换、按键与编辑器切入时序
    public func driveEditorActivated(pid: pid_t, bundleID: String, image: CGImage? = nil) {
        guard testDriver != nil else { return }
        if let image {
            cancelPendingTasks()
            trackedBacking?.releaseAll()
            trackedBacking = ClipboardImageBacking(cgImage: image, scaleFactor: 2.0)
            trackedFileBox = ClipboardFileBox(
                filenameTemplate: filenameTemplate, pixelWidth: image.width, pixelHeight: image.height
            )
            isForcedPathMode = false
        } else {
            guard checkOwnershipOrClear(), !isForcedPathMode else { return }
            cancelPendingTasks()
        }
        let isEditor = isAdaptiveEnabled && ClipboardTerminalAdapter.isEditorBundleID(bundleID) && pid > 0
        let mode: ClipboardProjectionMode = isEditor
            ? .imageOnly
            : ClipboardTerminalAdapter.projectionMode(forBundleID: bundleID, adaptiveEnabled: isAdaptiveEnabled)
        let editorPID: pid_t = isEditor ? pid : 0
        activeEditorPID = editorPID
        activeEditorFocus = .indeterminate
        let needsProbe = editorPID > 0 && mode == .imageOnly
        if image != nil || mode != lastMode || (needsProbe && currentProbe == nil) {
            writeProjection(mode: mode, transient: image == nil, attachProbe: needsProbe)
        }
        if editorPID > 0 { refreshEditorFocusAsync(forPID: editorPID) }
    }

    public func driveEditorFocusChanged() { handleEditorFocusChanged() }
    public func driveEditorCommandV() { handleEditorCommandVPressed() }
    public func driveEditorCopyOrCut() { handleEditorOtherKeyPressed() }

    public func writeImage(_ cgImage: CGImage, scaleFactor: CGFloat, forceIncludePath: Bool = false) {
        registerObserversIfNeeded()
        cancelPendingTasks()

        trackedBacking?.releaseAll()
        trackedBacking = ClipboardImageBacking(cgImage: cgImage, scaleFactor: max(1.0, scaleFactor))
        trackedFileBox = ClipboardFileBox(
            filenameTemplate: filenameTemplate, pixelWidth: cgImage.width, pixelHeight: cgImage.height
        )
        isForcedPathMode = forceIncludePath

        if forceIncludePath {
            editorMonitor.stop(); activeEditorPID = 0; activeEditorFocus = .indeterminate
            writeProjection(mode: .terminalImageAndPath, transient: false, attachProbe: false)
            return
        }

        let state = resolveImmediateTargetState(for: effectiveFrontmostApp())
        activeEditorPID = state.editorPID
        activeEditorFocus = .indeterminate
        syncEditorMonitor(forPID: state.editorPID)
        writeProjection(mode: state.mode, transient: false, attachProbe: state.editorPID > 0 && state.mode == .imageOnly)
        if state.editorPID > 0 {
            refreshEditorFocusAsync(forPID: state.editorPID)
        }
    }

    public func clearTrackedState() {
        cancelPendingTasks()
        editorMonitor.stop()
        trackedBacking?.releaseAll(); trackedBacking = nil
        trackedFileBox = nil; currentProbe = nil
        trackedChangeCount = -1; lastMode = .imageOnly; isForcedPathMode = false
        activeEditorPID = 0; activeEditorFocus = .indeterminate
    }

    /// 供划词翻译 `⌘C` 兜底临时借用系统剪贴板：若当前剪贴板正归 MSnip 延迟截图所有，借用期间暂停失效清理，归还时无损重挂原投影（避免触发整图 PNG 同步编码）
    public func beginTransientPasteboardBorrow() -> Bool {
        let owned = (trackedBacking != nil && trackedFileBox != nil && currentPasteboardChangeCount() == trackedChangeCount)
        transientBorrowDepth += 1
        if owned {
            if resumeAfterBorrow == nil {
                let revertPID = (pendingRevertWork != nil || pendingRevertPID != nil) ? (pendingRevertPID ?? activeEditorPID) : nil
                resumeAfterBorrow = (revertPID, pendingProbeRefresh != nil)
            }
            cancelPendingTasks()
        }
        return owned
    }

    /// 只有借用前的截图确实重新写入，且仍持有剪贴板时，才能报告恢复成功。
    @discardableResult
    public func endTransientPasteboardBorrow(restoreOwnedProjection: Bool) -> Bool {
        transientBorrowDepth = max(0, transientBorrowDepth - 1)
        guard transientBorrowDepth == 0, let resume = resumeAfterBorrow else { return false }
        resumeAfterBorrow = nil
        if restoreOwnedProjection, trackedBacking != nil, trackedFileBox != nil {
            let needsProbe = !isForcedPathMode && activeEditorPID > 0 && lastMode == .imageOnly
            writeProjection(mode: lastMode, transient: true, attachProbe: needsProbe)
        }
        // 借用期间暂停的计时器要接着跑：否则刚在终端粘贴过的截图会一直停在「路径」模式。
        // ⌘V 后的补粘贴只在几十毫秒内有意义，借用结束时已过期，不再恢复
        guard checkOwnershipOrClear() else { return false }
        if let pid = resume.revertPID { scheduleOpaqueEditorRevert(expectedPID: pid) }
        if resume.refreshProbe { handleImageConsumedInEditor() }
        return restoreOwnedProjection
    }

    // MARK: - Observers & State Transitions

    private func registerObserversIfNeeded() {
        guard !observerRegistered else { return }
        observerRegistered = true

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            Task { @MainActor [weak self] in self?.reprojectIfStillOwned(forApp: app) }
        }

        editorMonitor.onFocusChanged = { [weak self] in self?.handleEditorFocusChanged() }
        editorMonitor.onCommandVPressed = { [weak self] in self?.handleEditorCommandVPressed() }
        editorMonitor.onOtherKeyPressed = { [weak self] in self?.handleEditorOtherKeyPressed() }
    }

    private func reprojectIfStillOwned(forApp app: NSRunningApplication?) {
        guard checkOwnershipOrClear(), !isForcedPathMode else { return }
        if let bid = app?.bundleIdentifier, bid == Bundle.main.bundleIdentifier { return }

        cancelPendingTasks()
        let state = resolveImmediateTargetState(for: app)
        activeEditorPID = state.editorPID
        activeEditorFocus = .indeterminate
        syncEditorMonitor(forPID: state.editorPID)

        let needsProbe = state.editorPID > 0 && state.mode == .imageOnly
        if state.mode != lastMode || (needsProbe && currentProbe == nil) {
            writeProjection(mode: state.mode, transient: true, attachProbe: needsProbe)
        }
        if state.editorPID > 0 {
            refreshEditorFocusAsync(forPID: state.editorPID)
        }
    }

    private func handleEditorFocusChanged() {
        guard isActiveEditorContext(pid: activeEditorPID) else { return }
        clearPendingPasteFallback(invalidateInFlightProbe: true)
        clearPendingRevert(invalidateInFlightProbe: true)
        activeEditorFocus = .indeterminate
        // 离开内置终端时必须先同步撤掉剪贴板里的临时路径，避免用户切回代码区/聊天框立刻 ⌘V 时把路径插进正文
        if lastMode == .terminalImageAndPath {
            writeProjection(mode: .imageOnly, transient: true, attachProbe: true)
        }
        refreshEditorFocusAsync(forPID: activeEditorPID)
    }

    private func handleEditorCommandVPressed() {
        // 先确认剪贴板仍是本次截图：用户用菜单或带 ⌃ 的快捷键复制了别的内容时，不能再把旧截图路径写回剪贴板
        guard isActiveEditorContext(pid: activeEditorPID), checkOwnershipOrClear() else { return }
        if lastMode == .terminalImageAndPath {
            if pendingRevertWork != nil || pendingRevertPID != nil {
                scheduleOpaqueEditorRevert(expectedPID: activeEditorPID)
            }
            return
        }

        // 绝不在 ⌘V 瞬间于主线程同步调用 AX IPC，否则目标编辑器等剪贴板 Promise 时会与 MSnip 主线程形成 AB-BA 死锁
        guard let probe = currentProbe, !probe.wasImageRequested else { return }

        let targetPID = activeEditorPID
        let expectedCount = trackedChangeCount
        let priorFocus = activeEditorFocus
        let waitSeconds: TimeInterval = (priorFocus == .terminal) ? 0.045 : 0.12
        nextPasteRequestSeq &+= 1
        let pasteID = nextPasteRequestSeq
        if isFallbackProbeInFlight {
            isFallbackProbeInFlight = false
            focusProbeGeneration.advance()
        }
        pendingPasteRequest = PendingPasteRequest(
            id: pasteID, targetPID: targetPID, probe: probe, expectedCount: expectedCount, priorFocus: priorFocus
        )

        pendingPasteFallback = scheduleDelayed(replacing: pendingPasteFallback, after: waitSeconds) { [weak self] in
            guard let self else { return }
            self.pendingPasteFallback = nil
            guard let req = self.pendingPasteRequest, req.id == pasteID,
                  self.isActiveEditorContext(pid: targetPID),
                  self.trackedChangeCount == expectedCount,
                  self.lastMode == .imageOnly,
                  !probe.wasImageRequested else {
                if self.pendingPasteRequest?.id == pasteID { self.pendingPasteRequest = nil }
                return
            }

            self.isFallbackProbeInFlight = true
            self.requestAsyncFocusProbe(forPID: targetPID) { [weak self] liveFocus in
                guard let self else { return }
                self.isFallbackProbeInFlight = false
                guard let req = self.pendingPasteRequest, req.id == pasteID else { return }
                self.pendingPasteRequest = nil
                guard self.isActiveEditorContext(pid: targetPID),
                      self.trackedChangeCount == expectedCount,
                      self.lastMode == .imageOnly,
                      !probe.wasImageRequested else { return }

                if liveFocus == .nonTerminalInput {
                    self.activeEditorFocus = .nonTerminalInput
                    return
                }
                // 先前已确认处于非终端输入框，本次复核仅因 AX 超时返回 .indeterminate 时，绝不覆写状态或补贴路径
                if liveFocus == .indeterminate && req.priorFocus == .nonTerminalInput {
                    return
                }

                self.activeEditorFocus = liveFocus
                guard self.writeProjection(mode: .terminalImageAndPath, transient: true, attachProbe: false) else { return }
                self.postSyntheticCommandV()
                if liveFocus == .indeterminate { self.scheduleOpaqueEditorRevert(expectedPID: targetPID) }
            }
        }
    }

    private func handleEditorOtherKeyPressed() {
        clearPendingPasteFallback(invalidateInFlightProbe: true)
        focusProbeGeneration.advance()
        pendingOwnershipCheck = scheduleDelayed(replacing: pendingOwnershipCheck, after: 0.06) { [weak self] in
            self?.pendingOwnershipCheck = nil
            _ = self?.checkOwnershipOrClear()
        }
    }

    private func handleImageConsumedInEditor() {
        clearPendingPasteFallback(invalidateInFlightProbe: true)
        guard isActiveEditorContext(pid: activeEditorPID), lastMode == .imageOnly else { return }
        let targetPID = activeEditorPID
        pendingProbeRefresh = scheduleDelayed(replacing: pendingProbeRefresh, after: 0.30) { [weak self] in
            guard let self else { return }
            self.pendingProbeRefresh = nil
            guard self.isActiveEditorContext(pid: targetPID), self.lastMode == .imageOnly else { return }
            self.writeProjection(mode: .imageOnly, transient: true, attachProbe: true)
        }
    }

    private func scheduleOpaqueEditorRevert(expectedPID: pid_t) {
        if isRevertProbeInFlight {
            isRevertProbeInFlight = false
            focusProbeGeneration.advance()
        }
        pendingRevertPID = expectedPID
        pendingRevertWork = scheduleDelayed(replacing: pendingRevertWork, after: 0.22) { [weak self] in
            guard let self else { return }
            self.pendingRevertWork = nil
            guard self.pendingRevertPID == expectedPID,
                  self.isActiveEditorContext(pid: expectedPID),
                  self.lastMode == .terminalImageAndPath else {
                self.pendingRevertPID = nil
                return
            }
            self.isRevertProbeInFlight = true
            self.requestAsyncFocusProbe(forPID: expectedPID) { [weak self] liveFocus in
                guard let self else { return }
                self.isRevertProbeInFlight = false
                guard self.pendingRevertPID == expectedPID else { return }
                self.pendingRevertPID = nil
                guard self.isActiveEditorContext(pid: expectedPID),
                      self.lastMode == .terminalImageAndPath else { return }
                self.activeEditorFocus = liveFocus
                guard liveFocus != .terminal else { return }
                self.writeProjection(mode: .imageOnly, transient: true, attachProbe: true)
            }
        }
    }

    // MARK: - Helpers

    private func isActiveEditorContext(pid: pid_t) -> Bool {
        guard pid > 0, checkOwnershipOrClear(), !isForcedPathMode, isAdaptiveEnabled else { return false }
        guard activeEditorPID == pid else { return false }
        if let driver = testDriver { return driver.isEditorFrontmost(pid: pid) }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func resolveImmediateTargetState(
        for app: NSRunningApplication?
    ) -> (mode: ClipboardProjectionMode, editorPID: pid_t) {
        let bundleID = app?.bundleIdentifier
        guard isAdaptiveEnabled else { return (.imageOnly, 0) }
        if ClipboardTerminalAdapter.isEditorBundleID(bundleID), let pid = app?.processIdentifier, pid > 0 {
            return (.imageOnly, pid)
        }
        return (ClipboardTerminalAdapter.projectionMode(forBundleID: bundleID, adaptiveEnabled: true), 0)
    }

    private func refreshEditorFocusAsync(forPID targetPID: pid_t) {
        requestAsyncFocusProbe(forPID: targetPID) { [weak self] focus in
            guard let self, self.isActiveEditorContext(pid: targetPID) else { return }
            self.activeEditorFocus = focus
            if focus == .terminal {
                // 若用户在异步探测完成前已于内置终端按下 ⌘V（且 PNG 未被消费），切回路径后立即补发一次合成 ⌘V，避免吞掉首次粘贴
                let shouldReplayPaste: Bool
                if let pending = self.pendingPasteRequest,
                   pending.targetPID == targetPID,
                   !pending.probe.wasImageRequested {
                    shouldReplayPaste = true
                    self.clearPendingPasteFallback(invalidateInFlightProbe: false)
                } else {
                    shouldReplayPaste = false
                }
                if self.lastMode != .terminalImageAndPath {
                    guard self.writeProjection(mode: .terminalImageAndPath, transient: true, attachProbe: false) else { return }
                }
                if shouldReplayPaste {
                    self.postSyntheticCommandV()
                }
            } else {
                if focus == .nonTerminalInput {
                    self.clearPendingPasteFallback(invalidateInFlightProbe: false)
                }
                if self.lastMode != .imageOnly {
                    self.writeProjection(mode: .imageOnly, transient: true, attachProbe: true)
                }
            }
        }
    }

    private func requestAsyncFocusProbe(
        forPID pid: pid_t,
        onComplete: @escaping @MainActor (EditorFocusClassification) -> Void
    ) {
        let generation = focusProbeGeneration
        let token = generation.advance()
        if let driver = testDriver {
            driver.startAsyncFocusProbe(pid: pid) { focus in
                guard generation.isCurrent(token) else { return }
                onComplete(focus)
            }
            return
        }
        Self.axProbeQueue.async {
            guard generation.isCurrent(token) else { return }
            let focus = EditorTerminalFocusDetector.detectFocusedTarget(pid: pid)
            guard generation.isCurrent(token) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard generation.isCurrent(token) else { return }
                    onComplete(focus)
                }
            }
        }
    }

    @discardableResult
    private func writeProjection(mode: ClipboardProjectionMode, transient: Bool, attachProbe: Bool) -> Bool {
        guard let backing = trackedBacking, let box = trackedFileBox else { return false }
        let probe: ClipboardConsumptionProbe? = attachProbe
            ? ClipboardConsumptionProbe { [weak self] in
                Task { @MainActor [weak self] in self?.handleImageConsumedInEditor() }
            }
            : nil
        isInternalReproject = true
        if let driver = testDriver {
            trackedChangeCount = driver.writeProjection(mode: mode, transient: transient, probe: probe)
        } else {
            trackedChangeCount = ClipboardImagePromise.write(
                backing: backing, mode: mode, transient: transient, fileBox: box, probe: probe
            ) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isInternalReproject, self.transientBorrowDepth == 0 else { return }
                    _ = self.checkOwnershipOrClear()
                }
            }
        }
        isInternalReproject = false
        guard trackedChangeCount >= 0 else { clearTrackedState(); return false }
        lastMode = mode
        currentProbe = probe
        return true
    }

    private func postSyntheticCommandV() {
        if let driver = testDriver {
            driver.postSyntheticCommandV()
        } else {
            EditorPasteMonitor.postSyntheticCommandV()
        }
    }

    private func currentPasteboardChangeCount() -> Int {
        testDriver?.pasteboardChangeCount() ?? NSPasteboard.general.changeCount
    }

    private func syncEditorMonitor(forPID pid: pid_t) {
        guard testDriver == nil else { return }
        if isAdaptiveEnabled && !isForcedPathMode && pid > 0 { editorMonitor.start(forPID: pid) }
        else { editorMonitor.stop() }
    }

    @discardableResult
    private func checkOwnershipOrClear() -> Bool {
        guard trackedBacking != nil, trackedFileBox != nil else { return false }
        // 借用期间不能因切换应用或焦点而重写剪贴板，也不能提前销毁待恢复的截图。
        if transientBorrowDepth > 0 { return false }
        if currentPasteboardChangeCount() != trackedChangeCount { clearTrackedState(); return false }
        return true
    }

    private func effectiveFrontmostApp() -> NSRunningApplication? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return front
    }

    private func scheduleDelayed(
        replacing existing: DispatchWorkItem?,
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> DispatchWorkItem {
        existing?.cancel()
        if let driver = testDriver {
            return driver.scheduleDelay(delay, action: action)
        }
        let work = DispatchWorkItem { Task { @MainActor in action() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        return work
    }

    private func clearPendingPasteFallback(invalidateInFlightProbe: Bool) {
        pendingPasteFallback?.cancel(); pendingPasteFallback = nil
        pendingPasteRequest = nil
        if invalidateInFlightProbe && isFallbackProbeInFlight {
            isFallbackProbeInFlight = false
            focusProbeGeneration.advance()
        }
    }

    private func clearPendingRevert(invalidateInFlightProbe: Bool) {
        pendingRevertWork?.cancel(); pendingRevertWork = nil
        pendingRevertPID = nil
        if invalidateInFlightProbe && isRevertProbeInFlight {
            isRevertProbeInFlight = false
            focusProbeGeneration.advance()
        }
    }

    private func cancelPendingTasks() {
        focusProbeGeneration.advance()
        isFallbackProbeInFlight = false
        isRevertProbeInFlight = false
        pendingPasteFallback?.cancel(); pendingPasteFallback = nil
        pendingPasteRequest = nil
        pendingRevertWork?.cancel(); pendingRevertWork = nil
        pendingRevertPID = nil
        pendingProbeRefresh?.cancel(); pendingProbeRefresh = nil
        pendingOwnershipCheck?.cancel(); pendingOwnershipCheck = nil
    }
}
