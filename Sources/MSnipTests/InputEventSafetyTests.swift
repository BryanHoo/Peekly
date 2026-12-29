import CoreGraphics
import Foundation
import MSnipCore

func testInputEventSafety() {
    var tap = EventTapRecovery()
    check(!tap.shouldResume(after: .tapDisabledByUserInput, now: 10),
          "用户停用监听时应放行原事件并回退，不能自动重启")
    check(tap.isSuspended && !tap.shouldResume(after: .tapDisabledByTimeout, now: 30),
          "切换设置或迟到的超时不能解除用户停用状态")
    tap = EventTapRecovery()
    check(tap.shouldResume(after: .tapDisabledByTimeout, now: 1), "偶发超时允许一次延后恢复")
    check(tap.shouldResume(after: .tapDisabledByTimeout, now: 30), "稳定运行后允许新的单次恢复")
    check(!tap.shouldResume(after: .tapDisabledByTimeout, now: 31) && tap.isSuspended,
          "连续超时的监听保持停用，避免反复抢占输入")

    MainActor.assumeIsolated {
        var trusted = true, canPost = false
        let access = InputEventAccess(accessibility: { trusted }, postEvents: { canPost })
        var events: [String] = []
        var interrupted = false
        access.onPostDenied = { interrupted = true }
        check(!access.post { events.append("key") }, "辅助功能已开启也要单独检查模拟输入权限")
        check(interrupted, "系统拒绝模拟输入时通知其他正在进行的输入操作")
        canPost = true
        check(access.post { events += ["down", "up"] }, "允许时同一组按下和松开一起发送")
        interrupted = false
        trusted = false
        check(!access.post { events.append("scroll") } && events == ["down", "up"] && interrupted,
              "运行中撤权后不能再投递滚轮")
        testTapFallback()
        testTapResume()
        testSilentRevocation()
        testEditorTapDelivery()
        testApplicationReplacement(.replaceBundle)
        testApplicationReplacement(.replaceExecutable)
        testApplicationReplacement(.rewriteExecutable)
    }
}

@MainActor
private func testEditorTapDelivery() {
    var receive: InputEventTap.Receiver?
    let access = InputEventAccess(accessibility: { true }, postEvents: { false })
    let tap = InputEventTap(.editor, access: access) { _, options, receiver in
        check(options == .listenOnly, "编辑器始终使用只读监听")
        receive = receiver
        return (resume: { true }, close: { receive = nil })
    }
    var delivered: [Int] = []
    func listen(to pid: Int) {
        check(tap.start(mask: 1) { [weak tap] _, _ in
            tap?.enqueueIfCurrent { delivered.append(pid) }
            return false
        }, "编辑器只读监听无需模拟输入权限")
    }
    let key = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true)!
    key.flags = .maskCommand
    listen(to: 1)
    check(receive?(.keyDown, key) == false, "被动监听不能拦截粘贴")
    listen(to: 2)
    _ = receive?(.keyDown, key)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(delivered == [2], "换编辑器后只能交付新监听收到的按键")
    _ = receive?(.keyDown, key)
    _ = receive?(.tapDisabledByUserInput, key)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(delivered == [2] && receive == nil, "监听已停用时不能再交付队列中的粘贴")
}

@MainActor
private func testSilentRevocation() {
    var allowed = true, fallback = false, checks = 0
    var receive: InputEventTap.Receiver?
    let gate = InputEventAccess(accessibility: { true }, postEvents: { checks += 1; return allowed })
    let tap = InputEventTap(.hotKey, access: gate) { _, _, receiver in
        receive = receiver
        return (resume: { true }, close: {})
    }
    tap.start(mask: 1, onFallback: { fallback = true }) { _, _ in false }
    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
    allowed = false
    let passed = (0..<100).allSatisfy { _ in receive?(.keyDown, event) == false }
    check(passed && !fallback && checks == 1, "普通按键须立即放行，回调里不查询权限")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(fallback && !tap.isActive && checks == 2, "没有系统通知时，连续输入也只需一次异步复核就能发现撤权")
}

private enum ApplicationUpdate { case replaceBundle, replaceExecutable, rewriteExecutable }

@MainActor
private func testApplicationReplacement(_ update: ApplicationUpdate) {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    do {
        let app = root.appendingPathComponent("Test.app")
        let binary = app.appendingPathComponent("Contents/MacOS/Test")
        try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: binary)
        let access = InputEventAccess(accessibility: { true }, postEvents: { true })
        var listening = false
        let tap = InputEventTap(.hotKey, access: access) { _, _, _ in
            listening = true
            return (resume: { true }, close: { listening = false })
        }
        check(tap.start(mask: 1) { _, _ in false }, "覆盖前可以正常监听")
        var stopped = false
        check(access.observeUpdates(bundleURL: app, executableURL: binary) { tap.stop(); stopped = true },
              "仅观察测试目录里的应用包")
        try Data("unrelated".utf8).write(to: app.appendingPathComponent(".metadata"))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        check(!stopped && access.canPost, "普通目录变更不能误停热键")
        if update == .replaceBundle {
            try fm.moveItem(at: app, to: root.appendingPathComponent("Previous.app"))
            try fm.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if update == .rewriteExecutable {
            let handle = try FileHandle(forWritingTo: binary)
            try handle.write(contentsOf: Data("new".utf8))
            try handle.close()
        } else {
            try Data("new".utf8).write(to: binary, options: .atomic)
        }
        let deadline = Date(timeIntervalSinceNow: 2)
        while !stopped && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        check(stopped && !access.canListen && !access.canPost, "覆盖安装后旧进程要停止监听和模拟输入")
        check(!listening && !tap.start(mask: 1) { _, _ in false }, "覆盖后刷新设置不能重新挂载旧监听")
        check(!InputEventTap(.editor, access: access).start(mask: 1) { _, _ in false }, "覆盖后也不能重新挂载只读监听")
        check(!access.post { check(false, "换包后不能迟到补贴") }, "外部更新后拒绝旧进程的新请求")
    } catch {
        check(false, "准备换包测试失败 \(error)")
    }
}

@MainActor
private func testTapResume() {
    let access = InputEventAccess(accessibility: { true }, postEvents: { true })
    var receive: InputEventTap.Receiver?
    var canResume = true
    let tap = InputEventTap(.hotKey, access: access) { _, _, receiver in
        receive = receiver
        return (resume: { canResume }, close: {})
    }
    let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
    var fallback = false, pendingGesture = true
    func start() {
        fallback = false
        tap.resetSuspension()
        tap.start(mask: 1, beforeResume: { pendingGesture = false }, onFallback: { fallback = true }) { _, _ in false }
    }
    func timeout() {
        _ = receive?(.tapDisabledByTimeout, key)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    }
    start()
    timeout()
    check(!pendingGesture, "恢复前要清掉被中断的拖动状态")
    check(tap.isActive && !fallback && receive?(.keyDown, key) == false, "恢复后未绑定的普通按键放行")
    timeout()
    check(tap.isSuspended && fallback && !tap.isActive, "连续超时自动降级")
    start()
    canResume = false
    timeout()
    check(tap.isSuspended && fallback && !tap.isActive, "系统未能重新启用端口也要降级")
    canResume = true
    tap.resetSuspension()
    tap.start(mask: 1, beforeResume: { tap.stop() }) { _, _ in false }
    timeout()
    check(!tap.isActive, "清理手势时会话已结束，不能重新启用已释放的端口")
}

/// 仅替换系统端口。测试事件只送到回调，永不写入系统输入流。
@MainActor
private func testTapFallback() {
    var allowed = true
    let access = InputEventAccess(accessibility: { true }, postEvents: { allowed })
    var receive: InputEventTap.Receiver?
    var listening = false
    let tap = InputEventTap(.hotKey, access: access) { _, options, receiver in
        check(options == .defaultTap, "需要拦截时应保留主动监听")
        receive = receiver
        listening = true
        return (resume: { listening = true; return true }, close: { listening = false })
    }
    var fallback = false
    let key = CGEvent(keyboardEventSource: nil, virtualKey: 40, keyDown: true)!
    check(tap.start(mask: 1, onFallback: { fallback = true }) { _, _ in true }, "授权后可接管已绑定的热键")
    check(receive?(.keyDown, key) == true, "正常监听可处理已绑定的热键")
    listening = false
    check(receive?(.tapDisabledByTimeout, key) == false && !listening, "回调内不重新启用监听")
    check(receive?(.keyDown, key) == false, "等待恢复时原按键放行")
    allowed = false
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(fallback && !listening && !tap.isActive, "延后复核时权限丢失应卸载监听并通知回退")
    allowed = true
    fallback = false
    check(tap.start(mask: 1, onFallback: { fallback = true }) { _, _ in true }, "恢复授权允许重新注册")
    let old = receive
    _ = receive?(.tapDisabledByTimeout, key)
    tap.stop()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(!listening && !fallback && old?(.keyDown, key) == false, "关闭后旧回调不能重启监听或触发回退")
    tap.resetSuspension()
    tap.start(mask: 1, onFallback: { fallback = true }) { _, _ in true }
    check(old?(.keyDown, key) == false, "旧回调不能接管新一轮监听的按键")
    _ = receive?(.tapDisabledByTimeout, key)
    _ = receive?(.tapDisabledByUserInput, key)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
    check(fallback && !listening && tap.isSuspended, "恢复期间用户禁用时不能重新开启")
    check(!tap.start(mask: 1) { _, _ in true }, "设置页刷新不能重新开启已停用的热键")
    tap.resetSuspension()
    check(tap.start(mask: 1) { _, _ in true }, "用户手动重新开启后允许重试")
}
