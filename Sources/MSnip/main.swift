import AppKit
import Foundation
import MSnipCore

// 离线 Vision 独立子进程模式：不触发单实例检查、不初始化 AppKit/Dock，闲置自动退出以 100% 释放神经网络内存
if CommandLine.arguments.contains("--vision-worker") {
    VisionWorkerProcess.runMainLoop()
}

#if DEBUG
// 调试用离屏渲染设置页（不触发单实例转发、不挂载日志与热键）
if MainActor.assumeIsolated({ DebugSettingsSnapshot.runIfRequested() }) { exit(0) }
#endif

// 单实例快传：若 Peekly 已在菜单栏运行，带参数执行对应动作，无参数直接点击应用图标则呼出设置面板并 0.01s 退出
let myPID = ProcessInfo.processInfo.processIdentifier
let bundleID = Bundle.main.bundleIdentifier ?? PeeklyIdentity.bundleID
let alreadyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    .contains { $0.processIdentifier != myPID }
if alreadyRunning {
    let cmd = MSnipLaunchCommand.parse(arguments: CommandLine.arguments) ?? .settings
    if cmd != .tray {
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name(MSnipLaunchCommand.ipcNotificationName),
            object: cmd.rawValue,
            userInfo: nil,
            deliverImmediately: true
        )
    }
    exit(0)
}

// 新旧应用共用历史、配置和快捷键。旧版可能仍在录屏，必须让用户先完成操作再退出。
if NSRunningApplication.runningApplications(withBundleIdentifier: PeeklyIdentity.legacyID).contains(where: { $0.processIdentifier != myPID }) {
    _ = NSApplication.shared
    let alert = NSAlert()
    alert.messageText = L("请先退出旧版 MSnip 或 Peekly，再打开新版")
    alert.runModal()
    exit(0)
}
if Bundle.main.bundleIdentifier == PeeklyIdentity.bundleID {
    PeeklyIdentity.migratePreferences(.standard, from: PeeklyIdentity.legacyID, to: bundleID)
}

// 仅主实例挂载本地诊断日志（转发命令的第二实例 0.01s 即退出，不写日志）
DiagnosticLogging.bootstrap()

// 入口：菜单栏无主窗口常驻模式（不占用 Dock 栏，无轮询待机 0% CPU）
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MainActor.assumeIsolated { AppController() }
app.delegate = controller
app.run()
