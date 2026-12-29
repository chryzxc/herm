import SwiftUI

struct EdgeQuietMenu: View {
    @ObservedObject var coordinator: HermInterruptionCoordinator
    let open: (HermNotice) -> Void
    let showDigest: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            DockMenu(anchor: .point(.bottomTrailing)) {
                if let notice = coordinator.latestUpdate {
                    let gateway =
                        notice.gatewayID.map { GatewayWorkspaces.shared.workspace($0)?.settings.name ?? $0 }
                        ?? "Primary gateway"
                    DockMenuSection("\(notice.kind.title) · \(notice.createdAt.formatted())") {
                        Button("Open source · \(notice.source.rawValue) · \(gateway)") { open(notice) }
                            .disabled(notice.unavailable && !notice.canCheckCompletedSession)
                        Button("Later · Save to digest") { coordinator.deferUpdate(notice) }
                    }
                    Divider()
                }
                if coordinator.quiet {
                    Button {
                        coordinator.end()
                    } label: {
                        Label("End quiet period", icon: .bellRinging)
                    }
                } else {
                    Button {
                        coordinator.start(minutes: 30)
                    } label: {
                        Label("Quiet for 30 minutes", icon: .timer)
                    }
                    Button {
                        coordinator.start()
                    } label: {
                        Label("Quiet for 60 minutes", icon: .clockCountdown)
                    }
                    Button {
                        coordinator.start(minutes: nil)
                    } label: {
                        Label("Quiet until I end it", icon: .infinity)
                    }
                }
                Button(
                    coordinator.digestCompletions
                        ? "Announce completions individually" : "Collect completions in digest"
                ) {
                    coordinator.toggleCompletionDigest()
                }
                if !coordinator.entries.isEmpty || coordinator.overflow > 0 {
                    Divider()
                    Button(action: showDigest) {
                        Label("Review digest (\(coordinator.entries.count))", icon: .tray)
                    }
                }
            } label: {
                DockIcon(coordinator.quiet ? .bellSimpleSlash : .bellSimple, size: 13)
                    .foregroundStyle(coordinator.quiet ? Color.dockPrimaryText : Color.dockSecondaryText)
            }
            .fixedSize()
            .help(Self.title(quiet: coordinator.quiet, expiry: coordinator.expiry, now: context.date))
            .accessibilityLabel(
                coordinator.quiet
                    ? "Quiet period active. Manage interruptions" : "Recent update, digest and quiet periods")
        }
    }

    /// "Quiet", "Quiet · 42m", or "Quiet · On" for an open-ended period.
    static func title(quiet: Bool, expiry: Date?, now: Date) -> String {
        guard quiet else { return "Quiet" }
        guard let expiry else { return "Quiet · On" }
        let minutes = max(1, Int((expiry.timeIntervalSince(now) / 60).rounded(.up)))
        guard minutes >= 60 else { return "Quiet · \(minutes)m" }
        return minutes % 60 == 0 ? "Quiet · \(minutes / 60)h" : "Quiet · \(minutes / 60)h \(minutes % 60)m"
    }
}

struct EdgeDigestStack: Identifiable {
    struct ID: Hashable {
        let gateway: String?
        let profile: String?
        let board: String?
        let source: String
        let resource: String
    }
    let id: ID
    let latest: HermNotice
    var entries: [HermNotice]

    static func grouped(_ entries: [HermNotice]) -> [Self] {
        var stacks: [Self] = []
        var indices: [ID: Int] = [:]
        for entry in entries.reversed() {
            let key = ID(
                gateway: entry.gatewayID, profile: entry.profileID, board: entry.boardSlug,
                source: entry.source.rawValue, resource: entry.sourceID)
            if let index = indices[key] {
                stacks[index].entries.append(entry)
            } else {
                indices[key] = stacks.count
                stacks.append(Self(id: key, latest: entry, entries: [entry]))
            }
        }
        return stacks
    }
}

struct EdgeDigestView: View {
    @ObservedObject var coordinator: HermInterruptionCoordinator
    let back: () -> Void
    let open: (HermNotice) -> Void
    let openActivity: () -> Void
    var sessions: (String?) -> [HermesSession] = { _ in [] }
    @State private var confirmsClear = false
    @State private var expanded = Set<EdgeDigestStack.ID>()
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                DockIconButton(icon: .caretLeft, label: "Back", action: back)
                Text("Activity digest").dockFont(.body, weight: .semibold)
                Text("(\(coordinator.entries.count))").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                Spacer()
            }.dockPadding(.horizontal, 10).frame(height: 40)
            Divider().overlay(Color.dockBorderLight)
            EdgePreviewScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if coordinator.entries.isEmpty && coordinator.overflow == 0 {
                        DockEmptyState(
                            title: "No activity waiting", detail: "Completions and quota changes will appear here.",
                            icon: .tray)
                    }
                    ForEach(EdgeDigestStack.grouped(coordinator.entries)) { stack in
                        if stack.latest.id != coordinator.entries.last?.id {
                            Divider().overlay(Color.dockBorderLight).dockPadding(.leading, 28)
                        }
                        if stack.entries.count == 1 {
                            row(stack.latest)
                        } else {
                            let item = EdgeDigestItem(stack.latest, sessions: sessions)
                            DisclosureGroup(
                                isExpanded: Binding(
                                    get: { expanded.contains(stack.id) },
                                    set: { if $0 { expanded.insert(stack.id) } else { expanded.remove(stack.id) } }
                                )
                            ) {
                                ForEach(stack.entries) { entry in row(entry) }
                            } label: {
                                EdgeDigestStackLabel(
                                    title: item.title, profile: item.detail, count: stack.entries.count
                                )
                                .dockFont(.metadata).dockPadding(.vertical, 8)
                                .help(item.summary)
                            }
                        }
                    }
                    if coordinator.overflow > 0 {
                        Text("\(coordinator.overflow) earlier updates. Open activity to review their sources.")
                            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    }
                }.dockPadding(.horizontal, 10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Color.dockBorderLight)
            HStack {
                Button("Clear…") { confirmsClear = true }.buttonStyle(.dockSecondary)
                    .disabled(coordinator.entries.isEmpty && coordinator.overflow == 0)
                Button("Later", action: back).buttonStyle(.dockSecondary)
                Spacer()
                Button("Open Herm", action: openActivity).buttonStyle(.dockPrimary)
            }.dockFont(.body, weight: .medium).dockPadding(10)
        }
        .foregroundStyle(Color.dockPrimaryText)
        .confirmationDialog("Clear this digest?", isPresented: $confirmsClear) {
            Button("Clear digest", role: .destructive) { coordinator.clearDigest() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This removes Herm's saved activity references. The sessions, reports and outputs remain in Hermes."
            )
        }
    }

    private func row(_ entry: HermNotice) -> some View {
        let item = EdgeDigestItem(entry, sessions: sessions)
        let gateway =
            entry.gatewayID.map { GatewayWorkspaces.shared.workspace($0)?.settings.name ?? $0 }
            ?? "Primary gateway"
        return Button {
            open(entry)
        } label: {
            HStack(spacing: 8) {
                if !item.enabled {
                    DockStatusIcon(state: .blocked)
                } else if entry.kind == .completion {
                    DockStatusIcon(state: .complete)
                } else {
                    DockIcon(entry.kind == .quota ? .gauge : .info, size: 14, color: .dockSecondaryText)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).dockFont(.body, weight: .semibold)
                    Text(item.detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    Text("\(gateway) · \(entry.source.rawValue) · \(entry.kind.title)").dockFont(.metadata)
                    Text(entry.createdAt.formatted()).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if item.enabled {
                    Text("Open source").dockFont(.metadata).underline()
                    DockIcon(.caretRight, size: 12, color: .dockSecondaryText)
                }
            }
            .dockPadding(.horizontal, 6).dockPadding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .disabled(!item.enabled)
        .help(item.summary)
        .accessibilityLabel("\(gateway). \(item.summary)")
    }
}

struct EdgeDigestItem {
    let title: String
    let detail: String
    let enabled: Bool
    let summary: String

    init(_ entry: HermNotice, sessions: (String?) -> [HermesSession]) {
        enabled = !entry.unavailable || entry.canCheckCompletedSession
        let profile = entry.profileID ?? "Launch profile"
        let source =
            entry.source == .repository ? URL(fileURLWithPath: entry.sourceID).lastPathComponent : entry.sourceID
        let name: String?
        if entry.source == .session {
            name = sessions(entry.gatewayID).first {
                $0.id == entry.sourceID && $0.profileID == entry.profileID
            }.flatMap { EdgeNotchTask.sessionTitle($0.title, sessionID: entry.sourceID) }
        } else {
            name = nil
        }
        let chat = source.count > 8 ? "Chat …\(source.suffix(8))" : "Chat \(source)"
        title = entry.source == .session ? (name ?? chat) : entry.kind.title
        if !enabled {
            detail = "Source unavailable. Reconnect or open Herm."
        } else if entry.unavailable {
            detail = "\(profile) · Check saved reply"
        } else if entry.source == .session {
            detail = "\(profile) · \(entry.kind.title)"
        } else {
            detail = "\(profile) · \(source)"
        }
        summary = [
            name, entry.kind.title, profile, source, entry.createdAt.formatted(), entry.unavailable ? detail : nil,
        ]
        .compactMap { $0 }.joined(separator: ". ")
    }
}
