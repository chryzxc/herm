import SwiftUI

struct AgentConnectionMap: View {
    let bot: BotSummary
    let visible: [BotSummary]
    @ObservedObject var groups: GroupChatStore
    let inspect: (String) -> Void

    var body: some View {
        let links = AgentRelationship.branches(for: bot, visible: visible, rooms: groups.rooms)
        VStack(alignment: .leading, spacing: 0) {
            Text("Shared with \(bot.name)").dockFont(.rowTitle)
            if links.isEmpty {
                Text("No links to other visible agents in this roster. Check Groups for updated membership.")
                    .foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(.top, 6)
            }
            ForEach(links) { link in
                let folder = if case .folder = link.id { true } else { false }
                HStack(spacing: 6) {
                    DockIcon(folder ? .folder : .usersThree, size: 14, color: .dockSecondaryText)
                    Text(folder ? "Folder" : "Saved group").foregroundStyle(Color.dockSecondaryText)
                    Text(link.name).fontWeight(.medium)
                }
                .accessibilityElement(children: .combine)
                .dockPadding(.vertical, 8)
                .branch(last: link.id == links.last?.id)
                ForEach(link.peers) { peer in
                    Button {
                        inspect(peer.id)
                    } label: {
                        HStack(spacing: 8) {
                            BotAvatarView(bot: peer, imageData: nil, size: 26, animated: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.name).dockFont(.rowTitle)
                                if let role = peer.title, !role.isEmpty {
                                    Text(role).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            DockIcon(.caretRight, size: 12, color: .dockSecondaryText)
                        }
                        .frame(minHeight: 36)
                        .dockPadding(.horizontal, DockSpacing.control)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .help("Inspect \(peer.name)’s profile")
                    .accessibilityLabel(
                        "Inspect \(peer.name), \(peer.id), shared \(folder ? "folder" : "group") \(link.name) with \(bot.name)"
                    )
                    .branch(last: peer.id == link.peers.last?.id)
                    .branch(last: link.id == links.last?.id, trunk: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    fileprivate func branch(last: Bool, trunk: Bool = false) -> some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: 18)
                .overlay {
                    AgentBranch(last: last, trunk: trunk).stroke(Color.dockBorderStrong, lineWidth: 1)
                }
                .accessibilityHidden(true)
            self
        }
    }
}

private struct AgentBranch: Shape {
    let last: Bool
    let trunk: Bool

    func path(in rect: CGRect) -> Path {
        Path { path in
            guard !trunk || !last else { return }
            path.move(to: CGPoint(x: 7, y: 0))
            path.addLine(to: CGPoint(x: 7, y: last ? rect.midY : rect.maxY))
            if !trunk {
                path.move(to: CGPoint(x: 7, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}
