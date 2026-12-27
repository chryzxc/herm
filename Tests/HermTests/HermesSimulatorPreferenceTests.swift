import Foundation
import Testing

@testable import Herm

@MainActor
struct HermesSimulatorPreferenceTests {
    @Test func defaultsOnAndPersistsExplicitOff() throws {
        let name = "SimulatorPreference-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(HermesSimulatorPreference.isEnabled(defaults: defaults))
        defaults.set(false, forKey: HermesSimulatorPreference.key)
        #expect(!HermesSimulatorPreference.isEnabled(defaults: defaults))
        #expect(!HermesSimulatorPreference.isEnabled(defaults: try #require(UserDefaults(suiteName: name))))
        defaults.set(true, forKey: HermesSimulatorPreference.key)
        #expect(HermesSimulatorPreference.isEnabled(defaults: defaults))
    }

    @Test func submissionsAndSteeringUseCurrentPreferenceWithoutChangingScope() throws {
        let name = "SimulatorPreference-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for method in [HermesFeatureIDs.ID.promptSubmit, .sessionRedirect, .sessionSteer] {
            let params: [String: Any] = [
                "text": "Launch Android", "session_id": "a", "profile_id": "b", "queued": true,
            ]
            let on = HermesSimulatorPreference.applying(
                to: params, method: method.rawValue, defaults: defaults, servedByPlugin: false)
            let text = try #require(on["text"] as? String)
            #expect(!text.contains("herm-ui"))
            #expect(text.hasPrefix("Launch Android\n\n"))
            #expect(text.contains("ON."))
            #expect(text.contains("use the herm_simulator tool"))
            #expect(text.contains("If the tool is unavailable"))
            #expect(text.contains("herm_simulator_interact"))
            #expect(text.contains("Capture first"))
            #expect(text.contains("Do not substitute Device Hub"))
            #expect(text.contains("use the available Hermes browser tools"))
            #expect(GenerativeUIIntegration.displayUserText(text) == "Launch Android")
            #expect(
                HermesSimulatorPreference.agentSurface(defaults: defaults)?.rules.contains("herm_simulator_interact")
                    == true)
            #expect(on["session_id"] as? String == "a")
            #expect(on["profile_id"] as? String == "b")
            #expect(on["queued"] as? Bool == true)
            defaults.set(false, forKey: HermesSimulatorPreference.key)
            let off = HermesSimulatorPreference.applying(
                to: params, method: method.rawValue, defaults: defaults, servedByPlugin: false)
            #expect((off["text"] as? String)?.contains("supersedes earlier ON instructions") == true)
            defaults.removeObject(forKey: HermesSimulatorPreference.key)
        }
        let remote = HermesSimulatorPreference.applying(
            to: ["text": "Remote task"], method: HermesFeatureIDs.ID.promptSubmit.rawValue,
            defaults: defaults, servedByPlugin: false, includesBrowser: false)
        #expect((remote["text"] as? String)?.contains("use the available Hermes browser tools") == false)
        let untouched = HermesSimulatorPreference.applying(
            to: ["text": "command"], method: "shell.exec", defaults: defaults)
        #expect(untouched["text"] as? String == "command")
        #expect(
            HermesSimulatorPreference.applying(
                to: [:], method: HermesFeatureIDs.ID.promptSubmit.rawValue, defaults: defaults
            ).isEmpty)
    }

    @Test func writtenFallbackIsHiddenAndOnlyAddedToOrdinarySubmissions() throws {
        let name = "WrittenFallback-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let request = "Show the sales trend"
        func submitted(_ text: String, voice: Bool = false, plugin: Bool = false) throws -> String {
            let result = HermesSimulatorPreference.applying(
                to: ["text": text, "voice_turn": voice], method: HermesFeatureIDs.ID.promptSubmit.rawValue,
                defaults: defaults, servedByPlugin: plugin)
            return try #require(result["text"] as? String)
        }
        let fallback = try #require(RichFeatureRegistry.writtenInstructions(for: request))
        let prompt = try submitted(request)
        #expect(prompt.contains(fallback))
        #expect(!prompt.contains("Available blocks:"))
        #expect(GenerativeUIIntegration.displayUserText(prompt) == request)
        let examples = fallback.split(separator: "\n").filter { $0.hasPrefix("{") }
        #expect(examples.count == 1)
        #expect(fallback.contains(#""style":"line""#))
        #expect(try !submitted("Plain text only, show the sales trend").contains("herm-ui"))
        #expect(try !submitted("Hello").contains(#""kind":"native""#))
        for example in examples {
            let surface = try JSONDecoder().decode(RichSurface.self, from: Data(example.utf8))
            #expect(surface.validate())
        }
        #expect(try submitted(request, plugin: true) == request)
        #expect(try !submitted(request, voice: true).contains(fallback))
        let explicit = GenerativeUIIntegration.preparePrompt(request, enabled: true)
        #expect(try !submitted(explicit).contains(fallback))
        defaults.set(false, forKey: GenerativeUIIntegration.preferenceKey)
        #expect(try !submitted(request).contains(fallback))
    }

    @Test func hermPluginReplacesPerMessageNotes() {
        let params: [String: Any] = ["text": "Launch Android"]
        let served = HermesSimulatorPreference.applying(
            to: params, method: HermesFeatureIDs.ID.promptSubmit.rawValue, servedByPlugin: true)
        #expect(served["text"] as? String == "Launch Android")
        #expect(HermPlugin.isEnabled(in: ["plugins": [["name": "herm", "enabled": true]]]))
        #expect(!HermPlugin.isEnabled(in: ["plugins": [["name": "herm", "enabled": false]]]))
        #expect(!HermPlugin.isEnabled(in: ["plugins": [["name": "herm-simulator", "enabled": true]]]))
        #expect(!HermPlugin.isEnabled(in: nil))
    }

    @Test func missingPluginProbeKeepsLastAnswer() {
        #expect(HermPlugin.isLoaded(after: nil) == nil)
        #expect(HermPlugin.isLoaded(after: ["plugins": [["name": "herm", "enabled": false]]]) == false)
        #expect(HermPlugin.isLoaded(after: ["plugins": [["name": "herm", "enabled": true]]]) == true)
    }

    @Test func localTabPoliciesBlockExternalTargetsWithoutBlockingNormalDevelopment() throws {
        let name = "AgentTabPolicies-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let simulator = try #require(HermesSimulatorPreference.agentSurface(defaults: defaults))
        let browser = AgentBrowser.agentSurface(defaults: defaults)

        func blocks(_ surface: HermAgentSurface, _ tool: String, _ argument: String, _ value: String) -> Bool {
            surface.guards.contains {
                $0.tool == tool && $0.argument == argument
                    && value.range(of: $0.pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }

        for command in [
            #"cd project && /usr/bin/open -a "Device Hub""#,
            #"open -b com.apple.iphonesimulator"#,
            "xcrun simctl boot device-id",
            "emulator @Pixel_9",
            "emulator -no-snapshot -avd Pixel_9",
            "adb -s emulator-5554 shell input tap 50 60",
        ] {
            #expect(blocks(simulator, "terminal", "command", command), Comment(rawValue: command))
        }
        for app in ["Device Hub", "DeviceHub.app", "com.apple.iphonesimulator", "Android Emulator"] {
            #expect(blocks(simulator, "computer_use", "app", app), Comment(rawValue: app))
        }
        #expect(!blocks(simulator, "computer_use", "app", "Xcode"))
        #expect(!blocks(simulator, "terminal", "command", "xcrun simctl bootstatus device-id -b"))
        #expect(!blocks(simulator, "terminal", "command", "xcrun simctl launch device-id app.bundle"))
        #expect(!blocks(simulator, "terminal", "command", "adb -s emulator-5554 install app.apk"))
        #expect(!blocks(simulator, "terminal", "command", "adb -s phone-id shell input tap 50 60"))
        #expect(blocks(browser, "terminal", "command", "cd project\n /usr/bin/open https://example.com"))
        #expect(blocks(browser, "terminal", "command", "open -b com.apple.Safari"))
        #expect(blocks(browser, "computer_use", "app", "com.google.Chrome"))
        #expect(!blocks(browser, "terminal", "command", "curl https://example.com"))
        #expect(!blocks(browser, "computer_use", "app", "Finder"))

        defaults.set(false, forKey: HermesSimulatorPreference.key)
        defaults.set(false, forKey: AgentBrowser.openInHermKey)
        #expect(HermesSimulatorPreference.agentSurface(defaults: defaults) == nil)
        let external = AgentBrowser.agentSurface(defaults: defaults)
        #expect(!blocks(external, "terminal", "command", "open https://example.com/index.html"))
        #expect(blocks(external, "terminal", "command", "open 'file:///tmp/preview.html'"))
    }
}
