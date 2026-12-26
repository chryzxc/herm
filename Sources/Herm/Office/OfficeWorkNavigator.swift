import SwiftUI

struct OfficeWorkNavigator: View {
    let groups: OfficeDeskWorkGroups
    let focused: String?
    let locate: (String) -> Void
    @Environment(\.dockWorkspaceScale) private var scale

    var body: some View {
        let active = groups.active
        if let first = active.first {
            GeometryReader { geometry in
                // Reserve the opposite corner for the map at every workspace scale.
                if geometry.size.width >= 166 + DockWorkspaceScale.points(202, scale: scale),
                    geometry.size.height >= 140
                {
                    DockFloatingToolbar {
                        if active.count == 1 {
                            Button {
                                locate(first.id)
                            } label: {
                                counter(1, icon: .crosshair)
                            }
                            .buttonStyle(.dockHover)
                            .accessibilityLabel("Locate \(first.displayName)")
                            .help("Locate \(first.displayName)")
                        } else {
                            DockIconButton(icon: .caretLeft, label: "Locate previous active bot", size: 36) {
                                if let bot = groups.adjacent(to: focused, forward: false) { locate(bot.id) }
                            }
                            DockMenu {
                                ForEach(active) { bot in
                                    Button {
                                        locate(bot.id)
                                    } label: {
                                        Text("\(bot.displayName) · \(bot.workHeadline)")
                                    }
                                }
                            } label: {
                                counter(active.count, icon: .caretDown)
                            }
                            .help("Locate a working or blocked bot")
                            DockIconButton(icon: .caretRight, label: "Locate next active bot", size: 36) {
                                if let bot = groups.adjacent(to: focused, forward: true) { locate(bot.id) }
                            }
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    private func counter(_ count: Int, icon: Ph) -> some View {
        HStack(spacing: DockSpacing.tight) {
            DockIcon(.lightning, size: 14)
            Text("\(count) active").dockFont(.metadata, weight: .semibold).monospacedDigit()
            DockIcon(icon, size: count == 1 ? 14 : 11)
        }
        .dockToolInset()
        .dockPadding(.horizontal, DockSpacing.micro)
        .frame(minHeight: DockWorkspaceScale.points(36, scale: scale))
        .contentShape(Rectangle())
    }
}

extension View {
    /// Put breathing room inside the button so hover and click share the same bounds.
    func officeRowInset() -> some View {
        dockPadding(.horizontal, DockSpacing.control)
            .dockPadding(.vertical, DockSpacing.tight)
            .contentShape(Rectangle())
    }
}
