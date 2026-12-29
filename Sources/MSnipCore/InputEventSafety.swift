import ApplicationServices
import Foundation

/// 系统允许读辅助功能不代表允许投递事件。只做静默检查，不在事件拦截回调内查询权限。
@MainActor
package final class InputEventAccess {
    package static let shared = InputEventAccess(accessibility: AXIsProcessTrusted, postEvents: CGPreflightPostEventAccess)

    private let accessibility: () -> Bool
    private let postEvents: () -> Bool
    private var watchers: [DispatchSourceFileSystemObject] = []
    package private(set) var applicationReplaced = false
    package var onPostDenied: (() -> Void)?

    package init(accessibility: @escaping () -> Bool, postEvents: @escaping () -> Bool) {
        self.accessibility = accessibility
        self.postEvents = postEvents
    }

    deinit { for source in watchers { source.cancel() } }

    package var canListen: Bool { !applicationReplaced && accessibility() }
    package var canPost: Bool { permissions.post }
    package var permissions: (listen: Bool, post: Bool) {
        let listen = canListen
        return (listen, listen && postEvents())
    }

    /// 单独观察 .app 目录和可执行文件。替换目录时旧文件可能仍在，原地改写时目录也可能不动。
    /// 不监听目录的普通写入，修改扩展属性、生成 Finder 元数据不会停用输入。
    @discardableResult
    package func observeUpdates(bundleURL: URL, executableURL: URL, onReplacement: @escaping @MainActor () -> Void) -> Bool {
        guard !applicationReplaced, watchers.isEmpty else { return false }
        let removed: DispatchSource.FileSystemEvent = [.delete, .rename, .revoke]
        for (url, events) in [(bundleURL, removed), (executableURL, removed.union([.write, .extend]))] {
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else {
                for source in watchers { source.cancel() }
                watchers.removeAll()
                return false
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: events, queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.applicationReplaced else { return }
                    self.applicationReplaced = true
                    for watch in self.watchers { watch.cancel() }
                    self.watchers.removeAll()
                    onReplacement()
                }
            }
            watchers.append(source)
            source.resume()
        }
        return true
    }

    /// 一组按下、松开共用一次检查，避免中途丢失配对的松开事件。
    @discardableResult
    package func post(_ send: () -> Void) -> Bool {
        guard canPost else {
            if !applicationReplaced { onPostDenied?() }
            return false
        }
        send()
        return true
    }
}

/// 每个事件监听单独保存。用户主动禁用后，只有显式重新开启才能继续使用。
package struct EventTapRecovery {
    package fileprivate(set) var isSuspended = false
    fileprivate var userDisabled = false
    private var lastTimeout: TimeInterval?

    package init() {}

    package mutating func shouldResume(after type: CGEventType, now: TimeInterval) -> Bool {
        if type == .tapDisabledByUserInput { userDisabled = true }
        guard !isSuspended, type == .tapDisabledByTimeout || userDisabled else { return false }
        // 唤醒后的单次超时可以恢复，但 10 秒内再次超时就让出监听。
        if userDisabled || lastTimeout.map({ now - $0 < 10 }) == true {
            isSuspended = true
            return false
        }
        lastTimeout = now
        return true
    }
}

/// 三种监听都只挂在主 RunLoop。回调返回 true 才拦截原事件，停用后先放行，再到主队列做权限检查。
package final class InputEventTap {
    package enum Kind: String { case hotKey, editor, longShot }
    package typealias Receiver = @MainActor (CGEventType, CGEvent) -> Bool
    package typealias Port = (resume: () -> Bool, close: () -> Void)
    package typealias Install = @MainActor (CGEventMask, CGEventTapOptions, @escaping Receiver) -> Port?

    private let kind: Kind
    private let access: InputEventAccess?
    private let install: Install?
    private var port: Port?
    private var generation: UInt = 0
    private var nextAccessCheck: TimeInterval = 0
    private var recovery = EventTapRecovery()
    package private(set) var isActive = false
    package var isSuspended: Bool { recovery.isSuspended }

    package init(_ kind: Kind, access: InputEventAccess? = nil, install: Install? = nil) {
        self.kind = kind
        self.access = access
        self.install = install
    }

    deinit { stop() }

    @MainActor private func authorized(for options: CGEventTapOptions) -> Bool {
        let gate = access ?? .shared
        return options == .listenOnly ? gate.canListen : gate.canPost
    }

    package func stop() {
        generation &+= 1
        isActive = false
        port?.close()
        port = nil
    }

    package func resetSuspension() { recovery = EventTapRecovery() }

    /// 切换编辑器时旧监听和新监听可能在同一轮主队列中交替，单看 isActive 会把旧按键交给新窗口。
    @MainActor
    package func enqueueIfCurrent(_ action: @escaping @MainActor () -> Void) {
        guard isActive else { return }
        let current = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive, self.generation == current else { return }
            action()
        }
    }

    @MainActor @discardableResult
    package func start(mask: CGEventMask,
                       beforeResume: @escaping @MainActor () -> Void = {},
                       onFallback: @escaping @MainActor () -> Void = {},
                       handle: @escaping Receiver) -> Bool {
        stop()
        // 编辑器只感应按键，不能拦截。安装、运行中复核和超时恢复共用本次的监听方式。
        let options: CGEventTapOptions = kind == .editor ? .listenOnly : .defaultTap
        guard !isSuspended, authorized(for: options) else { return false }
        nextAccessCheck = 0
        let current = generation
        let receive: Receiver = { [weak self] type, event in
            guard let self, self.generation == current, self.port != nil else { return false }
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                let retry = self.recovery.shouldResume(after: type, now: ProcessInfo.processInfo.systemUptime)
                guard self.isActive else { return false }
                self.isActive = false
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == current, let port = self.port else { return }
                    if retry && !self.isSuspended && self.authorized(for: options) {
                        // 停用期间可能错过松开事件。结束旧手势时会话本身也可能被关闭。
                        beforeResume()
                        guard self.generation == current else { return }
                        if port.resume() {
                            self.nextAccessCheck = 0
                            self.isActive = true
                            MSnipLog.info(.hotkey, "\(self.kind.rawValue) event tap resumed after timeout")
                            return
                        }
                        self.recovery.isSuspended = true
                    }
                    let reason = self.recovery.userDisabled ? "user disabled" : (self.isSuspended ? "timeout" : "permission lost")
                    MSnipLog.warning(.hotkey, "\(self.kind.rawValue) event tap stopped: \(reason)")
                    self.stop()
                    onFallback()
                }
                return false
            }
            guard self.isActive else { return false }
            // PostEvent 可以单独失效，不一定有 AX 通知。只在实际有输入时异步复核，不等系统回复。
            let now = ProcessInfo.processInfo.systemUptime
            if now >= self.nextAccessCheck {
                self.nextAccessCheck = .infinity
                self.enqueueIfCurrent { [weak self] in
                    guard let self else { return }
                    self.nextAccessCheck = ProcessInfo.processInfo.systemUptime + 2
                    guard !self.authorized(for: options) else { return }
                    MSnipLog.warning(.permission, "\(self.kind.rawValue) event tap lost access")
                    self.stop()
                    onFallback()
                }
            }
            let consumed = handle(type, event)
            return options == .defaultTap && consumed
        }
        if let install { port = install(mask, options, receive) }
        else { port = systemPort(mask: mask, options: options, receive: receive) }
        isActive = port != nil
        return isActive
    }

    private final class Callback {
        let receive: Receiver
        init(_ receive: @escaping Receiver) { self.receive = receive }
    }

    @MainActor private func systemPort(mask: CGEventMask, options: CGEventTapOptions, receive: @escaping Receiver) -> Port? {
        let callback = Callback(receive)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: kind == .longShot ? .tailAppendEventTap : .headInsertEventTap,
            options: options,
            eventsOfInterest: mask, callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let callback = Unmanaged<Callback>.fromOpaque(info).takeUnretainedValue()
                let consumed = MainActor.assumeIsolated { callback.receive(type, event) }
                return consumed ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(callback).toOpaque()
        ) else { return nil }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return nil
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        let close = {
            // 系统只借用 refcon，端口失效后才释放。
            withExtendedLifetime(callback) {
                CFMachPortInvalidate(tap)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
        }
        guard CGEvent.tapIsEnabled(tap: tap) else { close(); return nil }
        return (resume: {
            guard CFMachPortIsValid(tap) else { return false }
            CGEvent.tapEnable(tap: tap, enable: true)
            return CGEvent.tapIsEnabled(tap: tap)
        }, close: close)
    }
}
