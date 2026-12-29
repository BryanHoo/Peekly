import AppKit
import MSnipCore

extension TranslationProfileUnreadyReason {
    /// 服务列表、详情和引擎选择菜单共用的配置提示。
    var setupStatus: String? {
        switch self {
        case .missingEndpoint, .invalidEndpoint: return L("填地址")
        case .needsVerification: return L("待验证")
        case .keychainUnavailable: return L("读取失败")
        default: return nil
        }
    }
}

extension TranslationSettingsWindow {
    /// 表单换了配置或服务时，旧请求不能再写入测试结果或模型列表。
    func cancelProfileRequests() {
        activeTestTask?.cancel()
        activeTestTask = nil
        activeFetchModelsTask?.cancel()
        activeFetchModelsTask = nil
        testBtn.isEnabled = true
        fetchModelsBtn.isEnabled = true
        testStatusLabel.setTextWithTooltip("")
    }

    func onSetAsPrimaryClicked() {
        commitCurrentFormEdits()
        guard draft.profiles.indices.contains(selectedIndex),
              draft.profiles[selectedIndex].isConfiguredReady else { return }
        cancelProfileRequests()
        if activateProfile(draft.profiles[selectedIndex]) {
            testStatusLabel.setTextWithTooltip(L("✓ 已设为当前翻译引擎"), color: GeekTheme.emerald)
        }
    }

    func onTestClicked() {
        commitCurrentFormEdits()
        guard draft.profiles.indices.contains(selectedIndex) else { return }
        cancelProfileRequests()
        guard persistDraft() else { showProfileSaveFailure(); return }
        let profile = draft.profiles[selectedIndex]
        testBtn.isEnabled = false
        testStatusLabel.setTextWithTooltip(L("正在探测连通性…"), color: GeekTheme.inkSecondary)
        activeTestTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let result = await TranslationService.shared.testConnectivity(profile: profile, hostWindow: self?.window)
            guard let self, !Task.isCancelled else { return }
            self.activeTestTask = nil
            self.testBtn.isEnabled = true
            self.finishProfileTest(result, tested: profile)
        }
    }

    func finishProfileTest(_ result: (ok: Bool, message: String), tested: TranslationProviderProfile) {
        commitCurrentFormEdits()
        guard activeTab == .translation, formProfileID == tested.id, draft.profiles.indices.contains(selectedIndex),
              draft.profiles[selectedIndex] == tested else { return }
        guard result.ok else {
            testStatusLabel.setTextWithTooltip(result.message, color: GeekTheme.amber)
            return
        }
        let wasActive = draft.activeProfileID == tested.id && tested.unreadyReason == nil
        var confirmed = tested
        confirmed.confirmKeylessTranslation()
        guard confirmed.isConfiguredReady, activateProfile(confirmed) else { return }
        let message = wasActive ? L("✓ 连通正常 · %@", result.message) : L("✓ 已启用 · %@", result.message)
        testStatusLabel.setTextWithTooltip(message, color: GeekTheme.emerald)
    }

    private func activateProfile(_ profile: TranslationProviderProfile) -> Bool {
        let previous = draft
        draft.profiles[selectedIndex] = profile
        draft.profiles[selectedIndex].isEnabled = true
        draft.activeProfileID = profile.id
        guard persistDraft() else {
            // 只回滚启用动作，保留用户的表单，不能让关窗自动保存一次失败的启用。
            draft = previous
            refreshSaveStatus()
            showProfileSaveFailure()
            return false
        }
        refreshTopBarPopups()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: selectedIndex), byExtendingSelection: false)
        loadSelectedProfileIntoForm()
        return true
    }

    private func showProfileSaveFailure() {
        testStatusLabel.setTextWithTooltip(L("未能保存配置，请检查钥匙串和配置目录权限"), color: GeekTheme.amber)
    }
}
