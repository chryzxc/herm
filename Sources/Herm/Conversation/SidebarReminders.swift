import SwiftUI

@MainActor @Observable final class SidebarReminders {
    struct Key: Hashable, Codable {
        let gateway: String
        let scope: ProfileScopedID
    }
    struct Marker: Codable {
        var unread = false
        var until: Date?
        var scheduledAt: Date?
        var revision: UUID?
    }
    struct Change {
        let key: Key
        let revision: UUID
        let previous: Marker?
    }
    private let defaults: UserDefaults
    private static let storage = "sidebar.reminders.v1"
    private(set) var markers: [Key: Marker] = [:]
    private var wake: Task<Void, Never>?
    static let shared = SidebarReminders()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.storage),
            let saved = try? JSONDecoder().decode([Key: Marker].self, from: data)
        {
            markers = saved
        }
        refresh()
    }
    func unread(in gateway: String) -> Set<ProfileScopedID> {
        Set(markers.compactMap { $0.key.gateway == gateway && $0.value.unread ? $0.key.scope : nil })
    }
    @discardableResult func snooze(_ key: Key, until: Date?) -> Change? {
        let now = Date()
        if let until, until <= now { return nil }
        let change = Change(key: key, revision: UUID(), previous: markers[key])
        markers[key, default: Marker()].until = until
        markers[key]?.scheduledAt = now
        markers[key]?.revision = change.revision
        refresh()
        return change
    }

    func undo(_ change: Change) {
        guard markers[change.key]?.revision == change.revision else { return }
        markers[change.key]?.until = change.previous?.until
        markers[change.key]?.scheduledAt = change.previous?.scheduledAt
        markers[change.key]?.revision = UUID()
        refresh()
    }

    func wakeForDecision(_ key: Key, at date: Date, replayed: Bool) {
        guard !replayed, let marker = markers[key], marker.until != nil,
            date > (marker.scheduledAt ?? .distantPast)
        else { return }
        snooze(key, until: nil)
    }
    func setUnread(_ unread: Bool, for keys: [Key]) {
        for key in keys where (markers[key]?.unread ?? false) != unread {
            markers[key, default: Marker()].unread = unread
        }
        refresh()
    }
    private func refresh() {
        wake?.cancel()
        let now = Date()
        markers = markers.compactMapValues { marker in
            if let until = marker.until, until > now { return marker }
            return marker.unread ? Marker(unread: true) : nil
        }
        if let data = try? JSONEncoder().encode(markers) { defaults.set(data, forKey: Self.storage) }
        guard let next = markers.values.compactMap(\.until).min() else { return }
        wake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now)), clock: .continuous) } catch { return }
            self?.refresh()
        }
    }
}

struct SidebarReminderScope: Equatable {
    let store: SidebarReminders
    let gateway: String
    let profile: String?
    let showUndo: @MainActor (SidebarReminders.Change, Date) -> Void

    /// `showUndo` always reaches the same sidebar. Comparing the rest lets unchanged rows skip an update.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.store === rhs.store && lhs.gateway == rhs.gateway && lhs.profile == rhs.profile
    }

    @MainActor func schedule(_ key: SidebarReminders.Key, until: Date?) {
        guard let until, let change = store.snooze(key, until: until) else { return }
        showUndo(change, until)
    }
    func key(_ session: HermesSession) -> SidebarReminders.Key {
        .init(gateway: gateway, scope: .init(profileID: session.profileID ?? profile, resourceID: session.id))
    }
}
extension EnvironmentValues {
    @Entry var reminderScope: SidebarReminderScope? = nil
}
