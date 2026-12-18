import SwiftUI

@MainActor @Observable final class SidebarReminders {
    struct Key: Hashable, Codable {
        let gateway: String
        let scope: ProfileScopedID
    }
    struct Marker: Codable {
        var unread = false
        var until: Date?
    }
    private static let storage = "sidebar.reminders.v1"
    private(set) var markers: [Key: Marker] = [:]
    private var wake: Task<Void, Never>?
    init() {
        if let data = UserDefaults.standard.data(forKey: Self.storage),
            let saved = try? JSONDecoder().decode([Key: Marker].self, from: data)
        {
            markers = saved
        }
        refresh()
    }
    func unread(in gateway: String) -> Set<ProfileScopedID> {
        Set(markers.compactMap { $0.key.gateway == gateway && $0.value.unread ? $0.key.scope : nil })
    }
    func set(_ key: Key, unread: Bool = false, until: Date? = nil) {
        markers[key] = Marker(unread: unread, until: until)
        refresh()
    }
    private func refresh() {
        wake?.cancel()
        let now = Date()
        markers = markers.filter { $0.value.unread || ($0.value.until ?? .distantPast) > now }
        if let data = try? JSONEncoder().encode(markers) { UserDefaults.standard.set(data, forKey: Self.storage) }
        guard let next = markers.values.compactMap(\.until).min() else { return }
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now)), clock: .continuous) } catch { return }
            self?.refresh()
        }
    }
}

struct SidebarReminderScope {
    let store: SidebarReminders
    let gateway: String
    let profile: String?
    func key(_ session: HermesSession) -> SidebarReminders.Key {
        .init(gateway: gateway, scope: .init(profileID: session.profileID ?? profile, resourceID: session.id))
    }
}
extension EnvironmentValues {
    @Entry var reminderScope: SidebarReminderScope? = nil
}
