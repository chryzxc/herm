import Foundation

struct LocalPromptLink: Identifiable {
    let id: UUID
    static let prefix = "herm://saved-prompt/"
    var value: String { Self.prefix + id.uuidString }

    init(id: UUID) { self.id = id }

    init?(_ value: String) {
        guard value.hasPrefix(Self.prefix), value.count == Self.prefix.count + 36,
            let id = UUID(uuidString: String(value.dropFirst(Self.prefix.count)))
        else { return nil }
        self.id = id
    }
}
