import SwiftUI

struct ConversationConnectorDirectory: View {
    let model: DockModel
    let operation: HermesConnectionOperation
    let suggested: [String]
    @State private var connectors: [WorkflowConnector] = []
    @State private var selected: String?
    @State private var account: WorkflowConnectorOperation?
    @State private var loading = true
    @State private var opening = false
    @State private var failure: String?

    private var connector: WorkflowConnector? { connectors.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            if loading {
                DockLoadingIndicator("Loading connectors…")
            } else if connectors.isEmpty, failure == nil {
                Text("No connectors are available.")
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
            } else if !connectors.isEmpty {
                DockOptionPicker(
                    label: "App", placeholder: "Choose an app", selection: $selected,
                    options: [(nil, "Choose an app")] + connectors.map { (Optional($0.id), $0.name) },
                    maxTitleWidth: 150
                )
                .disabled(account?.settled == false || opening)
                if let connector {
                    if !connector.detail.isEmpty {
                        DockExpandableText(DockModel.safeUserDiagnostic(connector.detail), lineLimit: 2)
                    }
                    controls(connector)
                }
            }
            if let failure {
                DockExpandableText(failure)
                DockIconButton(
                    icon: .arrowsClockwise, label: "Refresh apps", isBusy: loading, hasBackground: false, size: 24
                ) {
                    Task { await load() }
                }
            }
        }
        .task { await load() }
        .task(id: account?.id) {
            guard let id = account?.id else { return }
            while account?.id == id, account?.settled == false, operation.deadline > .now {
                do {
                    try await Task.sleep(for: .seconds(2))
                    let snapshot = try await model.checkDirectoryConnection(operation, id: id)
                    guard !Task.isCancelled, snapshot.id == id else { return }
                    account = snapshot
                    if snapshot.settled {
                        if snapshot.connected {
                            await load()
                        } else {
                            failure = "The app didn’t connect. Select the app to try again."
                        }
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = DockModel.safeUserDiagnostic(error.localizedDescription)
                    account = nil
                }
            }
        }
        .onChange(of: selected) { _, _ in
            account = nil
        }
    }

    @ViewBuilder
    private func controls(_ connector: WorkflowConnector) -> some View {
        if connector.connected {
            DockStatusPill(tone: .complete, text: "Connected")
        } else if !connector.allowed {
            DockStatusPill(tone: .attention, text: "Blocked by connector policy")
        } else if let account, !account.settled {
            if let url = account.url {
                DockStatusPill(tone: .working, text: "Waiting for browser")
                Button {
                    do {
                        try model.openDirectoryAuthorization(operation, url: url)
                    } catch {
                        failure = DockModel.safeUserDiagnostic(error.localizedDescription)
                    }
                } label: {
                    Label("Reopen browser", icon: .arrowUpRight)
                }
                .buttonStyle(.dockSecondary)
            } else {
                DockLoadingIndicator("Preparing authorization…")
            }
        } else {
            Button {
                opening = true
                failure = nil
                Task {
                    defer { opening = false }
                    do {
                        account = try await model.startDirectoryConnection(operation, connector: connector)
                        if account?.settled == true { await load() }
                    } catch {
                        failure = DockModel.safeUserDiagnostic(error.localizedDescription)
                    }
                }
            } label: {
                DockActionLabel(
                    title: "Connect \(connector.name)", pendingTitle: "Opening…",
                    isPending: opening, tint: .dockPrimaryText)
            }
            .buttonStyle(.dockPrimary)
            .disabled(opening)
        }
    }

    private func load() async {
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let rows = try await model.readConnectionDirectory(operation)
            guard !Task.isCancelled else { return }
            connectors = rows.sorted { lhs, rhs in
                let first = suggested.firstIndex(of: lhs.id) ?? Int.max
                let second = suggested.firstIndex(of: rhs.id) ?? Int.max
                return first == second
                    ? lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending : first < second
            }
        } catch {
            if !Task.isCancelled { failure = DockModel.safeUserDiagnostic(error.localizedDescription) }
        }
    }
}
