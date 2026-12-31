import Foundation

extension DockModel {
    /// Layouts are saved under the profile scope a chat is opened from: its own, or the current one.
    private func inspectorLayouts(profileID: String?, sessionID: String) -> Set<String> {
        Set([profileID, profileScopeID].map { workspaceIdentity(profileID: $0, sessionID: sessionID) })
    }

    func listAgentPreview(_ url: URL, owner key: SessionBrowserKey) -> Bool {
        SessionBrowserStore.shared.listAgentPreview(
            url, owner: key, layouts: inspectorLayouts(profileID: key.profileID, sessionID: key.sessionID),
            defaults: defaults) != nil
    }

    /// Lists the inspector tab an agent just started or asked for in its own chat, even while the
    /// inspector is closed, the chat is in the background, or web links open outside Herm.
    /// Listing never expands the inspector; `revealInspector` does that for the chat in view.
    func listAgentTab(type: String, params: [String: Any], sessionID: String, isSelected: Bool) {
        guard secondaryGatewaySettings == nil, sharesMacWorkspace, params["herm_trace_replayed"] as? Bool != true
        else { return }
        let payload = params["payload"] as? [String: Any] ?? params
        let tool = (payload["name"] ?? payload["tool"] ?? payload["tool_name"]) as? String ?? ""
        switch type {
        case "tool.call", "tool.start", "tool.use", "tool_use":
            guard tool.hasPrefix("browser_") else { return }
        case "tool.result", "tool_result", "tool.complete", "tool_complete":
            guard ["herm_simulator", "herm_inspector", "terminal"].contains(tool),
                payload["is_error"] as? Bool != true
            else { return }
        case "pane.reveal", "message.start", "preview.open": break
        default: return
        }
        // A matching session ID alone doesn't prove the event belongs to the open chat's profile.
        let isSelected =
            isSelected
            && [params["profile"], payload["profile"]].compactMap { $0 as? String }.allSatisfy {
                (Self.normalizedProfileID($0) ?? "default") == (browserProfileID ?? "default")
            }
        let storageID = isSelected ? navigationSessionID : rowSessionID(sessionID)
        let profileID = isSelected ? browserProfileID : attentionProfile(sessionID: sessionID, params: params)
        // An unproven owner must not get another profile's tab.
        guard let storageID, isSelected || profileID != nil else { return }
        let workspaces = inspectorLayouts(profileID: profileID, sessionID: storageID)
        let turn = workspaceIdentity(profileID: profileID, sessionID: storageID)
        if type == "message.start" {
            agentTabsListedThisTurn[turn] = nil
            return
        }
        if type == "preview.open" {
            // `handleEvent` reveals the open chat's page.
            guard !isSelected,
                let url = AgentPreviewAddress.resolve(payload["url"] as? String, allowLocalHTML: true),
                url.isFileURL || AgentBrowser.opensInHerm()
            else { return }
            _ = listAgentPreview(url, owner: SessionBrowserKey(profileID: profileID, sessionID: storageID))
            return
        }
        let result = Self.eventText(payload["result"] ?? payload["output"])

        let section: SessionInspector.Section
        switch tool {
        case _ where type == "pane.reveal":
            guard let pane = SessionInspector.Section(agentTab: payload["pane"] as? String ?? "") else { return }
            section = pane
        case "herm_inspector":
            guard let requested = SessionInspector.Section.receipt(result) else { return }
            section = requested
        case "herm_simulator":
            guard HermesSimulatorPreference.isEnabled(),
                let receipt = SessionSimulatorLaunch.receipt(
                    tool: tool, result: result, isError: false, localHost: ProcessInfo.processInfo.hostName)
            else { return }
            // The chat in view records its launch as it reveals the tab.
            if !isSelected, let callID = (payload["tool_id"] ?? payload["id"]) as? String {
                for workspace in workspaces {
                    SessionSimulatorLaunchStore.shared.present(
                        receipt, session: workspace, callID: callID, reveals: false)
                }
            }
            section = receipt.target == .ios ? .iosSimulator : .androidEmulator
        case "terminal":
            let file = DesignFile(profile: profileID ?? "default", session: storageID)
            guard DesignCommand.receipt(result, key: file.key) == .saved else { return }
            section = .design
        default: section = .browser
        }

        // Ongoing work lists its tab once a turn; an explicit request always does.
        if tool.hasPrefix("browser_") || tool == "terminal",
            !agentTabsListedThisTurn[turn, default: []].insert(section).inserted
        {
            return
        }
        if section == .browser {
            let key = SessionBrowserKey(profileID: profileID, sessionID: storageID)
            let raw = defaults.string(forKey: SessionBrowserKey.openSessionsKey) ?? ""
            guard !key.isOpen(in: raw) else { return }
            defaults.set(key.settingOpen(true, in: raw), forKey: SessionBrowserKey.openSessionsKey)
        } else {
            let store = WorkspacePresentationStore(defaults: defaults)
            for workspace in workspaces { store.list(section, identity: workspace) }
        }
    }
}
