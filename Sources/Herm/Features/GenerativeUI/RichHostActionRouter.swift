import Combine
import SwiftUI

@MainActor
final class RichHostActionRouter: ObservableObject {
    struct ResolvedRecord {
        struct Step: Identifiable {
            let id: Int
            let title: String
            let status: DockStatusIconState
        }
        let title: String
        let detail: String
        var status: DockStatusIconState? = nil
        var statusLabel: String? = nil
        var facts: [String] = []
        var kanbanTenant: String? = nil
        var steps: [Step] = []
        /// Drawn only when the record reports a real total.
        var meter: [DockSegmentMeter.Segment] = []
        var hiddenSteps = 0
        /// Nil when Herm has no page that shows this record.
        let open: (@MainActor () -> Void)?
    }
    struct TerminalAction {
        let directory: String
        let run: @MainActor (String) throws -> Void
    }
    let terminal: TerminalAction?
    let scope: ProfileScopedID?
    var openSource: @MainActor (RichArtifactReference) async throws -> Void
    struct Feature {
        let kind: RichRecordTarget.Kind
        let ids: @MainActor () -> [String]
        let resolve: @MainActor (String) -> ResolvedRecord?
    }
    let features: [Feature]
    /// Fires when runtime-owned records change without a new router being built.
    let changes: AnyPublisher<Void, Never>
    init(
        scope: ProfileScopedID? = nil,
        openSource: @escaping @MainActor (RichArtifactReference) async throws -> Void = { _ in
            throw QuickDraftError.message("Open the source session to inspect this reply.")
        }, terminal: TerminalAction? = nil, features: [Feature],
        changes: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher()
    ) {
        self.changes = changes
        self.terminal = terminal
        self.scope = scope
        self.openSource = openSource
        self.features = features
    }
    func canRunCommand(context: RichReplyContext?) -> Bool {
        guard UserDefaults.standard.object(forKey: GenerativeUIIntegration.preferenceKey) as? Bool != false,
            let terminal, !terminal.directory.isEmpty, let scope, let context, context.isCurrent,
            context.model?.isRestoringSession == false, context.model?.sessionActionsReady == true
        else { return false }
        return scope.resourceID == context.destination.sessionID && scope.profileID == context.destination.profileID
    }

    func run(_ command: RichCommand, context: RichReplyContext?) throws {
        guard command.validate(), canRunCommand(context: context), let terminal else {
            throw QuickDraftError.message("This command is unavailable. Open the original reply in its session.")
        }
        try terminal.run(command.command)
    }

    func resolve(_ target: RichRecordTarget) -> ResolvedRecord? {
        features.first { $0.kind == target.kind }?.resolve(target.id)
    }
    func contextProvider() -> (QuickDestination) -> RichGenerationContext {
        let scope = scope
        let terminalDirectory = terminal?.directory
        // Capture only data readers, never navigation handlers that retain their view.
        let readers = features.map { ($0.kind, $0.ids) }
        return { destination in
            guard let scope, scope.resourceID == destination.sessionID, scope.profileID == destination.profileID else {
                return RichGenerationContext(profileID: destination.profileID, sessionID: destination.sessionID)
            }
            let records = readers.flatMap { kind, ids in
                // Readers list the most recent records first.
                ids().prefix(20).map { RichRecordTarget(kind: kind, id: $0) }
            }
            return RichGenerationContext(
                profileID: scope.profileID, sessionID: scope.resourceID,
                availableRecords: Set(records.map(\.kind)), recordReferences: records,
                terminalDirectory: terminalDirectory)
        }
    }
    func generationContext() -> RichGenerationContext {
        contextProvider()(QuickDestination(profileID: scope?.profileID, sessionID: scope?.resourceID, title: "Session"))
    }
}
private struct RichHostActionRouterKey: EnvironmentKey {
    static let defaultValue: RichHostActionRouter? = nil
}
extension EnvironmentValues {
    var richHostActionRouter: RichHostActionRouter? {
        get { self[RichHostActionRouterKey.self] }
        set { self[RichHostActionRouterKey.self] = newValue }
    }
}
struct RichConnectedRecordView: View {
    let target: RichRecordTarget
    @Environment(\.richHostActionRouter) private var router
    @Environment(\.richArtifactReference) private var reference
    @State private var revision = 0
    var body: some View {
        content(revision: revision)
            .onReceive(router?.changes ?? Empty().eraseToAnyPublisher()) { revision &+= 1 }
    }

    @ViewBuilder private func content(revision _: Int) -> some View {
        if let router,
            reference.map({ router.scope == ProfileScopedID(profileID: $0.profileID, resourceID: $0.sessionID) })
                ?? true,
            let record = router.resolve(target)
        {
            VStack(alignment: .leading, spacing: DockSpacing.group) {
                // Status glyphs have no shared text baseline: the running one is a native view.
                HStack(alignment: .top, spacing: DockSpacing.tight) {
                    if let status = record.status {
                        DockStatusIcon(state: status).dockPadding(.top, 2).accessibilityHidden(true)
                    }
                    Text(record.title).dockFont(.rowTitle, weight: .semibold).lineLimit(3)
                    Spacer(minLength: DockSpacing.tight)
                    if let label = record.statusLabel {
                        Text(label).dockFont(.metadata, weight: .medium).foregroundStyle(Color.dockSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // A plan's current step already leads its list.
                if record.detail != record.steps.first?.title {
                    Text(record.detail).foregroundStyle(Color.dockSecondaryText).lineLimit(4)
                }
                if !record.meter.isEmpty { DockSegmentMeter(segments: record.meter) }
                ForEach(record.steps) { step in
                    HStack(alignment: .top, spacing: DockSpacing.tight) {
                        DockStatusIcon(state: step.status).dockPadding(.top, 2)
                        Text(step.title)
                    }
                    .accessibilityElement(children: .combine)
                }
                if record.hiddenSteps > 0 {
                    Text("\(record.hiddenSteps) more").foregroundStyle(Color.dockSecondaryText)
                }
                if !record.facts.isEmpty || record.kanbanTenant != nil {
                    DockChipFlow {
                        KanbanTenantPill(tenant: record.kanbanTenant)
                        ForEach(Array(record.facts.enumerated()), id: \.offset) {
                            DockMetadataPill(text: $0.element, compact: true)
                        }
                    }
                }
                if let open = record.open { Button("Open in Herm", action: open).buttonStyle(.dockSecondary) }
            }
        } else {
            Text("This \(target.kind.rawValue) record is unavailable in the current workspace.")
                .foregroundStyle(Color.dockSecondaryText)
        }
    }
}
