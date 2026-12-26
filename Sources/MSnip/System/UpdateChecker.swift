import AppKit
import CryptoKit
import Foundation
import MSnipCore

/// 检查更新与应用内一键更新：
/// - 启动、打开设置面板、点击设置窗左上角版本号，或展开状态栏菜单且距上次检查超过 10 分钟时向 GitHub 查询最新正式版，平时常驻待机不联网；
/// - 点击更新前若缓存已超出 30 秒，会先轻量核对一次 `releases/latest`，确保连续发版后直接下载并安装最新版本；
/// - 安装路径可写时，直接在应用内下载当前芯片安装包，完成 SHA-256 / 签名 / 架构校验后原子替换并重启，免去手动下载与 `xattr`。
@MainActor
final class UpdateChecker {
    enum Outcome {
        case upToDate
        case available(ReleaseInfo)
        case failed
    }

    /// 已知可用的新版本（启动时从上次检查结果恢复）；变化时回调 onAvailabilityChanged 同步菜单与设置窗顶栏
    private(set) var available: ReleaseInfo?
    private(set) var isInstalling = false
    var onAvailabilityChanged: (() -> Void)?

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    private let defaults = UserDefaults.standard
    private var isChecking = false
    private var handledUpdateManually = false
    private var isResolvingBeforeInstall = false
    private var lastAttemptAt: Date?
    private var downloadSessionToken: UInt64 = 0
    private var isDownloadingPhase = false
    private var lastProgressFraction: Double = 0.02
    private var pendingCompletions: [(Outcome) -> Void] = []

    private enum Key {
        static let ignoredVersion = "PeeklyUpdateIgnoredVersion"
        static let latestVersion = "PeeklyUpdateLatestVersion"
        static let latestPage = "PeeklyUpdateLatestPage"
        static let latestAssetName = "PeeklyUpdateLatestAssetName"
        static let latestAssetURL = "PeeklyUpdateLatestAssetURL"
        static let latestAssetSHA256 = "PeeklyUpdateLatestAssetSHA256"
        static let latestAssetSize = "PeeklyUpdateLatestAssetSize"
        static let latestNotes = "PeeklyUpdateLatestNotes"
        static let latestNotesChecked = "PeeklyUpdateLatestNotesChecked"
        static let lastCheckedAt = "PeeklyUpdateLastCheckedAt"
        static let etag = "PeeklyUpdateETag"
    }

    private var lastCheckedDate: Date? {
        let ts = defaults.double(forKey: Key.lastCheckedAt)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    func start(isBusy: @escaping () -> Bool) {
        guard let currentVersion else { return }
        restoreLastResult()
        // 缓存只用于恢复菜单。每次启动仅在 GitHub 确认仍有新版后提醒，避免离线时提示已撤回的版本。
        check(userInitiated: false) { [weak self] outcome in
            guard let self, case .available(let release) = outcome,
                  UpdateCheck.shouldPrompt(release, ignoring: self.defaults.string(forKey: Key.ignoredVersion)) else { return }
            Task { @MainActor in
                // 截图、录屏和其他模态窗口结束后再提示，避免抢焦点或把弹窗录进去。
                while isBusy() || NSApp.modalWindow != nil {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
                guard !self.handledUpdateManually, self.available?.version == release.version else { return }
                self.promptForUpdate(release, installed: currentVersion)
            }
        }
    }

    private func promptForUpdate(_ release: ReleaseInfo, installed: String) {
        let alert = NSAlert()
        alert.messageText = L("Peekly %@ 已发布", release.version.description)
        let canInstall = canInstallInPlace(for: release)
        let action = canInstall ? L("自动下载校验并重启更新到 %@", release.version.description) : L("打开发布页下载新版本")
        alert.informativeText = [L("当前版本 %@", installed), release.releaseNotes, action]
            .compactMap { $0 }.joined(separator: "\n\n")
        alert.addButton(withTitle: canInstall ? L("立即更新") : L("查看更新"))
        alert.addButton(withTitle: L("稍后提醒")).keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: L("忽略此版本"))
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            performUpdate()
        case .alertThirdButtonReturn:
            defaults.set(release.version.description, forKey: Key.ignoredVersion)
        default:
            break
        }
    }

    /// 打开设置面板时静默检查一次；无弹窗打扰，发现新版本后直接点亮设置窗左上角版本胶囊与菜单入口
    func checkSilently() {
        guard currentVersion != nil, !isInstalling else { return }
        check(userInitiated: false)
    }

    /// 展开状态栏菜单时按冷却间隔静默刷新（复用 ETag，无更新返回 304 不占限额；离线时 60 秒内不重试）
    func checkSilentlyFromMenu() {
        guard currentVersion != nil, !isInstalling else { return }
        let now = Date()
        if let lastAttemptAt {
            let sinceAttempt = now.timeIntervalSince(lastAttemptAt)
            if sinceAttempt >= 0 && sinceAttempt < 60 { return }
        }
        guard UpdateCheck.isDue(lastCheck: lastCheckedDate, now: now, interval: UpdateCheck.menuRefreshInterval) else { return }
        check(userInitiated: false)
    }

    func canInstallInPlace(for release: ReleaseInfo) -> Bool {
        guard currentVersion != nil, release.asset != nil else { return false }
        let appURL = Bundle.main.bundleURL
        guard UpdateCheck.isSelfReplaceable(bundlePath: appURL.path) else { return false }
        let fm = FileManager.default
        return fm.isWritableFile(atPath: appURL.path)
            && fm.isWritableFile(atPath: appURL.deletingLastPathComponent().path)
    }

    func check(userInitiated: Bool, completion: ((Outcome) -> Void)? = nil) {
        // 手动检查可能与启动请求合并，此时只展示手动检查结果。
        if userInitiated { handledUpdateManually = true }
        if let completion { pendingCompletions.append(completion) }
        guard !isChecking else { return }
        guard let currentVersion else { finish(.failed); return }
        isChecking = true
        lastAttemptAt = Date()

        var request = URLRequest(url: UpdateCheck.latestReleaseAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Peekly/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let cached = cachedRelease()
        // 仅当缓存里已存有安装包资产与更新摘要记录时才复用 ETag，确保老版本升级后自动补全 SHA-256、直链与更新说明
        if cached?.asset != nil, defaults.bool(forKey: Key.latestNotesChecked),
           let etag = defaults.string(forKey: Key.etag), !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let session = URLSession(configuration: .ephemeral)
        Task { @MainActor [weak self] in
            var outcome = Outcome.failed
            var parsedRelease: ReleaseInfo?
            var newETag: String?
            var clearCache = false
            do {
                let (data, response) = try await session.data(for: request)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 0
                if status == 304, let cached {
                    outcome = UpdateCheck.isNewer(cached, than: currentVersion) ? .available(cached) : .upToDate
                } else if status == 200, let release = UpdateCheck.parseLatestRelease(data) {
                    parsedRelease = release
                    newETag = http?.value(forHTTPHeaderField: "ETag")
                    outcome = UpdateCheck.isNewer(release, than: currentVersion) ? .available(release) : .upToDate
                    MSnipLog.info(.app, "Update check: latest=\(release.version) installed=\(currentVersion)")
                } else if status == 404 {
                    clearCache = true
                    outcome = .upToDate
                } else {
                    MSnipLog.warning(.app, "Update check failed: HTTP \(status)")
                }
            } catch {
                MSnipLog.warning(.app, "Update check failed: URLError \((error as? URLError)?.code.rawValue ?? -1)")
            }
            session.finishTasksAndInvalidate()
            self?.finish(outcome, parsedRelease: parsedRelease, newETag: newETag, clearCache: clearCache)
        }
    }

    /// 统一更新入口：点击更新前若缓存超过新鲜期先核对一次 `releases/latest` 防止安装过时包；安装路径可写时原子替换，受限路径回退发布页
    func performUpdate() {
        handledUpdateManually = true
        if isInstalling {
            if !ToastHUD.isShowingProgress, let release = available {
                if isDownloadingPhase {
                    ToastHUD.showProgress(
                        message: L("正在下载 Peekly %@…", release.version.description),
                        subtitle: L("正在下载更新，请稍候…"),
                        progress: lastProgressFraction
                    )
                } else {
                    ToastHUD.showProgress(
                        message: L("正在校验并安装 Peekly %@…", release.version.description),
                        subtitle: L("完成后将自动校验并重启"),
                        progress: 1.0
                    )
                }
            }
            return
        }
        guard !isResolvingBeforeInstall else { return }
        // 悬停可使更新通知长时间保留，点击时与菜单、设置一样复核缓存。
        let fallback = available
        let isFresh = !UpdateCheck.isDue(lastCheck: lastCheckedDate, now: Date(), interval: UpdateCheck.preInstallFreshnessWindow)
        if isFresh, let fallback {
            executeUpdate(for: fallback)
            return
        }
        isResolvingBeforeInstall = true
        ToastHUD.show(message: L("正在检查更新…"), essential: true)
        check(userInitiated: true) { [weak self] outcome in
            guard let self else { return }
            self.isResolvingBeforeInstall = false
            switch outcome {
            case .available(let latest):
                self.executeUpdate(for: latest)
            case .upToDate:
                ToastHUD.show(message: L("✓ 已是最新版本（%@）", self.currentVersion ?? "-"), essential: true)
            case .failed:
                if let fallback {
                    self.executeUpdate(for: fallback)
                } else {
                    ToastHUD.show(message: L("检查更新失败，请检查网络后重试"), essential: true)
                }
            }
        }
    }

    private func executeUpdate(for release: ReleaseInfo) {
        guard let asset = release.asset else {
            openReleasePage(for: release)
            return
        }
        guard canInstallInPlace(for: release) else {
            ToastHUD.show(message: L("当前安装位置无法自动覆盖，已打开发布页"), essential: true)
            openReleasePage(for: release)
            return
        }
        installInPlace(release: release, asset: asset)
    }

    func openReleasePage(for release: ReleaseInfo? = nil) {
        let isFresh = !UpdateCheck.isDue(lastCheck: lastCheckedDate, now: Date(), interval: UpdateCheck.menuRefreshInterval)
        let targetURL = release?.pageURL ?? (isFresh ? available?.pageURL : nil) ?? UpdateCheck.releasesPage
        NSWorkspace.shared.open(targetURL)
    }

    // MARK: - In-App Download, Verify & Atomic Replace

    private func installInPlace(release: ReleaseInfo, asset: ReleaseAsset) {
        isInstalling = true
        isDownloadingPhase = true
        downloadSessionToken &+= 1
        let sessionToken = downloadSessionToken
        lastProgressFraction = 0.02
        let versionLabel = release.version.description
        ToastHUD.showProgress(
            message: L("正在下载 Peekly %@…", versionLabel),
            subtitle: L("正在连接下载服务器…"),
            progress: 0.02
        )
        let targetAppURL = Bundle.main.bundleURL
        let verStr = currentVersion ?? "0"
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 120

        Task { @MainActor [weak self] in
            defer {
                self?.isDownloadingPhase = false
                self?.isInstalling = false
                self?.lastProgressFraction = 0.02
            }
            let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("peekly-upd-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: stageDir) }
            do {
                try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                var req = URLRequest(url: asset.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                req.setValue("Peekly/\(verStr)", forHTTPHeaderField: "User-Agent")
                let zipURL = stageDir.appendingPathComponent("update.zip")
                let fallbackSize = asset.size
                try await Self.downloadWithProgress(request: req, destinationURL: zipURL, configuration: cfg) { [weak self] written, expected in
                    guard let self, self.downloadSessionToken == sessionToken, self.isDownloadingPhase else { return }
                    let total = expected > 0 ? expected : fallbackSize
                    let frac: Double
                    let sub: String
                    if total > 0 {
                        let ratio = min(1.0, max(0.0, Double(written) / Double(total)))
                        let pct = min(99, Int((ratio * 100.0).rounded()))
                        frac = min(0.99, max(0.03, ratio))
                        sub = "\(pct)% · \(Self.formatMB(written)) / \(Self.formatMB(total)) MB"
                    } else {
                        frac = min(0.95, 0.1 + Double(written) / 4_000_000.0)
                        sub = L("已下载 %@ MB", Self.formatMB(written))
                    }
                    self.lastProgressFraction = frac
                    ToastHUD.showProgress(
                        message: L("正在下载 Peekly %@…", versionLabel),
                        subtitle: sub,
                        progress: frac
                    )
                }

                self?.isDownloadingPhase = false
                self?.lastProgressFraction = 1.0
                ToastHUD.showProgress(
                    message: L("正在校验并安装 Peekly %@…", versionLabel),
                    subtitle: L("完成后将自动校验并重启"),
                    progress: 1.0
                )

                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            try Self.verifyAndReplaceApp(
                                zipURL: zipURL,
                                stageDir: stageDir,
                                expectedVersion: release.version,
                                expectedSHA256: asset.sha256,
                                targetAppURL: targetAppURL
                            )
                            cont.resume()
                        } catch {
                            cont.resume(throwing: error)
                        }
                    }
                }

                MSnipLog.info(.app, "In-app update installed: \(release.version)")
                self?.clearCachedRelease()
                self?.setAvailable(nil)
                ToastHUD.show(message: L("✓ 更新已就绪，正在重启 Peekly…"), essential: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    MSnipRelauncher.relaunch()
                }
            } catch {
                let reason = (error as? UpdateInstallError)?.userMessage ?? L("下载超时或网络中断")
                let tag = (error as? UpdateInstallError)?.logTag ?? "net-\((error as? URLError)?.code.rawValue ?? -1)"
                MSnipLog.warning(.app, "In-app update failed: \(tag)")
                ToastHUD.show(
                    message: L("自动更新失败：%@", reason),
                    actionTitle: L("打开发布页 ›"),
                    essential: true
                ) { [weak self] in self?.openReleasePage() }
            }
        }
    }

    private static func formatMB(_ bytes: Int64) -> String {
        String(format: "%.1f", max(0.0, Double(bytes) / 1_048_576.0))
    }

    private static func downloadWithProgress(
        request: URLRequest,
        destinationURL: URL,
        configuration: URLSessionConfiguration,
        onProgress: @escaping @MainActor (Int64, Int64) -> Void
    ) async throws {
        let delegate = UpdateDownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            delegate.start(continuation: cont, session: session, request: request)
        }
    }

    nonisolated static func verifyAndReplaceApp(
        zipURL: URL,
        stageDir: URL,
        expectedVersion: AppVersion,
        expectedSHA256: String,
        targetAppURL: URL
    ) throws {
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: zipURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0, size <= 64 * 1024 * 1024 else { throw UpdateInstallError.checksumMismatch }

        // 1) SHA-256 完整性校验（分块流式计算）
        let actualSHA = try sha256Hex(of: zipURL)
        guard actualSHA == expectedSHA256 else { throw UpdateInstallError.checksumMismatch }

        // 2) 使用系统 ditto 无 shell 解压至私有临时目录
        let extractDir = stageDir.appendingPathComponent("extract", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        guard runTool("/usr/bin/ditto", ["-xk", zipURL.path, extractDir.path]).status == 0 else {
            throw UpdateInstallError.extractFailed
        }

        // 3) 核验包身份、版本号、目标芯片架构与代码签名
        let stagedAppURL = extractDir.appendingPathComponent("Peekly.app", isDirectory: true)
        let plistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist")
        let binURL = stagedAppURL.appendingPathComponent("Contents/MacOS/Peekly")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = (try? PropertyListSerialization.propertyList(from: plistData, format: nil)) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == PeeklyIdentity.bundleID,
              let rawVer = plist["CFBundleShortVersionString"] as? String,
              AppVersion(rawVer) == expectedVersion,
              let binHandle = try? FileHandle(forReadingFrom: binURL) else {
            throw UpdateInstallError.invalidPackage
        }
        let headerData = binHandle.readData(ofLength: 8)
        binHandle.closeFile()
        guard UpdateCheck.matchesMachOArchitecture(headerData: headerData) else {
            throw UpdateInstallError.invalidPackage
        }
        guard runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", stagedAppURL.path]).status == 0 else {
            throw UpdateInstallError.invalidSignature
        }
        // 若当前已安装的是 Developer ID 签名包，强制要求新版具备相同 Team ID，防止签名降级
        let currentCodeInfo = runTool("/usr/bin/codesign", ["-dv", targetAppURL.path]).stderr
        let stagedCodeInfo = runTool("/usr/bin/codesign", ["-dv", stagedAppURL.path]).stderr
        if let currentTeam = UpdateCheck.parseTeamIdentifier(codesignOutput: currentCodeInfo) {
            guard UpdateCheck.parseTeamIdentifier(codesignOutput: stagedCodeInfo) == currentTeam else {
                throw UpdateInstallError.invalidSignature
            }
        }

        // 4) 原子替换目标 .app（失败自动保留原版）
        do {
            _ = try fm.replaceItemAt(
                targetAppURL,
                withItemAt: stagedAppURL,
                backupItemName: "Peekly.app.update-backup",
                options: .usingNewMetadataOnly
            )
        } catch {
            throw UpdateInstallError.replaceFailed
        }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: targetAppURL.path)

        // 若替换后为无证书 ad-hoc 签名，旧 CDHash 在系统设置里的授权记录已失效；顺手清掉僵尸记录避免出现「假开启开关」
        if UpdateCheck.isAdHocSigned(codesignOutput: stagedCodeInfo) {
            _ = runTool("/usr/bin/tccutil", ["reset", "ScreenCapture", PeeklyIdentity.bundleID])
            _ = runTool("/usr/bin/tccutil", ["reset", "Accessibility", PeeklyIdentity.bundleID])
            _ = runTool("/usr/bin/tccutil", ["reset", "Microphone", PeeklyIdentity.bundleID])
        }
    }

    private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: fileURL)
        defer { fh.closeFile() }
        var hasher = SHA256()
        while true {
            let chunk = fh.readData(ofLength: 262_144)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        let hexChars = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hexChars[Int(byte >> 4)])
            out.append(hexChars[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private nonisolated static func runTool(_ path: String, _ args: [String]) -> (status: Int32, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe
        do {
            try proc.run()
        } catch {
            return (-1, "")
        }
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, String(decoding: errData, as: UTF8.self))
    }

    // MARK: - Cache & State

    private func finish(_ outcome: Outcome, parsedRelease: ReleaseInfo? = nil, newETag: String? = nil, clearCache: Bool = false) {
        isChecking = false
        if clearCache {
            clearCachedRelease()
        } else if let parsedRelease {
            defaults.set(parsedRelease.version.description, forKey: Key.latestVersion)
            defaults.set(parsedRelease.pageURL.absoluteString, forKey: Key.latestPage)
            if let asset = parsedRelease.asset {
                defaults.set(asset.name, forKey: Key.latestAssetName)
                defaults.set(asset.downloadURL.absoluteString, forKey: Key.latestAssetURL)
                defaults.set(asset.sha256, forKey: Key.latestAssetSHA256)
                defaults.set(asset.size, forKey: Key.latestAssetSize)
            } else {
                clearCachedAsset()
            }
            if let notes = parsedRelease.releaseNotes, !notes.isEmpty {
                defaults.set(notes, forKey: Key.latestNotes)
            } else {
                defaults.removeObject(forKey: Key.latestNotes)
            }
            defaults.set(true, forKey: Key.latestNotesChecked)
            if let newETag, !newETag.isEmpty {
                defaults.set(newETag, forKey: Key.etag)
            } else {
                defaults.removeObject(forKey: Key.etag)
            }
        }
        switch outcome {
        case .available(let release):
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastCheckedAt)
            setAvailable(release)
        case .upToDate:
            defaults.set(Date().timeIntervalSince1970, forKey: Key.lastCheckedAt)
            setAvailable(nil)
        case .failed:
            break
        }
        let completions = pendingCompletions
        pendingCompletions = []
        completions.forEach { $0(outcome) }
    }

    private func clearCachedAsset() {
        defaults.removeObject(forKey: Key.latestAssetName)
        defaults.removeObject(forKey: Key.latestAssetURL)
        defaults.removeObject(forKey: Key.latestAssetSHA256)
        defaults.removeObject(forKey: Key.latestAssetSize)
    }

    private func clearCachedRelease() {
        defaults.removeObject(forKey: Key.latestVersion)
        defaults.removeObject(forKey: Key.latestPage)
        defaults.removeObject(forKey: Key.latestNotes)
        defaults.removeObject(forKey: Key.latestNotesChecked)
        defaults.removeObject(forKey: Key.lastCheckedAt)
        defaults.removeObject(forKey: Key.etag)
        clearCachedAsset()
    }

    private func cachedRelease() -> ReleaseInfo? {
        guard let raw = defaults.string(forKey: Key.latestVersion), let version = AppVersion(raw) else { return nil }
        let page = defaults.string(forKey: Key.latestPage).flatMap(URL.init(string:)).flatMap { UpdateCheck.isTrustedReleasePage($0) ? $0 : nil }
        var asset: ReleaseAsset?
        if let name = defaults.string(forKey: Key.latestAssetName),
           let rawURL = defaults.string(forKey: Key.latestAssetURL),
           let url = URL(string: rawURL), UpdateCheck.isTrustedAssetURL(url),
           let sha = defaults.string(forKey: Key.latestAssetSHA256), sha.count == 64 {
            let size = (defaults.object(forKey: Key.latestAssetSize) as? NSNumber)?.int64Value ?? 0
            asset = ReleaseAsset(name: name, downloadURL: url, sha256: sha, size: size)
        }
        let notes = defaults.string(forKey: Key.latestNotes)
        return ReleaseInfo(version: version, pageURL: page ?? UpdateCheck.releasesPage, asset: asset, releaseNotes: notes)
    }

    private func restoreLastResult() {
        guard let release = cachedRelease() else { return }
        setAvailable(UpdateCheck.isNewer(release, than: currentVersion) ? release : nil)
    }

    private func setAvailable(_ release: ReleaseInfo?) {
        guard release != available else { return }
        available = release
        onAvailabilityChanged?()
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @MainActor (Int64, Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var lastReportUptime: TimeInterval = 0

    init(destinationURL: URL, onProgress: @escaping @MainActor (Int64, Int64) -> Void) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func start(continuation: CheckedContinuation<Void, Error>, session: URLSession, request: URLRequest) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
        session.downloadTask(with: request).resume()
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let shouldReport = (now - lastReportUptime) >= 0.08
            || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        if shouldReport { lastReportUptime = now }
        lock.unlock()
        guard shouldReport else { return }
        let cb = onProgress
        DispatchQueue.main.async {
            MainActor.assumeIsolated { cb(totalBytesWritten, totalBytesExpectedToWrite) }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse,
              http.statusCode == 200,
              downloadTask.response?.url?.scheme == "https" else {
            finish(.failure(UpdateInstallError.downloadFailed))
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: destinationURL)
            finish(.success(()))
        } catch {
            finish(.failure(UpdateInstallError.downloadFailed))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        } else {
            finish(.failure(UpdateInstallError.downloadFailed))
        }
    }
}

private enum UpdateInstallError: Error {
    case downloadFailed
    case checksumMismatch
    case extractFailed
    case invalidPackage
    case invalidSignature
    case replaceFailed

    var logTag: String {
        switch self {
        case .downloadFailed:   return "download"
        case .checksumMismatch: return "sha256"
        case .extractFailed:    return "extract"
        case .invalidPackage:   return "package"
        case .invalidSignature: return "codesign"
        case .replaceFailed:    return "replace"
        }
    }

    var userMessage: String {
        switch self {
        case .downloadFailed:   return L("下载失败，请检查网络")
        case .checksumMismatch: return L("安装包完整性校验未通过")
        case .extractFailed:    return L("安装包解压失败")
        case .invalidPackage:   return L("安装包版本或架构校验失败")
        case .invalidSignature: return L("安装包签名校验未通过")
        case .replaceFailed:    return L("替换应用失败，请确认权限")
        }
    }
}
