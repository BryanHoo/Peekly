import AppKit
import CoreGraphics
import Foundation
import MSnipCore

/// 菜单栏图标的下拉菜单：截图与录屏、识别与翻译、贴图与整理、设置四组；录屏进行中、有新版本、缺录屏权限时在最上方插入入口，贴图管理项按需显示
extension AppController {
    private static let historyTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f
    }()

    @discardableResult @inline(never)
    private func addMenuItem(
        to targetMenu: NSMenu, title: String, symbol: String? = nil, action: Selector? = nil,
        key: String = "", mods: NSEvent.ModifierFlags? = nil, tag: Int = 0, toolTip: String? = nil
    ) -> NSMenuItem {
        targetMenu.addActionItem(title, symbol: symbol, target: self, action: action, key: key, mods: mods, tag: tag, toolTip: toolTip)
    }

    @discardableResult @inline(never)
    private func addHotKeyMenuItem(
        to targetMenu: NSMenu, title: String, symbol: String, action: Selector, slot: GlobalHotKeyAction, toolTip: String? = nil
    ) -> NSMenuItem {
        let combo = config.hotKeysEnabled ? config.activeCombo(for: slot) : nil
        return addMenuItem(
            to: targetMenu, title: title, symbol: symbol, action: action,
            key: combo?.menuKeyEquivalent ?? "", mods: combo?.cocoaModifierMask ?? [], toolTip: toolTip
        )
    }

    func addRecordingItems(to menu: NSMenu, phase: RecordingPhase) {
        if phase == .saving {
            addMenuItem(to: menu, title: L("正在保存录屏…")).isEnabled = false
        } else if phase == .trimming {
            addMenuItem(to: menu, title: L("回到录屏剪辑窗口"), symbol: "scissors", action: #selector(finishActiveRecordingFromMenu))
        } else if phase.isCapturing {
            addMenuItem(to: menu, title: L("完成并复制当前录屏"), symbol: "stop.circle", action: #selector(finishActiveRecordingFromMenu))
        }
        if phase.canDiscardFromCapture {
            addMenuItem(to: menu, title: L("放弃当前录屏"), symbol: "xmark.circle", action: #selector(cancelActiveRecordingFromMenu))
        }
    }

    func rebuildMenu() {
        if isStatusMenuOpen {
            needsMenuRebuild = true
            return
        }
        needsMenuRebuild = false
        let menu = NSMenu()
        menu.autoenablesItems = false

        if let rec = activeRecording {
            addRecordingItems(to: menu, phase: rec.phase)
            menu.addItem(.separator())
        }

        // 有新版本时在顶部显示更新入口（打开设置或展开菜单按冷却间隔静默刷新；占位项常驻便于展开中原地更新）
        let updItem = addMenuItem(to: menu, title: "", symbol: "arrow.down.circle", action: #selector(openUpdatePage))
        let updSep = NSMenuItem.separator()
        menu.addItem(updSep)
        updateMenuItem = updItem
        updateSepItem = updSep
        syncUpdateMenuItem()

        // 仅在缺失屏幕录制权限时于最顶部显示单行提醒，授权后自动隐藏
        let screenOK = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        let warnItem = addMenuItem(to: menu, title: L("开启屏幕录制权限…"), symbol: "exclamationmark.triangle", action: #selector(openPermissionGuide))
        warnItem.isHidden = screenOK; axMenuItem = warnItem

        let warnSep = NSMenuItem.separator(); warnSep.isHidden = screenOK
        menu.addItem(warnSep); permWarnSepItem = warnSep

        // 1) 截图与录屏
        addHotKeyMenuItem(to: menu, title: L("区域截图"), symbol: "viewfinder", action: #selector(startCapture), slot: .capture)
        addHotKeyMenuItem(
            to: menu, title: L("截取当前全屏"), symbol: "rectangle.dashed", action: #selector(captureCurrentFullScreen), slot: .fullScreenCapture,
            toolTip: L("截取鼠标所在屏幕并复制（按住 ⌥ 点击直接保存到默认目录）")
        )
        addHotKeyMenuItem(to: menu, title: L("滚动长截图"), symbol: "msnip.longshot", action: #selector(startQuickLongShot), slot: .longShot)
        let delayRoot = addMenuItem(to: menu, title: L("延时截图"), symbol: "timer")
        let delaySub = NSMenu(); delaySub.autoenablesItems = false
        for secs in DelayedCaptureSettings.quickPresets {
            if secs == DelayedCaptureSettings.defaultSeconds {
                addHotKeyMenuItem(to: delaySub, title: L("%@ 秒后冻结截屏", secs), symbol: "timer", action: #selector(startDefaultDelayedCapture), slot: .delayedCapture)
            } else {
                addMenuItem(to: delaySub, title: L("%@ 秒后冻结截屏", secs), action: #selector(startDelayedCapture(_:)), tag: secs)
            }
        }
        delayRoot.submenu = delaySub
        addHotKeyMenuItem(to: menu, title: L("重截上次选区"), symbol: "arrow.counterclockwise", action: #selector(repeatLastCapture(_:)), slot: .repeatCapture)
        addHotKeyMenuItem(to: menu, title: L("区域录屏"), symbol: "video", action: #selector(startQuickRecord), slot: .record)

        menu.addItem(.separator())

        // 2) 识别与翻译（公式识别最不常用、默认无快捷键，放最后）
        addHotKeyMenuItem(to: menu, title: L("快捷识字"), symbol: "text.viewfinder", action: #selector(startQuickOCR), slot: .ocr)
        addHotKeyMenuItem(to: menu, title: L("截图翻译"), symbol: "character.bubble", action: #selector(startQuickTranslate), slot: .translate)
        addHotKeyMenuItem(
            to: menu, title: L("划词 / 文本翻译"), symbol: "text.bubble", action: #selector(startTextTranslate), slot: .textTranslate,
            toolTip: L("在任意应用中选中文字按快捷键直接划词翻译；未选中文字时弹出输入翻译小窗")
        )
        addHotKeyMenuItem(
            to: menu, title: L("翻译并原地替换"), symbol: "arrow.left.arrow.right.square", action: #selector(startTranslateReplace), slot: .translateReplace,
            toolTip: L("在可编辑输入框中选中文字或停留光标，直接原地翻译替换为译文")
        )
        addHotKeyMenuItem(to: menu, title: L("公式识别（LaTeX）"), symbol: "function", action: #selector(startQuickLatex(_:)), slot: .latex)

        menu.addItem(.separator())

        // 3) 贴图与整理
        addHotKeyMenuItem(to: menu, title: L("桌面贴图"), symbol: "pin", action: #selector(handlePinHotKey), slot: .pin)
        addHotKeyMenuItem(to: menu, title: L("顶部暂存架"), symbol: "tray.and.arrow.down", action: #selector(toggleTopShelf), slot: .toggleShelf)
        addMenuItem(to: menu, title: L("拼图…"), symbol: "rectangle.split.2x2", action: #selector(openCollageStudioWindow))

        // 最近截图（按需懒加载缩略图子菜单，避免每次配置变更/开关贴图都重复解码全部历史缩略图）
        let histRoot = addMenuItem(to: menu, title: L("最近截图"), symbol: "clock")
        let lazyHistoryMenu = NSMenu(); lazyHistoryMenu.autoenablesItems = false; lazyHistoryMenu.delegate = self
        histRoot.submenu = lazyHistoryMenu
        historyRootItem = histRoot; historySubmenu = lazyHistoryMenu; renderedHistoryMenuIDs = []

        if pinManager.canRestorePin {
            addHotKeyMenuItem(to: menu, title: GlobalHotKeyAction.restorePin.title, symbol: "arrow.uturn.backward",
                              action: #selector(restoreLastPin), slot: .restorePin)
        }
        if pinManager.count > 0 {
            let visTitle = pinManager.arePinsHidden ? L("显示全部贴图（%@）", pinManager.count) : L("隐藏全部贴图（%@）", pinManager.count)
            addHotKeyMenuItem(to: menu, title: visTitle, symbol: pinManager.arePinsHidden ? "eye" : "eye.slash", action: #selector(togglePinsVisibility), slot: .togglePins)
        }
        if pinManager.clickThroughCount > 0 {
            addMenuItem(to: menu, title: L("取消贴图穿透（%@）", pinManager.clickThroughCount), symbol: "hand.point.up.left", action: #selector(restoreClickThroughPins))
        }
        if pinManager.count > 0 {
            addMenuItem(to: menu, title: L("关闭全部贴图（%@）", pinManager.count), symbol: "xmark.circle", action: #selector(closeAllPins))
        }

        menu.addItem(.separator())

        // 4) 设置
        addMenuItem(to: menu, title: L("设置…"), symbol: "slider.horizontal.3", action: #selector(openGeneralPreferences), key: ",", mods: [.command])
        addMenuItem(to: menu, title: L("退出 Peekly"), symbol: "power", action: #selector(quitApp), key: "q")

        menu.delegate = self
        statusMenu = menu
        statusItem.menu = menu
    }

    private func populateHistorySubmenu(_ sub: NSMenu) {
        let currentEntries = historyRing.entries
        let currentIDs = currentEntries.map(\.id)
        if !sub.items.isEmpty && currentIDs == renderedHistoryMenuIDs { return }
        renderedHistoryMenuIDs = currentIDs
        sub.removeAllItems()
        if currentEntries.isEmpty {
            addMenuItem(to: sub, title: L("暂无截图记录")).isEnabled = false
            sub.addItem(.separator())
            addMenuItem(to: sub, title: L("打开最近截图目录…"), symbol: "folder", action: #selector(openHistoryDirectory))
            return
        }

        addMenuItem(to: sub, title: L("点击复制（按住 ⌘贴图 / ⇧识字 / ⌥打开）")).isEnabled = false
        sub.addItem(.separator())

        for (idx, entry) in currentEntries.enumerated() {
            let tag = entry.isCollage ? L("拼图 · ") : ""
            let title = "\(Self.historyTimeFormatter.string(from: entry.createdAt))  ·  \(tag)\(entry.pixelWidth) × \(entry.pixelHeight)"
            let item = addMenuItem(to: sub, title: title, action: #selector(restoreHistoryItem(_:)), tag: idx)
            item.setVisibleImage(historyRing.menuThumbnail(for: entry))
        }

        sub.addItem(.separator())
        addMenuItem(to: sub, title: L("拼图…"), symbol: "rectangle.split.2x2", action: #selector(openCollageStudioWindow))
        addMenuItem(to: sub, title: L("打开最近截图目录…"), symbol: "folder", action: #selector(openHistoryDirectory))
        addMenuItem(to: sub, title: L("清空记录"), symbol: "trash", action: #selector(clearCaptureHistory))
    }

    func beginMenuInteractiveActivity() {
        guard menuActivityToken == nil else { return }
        let opts: ProcessInfo.ActivityOptions = [.userInteractive, .latencyCritical]
        menuActivityToken = ProcessInfo.processInfo.beginActivity(options: opts, reason: "Peekly Interactive Menu Tracking")
    }

    func endMenuInteractiveActivity() {
        if let tok = menuActivityToken { ProcessInfo.processInfo.endActivity(tok); menuActivityToken = nil }
    }

    func syncUpdateMenuItem() {
        guard let item = updateMenuItem, let sep = updateSepItem else { return }
        guard let update = updateChecker.available else {
            item.isHidden = true
            sep.isHidden = true
            return
        }
        var tip: String
        if updateChecker.canInstallInPlace(for: update) {
            tip = L("自动下载校验并重启更新到 %@", update.version.description)
        } else {
            tip = L("打开发布页下载新版本")
        }
        if let notes = update.releaseNotes, !notes.isEmpty {
            tip += "\n\n\(notes)"
        }
        item.title = L("更新到 %@…", update.version.description)
        item.toolTip = tip
        item.isHidden = false
        sep.isHidden = false
    }

    func prepareStatusMenuBeforeOpen() {
        syncUpdateMenuItem()
        let screenOK = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        axMenuItem?.isHidden = screenOK
        permWarnSepItem?.isHidden = screenOK
        let count = historyRing.entries.count
        historyRootItem?.title = count == 0 ? L("最近截图") : L("最近截图（%@）", count)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu {
            prepareStatusMenuBeforeOpen()
        } else if menu === historySubmenu {
            populateHistorySubmenu(menu)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusMenu {
            trackingRootMenu = menu
            isStatusMenuOpen = true
            if hasShelfInitialized { shelfController.setMenuTrackingPaused(true) }
            beginMenuInteractiveActivity()
            historyRing.prewarmMenuIconsAsync()
            updateChecker.checkSilently()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === trackingRootMenu || menu === statusMenu {
            finishStatusMenuTrackingIfNeeded()
        }
    }

    /// 统一收尾状态栏菜单追踪态：恢复顶边暂存架监听、释放高优先级功耗锁并补跑被延迟的菜单重建
    func finishStatusMenuTrackingIfNeeded() {
        let wasOpen = isStatusMenuOpen
        isStatusMenuOpen = false
        trackingRootMenu = nil
        if wasOpen, hasShelfInitialized { shelfController.setMenuTrackingPaused(false) }
        endMenuInteractiveActivity()
        if needsMenuRebuild {
            needsMenuRebuild = false
            rebuildMenu()
        }
    }

    @objc func finishActiveRecordingFromMenu() {
        activeRecording?.finishActiveRecordingFromMenu()
    }

    @objc func cancelActiveRecordingFromMenu() {
        activeRecording?.cancel()
    }

    /// 退出自身状态栏菜单模态追踪循环（`NSEventTrackingRunLoopMode`）并待菜单淡出后再执行抓屏，彻底避免自锁与截进自身菜单
    func runAfterStatusMenuDismissed(fromMenuClick: Bool = false, _ work: @escaping @MainActor () -> Void) {
        if isStatusMenuOpen {
            (trackingRootMenu ?? statusMenu)?.cancelTrackingWithoutAnimation()
            finishStatusMenuTrackingIfNeeded()
        }
        let delay: TimeInterval = fromMenuClick ? 0.065 : 0.08
        RunLoop.main.perform(inModes: [.default]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { work() }
            }
        }
    }

    @objc func openHistoryDirectory() {
        try? FileManager.default.createDirectory(at: historyRing.directoryURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(historyRing.directoryURL)
    }

    @objc func restoreHistoryItem(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard historyRing.entries.indices.contains(idx) else { return }
        let entry = historyRing.entries[idx]
        let mods = NSEvent.modifierFlags
        if mods.contains(.option) {
            let entries = historyRing.entries
            runAfterStatusMenuDismissed(fromMenuClick: true) { [weak self] in
                guard let self else { return }
                self.historyPreviewSlot.value.present(entries: entries, startIndex: idx, historyRing: self.historyRing)
            }
            return
        }
        guard let cg = historyRing.loadCGImage(for: entry) else {
            NSSound.beep(); return
        }
        if mods.contains(.command), let scr = MSnipUITheme.activeScreen {
            pinManager.pin(cgImage: cg, scaleFactor: entry.scaleFactor, topLeftOnScreen: nil, screen: scr)
            ToastHUD.show(message: L("已将历史截图贴到屏幕"))
        } else if mods.contains(.shift), let scr = MSnipUITheme.activeScreen {
            presentOCR(img: cg, scale: entry.scaleFactor, screen: scr)
        } else {
            ClipboardAndSave.copyToClipboard(cgImage: cg, scaleFactor: entry.scaleFactor)
            ToastHUD.show(message: L("已恢复历史截图到剪贴板 · %@ × %@", entry.pixelWidth, entry.pixelHeight))
        }
    }

    @objc func clearCaptureHistory() {
        historyRing.clearAll()
        rebuildMenu()
        ToastHUD.show(message: L("已清空最近截图记录"))
    }

    @objc func startDelayedCapture(_ sender: NSMenuItem) {
        let secs = max(1, sender.tag)
        delayedCapture.start(seconds: secs) { [weak self] in self?.beginCaptureSession(mode: .standard) }
    }

    @objc func restoreClickThroughPins() { pinManager.restoreAllClickThroughPins() }
    @objc func restoreLastPin() {
        if pinManager.restoreLastPin() == nil { NSSound.beep() }
    }
    @objc func closeAllPins() { pinManager.closeAll() }
    @objc func openHotKeyRecorder() { translationSettings.show(tab: .shortcuts) }

    @objc func openPermissionGuide() {
        showPermissionGuide(pane: nil)
    }

    func showPermissionGuide(pane preferredPane: PermissionPane?) {
        if let target = preferredPane { permissionGuide.show(opening: target); return }
        let screenOK = ScreenCapturer.runtimeVerifiedAccess || CGPreflightScreenCaptureAccess()
        let pane: PermissionPane? = !screenOK
            ? .screenRecording
            : (!RegionDetector.checkAccessibilityPermission(prompt: false) ? .accessibility : nil)
        permissionGuide.show(opening: pane)
    }

    @objc func quitApp() { NSApp.terminate(nil) }
    @objc func openUpdatePage() { updateChecker.performUpdate() }
}
