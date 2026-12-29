import SwiftUI

/// Use the visible order, not the saved inventory: hidden sections are not destinations.
struct SidebarMoveCommands<ID: Equatable>: ViewModifier {
    let id: ID
    let order: [ID]
    let move: (ID, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func neighbor(of id: ID, in order: [ID], down: Bool) -> ID? {
        guard let index = order.firstIndex(of: id) else { return nil }
        let target = index + (down ? 1 : -1)
        return order.indices.contains(target) ? order[target] : nil
    }

    func body(content: Content) -> some View {
        content
            .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                guard key.modifiers.intersection([.control, .option, .shift, .command]) == [.option, .command],
                    let target = Self.neighbor(of: id, in: order, down: key.key == .downArrow)
                else { return .ignored }
                perform(target, down: key.key == .downArrow)
                return .handled
            }
            .accessibilityActions {
                if let above = Self.neighbor(of: id, in: order, down: false) {
                    Button("Move up") { perform(above, down: false) }
                }
                if let below = Self.neighbor(of: id, in: order, down: true) {
                    Button("Move down") { perform(below, down: true) }
                }
            }
    }

    private func perform(_ target: ID, down: Bool) {
        withAnimation(DockMotion.isEnabled(reduceMotion: reduceMotion) ? BotFolderMotion.spring : nil) {
            move(target, down)
        }
    }
}
