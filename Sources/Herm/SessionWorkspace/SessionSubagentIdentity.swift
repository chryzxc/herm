import SwiftUI

struct SessionSubagentIdentity: View {
    let worker: HermesSubagent
    let showsActivity: Bool
    /// Off when the connection is gone and the last status may be old.
    let status: SessionSubagentJournalProjection.Group
    var bot: BotSummary?
    var avatar: Data?

    // A model family can supply artwork without implying a particular runtime connection.
    static func mark(for model: String) -> ProviderMark? {
        let id = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if id.hasPrefix("gpt-") { return .openAI }
        let mark = ProviderMark(hermesProvider: id)
        if case .monogram = mark { return nil }
        return mark
    }

    private var heading: String? {
        if let name = worker.name, !name.isEmpty { return name }
        if let bot { return bot.name }
        if let role = worker.role, !role.isEmpty { return role }
        return showsActivity ? SessionTraceProjection.taskTitle(worker.goal) : status.title
    }

    var body: some View {
        HStack(spacing: 10) {
            SubagentAvatar(
                worker: worker, bot: bot, imageData: avatar, state: status == .running ? .running : .unknown, size: 36,
                showsStatus: false)
            VStack(alignment: .leading, spacing: 4) {
                if let heading {
                    Text(verbatim: heading).dockFont(.body, weight: .semibold)
                        .lineLimit(2).textSelection(.enabled).help(heading)
                }
                DockChipFlow(spacing: 10) {
                    if let profile = worker.profileID, !profile.isEmpty {
                        field("Profile", value: profile, icon: .userCircle)
                    }
                    if let model = worker.model, !model.isEmpty {
                        field("Model", value: model, icon: .cpu, mark: Self.mark(for: model))
                    }
                    if let route = worker.modelRoute, !route.isEmpty {
                        field("Model route", value: route, icon: .gitBranch)
                    }
                    if let role = worker.role, !role.isEmpty, role != heading {
                        field("Role", value: role, icon: .identificationBadge)
                    }
                }
            }
        }
    }

    private func field(_ label: String, value: String, icon: Ph, mark: ProviderMark? = nil) -> some View {
        HStack(spacing: 4) {
            if let mark {
                ProviderMarkBadge(mark: mark, size: 15, tile: false)
            } else {
                DockIcon(icon, size: 14, color: .dockSecondaryText)
            }
            Text(verbatim: value).dockFont(.metadata).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(Color.dockSecondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .help("\(label) · \(value)")
    }
}
