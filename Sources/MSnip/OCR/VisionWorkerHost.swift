import CoreGraphics
import Darwin
import Foundation
import MSnipCore

/// 离线 Vision 子进程（`--vision-worker`）入口：
/// - 独立承载 Apple `VNRecognizeTextRequest` / `VNDetectBarcodesRequest` 的 `Espresso` / `BNNS` 神经网络模型缓存，
/// - 闲置 25 秒或父进程关闭 stdin 管道后直接 `_exit(0)`，把几十到上百 MB 的模型内存全部归还系统。
///   模型编译结果由系统缓存在磁盘上，重新拉起的子进程第一次识字只比常驻慢 0.1–0.2 秒，不会重新编译。
enum VisionWorkerProcess {
    static func runMainLoop() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let respFD = dup(STDOUT_FILENO)
        guard respFD >= 0 else { _exit(1) }
        // 重定向 stdout 至 /dev/null，防止系统 Vision / CoreML 偶发控制台输出污染二进制响应帧
        let devNull = open("/dev/null", O_WRONLY)
        if devNull >= 0 {
            dup2(devNull, STDOUT_FILENO)
            close(devNull)
        }

        while true {
            guard VisionPipeIO.waitFD(STDIN_FILENO, events: Int16(POLLIN), timeoutMs: 25_000),
                  let headerData = VisionPipeIO.readExact(fd: STDIN_FILENO, count: VisionWorkerRequestHeader.byteSize, timeoutMs: 10_000),
                  let header = VisionWorkerRequestHeader.decode(headerData),
                  let rgbaData = VisionPipeIO.readExact(fd: STDIN_FILENO, count: header.payloadLength, timeoutMs: 15_000) else {
                break
            }

            let frame: Data = autoreleasepool {
                guard let cgImage = VisionWorkerCodec.makeCGImage(rgba: rgbaData, width: header.width, height: header.height) else {
                    return VisionWorkerResponse().encodeFrame()
                }
                return VisionTextExtractor.runInProcess(
                    op: header.op,
                    cgImage: cgImage,
                    exactCodeMode: header.exactCodeMode,
                    detectBarcodes: header.detectBarcodes
                ).encodeFrame()
            }

            if !VisionPipeIO.writeAll(fd: respFD, data: frame) { break }
        }
        close(respFD)
        _exit(0)
    }
}

/// 主进程侧离线 Vision 子进程客户端：单串行队列按需拉起、取消即跳过；模型还没编译好时耐心等系统编译（不中途结束，否则下次要从头编），
/// 已编译好仍超时才强杀子进程并改在进程内用处理器识别。启动后在后台预热，让用户第一次识字时模型已经编译好。
final class VisionWorkerClient: @unchecked Sendable {
    static let shared = VisionWorkerClient()

    private enum SendOutcome {
        case ok(VisionWorkerResponse)
        case timedOut
        case failed
    }

    private let queue = DispatchQueue(label: "top.xy.msnip.vision-worker", qos: .userInitiated)
    private var inPipe: Pipe?
    private var outPipe: Pipe?
    private var sigPipeIgnored = false
    /// 当前子进程是否已完成过一次请求（模型已加载），没完成过时读结果多等一会
    private var workerServedRequest = false
    /// 以下状态跨线程读写，用 `stateLock` 保护：正在等结果的用户请求数、当前请求是否在等系统第一次编译模型、是否已发出等待提示
    private let stateLock = NSLock()
    // 退出可从主线程打断管道读写。进程的登记、取走和关闭标记共用同一把锁。
    private var process: Process?
    private var shuttingDown = false
    private var isShuttingDown: Bool { stateLock.withLock { shuttingDown } }
    private var userWaiters = 0
    private var preparingInFlight = false
    private var preparationWaitNotified = false
    private var prewarmScheduled = false

    /// 用户的离线识别是否正在等系统第一次编译模型（等了 3 秒以上），静默识字的等待提示据此换成首次准备的说明
    var isPreparationWaitActive: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return preparationWaitNotified
    }

    private init() {}

    func request(
        op: VisionWorkerOp,
        image: CGImage,
        exactCodeMode: Bool = false,
        detectBarcodes: Bool = false
    ) async -> VisionWorkerResponse {
        if Task.isCancelled || isShuttingDown { return VisionWorkerResponse() }
        let cancelFlag = AtomicCancelFlag()
        let waitEnded = AtomicCancelFlag()
        beginUserWait()
        defer { if !waitEnded.testAndSet() { endUserWait() } }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                queue.async { [self] in
                    guard let result = processLocked(
                        op: op, image: image, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes, cancelFlag: cancelFlag
                    ) else {
                        cont.resume(returning: VisionWorkerResponse())
                        return
                    }
                    // 大图跨进程传输会临时分配数 MB 原始 RGBA 缓冲；完成后延迟归还大块空闲页，避免滞留为 Malloc Large (empty)
                    if image.width * image.height * 4 >= 2 * 1024 * 1024 {
                        DispatchQueue.main.async { MemoryRelief.schedule(delay: 1.0) }
                    }
                    cont.resume(returning: result)
                }
            }
        } onCancel: {
            cancelFlag.cancel()
            // 用户已放弃（关窗、退出截图）就收起等待提示；正在进行的编译照常完成并写入缓存
            if !waitEnded.testAndSet() { self.endUserWait() }
        }
    }

    /// 启动后在后台把还没编译的模型编好（每次升级系统、新装或缓存被清掉后一次），之后闲置 25 秒照常退出。
    /// 用户请求优先：有用户在等就不再排新的预热；低电量模式下跳过，留到用户第一次识字时再编
    func prewarmIfNeeded() {
        guard !isShuttingDown, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              let image = VisionModelPreparation.makeWarmupImage() else { return }
        stateLock.lock()
        let already = prewarmScheduled
        prewarmScheduled = true
        stateLock.unlock()
        guard !already else { return }
        queue.async { [self] in
            defer { stateLock.lock(); prewarmScheduled = false; stateLock.unlock() }
            for group in [VisionModelGroup.text, .formula] where VisionModelPreparation.needs(group) {
                stateLock.lock(); let busy = shuttingDown || userWaiters > 0; stateLock.unlock()
                if busy { return }
                let op: VisionWorkerOp = group == .formula ? .formula : .ocr
                let t0 = ProcessInfo.processInfo.systemUptime
                let outcome = sendLocked(op: op, image: image, exactCodeMode: false, detectBarcodes: group == .text)
                if isShuttingDown { return }
                let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
                if case .ok = outcome {
                    MSnipLog.info(.ocr, "Vision models prewarmed group=\(group.name) in \(ms)ms")
                } else {
                    MSnipLog.warning(.ocr, "Vision prewarm failed group=\(group.name) after \(ms)ms")
                    return
                }
            }
        }
    }

    private func beginUserWait() {
        stateLock.lock(); userWaiters += 1; stateLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [self] in
            stateLock.lock()
            let show = !shuttingDown && userWaiters > 0 && preparingInFlight && !preparationWaitNotified
            if show { preparationWaitNotified = true }
            stateLock.unlock()
            if show { NotificationCenter.default.post(name: .msnipVisionPreparationWait, object: true) }
        }
    }

    private func endUserWait() {
        stateLock.lock()
        userWaiters = max(0, userWaiters - 1)
        let hide = userWaiters == 0 && preparationWaitNotified
        if hide { preparationWaitNotified = false }
        stateLock.unlock()
        if hide { DispatchQueue.main.async { NotificationCenter.default.post(name: .msnipVisionPreparationWait, object: false) } }
    }

    func shutdown() {
        stateLock.lock()
        guard !shuttingDown else { stateLock.unlock(); return }
        shuttingDown = true
        let worker = process
        process = nil
        stateLock.unlock()
        // 子进程退出会唤醒 poll。文件句柄仍由原队列关闭，避免跨线程关闭时描述符被复用。
        Self.stop(worker, forceKill: true)
        queue.async { self.teardownLocked(forceKill: false) }
    }

    /// 串行逐段发送原比例像素，单段出错只回退该段。关窗取消后不再发送后续分段。
    private func processLocked(
        op: VisionWorkerOp, image: CGImage, exactCodeMode: Bool, detectBarcodes: Bool,
        cancelFlag: AtomicCancelFlag
    ) -> VisionWorkerResponse? {
        guard !cancelFlag.isCancelled, !isShuttingDown else { return nil }
        if op == .ocr, !VisionWorkerRequestHeader.canTransfer(width: image.width, height: image.height) {
            let plan = OCRStripPlanner.transferStrips(width: image.width, height: image.height)
            guard let (lines, codes) = OCRStripPlanner.recognize(image, vertical: plan.vertical, strips: plan.strips, using: { piece in
                guard let part = processLocked(
                    op: op, image: piece, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes, cancelFlag: cancelFlag
                ) else { return nil }
                return (part.observations, part.barcodes)
            }) else { return nil }
            return VisionWorkerResponse(observations: lines, barcodes: codes)
        }

        let t0 = ProcessInfo.processInfo.systemUptime
        let result: VisionWorkerResponse
        let modeTag: String
        let outcome = sendLocked(
            op: op, image: image, exactCodeMode: exactCodeMode,
            detectBarcodes: detectBarcodes, cancelFlag: cancelFlag
        )
        // 关窗时已进行的模型准备仍可完成，但取消或退出后不要再启动进程内识别。
        if cancelFlag.isCancelled || isShuttingDown {
            return nil
        }
        switch outcome {
        case .ok(let resp):
            result = resp
            modeTag = "worker"
        case .timedOut:
            // 子进程卡住超时（模型已编译好仍不出结果，或第一次编译超过两分钟）：扫码直接放弃，识字改在进程内只用处理器跑高精度（中日韩仍可识别）
            if op == .barcodes {
                result = VisionWorkerResponse()
                modeTag = "barcode-timeout-skip"
            } else {
                result = VisionTextExtractor.runInProcess(
                    op: op, cgImage: image, exactCodeMode: exactCodeMode,
                    detectBarcodes: detectBarcodes, cpuFallback: true
                )
                modeTag = "cpu-fallback"
            }
        case .failed:
            result = VisionTextExtractor.runInProcess(
                op: op, cgImage: image, exactCodeMode: exactCodeMode,
                detectBarcodes: detectBarcodes
            )
            modeTag = "in-process"
        }
        let ms = Int(((ProcessInfo.processInfo.systemUptime - t0) * 1000).rounded())
        if op == .ocr && (ms >= 2500 || modeTag != "worker") {
            MSnipLog.info(.ocr, "Vision op=\(op.rawValue) \(image.width)×\(image.height) finished in \(ms)ms via \(modeTag) lines=\(result.observations.count)")
        }
        return cancelFlag.isCancelled || isShuttingDown ? nil : result
    }

    private func sendLocked(
        op: VisionWorkerOp,
        image: CGImage,
        exactCodeMode: Bool,
        detectBarcodes: Bool, cancelFlag: AtomicCancelFlag? = nil
    ) -> SendOutcome {
        if !sigPipeIgnored {
            signal(SIGPIPE, SIG_IGN)
            sigPipeIgnored = true
        }
        let longSide = max(image.width, image.height)
        let shortSide = max(1, min(image.width, image.height))
        let isLongStrip = longSide > shortSide * OCRStripPlanner.maxAspect
        // 这组模型还没在当前系统上编译过：耐心等系统编译完（中途结束会丢掉进度），等待超过 3 秒时提示用户
        let group = VisionModelGroup(op: op)
        let needsPreparation = VisionModelPreparation.needs(group)
        stateLock.lock(); preparingInFlight = needsPreparation; stateLock.unlock()
        defer { stateLock.lock(); preparingInFlight = false; stateLock.unlock() }

        // 仅在首次命中闲置退出/管道断开时静默拉起新进程重试 1 次；超时卡住时直接强杀子进程并跳出，绝不做第二次漫长等待
        var lastStage = "unknown"
        for attempt in 0..<2 {
            // 预热没有用户任务。普通识别取消后，断管也不应重试或重新拉起子进程。
            guard cancelFlag?.isCancelled != true, !isShuttingDown else { return .failed }
            // 收到结果前子进程会创建自己的识别位图。写完管道就释放这一份，只有断管重试才重画。
            let wrote: Bool, outFD: Int32
            do {
                guard let rgba = VisionWorkerCodec.extractRGBA(from: image) else {
                    MSnipLog.warning(.ocr, "Vision worker RGBA extract failed (\(image.width)×\(image.height)); falling back in-process")
                    return .failed
                }
                guard cancelFlag?.isCancelled != true, let (input, output) = ensureWorkerLocked() else { return .failed }
                outFD = output
                let header = VisionWorkerRequestHeader(
                    op: op, exactCodeMode: exactCodeMode, detectBarcodes: detectBarcodes, width: rgba.width, height: rgba.height,
                    payloadLength: rgba.data.count
                ).encode()
                wrote = VisionPipeIO.writeAll(fd: input, data: header, timeoutMs: 5_000)
                    && VisionPipeIO.writeAll(fd: input, data: rgba.data, timeoutMs: 10_000)
            }
            let readTimeoutMs = VisionWorkerTimeouts.readTimeoutMs(
                op: op, isLongStrip: isLongStrip, workerWarm: workerServedRequest, needsPreparation: needsPreparation
            )
            if !wrote {
                lastStage = "pipe-write"
            } else if let respHdr = VisionPipeIO.readExact(fd: outFD, count: VisionWorkerResponse.headerByteSize, timeoutMs: readTimeoutMs) {
                if let parsed = VisionWorkerResponse.decodeHeader(respHdr), parsed.ok {
                    if let body = VisionPipeIO.readExact(fd: outFD, count: parsed.payloadLength, timeoutMs: 10_000) {
                        if let resp = VisionWorkerResponse.decodeBody(body) {
                            workerServedRequest = true
                            if needsPreparation && VisionModelGroup.provesPrepared(op: op) { VisionModelPreparation.markPrepared(group) }
                            return .ok(resp)
                        }
                        lastStage = "decode-body"
                    } else {
                        lastStage = "read-body"
                    }
                } else {
                    lastStage = "decode-header"
                }
            } else {
                lastStage = "read-header"
            }

            if isShuttingDown { return .failed }
            let exitDetail = workerExitDetailLocked()
            let timedOutRunning = (lastStage == "read-header" || lastStage == "read-body") && exitDetail == "running"
            teardownLocked(forceKill: timedOutRunning)

            if timedOutRunning {
                MSnipLog.warning(.ocr, "Vision worker timed out op=\(op.rawValue) stage=\(lastStage) \(image.width)×\(image.height) after \(readTimeoutMs)ms; killed worker and switching to CPU fallback")
                return .timedOut
            }
            if attempt == 0 && (exitDetail == "idle-exit" || lastStage == "pipe-write") { continue }
            MSnipLog.warning(.ocr, "Vision worker failed op=\(op.rawValue) stage=\(lastStage) worker=\(exitDetail) attempt=\(attempt + 1); \(attempt == 0 ? "retrying" : "falling back in-process")")
        }
        return .failed
    }

    private func workerExitDetailLocked() -> String {
        guard let proc = stateLock.withLock({ process }) else { return "none" }
        if proc.isRunning { return "running" }
        if proc.terminationReason == .exit && proc.terminationStatus == 0 { return "idle-exit" }
        let reason = proc.terminationReason == .uncaughtSignal ? "signal" : "exit"
        return "\(reason)#\(proc.terminationStatus)"
    }

    private func ensureWorkerLocked() -> (Int32, Int32)? {
        guard !isShuttingDown else { return nil }
        if let proc = stateLock.withLock({ process }), proc.isRunning, let inp = inPipe, let outp = outPipe {
            return (inp.fileHandleForWriting.fileDescriptor, outp.fileHandleForReading.fileDescriptor)
        }
        teardownLocked(forceKill: false)
        guard let exe = Bundle.main.executableURL else { return nil }

        let inp = Pipe()
        let outp = Pipe()
        let proc = Process()
        proc.executableURL = exe
        proc.arguments = ["--vision-worker"]
        proc.standardInput = inp
        proc.standardOutput = outp
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            inp.fileHandleForWriting.closeFile(); inp.fileHandleForReading.closeFile()
            outp.fileHandleForWriting.closeFile(); outp.fileHandleForReading.closeFile()
            MSnipLog.warning(.ocr, "Vision worker launch failed, falling back in-process", error: error)
            return nil
        }
        // 关闭父进程侧不需要的远端句柄，确保仅子进程持有读/写端，子进程退出时立即触发 EOF
        inp.fileHandleForReading.closeFile()
        outp.fileHandleForWriting.closeFile()
        let inFD = inp.fileHandleForWriting.fileDescriptor
        let fl = fcntl(inFD, F_GETFL)
        if fl >= 0 { _ = fcntl(inFD, F_SETFL, fl | O_NONBLOCK) }

        // 进程启动期间也可能收到退出，不能留下未登记的子进程。
        stateLock.lock()
        if shuttingDown {
            stateLock.unlock()
            Self.stop(proc, forceKill: true)
            inp.fileHandleForWriting.closeFile()
            outp.fileHandleForReading.closeFile()
            return nil
        }
        process = proc
        stateLock.unlock()
        inPipe = inp; outPipe = outp; workerServedRequest = false
        return (inFD, outp.fileHandleForReading.fileDescriptor)
    }

    private func detachWorkerLocked() -> Process? {
        inPipe?.fileHandleForWriting.closeFile()
        outPipe?.fileHandleForReading.closeFile()
        inPipe = nil; outPipe = nil
        return stateLock.withLock { let current = process; process = nil; return current }
    }

    private func teardownLocked(forceKill: Bool) {
        Self.stop(detachWorkerLocked(), forceKill: forceKill)
    }

    private static func stop(_ worker: Process?, forceKill: Bool) {
        guard let worker, worker.isRunning else { return }
        let pid = worker.processIdentifier
        if forceKill && pid > 0 { _ = Darwin.kill(pid, SIGKILL) }
        else { worker.terminate() }
    }
}

private final class AtomicCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    /// 置位并返回之前的值：保证某件事只做一次
    func testAndSet() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let was = cancelled
        cancelled = true
        return was
    }
}

private enum VisionPipeIO {
    static func waitFD(_ fd: Int32, events: Int16, timeoutMs: Int32) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(1, timeoutMs)) * 1_000_000
        return waitFD(fd, events: events, deadline: deadline)
    }

    static func waitFD(_ fd: Int32, events: Int16, deadline: UInt64) -> Bool {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { return false }
            let remainMs = Int32(min(UInt64(Int32.max), (deadline - now) / 1_000_000 + 1))
            var pfd = pollfd(fd: fd, events: events, revents: 0)
            let ready = poll(&pfd, 1, remainMs)
            if ready > 0 { return true }
            if ready < 0 && errno == EINTR { continue }
            return false
        }
    }

    static func writeAll(fd: Int32, data: Data, timeoutMs: Int32 = 15_000) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            let deadline = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(1, timeoutMs)) * 1_000_000
            while sent < raw.count {
                let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    if !waitFD(fd, events: Int16(POLLOUT), deadline: deadline) { return false }
                } else {
                    return false
                }
            }
            return true
        }
    }

    static func readExact(fd: Int32, count: Int, timeoutMs: Int32) -> Data? {
        guard count >= 0 else { return nil }
        if count == 0 { return Data() }
        var out = Data(count: count)
        let ok: Bool = out.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var got = 0
            let deadline = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(1, timeoutMs)) * 1_000_000
            while got < count {
                if !waitFD(fd, events: Int16(POLLIN), deadline: deadline) { return false }
                let n = Darwin.read(fd, base.advanced(by: got), count - got)
                if n > 0 {
                    got += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        return ok ? out : nil
    }
}
