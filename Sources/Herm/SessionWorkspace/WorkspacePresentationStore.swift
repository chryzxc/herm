import CryptoKit
import Foundation

struct InspectorPresentation: Codable {
    var selected = "Timeline"
    var closed = "Browser"
    var recentClosed: [String] = []
    var browserURL: String?
    var terminalTabs: [UUID]?
    var browserTabs: [String]?
    var selectedExtra: UUID?
    var selectedBrowser: Int?
    var simulatorSections: [String]?
    /// Optional proof of ownership for legacy presentation records.
    var browserOwner: SessionBrowserKey?
    var pinnedSections: [String]?

    /// Activity became Trace, which became Timeline.
    static func migratedTab(_ value: String) -> String { value == "Activity" || value == "Trace" ? "Timeline" : value }

    var migratingActivity: Self {
        var result = self
        result.selected = Self.migratedTab(selected)
        result.closed = closed.split(separator: "|").map { Self.migratedTab(String($0)) }.joined(separator: "|")
        result.recentClosed = recentClosed.map(Self.migratedTab)
        return result
    }
}

/// Durable references and bounded native-input preferences; no transcripts, HTML state, or terminal output.
@MainActor
final class WorkspacePresentationStore {
    static let shared = WorkspacePresentationStore()
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    private func key(_ identity: String) -> String {
        "herm.workspace.v1." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func defaultsData(_ identity: String) -> Data? { defaults.data(forKey: key(identity) + ".references") }
    func saveData(_ data: Data, identity: String) { defaults.set(data, forKey: key(identity) + ".references") }
    func load(_ identity: String) -> InspectorPresentation? {
        defaults.data(forKey: key(identity)).flatMap {
            (try? JSONDecoder().decode(InspectorPresentation.self, from: $0))?.migratingActivity
        }
    }
    func save(_ value: InspectorPresentation, identity: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key(identity)) }
    }
    /// Opens a tab in a chat's saved layout, which its inspector restores on mount.
    func list(_ section: SessionInspector.Section, identity: String) {
        var layout = load(identity) ?? InspectorPresentation(closed: SessionInspector.Section.allClosed)
        layout.closed = layout.closed.split(separator: "|").filter { $0 != section.rawValue }.joined(separator: "|")
        var onDemand = layout.simulatorSections ?? []
        if section.isOnDemand, !onDemand.contains(section.rawValue) { onDemand.append(section.rawValue) }
        layout.simulatorSections = onDemand
        save(layout, identity: identity)
    }
    func browserIdentity(_ browser: SessionBrowserKey) -> String {
        WorkspaceIdentity.session(profileID: browser.profileID, sessionID: browser.sessionID)
            + ":browser:" + browser.profileDirectory
    }
    static func browserRestored(_ restored: SessionBrowserKey?, current: SessionBrowserKey?) -> Bool {
        current != nil && restored == current
    }
    func loadBrowser(_ browser: SessionBrowserKey) -> InspectorPresentation? {
        if let saved = load(browserIdentity(browser)) { return saved }
        let legacyIdentity = WorkspaceIdentity.session(profileID: browser.profileID, sessionID: browser.sessionID)
        guard let legacy = load(legacyIdentity), legacy.browserOwner == browser else { return nil }
        let migrated = InspectorPresentation(
            browserURL: legacy.browserURL, browserTabs: legacy.browserTabs, selectedBrowser: legacy.selectedBrowser)
        saveBrowser(migrated, for: browser)
        return migrated
    }
    func saveBrowser(_ value: InspectorPresentation, for browser: SessionBrowserKey) {
        save(value, identity: browserIdentity(browser))
    }
    static func restorableBrowserURL(_ text: String) -> String? {
        guard var parts = URLComponents(string: text), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
            parts.host != nil
        else { return nil }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        return parts.url?.absoluteString
    }
}
