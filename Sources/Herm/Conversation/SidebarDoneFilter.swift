import Foundation

/// A projection of the normal recents inventory, never an archive mutation.
enum SidebarDoneFilter {
    static func includes(
        messages: Int, updated: Date?, seen: Date?, idle: Bool, unread: Bool, snoozed: Bool
    ) -> Bool {
        guard messages > 0, idle, !unread, !snoozed, let updated, let seen else { return false }
        return updated <= seen
    }
}
