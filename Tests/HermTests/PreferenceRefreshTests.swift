import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct PreferenceRefreshTests {
    @Test func onlyChangedInputsScheduleWork() throws {
        let domain = "PreferenceRefresh.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let center = NotificationCenter()
        let changes = HermPreferenceChanges.publisher(defaults: defaults, center: center) {
            [$0.string(forKey: "first"), $0.string(forKey: "second")]
        }
        defaults.set("baseline", forKey: "first")
        var count = 0
        let subscription = changes.sink { count += 1 }
        defer { subscription.cancel() }
        func notify() { center.post(name: UserDefaults.didChangeNotification, object: defaults) }
        defaults.set(42, forKey: "unrelated")
        for _ in 0..<100 { notify() }
        #expect(count == 0)
        defaults.set("new", forKey: "first")
        notify()
        notify()
        #expect(count == 1)
        defaults.set("two", forKey: "second")
        notify()
        defaults.removeObject(forKey: "second")
        notify()
        #expect(count == 3)
    }

    @Test func agentCatalogSkipsUnchangedInputsAndRetriesFailedWrites() throws {
        let domain = "AgentCatalog.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var writer = HermAgentManifest.Writer()
        var writes: [HermAgentManifest] = []
        func publish() throws {
            try writer.publish(HermAgentSurfaces.manifest(defaults: defaults)) { data in
                writes.append(try JSONDecoder().decode(HermAgentManifest.self, from: data))
            }
        }
        try publish()
        defaults.set(1, forKey: "unrelated")
        try publish()
        #expect(writes.count == 1)
        for key in [AgentBrowser.openInHermKey, HermesSimulatorPreference.key, GenerativeUIIntegration.preferenceKey] {
            defaults.set(false, forKey: key)
            try publish()
            try publish()
        }
        #expect(writes.count == 4)
        var changed = try #require(writes.last)
        changed.sessions["fixture"] = ["surface": "updated"]
        do {
            try writer.publish(changed) { _ in throw CocoaError(.fileWriteUnknown) }
            Issue.record("The write failure should propagate.")
        } catch let error as CocoaError {
            #expect(error.code == .fileWriteUnknown)
        }
        try writer.publish(changed) { data in
            writes.append(try JSONDecoder().decode(HermAgentManifest.self, from: data))
        }
        #expect(writes.last == changed)
    }
}
