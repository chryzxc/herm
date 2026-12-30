import SwiftUI

/// A machine and its Hermes Agent endpoint form one inspectable path, not a gateway switch.
struct GatewayRoute<Detail: View>: View {
    let id: String
    let machine: String
    let local: Bool
    let gateway: String
    let health: GatewayHealthSummary.Health
    @Binding var selection: GatewayRouteSelection
    @ViewBuilder let detail: () -> Detail
    @FocusState private var focused: Bool

    private var selected: Bool { selection.id == id }
    private var tone: Color {
        switch health {
        case .online: .dockSuccess
        case .connecting, .reconciling: .dockWarning
        case .failed: .dockDestructive
        case .offline: .dockSecondaryText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                selection.toggle(id)
            } label: {
                HStack(spacing: 6) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            host.fixedSize()
                            link.frame(minWidth: 30, maxWidth: .infinity)
                            endpoint.fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            host
                            HStack(spacing: 6) {
                                link.frame(width: 30)
                                endpoint
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    DockIcon(selected ? .caretDown : .caretRight, size: 10, color: .dockSecondaryText)
                }
                .dockListRow(isHighlighted: selected || focused)
            }
            .buttonStyle(.dockHover)
            .focused($focused)
            .accessibilityLabel("\(machine), Hermes Agent gateway \(gateway), \(health.rawValue)")
            .accessibilityValue(selected ? "Expanded" : "Collapsed")
            .accessibilityHint(selected ? "Hide activity" : "Inspect bots, processes and chats")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .id(id)
            if selected {
                detail()
                    .fixedSize(horizontal: false, vertical: true)
                    .dockPadding(10)
                Divider()
            }
        }
    }

    private var host: some View {
        HStack(spacing: 5) {
            DockIcon(local ? .desktop : .globe, size: 15, color: .dockSecondaryText)
            Text(machine).dockFont(.body).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var endpoint: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(gateway).dockFont(.body, weight: focused ? .semibold : .medium)
            Text(health.rawValue).dockFont(.metadata).foregroundStyle(tone)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var link: some View {
        HStack(spacing: 0) {
            Circle().strokeBorder(lineWidth: 1).frame(width: 6, height: 6)
            Canvas { context, size in
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(
                    path, with: .color(tone),
                    style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: health.canOpenSession ? [] : [3, 3]))
            }
            .frame(height: 2)
            Circle().frame(width: 7, height: 7)
        }
        .foregroundStyle(tone)
        .accessibilityHidden(true)
    }
}
