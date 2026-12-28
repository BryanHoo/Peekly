#if DEBUG
import AppKit
import MSnipCore

/// 通过实际窗口和表单事件核对持久化次数，所有凭据和文件操作都由内存替身承接。
@MainActor
enum DebugSettingsPersistenceAudit {
    static func run() -> [String] {
        var profile = TranslationProviderProfile.makePreset(.openAICompatible)
        profile.isEnabled = false
        profile.apiKey = " fixture-key "
        var translation = TranslationSettingsConfig(profiles: [profile])
        var ocr = OCRRecognitionConfig(), latex = LatexRecognitionConfig()
        ocr.baiduSecretKey = " fixture-ocr "
        latex.simpleTexToken = " fixture-latex "
        var writes: [String] = [], notifications = 0
        var failOCR = false, readModes: [Bool] = []
        let settings = TranslationSettingsWindow()
        settings.persistence = SettingsPersistence(
            loadTranslation: { translation },
            loadOCR: { readModes.append(translation.preferKeychainStorage); return ocr },
            loadLatex: { readModes.append(translation.preferKeychainStorage); return latex },
            saveTranslation: { translation = $0; writes.append("translation"); return true },
            saveOCR: { config, keychain, _ in
                writes.append(keychain ? "ocr.keychain" : "ocr.file")
                guard !failOCR else { return false }
                ocr = config
                return true
            },
            saveLatex: { config, keychain, _ in latex = config; writes.append(keychain ? "latex.keychain" : "latex.file"); return true },
            notify: { notifications += 1 }, saveWindowSize: { _ in })
        var appConfig = AppConfig()
        appConfig.hotKeysEnabled = false  // 扫描页不向 Carbon 注册任何热键
        settings.appConfigProvider = { appConfig }
        settings.onAppConfigMutated = { $0(&appConfig); writes.append("app") }
        let event = Notification(name: NSWindow.didResignKeyNotification)
        var failures: [String] = []
        func expect(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
        func expectEvents(_ expected: [String], _ count: Int, _ message: String) {
            expect(writes == expected && notifications == count, "\(message) (writes=\(writes), notifications=\(notifications))")
            writes.removeAll(); notifications = 0
        }

        settings.prepareToShow(tab: .general)
        for tab in TranslationSettingsWindow.SettingsTab.allCases {
            settings.switchTab(tab)
            settings.windowDidResignKey(event)
        }
        settings.windowWillClose(event)
        expectEvents([], 0, "Browsing, losing focus and closing must not save")
        expect(translation.profiles == [profile], "Browsing must preserve disabled services and their original fields")

        settings.prepareToShow(tab: .translation)
        settings.nameField.stringValue = "Renamed fixture"
        settings.controlTextDidEndEditing(Notification(name: NSText.didEndEditingNotification, object: settings.nameField))
        settings.switchTab(.ocrAndLatex)
        expectEvents(["translation"], 1, "Editing a service must save and notify once")
        expect(translation.profiles[0].name == "Renamed fixture" && translation.profiles[0].apiKey == profile.apiKey,
               "Renaming must preserve the original credential")

        settings.ocrLatex.ocrVisionModelField?.stringValue = "fixture-model"
        settings.switchTab(.general)
        settings.windowDidResignKey(event)
        expect(ocr.visionModelOverride == "fixture-model", "Leaving the OCR tab must commit its active field")
        expectEvents(["ocr.file"], 1, "An OCR edit must not write translation or LaTeX")

        settings.switchTab(.ocrAndLatex)
        settings.ocrLatex.ocrVisionModelField?.stringValue = "second-model"
        settings.ocrLatex.latexVisionModelField?.stringValue = "formula-model"
        settings.switchTab(.general)
        expectEvents(["ocr.file", "latex.file"], 1, "One form commit must coalesce two changed domains into one notification")

        readModes.removeAll()
        let savedStatus = settings.footerTipLabel.stringValue
        failOCR = true
        settings.changeCredentialStorage(to: true)
        expect(settings.footerTipLabel.stringValue != savedStatus, "Failed OCR migration must show unsaved status")
        expect(readModes == [false, false] && translation.preferKeychainStorage, "Migration must read both domains in their original mode")
        expectEvents(["translation", "ocr.keychain", "latex.keychain"], 1, "Enabling keychain must migrate both domains")
        failOCR = false
        settings.windowDidResignKey(event)
        expect(settings.footerTipLabel.stringValue == savedStatus, "Retry must restore saved status")
        expectEvents(["ocr.keychain"], 1, "Retry only the recognition domain whose save failed")
        readModes.removeAll()
        failOCR = true
        settings.changeCredentialStorage(to: false)
        expect(translation.preferKeychainStorage && readModes == [true, true], "Failed migration must keep the former read mode")
        expectEvents(["ocr.file", "latex.file", "latex.keychain"], 0, "A partial migration out must restore the previously committed domain")
        failOCR = false
        settings.changeCredentialStorage(to: false)
        expectEvents(["ocr.file", "latex.file", "translation"], 1, "Disable vault reads after durable file writes")
        expect(!translation.preferKeychainStorage && ocr.baiduSecretKey == " fixture-ocr " && latex.simpleTexToken == " fixture-latex ",
               "Migrating both ways must preserve recognition credentials")
        settings.windowWillClose(event)
        expectEvents([], 0, "Closing after migration must not write again")

        // 每个入口各用一个新窗口。普通切页、权限通知都不能顺带构建或扫描别的页面。
        typealias Tab = TranslationSettingsWindow.SettingsTab
        for tab in Tab.allCases {
            let fresh = TranslationSettingsWindow()
            fresh.persistence = settings.persistence
            fresh.appConfigProvider = { appConfig }
            var scans = 0
            fresh.onBeginHotKeyRecording = { scans += 1 }
            fresh.prepareToShow(tab: tab)
            guard let first = fresh.loadedPages[tab], let win = fresh.window else {
                failures.append("Missing settings page for direct entry to \(tab)"); continue
            }
            expect(fresh.loadedPages.count == 1 && !first.isHidden && first.window === win
                   && fresh.tabSegment.selectedIndex == tab.rawValue, "Direct entry must mount only \(tab)")
            expect(scans == (tab == .shortcuts ? 1 : 0), "Scan shortcuts only on entry to Shortcuts")
            fresh.refreshOCRAndLatexUI()  // 模拟权限通知
            expect(fresh.ocrLatex.hasLoadedConfigs == (tab == .ocrAndLatex), "Load recognition settings only on the OCR tab")
            switch tab {
            case .general:
                var active = false, retries = 0
                fresh.isPriorityTapActiveProvider = { active }
                fresh.onReapplyHotKeys = { active = true; retries += 1 }
                appConfig.hotKeysEnabled = true; appConfig.forcePriorityHotKeys = true
                fresh.refreshPermissionsRows(accessibilityGranted: false)
                expect(retries == 0, "Wait for Accessibility permission before retrying priority hotkeys")
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(retries == 1 && scans == 0 && fresh.hotKeyEnableSwitch == nil,
                       "Recover priority hotkeys without building or scanning the Shortcuts tab")
                appConfig.hotKeysEnabled = false; appConfig.forcePriorityHotKeys = false
            case .shortcuts:
                expect(fresh.hotKeyEnableSwitch?.isOn == false, "Direct Shortcuts entry must show the configured switch")
                fresh.switchShortcutSubMode(1)
            case .ocrAndLatex:
                expect(fresh.ocrLatex.ocrVisionModelField?.stringValue == ocr.visionModelOverride,
                       "Direct OCR entry must load the configured model")
            case .translation:
                expect(fresh.apiKeySecureField?.stringValue == profile.apiKey && fresh.removeBtn?.isEnabled == false,
                       "Direct Models entry must show the selected profile and protect the last service")
            }

            win.setContentSize(TranslationSettingsWindow.minWindowSize)
            let next: Tab = tab == .general ? .translation : .general
            fresh.switchTab(next)
            let compactFrame = TranslationSettingsWindow.pageFrame(for: TranslationSettingsWindow.minWindowSize)
            expect(first.isHidden && fresh.loadedPages[next]?.frame == compactFrame, "First visit after resizing must fit the window")
            if tab == .shortcuts {
                let previousScans = scans
                fresh.shortcutAudit.snapshot = .empty
                fresh.refreshPermissionsRows(accessibilityGranted: true)
                expect(scans == previousScans, "Permission updates must not rescan a hidden Shortcuts tab")
            }
            fresh.switchTab(tab)
            expect(fresh.loadedPages.count == 2 && fresh.loadedPages[tab] === first && !first.isHidden
                   && fresh.loadedPages[next]?.isHidden == true, "Revisiting \(tab) must reuse its page")
            if tab == .shortcuts {
                expect(fresh.shortcutModeSegment?.selectedIndex == 1, "Keep the shortcut subpage on return")
                fresh.switchTab(.ocrAndLatex)
                let previousScans = scans
                fresh.ocrLatex.textTransHotKeyBtn?.onClick?()
                expect(fresh.activeTab == .shortcuts && fresh.shortcutModeSegment.selectedIndex == 0 && !fresh.globalShortcutsBox.isHidden,
                       "The text translation shortcut link must open Global Hotkeys")
                if let pill = fresh.hotKeyPills[.textTranslate] {
                    expect(pill.visibleRect.contains(pill.bounds), "Reveal the text translation hotkey in the scroll viewport")
                } else { failures.append("Missing text translation hotkey") }
                expect(scans == previousScans + 1, "The shortcut link must scan only once")
            }
            expectEvents([], 0, "Direct entry and navigation must not write settings")

            if tab == .translation { fresh.nameField.stringValue = "Close fixture" }
            if tab == .ocrAndLatex { fresh.ocrLatex.ocrVisionModelField?.stringValue = "close-fixture" }
            fresh.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: win))
            switch tab {
            case .translation:
                expect(translation.profiles.first?.name == "Close fixture", "Closing Models must commit the active field")
                expectEvents(["translation"], 1, "Save only the edited service on close")
            case .ocrAndLatex:
                expect(ocr.visionModelOverride == "close-fixture", "Closing OCR must commit the active field")
                expectEvents(["ocr.file"], 1, "Save only the edited recognition config on close")
            default: expectEvents([], 0, "Closing an unedited tab must not write settings")
            }
        }

        // 没打开过「模型与服务」页就在「识字与翻译」页换默认翻译引擎：服务列表还没建，不能崩溃，也不能顺带建页
        var engines = [TranslationProviderProfile.makePreset(.openAICompatible), TranslationProviderProfile.makePreset(.openAICompatible)]
        for i in engines.indices { engines[i].isEnabled = true }
        var pickConfig = TranslationSettingsConfig(profiles: engines)
        let picker = TranslationSettingsWindow()
        picker.persistence = SettingsPersistence(
            loadTranslation: { pickConfig }, loadOCR: { ocr }, loadLatex: { latex },
            saveTranslation: { pickConfig = $0; return true },
            saveOCR: { _, _, _ in true }, saveLatex: { _, _, _ in true },
            notify: {}, saveWindowSize: { _ in })
        picker.appConfigProvider = { appConfig }
        picker.prepareToShow(tab: .ocrAndLatex)
        if picker.ocrLatex.transEnginePill?.onCustomClick != nil {
            picker.selectTranslationEngine(profileID: engines[1].id)
            expect(pickConfig.activeProfileID == engines[1].id && picker.loadedPages[.translation] == nil,
                   "Picking the default engine before opening Models must save it without building that tab")
            picker.switchTab(.translation)
            expect(picker.tableView?.selectedRow == 1, "Models must show the engine picked on the OCR tab")
        } else { failures.append("Missing default translation engine picker") }
        picker.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: picker.window))
        return failures + auditTranslationSwitch()
    }

    /// 划词浮窗可能没收到单独的失焦事件。流式翻译中第一次切到外部应用就应该关闭。
    private static func auditTranslationSwitch() -> [String] {
        let translation = TextTranslateWindowController()
        translation.debugPrepareParallelForAudit()
        guard let panel = translation.window else { return ["Missing translation panel"] }
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFront(nil)
        defer { if panel.isVisible { translation.isPinned = false; panel.close() } }
        var closes = 0
        translation.onWindowClosed = { closes += 1 }
        let center = NotificationCenter.default
        func leave() { center.post(name: NSApplication.didResignActiveNotification, object: NSApp) }
        func returnToApp() { center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }
        translation.isPinned = true
        leave()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard panel.isVisible, closes == 0 else { return ["Pinned translation dismissed on app switch"] }
        returnToApp()
        translation.isPinned = false
        leave()
        returnToApp()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        guard panel.isVisible, closes == 0 else { return ["Reactivated translation dismissed"] }
        translation.scheduleStreamingRelayout()
        leave()
        let deadline = Date().addingTimeInterval(1)
        while closes == 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return closes == 1 && !panel.isVisible && translation.window == nil
            ? [] : ["Translation needs a second click to close after losing app focus"]
    }
}
#endif
