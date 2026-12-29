import Foundation

enum SidebarDecisionOrder {
    static func next<ID: Equatable>(in ordered: [ID], after current: ID?) -> ID? {
        guard let current, let index = ordered.firstIndex(of: current) else { return ordered.first }
        guard ordered.count > 1 else { return nil }
        return ordered[(index + 1) % ordered.count]
    }
}
