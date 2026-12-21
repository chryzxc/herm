import Foundation

/// Herm-owned preference, served to the agent through `HermAgentSurfaces`.
enum HermesSimulatorPreference {
    static let key = "herm.simulators.openInHerm"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil || defaults.bool(forKey: key)
    }

    private static let routingRules = """
        Mobile devices: use the herm_simulator tool to launch or attach to the device before opening, showing, or testing a mobile app. This opens the owning chat's iOS Simulator or Android Emulator tab, including when reusing a running device. Infer the platform from the project or list devices and ask if ambiguous. Use the returned device ID with normal build, install, and app launch commands. Use herm_simulator_interact for device UI: Capture first, then tap/swipe/button/key and verify the returned capture. Do not substitute Device Hub, a generated device UI, Simulator.app, Android Studio, desktop computer_use, or a direct boot command. If the tool is unavailable, report what's missing instead. Do not claim the tab is connected merely because the device booted.
        """

    /// Off removes the rules and guards; the plugin tells running sessions the rules changed.
    static func agentSurface(defaults: UserDefaults = .standard) -> HermAgentSurface? {
        guard isEnabled(defaults: defaults) else { return nil }
        let message =
            "Blocked by Herm: Open simulators in Herm is on. Open the device in this chat's tab with herm_simulator and use herm_simulator_interact with the returned device ID. The user can turn this off in Herm Settings → Chat → Simulators."
        let deviceApp =
            #"(?:device[ ._-]*hub|simulator(?:\.app)?|android[ ._-]*(?:studio|emulator)"#
            + #"|com\.apple\.iphonesimulator|com\.android\.emulator)"#
        return HermAgentSurface(
            id: "herm.simulator",
            rules: routingRules,
            guards: [
                #"(^|[;&|(\n])\s*(?:/usr/bin/)?open\s[^;&|\n]*\b\#(deviceApp)\b"#,
                #"\bsimctl\s+boot\b"#,
                #"\bemulator["']?\s+(?:[^;&|\n]*\s)?(?:-avd\b|@\w)"#,
                #"\badb["']?\s+(?:-e|-s\s+emulator-\d+)\s+shell\s+input\b"#,
            ].map { .init(tool: "terminal", argument: "command", pattern: $0, message: message) }
                + [
                    .init(tool: "computer_use", argument: "app", pattern: #"\b\#(deviceApp)\b"#, message: message)
                ])
    }
    /// Fallback for a Hermes without the `herm` plugin, whose rules and live guards replace this note.
    @MainActor
    static func applying(
        to params: [String: Any], method: String, defaults: UserDefaults = .standard,
        servedByPlugin: Bool = HermPlugin.isLoaded, includesBrowser: Bool = true
    ) -> [String: Any] {
        guard !servedByPlugin,
            [
                HermesFeatureIDs.ID.promptSubmit.rawValue,
                HermesFeatureIDs.ID.sessionRedirect.rawValue,
                HermesFeatureIDs.ID.sessionSteer.rawValue,
            ].contains(method), let text = params["text"] as? String, !text.isEmpty
        else { return params }
        let instruction: String
        if isEnabled(defaults: defaults) {
            instruction = """
                Herm setting — Open simulators in Herm: ON.
                \(routingRules)
                """
        } else {
            instruction = """
                Herm setting — Open simulators in Herm: OFF.
                This supersedes earlier ON instructions in this conversation. Herm no longer requires the herm_simulator launch tool or automatically opens simulator tabs.
                Follow the user's requested simulator workflow using available tools. Do not change or stop already-running devices merely because this setting is off.
                """
        }
        var result = params
        var rules =
            includesBrowser ? instruction + "\n\n" + AgentBrowser.agentSurface(defaults: defaults).rules : instruction
        // The composer marks written turns explicitly. Control prompts and form answers omit this field.
        if method == HermesFeatureIDs.ID.promptSubmit.rawValue, params["voice_turn"] as? Bool == false,
            let guidance = GenerativeUIIntegration.writtenFallback(for: text, defaults: defaults)
        {
            rules += "\n\n" + guidance
        }
        result["text"] = text + "\n\n<herm-simulator-preference>\n" + rules + "\n</herm-simulator-preference>"
        return result
    }
}
