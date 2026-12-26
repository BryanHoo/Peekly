import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import MSnipCore
import ScreenCaptureKit
import Security
import VideoToolbox

/// 单块显示器的冻结快照数据（线程安全惰性解包采样器，窗口瞬时冻结后再后台预热）
final class ScreenSnapshot: @unchecked Sendable {
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    let cgImage: CGImage
    let scaleFactor: CGFloat

    private let samplerLock = NSLock()
    private var _sampler: PixelSampler?

    var isSamplerReady: Bool {
        samplerLock.lock()
        defer { samplerLock.unlock() }
        return _sampler != nil
    }

    var sampler: PixelSampler {
        samplerLock.lock()
        if let existing = _sampler {
            samplerLock.unlock()
            return existing
        }
        samplerLock.unlock()
        let created = PixelSampler(cgImage: cgImage)
        samplerLock.lock()
        if let existing = _sampler {
            samplerLock.unlock()
            return existing
        }
        _sampler = created
        samplerLock.unlock()
        return created
    }

    private var preheatDispatched = false

    func preheatSamplerInBackground(completion: @escaping @MainActor () -> Void) {
        if isSamplerReady {
            Task { @MainActor in completion() }
            return
        }
        samplerLock.lock()
        let shouldDispatch = !preheatDispatched
        preheatDispatched = true
        samplerLock.unlock()
        guard shouldDispatch else { return }
        Task.detached(priority: .high) { [weak self] in
            guard let self else { return }
            _ = self.sampler
            await MainActor.run { completion() }
        }
    }

    init(screen: NSScreen, displayID: CGDirectDisplayID, cgImage: CGImage) {
        self.screen = screen
        self.displayID = displayID
        self.cgImage = cgImage
        let screenWidthPt = max(1.0, screen.frame.width)
        self.scaleFactor = CGFloat(cgImage.width) / screenWidthPt
    }
}

/// 跨 macOS 版本极速零色差屏幕抓取引擎：
/// - 缓存显示器 `SCContentFilter` 与目标标准色域（等价 Display P3 屏保留 `.displayP3`，外接 HDR / 自定义 ICC 屏自动归一化为 `.sRGB`）；
/// - 显示器热插拔、分辨率或色彩配置文件变化时自动失效重建缓存。
enum ScreenCapturer {
    @MainActor static var runtimeVerifiedAccess = false {
        didSet { if runtimeVerifiedAccess && !oldValue { hasTCCRecord = true } }
    }

    /// 本程序（按代码签名 CDHash 区分）在系统「录屏」授权列表里已有记录：确认过有权限，或用户刚从引导卡片把 MSnip 拖进了列表。
    /// 没有记录时第一次调用 `SCShareableContent` 会立刻弹出系统授权框，和我们自己的提示、拖动引导同时出现，
    /// 点系统框又会绕开拖动引导；所以没有记录时只做静默判断，不碰 ScreenCaptureKit
    @MainActor static var hasTCCRecord: Bool {
        get { UserDefaults.standard.string(forKey: tccRecordKey) == codeIdentity }
        set {
            guard newValue != hasTCCRecord else { return }
            if newValue { UserDefaults.standard.set(codeIdentity, forKey: tccRecordKey) } else { UserDefaults.standard.removeObject(forKey: tccRecordKey) }
        }
    }
    private static let tccRecordKey = "PeeklyScreenCaptureTCCRecord"
    /// ad-hoc 签名的授权记录绑定 CDHash，换了二进制旧记录就不算数；取不到签名信息时退回版本号
    private static let codeIdentity: String = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        if SecCodeCopySelf([], &code) == errSecSuccess, let code,
           SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
           SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
           let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data {
            return hash.map { String(format: "%02x", $0) }.joined()
        }
        let plist = Bundle.main.infoDictionary
        return "v\(plist?["CFBundleShortVersionString"] as? String ?? "?")-\(plist?["CFBundleVersion"] as? String ?? "?")"
    }()

    /// 现在调用 ScreenCaptureKit 不会弹出系统授权框
    @MainActor static var canUseScreenCaptureKitSilently: Bool {
        runtimeVerifiedAccess || CGPreflightScreenCaptureAccess() || hasTCCRecord
    }

    @MainActor private static var cachedDisplayFilters: [CGDirectDisplayID: AnyObject] = [:]
    @MainActor private static var cachedCaptureColorSpaceNames: [CGDirectDisplayID: (space: CGColorSpace, name: CFString)] = [:]
    @MainActor private static var screenObserverRegistered = false

    @MainActor
    private static func registerScreenObserverIfNeeded() {
        guard !screenObserverRegistered else { return }
        screenObserverRegistered = true
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                cachedDisplayFilters.removeAll()
                cachedCaptureColorSpaceNames.removeAll()
            }
        }
    }

    /// 按显示器缓存标准抓取色域（等价 Display P3 屏保留 `.displayP3`，自定义 ICC / 外接 HDR BT.2020 等一律请求 `.sRGB`）；
    /// 每次用 `CFEqual` 核对当前显示器色域引用，只改 ICC 或开关 HDR 未触发屏幕参数通知时也不会命中过期缓存。
    @MainActor
    static func captureColorSpaceName(for screen: NSScreen, displayID: CGDirectDisplayID? = nil) -> CFString {
        registerScreenObserverIfNeeded()
        let id = displayID ?? screenDisplayID(screen)
        let displayCS = screen.colorSpace?.cgColorSpace ?? id.map { CGDisplayCopyColorSpace($0) }
        if let id, let displayCS, let hit = cachedCaptureColorSpaceNames[id], CFEqual(hit.space, displayCS) {
            return hit.name
        }
        let chosen = CaptureColorSpace.preferredCaptureColorSpaceName(for: displayCS)
        if let id, let displayCS { cachedCaptureColorSpaceNames[id] = (displayCS, chosen) }
        return chosen
    }

    private static func normalizeCapturedFrame(
        _ image: CGImage,
        expectedName: CFString?,
        displayColorSpace: CGColorSpace?
    ) -> CGImage {
        if let expectedName {
            let actualName = image.colorSpace?.name
            if actualName == nil || !CFEqual(actualName!, expectedName) {
                MSnipLog.warning(
                    .capture,
                    "Captured colorSpace mismatch requested=\(expectedName as String) actual=\(CaptureColorSpace.diagnosticTag(for: image.colorSpace)) display=\(CaptureColorSpace.diagnosticTag(for: displayColorSpace))"
                )
            }
        }
        return CaptureColorSpace.normalizedCapturedImage(image)
    }

    /// 检查屏幕录制权限：优先走 0 开销的 `CGPreflightScreenCaptureAccess()`；
    /// 返回 false 且已有授权记录时再用 `SCShareableContent` 穿透进程内旧缓存（拖入开启后不用重启就能识别），
    /// 没有记录时直接返回 false，见 `hasTCCRecord`
    @MainActor
    static func hasScreenCapturePermission() async -> Bool {
        if runtimeVerifiedAccess || CGPreflightScreenCaptureAccess() {
            runtimeVerifiedAccess = true
            return true
        }
        guard hasTCCRecord else { return false }
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
           !content.displays.isEmpty {
            runtimeVerifiedAccess = true
            for d in content.displays {
                cachedDisplayFilters[d.displayID] = SCContentFilter(display: d, excludingWindows: [])
            }
            return true
        }
        return false
    }

    @MainActor
    static func captureAllScreens() async -> [ScreenSnapshot] {
        registerScreenObserverIfNeeded()
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return [] }
        return await captureScreens(screens)
    }

    /// 仅抓取指定单块显示器（供「重截上次区域」直通使用，跳过副屏抓拍与整屏位图解包）
    @MainActor
    static func captureScreen(displayID: CGDirectDisplayID) async -> ScreenSnapshot? {
        registerScreenObserverIfNeeded()
        let screens = NSScreen.screens
        guard let target = screens.first(where: { screenDisplayID($0) == displayID }) ?? screens.first else {
            return nil
        }
        return await captureScreens([target]).first
    }

    @MainActor
    private static func captureScreens(_ screens: [NSScreen]) async -> [ScreenSnapshot] {
        // 还没授权时直接返回空，由调用方打开权限引导；去抓屏会弹出系统授权框，和引导同时出现
        guard canUseScreenCaptureKitSilently else {
            MSnipLog.info(.permission, "Screen recording not granted yet; skipped capture to keep the system prompt away")
            return []
        }
        if let sck = await captureViaScreenCaptureKit(screens: screens), !sck.isEmpty {
            runtimeVerifiedAccess = true
            return sck
        }
        // ScreenCaptureKit 偶发失败（如显示器刚热插拔）时，用 CoreGraphics 旧接口兜底再抓一次
        MSnipLog.warning(.capture, "ScreenCaptureKit capture failed for \(screens.count) display(s); falling back to CoreGraphics")
        let legacy = captureViaLegacyCoreGraphics(screens: screens)
        if !legacy.isEmpty {
            runtimeVerifiedAccess = true
        } else {
            MSnipLog.error(.capture, "All capture paths returned no image (displays=\(screens.count), preflight=\(CGPreflightScreenCaptureAccess()))")
        }
        return legacy
    }

    @MainActor
    private static func ensureDisplayFilters(for screens: [NSScreen]) async -> [CGDirectDisplayID: SCContentFilter]? {
        let neededIDs = screens.compactMap(screenDisplayID)
        var out: [CGDirectDisplayID: SCContentFilter] = [:]
        for id in neededIDs {
            if let hit = cachedDisplayFilters[id] as? SCContentFilter { out[id] = hit }
        }
        if out.count == neededIDs.count && !out.isEmpty { return out }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            MSnipLog.warning(.capture, "SCShareableContent unavailable", error: error)
            return nil
        }
        cachedDisplayFilters.removeAll()
        out.removeAll()
        for d in content.displays {
            let f = SCContentFilter(display: d, excludingWindows: [])
            cachedDisplayFilters[d.displayID] = f
            out[d.displayID] = f
        }
        return out
    }

    private struct DisplayCaptureSpec: @unchecked Sendable {
        let index: Int
        let displayID: CGDirectDisplayID
        let filter: SCContentFilter
        let cfg: SCStreamConfiguration
        let expectedColorSpaceName: CFString
        let displayColorSpace: CGColorSpace?
    }

    @inline(never)
    private static func captureDisplayBatch(_ batch: [DisplayCaptureSpec]) async -> [(Int, CGDirectDisplayID, CGImage)] {
        if batch.count == 1, let s = batch.first {
            do {
                let raw = try await SCScreenshotManager.captureImage(contentFilter: s.filter, configuration: s.cfg)
                let img = normalizeCapturedFrame(raw, expectedName: s.expectedColorSpaceName, displayColorSpace: s.displayColorSpace)
                return [(s.index, s.displayID, img)]
            } catch {
                MSnipLog.warning(.capture, "SCScreenshotManager capture failed", error: error)
                return []
            }
        }
        return await withTaskGroup(of: (Int, CGDirectDisplayID, CGImage)?.self) { group in
            for s in batch {
                group.addTask {
                    guard let raw = try? await SCScreenshotManager.captureImage(contentFilter: s.filter, configuration: s.cfg) else {
                        return nil
                    }
                    let img = normalizeCapturedFrame(raw, expectedName: s.expectedColorSpaceName, displayColorSpace: s.displayColorSpace)
                    return (s.index, s.displayID, img)
                }
            }
            var out: [(Int, CGDirectDisplayID, CGImage)] = []
            for await item in group { if let item { out.append(item) } }
            return out
        }
    }

    @MainActor
    private static func captureViaScreenCaptureKit(screens: [NSScreen]) async -> [ScreenSnapshot]? {
        guard let filterMap = await ensureDisplayFilters(for: screens) else { return nil }

        var specs: [DisplayCaptureSpec] = []
        for (idx, screen) in screens.enumerated() {
            guard let id = screenDisplayID(screen), let filter = filterMap[id] else { continue }
            let cfg = SCStreamConfiguration()
            let scale = screen.backingScaleFactor
            let displayCS = screen.colorSpace?.cgColorSpace ?? CGDisplayCopyColorSpace(id)
            let targetCS = captureColorSpaceName(for: screen, displayID: id)
            cfg.width = Int((screen.frame.width * scale).rounded())
            cfg.height = Int((screen.frame.height * scale).rounded())
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = targetCS
            cfg.showsCursor = false
            cfg.capturesAudio = false
            // macOS 26/27 上 SCScreenshotManager.captureImage 对整屏 filter 也会误读默认 true 的 ignoreShadowsSingleWindow，导致窗口系统阴影丢失
            cfg.ignoreShadowsDisplay = false
            cfg.ignoreShadowsSingleWindow = false
            specs.append(DisplayCaptureSpec(index: idx, displayID: id, filter: filter, cfg: cfg, expectedColorSpaceName: targetCS, displayColorSpace: displayCS))
        }
        guard !specs.isEmpty else { return nil }

        var capturedPairs = await captureDisplayBatch(specs)
        if capturedPairs.count < specs.count {
            MSnipLog.warning(.capture, "Display capture got \(capturedPairs.count)/\(specs.count) displays; retrying with fresh filters")
            cachedDisplayFilters.removeAll()
            if let fresh = await ensureDisplayFilters(for: screens) {
                let refreshedSpecs = specs.compactMap { s -> DisplayCaptureSpec? in
                    guard let f = fresh[s.displayID] else { return nil }
                    return DisplayCaptureSpec(index: s.index, displayID: s.displayID, filter: f, cfg: s.cfg, expectedColorSpaceName: s.expectedColorSpaceName, displayColorSpace: s.displayColorSpace)
                }
                if !refreshedSpecs.isEmpty { capturedPairs = await captureDisplayBatch(refreshedSpecs) }
            }
        }
        guard !capturedPairs.isEmpty else { return nil }
        return capturedPairs.compactSorted { $0.0 < $1.0 }.map { idx, dispID, img in
            ScreenSnapshot(screen: screens[idx], displayID: dispID, cgImage: img)
        }
    }

    @MainActor
    private static func captureViaLegacyCoreGraphics(screens: [NSScreen]) -> [ScreenSnapshot] {
        typealias LegacyCaptureFn = @convention(c) (CGDirectDisplayID) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayCreateImage") else { return [] }
        let createImage = unsafeBitCast(sym, to: LegacyCaptureFn.self)
        return screens.compactMap { screen in
            guard let id = screenDisplayID(screen), let raw = createImage(id)?.takeRetainedValue() else { return nil }
            let img = CaptureColorSpace.normalizedCapturedImage(raw)
            return ScreenSnapshot(screen: screen, displayID: id, cgImage: img)
        }
    }

    static func screenDisplayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    @MainActor
    static func captureIsolatedWindow(
        windowID: CGWindowID,
        scaleFactor: CGFloat,
        backdropStyle: BackdropStyle = .none,
        screen: NSScreen? = nil
    ) async -> CGImage? {
        let scale = max(1.0, scaleFactor)
        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let targetCS = targetScreen.map { captureColorSpaceName(for: $0) } ?? CGColorSpace.sRGB
        if let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
           let scWin = content.windows.first(where: { $0.windowID == windowID }) {
            let filter = SCContentFilter(desktopIndependentWindow: scWin)
            let cfg = SCStreamConfiguration()
            cfg.width = max(16, Int((scWin.frame.width * scale).rounded()))
            cfg.height = max(16, Int((scWin.frame.height * scale).rounded()))
            cfg.pixelFormat = kCVPixelFormatType_32BGRA
            cfg.colorSpaceName = targetCS
            cfg.showsCursor = false
            cfg.capturesAudio = false
            cfg.shouldBeOpaque = false
            cfg.backgroundColor = .clear
            cfg.ignoreShadowsSingleWindow = true

            if let rawWin = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                let normalized = normalizeCapturedFrame(
                    rawWin,
                    expectedName: targetCS,
                    displayColorSpace: targetScreen?.colorSpace?.cgColorSpace
                )
                if backdropStyle != .none {
                    return BackdropBeautifier.apply(to: normalized, style: backdropStyle, imageScale: scale, innerCornerRadiusPt: 12)
                }
                return BackdropBeautifier.applyTransparentWindowShadow(to: normalized, imageScale: scale)
            }
        }

        typealias LegacyWinCaptureFn = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let fn = unsafeBitCast(sym, to: LegacyWinCaptureFn.self)
        let listOpt = CGWindowListOption.optionIncludingWindow.rawValue
        let imgOpt: UInt32 = (backdropStyle != .none) ? CGWindowImageOption.boundsIgnoreFraming.rawValue : 0
        guard let raw = fn(.null, listOpt, windowID, imgOpt)?.takeRetainedValue() else { return nil }
        let normalized = CaptureColorSpace.normalizedCapturedImage(raw)
        if backdropStyle != .none {
            return BackdropBeautifier.apply(to: normalized, style: backdropStyle, imageScale: scale, innerCornerRadiusPt: 12)
        }
        return normalized
    }
}

// MARK: - 局部选区实时采集流 (SCStream)

/// 面向长截图与区域录屏的局部选区实时帧采集器：
/// 基于 `SCStream` 仅抓取选区矩形，并自动在 `SCContentFilter` 中剔除 `MSnip` 自身全部窗口。
@MainActor
final class RegionStreamSampler {
    private var activeStream: SCStream?
    private var outputProxy: AnyObject?
    private let captureQueue = DispatchQueue(label: "top.xy.msnip.longshot.capture", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "top.xy.msnip.recording.audio", qos: .userInteractive)
    private var stopped = false
    private var sessionGen: UInt64 = 0

    func start(
        screen: NSScreen,
        localTopLeftRect: CGRect,
        fps: Int = 20,
        showsCursor: Bool = false,
        losslessBGRA: Bool = false,
        maxLongSide: Int? = nil,
        capturesAudio: Bool = false,
        onFrameBackground: @escaping @Sendable (CGImage) -> Void,
        onPixelBufferBackground: (@Sendable (CVPixelBuffer) -> Void)? = nil,
        onAudioSampleBackground: (@Sendable (CMSampleBuffer) -> Void)? = nil,
        onError: @escaping @MainActor (String) -> Void
    ) {
        stopped = false
        sessionGen &+= 1
        let myGen = sessionGen
        guard let displayID = ScreenCapturer.screenDisplayID(screen) else {
            MSnipLog.error(.capture, "Region stream: display ID unavailable")
            onError(L("无法识别目标显示器"))
            return
        }

        let clampedRect = localTopLeftRect.intersection(CGRect(origin: .zero, size: screen.frame.size))
        guard clampedRect.width >= 24, clampedRect.height >= 32 else {
            onError(L("长截图选区过小"))
            return
        }
        let scale = max(1.0, screen.backingScaleFactor)

        Task { @MainActor [weak self] in
            guard let self, !self.stopped, self.sessionGen == myGen else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard !self.stopped, self.sessionGen == myGen else { return }
                guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    MSnipLog.error(.capture, "Region stream: display \(displayID) not in shareable content (\(content.displays.count) displays)")
                    onError(L("未找到目标屏幕采集源"))
                    return
                }

                let selfPID = ProcessInfo.processInfo.processIdentifier
                let ownApps = content.applications.filter { $0.processID == selfPID }
                let filter: SCContentFilter
                if !ownApps.isEmpty {
                    // 按进程级排除 MSnip 自身全部现有与未来悬浮窗（刻意不设 sharingType = .none，保证远程桌面/投屏下自身取景框与提示正常可见）
                    filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
                } else {
                    let ownWindows = content.windows.filter { $0.owningApplication?.processID == selfPID }
                    filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
                }

                let cfg = SCStreamConfiguration()
                if losslessBGRA {
                    // 长截图模式：严格对齐物理整数像素并使用无损 32BGRA + 与整屏抓拍一致的标准色域（P3 或 sRGB），杜绝二次缩放与色差
                    let pxX = round(clampedRect.minX * scale)
                    let pxY = round(clampedRect.minY * scale)
                    let pxW = max(24, Int((clampedRect.width * scale).rounded()))
                    let pxH = max(32, Int((clampedRect.height * scale).rounded()))
                    cfg.sourceRect = CGRect(
                        x: pxX / scale,
                        y: pxY / scale,
                        width: CGFloat(pxW) / scale,
                        height: CGFloat(pxH) / scale
                    )
                    cfg.width = pxW
                    cfg.height = pxH
                    cfg.pixelFormat = kCVPixelFormatType_32BGRA
                    cfg.colorSpaceName = ScreenCapturer.captureColorSpaceName(for: screen, displayID: displayID)
                    cfg.queueDepth = 4
                } else {
                    // 视频编码模式：按清晰度预设在 GPU 采集端直接等比缩放并保持偶数像素，确保 H.264 零拷贝直通
                    let rawW = max(24, Int((clampedRect.width * scale).rounded()) & ~1)
                    let rawH = max(32, Int((clampedRect.height * scale).rounded()) & ~1)
                    let outW: Int, outH: Int
                    if let limit = maxLongSide, max(rawW, rawH) > limit {
                        let ratio = Double(limit) / Double(max(rawW, rawH))
                        outW = max(64, Int((Double(rawW) * ratio).rounded()) & ~1)
                        outH = max(64, Int((Double(rawH) * ratio).rounded()) & ~1)
                    } else {
                        outW = rawW; outH = rawH
                    }
                    cfg.sourceRect = CGRect(
                        x: clampedRect.minX,
                        y: clampedRect.minY,
                        width: CGFloat(rawW) / scale,
                        height: CGFloat(rawH) / scale
                    )
                    cfg.width = outW
                    cfg.height = outH
                    cfg.pixelFormat = kCVPixelFormatType_32BGRA
                    cfg.colorSpaceName = CGColorSpace.sRGB
                    cfg.queueDepth = fps > 60 ? 8 : 6
                }
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(5, fps)))
                cfg.showsCursor = showsCursor
                let wantAudio = capturesAudio && onAudioSampleBackground != nil
                cfg.capturesAudio = wantAudio
                if wantAudio {
                    cfg.excludesCurrentProcessAudio = true
                    cfg.sampleRate = 48_000
                    cfg.channelCount = 2
                }

                let proxy = StreamOutputProxy(
                    captureQueue: self.captureQueue,
                    cachesLastFrame: !losslessBGRA,
                    normalizesFrames: losslessBGRA,
                    onFrame: onFrameBackground,
                    onPixelBuffer: onPixelBufferBackground,
                    onAudioSample: wantAudio ? onAudioSampleBackground : nil
                )
                let stream = SCStream(filter: filter, configuration: cfg, delegate: proxy)
                try stream.addStreamOutput(proxy, type: .screen, sampleHandlerQueue: self.captureQueue)
                if wantAudio {
                    do {
                        try stream.addStreamOutput(proxy, type: .audio, sampleHandlerQueue: self.audioQueue)
                    } catch {
                        MSnipLog.warning(.recording, "System audio output unavailable; recording video only", error: error)
                    }
                }
                MSnipLog.info(.capture, "Region stream start \(cfg.width)×\(cfg.height) fps=\(fps) audio=\(wantAudio) lossless=\(losslessBGRA)")
                try await stream.startCapture()

                if self.stopped || self.sessionGen != myGen {
                    self.captureQueue.async { proxy.stopAndClear() }
                    try? await stream.stopCapture()
                    return
                }
                self.outputProxy = proxy
                self.activeStream = stream
            } catch {
                if !self.stopped {
                    MSnipLog.error(.capture, "Region stream failed to start", error: error)
                    onError(L("启动实时画面采集流失败：%@", error.localizedDescription))
                }
            }
        }
    }

    /// 当底层被录窗口完全静止（`SCStream` 处于 `.idle` 不出新帧）而 MSnip 标注层发生变化时，按最小间隔合并重放最近一帧画面
    func requestReplay(minAge: TimeInterval = 0.03) {
        guard !stopped, let proxy = outputProxy as? StreamOutputProxy else { return }
        captureQueue.async { proxy.requestReplay(minAge: minAge) }
    }

    /// 回调排在已投递的视频帧之后，运行在串行采集队列，不阻塞主线程；会话停止立即释放缓存帧。
    func stop(replayLastFrame: Bool = false, afterPendingVideoFrames work: (@Sendable () -> Void)? = nil) {
        stopped = true
        let stream = activeStream
        let proxy = outputProxy as? StreamOutputProxy
        activeStream = nil
        outputProxy = nil
        captureQueue.async {
            if replayLastFrame { proxy?.flushImmediate() }
            proxy?.stopAndClear()
            work?()
        }
        if let stream { Task { try? await stream.stopCapture() } }
    }
}

private final class StreamOutputProxy: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let captureQueue: DispatchQueue
    private let cachesLastFrame: Bool
    private let normalizesFrames: Bool
    private let onFrame: @Sendable (CGImage) -> Void
    private let onPixelBuffer: (@Sendable (CVPixelBuffer) -> Void)?
    private let onAudioSample: (@Sendable (CMSampleBuffer) -> Void)?
    private var lastPixelBuffer: CVPixelBuffer?
    private var lastEmitMediaTime: TimeInterval = 0
    private var replayToken: UInt64 = 1
    private var scheduledToken: UInt64 = 0
    private var isStopped = false

    init(
        captureQueue: DispatchQueue,
        cachesLastFrame: Bool,
        normalizesFrames: Bool = false,
        onFrame: @escaping @Sendable (CGImage) -> Void,
        onPixelBuffer: (@Sendable (CVPixelBuffer) -> Void)?,
        onAudioSample: (@Sendable (CMSampleBuffer) -> Void)?
    ) {
        self.captureQueue = captureQueue
        self.cachesLastFrame = cachesLastFrame
        self.normalizesFrames = normalizesFrames
        self.onFrame = onFrame
        self.onPixelBuffer = onPixelBuffer
        self.onAudioSample = onAudioSample
    }

    /// 系统中途终止采集流（权限被撤销、显示器断开等）时只记录日志，不改变既有会话行为
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        MSnipLog.error(.capture, "Region stream stopped by system", error: error)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        if outputType == .audio {
            onAudioSample?(sampleBuffer)
            return
        }
        guard outputType == .screen, !isStopped else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if cachesLastFrame {
            lastPixelBuffer = pixelBuffer
            lastEmitMediaTime = CACurrentMediaTime()
            replayToken &+= 1
        }
        emit(pixelBuffer)
    }

    func requestReplay(minAge: TimeInterval) {
        guard !isStopped, let pb = lastPixelBuffer else { return }
        let now = CACurrentMediaTime()
        let wait = minAge - (now - lastEmitMediaTime)
        if wait <= 0 {
            replayToken &+= 1
            lastEmitMediaTime = now
            emit(pb)
        } else if scheduledToken != replayToken {
            let expected = replayToken
            scheduledToken = expected
            captureQueue.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self, !self.isStopped, self.replayToken == expected, let latest = self.lastPixelBuffer else { return }
                self.replayToken &+= 1
                self.lastEmitMediaTime = CACurrentMediaTime()
                self.emit(latest)
            }
        }
    }

    func flushImmediate() {
        guard !isStopped, let pb = lastPixelBuffer else { return }
        replayToken &+= 1
        lastEmitMediaTime = CACurrentMediaTime()
        emit(pb)
    }

    func stopAndClear() {
        isStopped = true
        replayToken &+= 1
        lastPixelBuffer = nil
    }

    private func emit(_ pixelBuffer: CVPixelBuffer) {
        if let onPixelBuffer {
            onPixelBuffer(pixelBuffer)
            return
        }
        var cgImage: CGImage?
        let err = VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cgImage)
        if err == noErr, let img = cgImage {
            onFrame(normalizesFrames ? CaptureColorSpace.normalizedCapturedImage(img) : img)
        }
    }
}
