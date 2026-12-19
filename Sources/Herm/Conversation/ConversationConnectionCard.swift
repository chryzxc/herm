import SwiftUI

struct ConversationConnectionCard: View {
    let model: DockModel
    let operation: HermesConnectionOperation
    @State private var sending = false
    @State private var finished = false
    @State private var expired = false
    @State private var opened: Set<String> = []

    private var isOpen: Bool { !expired && !operation.settled && !finished }
    private var heading: (title: String, icon: Ph) {
        if let target = singleTarget {
            let name = target.display ?? target.name
            switch target.kind {
            case "connector": return (isOpen ? "Connect \(name)" : name, .plugsConnected)
            case "mcp": return ("MCP setup", .plug)
            default: return ("Catalog setup", .package)
            }
        }
        if operation.suggested != nil { return ("Connector directory", .plugs) }
        if operation.targets.allSatisfy({ ["plugin", "skill"].contains($0.kind) }) {
            return ("Catalog setup", .package)
        }
        if operation.targets.allSatisfy({ $0.kind == "mcp" }) { return ("MCP setup", .plug) }
        return ("Connect apps", .plugsConnected)
    }

    private var message: String? {
        guard let target = singleTarget else { return nil }
        if target.kind == "connector" { return target.alias }
        let name = target.display ?? target.name
        return isOpen ? "\(target.action.capitalized) \(name)" : name
    }

    private var badge: String? {
        switch operation.settledBy {
        case "deadline": return "Timed out"
        case "interrupt": return "Interrupted"
        default:
            if finished && !operation.settled { return "Finished" }
            if expired { return "Time limit reached" }
            if sending { return "Sending…" }
            if let target = singleTarget {
                return ConversationConnectionTargetRow.status(
                    for: target, isOpen: isOpen, opened: opened.contains(target.id)
                ).text
            }
            return operation.settled ? "Finished" : nil
        }
    }

    private var singleTarget: HermesConnectionOperation.Target? {
        operation.suggested == nil && operation.targets.count == 1 ? operation.targets.first : nil
    }

    var body: some View {
        DockCallout(
            tone: .info, icon: heading.icon, title: heading.title, message: message, badge: badge
        ) {
            VStack(alignment: .leading, spacing: DockSpacing.group) {
                if isOpen, let suggested = operation.suggested {
                    ConversationConnectorDirectory(model: model, operation: operation, suggested: suggested)
                }
                ForEach(operation.targets) { target in
                    if target.id != operation.targets.first?.id {
                        Divider()
                    }
                    ConversationConnectionTargetRow(
                        target: target, isOpen: isOpen, opened: opened.contains(target.id), single: singleTarget != nil,
                        profile: target.targetProfile ?? model.sessionProfileID ?? model.profileScopeID,
                        open: { open(target) }, retry: { retry(target) }, answer: send)
                }
                if isOpen && singleTarget == nil {
                    DockCalloutActions(alignment: .trailing) {
                        Button(operation.suggested == nil ? "End setup" : "Close directory") { send(.finish) }
                            .buttonStyle(.dockSecondary)
                    }
                }
            }
            .disabled(sending || !model.isHermesConnected || model.isGatewayNetworkOffline)
        }
        .dockButtonSize(.compact)
        .task(id: operation.deadline) {
            expired = operation.deadline <= .now
            guard !expired else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, operation.deadline.timeIntervalSinceNow)))
                expired = true
            } catch {}
        }
    }

    private func open(_ target: HermesConnectionOperation.Target) {
        do {
            try model.openConnectionAuthorization(operation, target: target.id)
            opened.insert(target.id)
        } catch {
            DockActionErrorCenter.shared.report("Couldn’t open authorization", error: error)
        }
    }

    private func retry(_ target: HermesConnectionOperation.Target) {
        guard !sending else { return }
        sending = true
        opened.remove(target.id)
        Task {
            defer { sending = false }
            do {
                try await model.retryConnectionAuthorization(operation, target: target)
            } catch {
                DockActionErrorCenter.shared.report("Couldn’t refresh authorization", error: error)
            }
        }
    }

    private func send(_ answer: HermesConnectionOperation.Answer) {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                finished = try await model.respondToConnectionOperation(operation, answer: answer)
            } catch {
                DockActionErrorCenter.shared.report("Couldn’t answer connection request", error: error)
            }
        }
    }
}

private struct ConversationConnectionTargetRow: View {
    let target: HermesConnectionOperation.Target
    let isOpen: Bool
    let opened: Bool
    let single: Bool
    let profile: String?
    let open: () -> Void
    let retry: () -> Void
    let answer: (HermesConnectionOperation.Answer) -> Void
    @State private var inputs: [String: String] = [:]
    @State private var confirmsSetup = false

    private var name: String { target.display ?? target.name }
    private var fields: [HermesConnectionOperation.Target.Field] { target.requiredEnv ?? [] }
    private var actionTitle: String { "\(target.action.capitalized) \(name)" }

    static func status(
        for target: HermesConnectionOperation.Target, isOpen: Bool, opened: Bool
    ) -> (text: String, tone: DockStatusTone) {
        switch target.state {
        case "connected": return (target.kind == "connector" ? "Connected" : "Completed", .complete)
        case "skipped": return ("Skipped", .inactive)
        case "failed": return ("Failed", .attention)
        case "expired": return ("Expired", .attention)
        case "not_connected": return ("Not connected", .inactive)
        case "pending", "initiated":
            if !isOpen { return ("No result received", .inactive) }
            if target.authorizationURL != nil {
                return opened ? ("Waiting for browser", .working) : ("Needs sign-in", .attention)
            }
            if target.state == "pending" && target.kind != "connector" { return ("Needs review", .review) }
            return ("Preparing setup", .working)
        default: return ("Status unavailable", .inactive)
        }
    }

    private var targetHeading: some View {
        let status = Self.status(for: target, isOpen: isOpen, opened: opened)
        return VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Text(name)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            HStack(spacing: DockSpacing.micro) {
                DockStatusDot(tone: status.tone, size: 5)
                Text(status.text)
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockSecondaryText)
            if let alias = target.alias, alias != name {
                Text(alias)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
        }
    }

    private var endSetupMenu: some View {
        DockMenu(outlined: true) {
            Button("End setup", icon: .stop) { answer(.finish) }
        } label: {
            DockIcon(.dotsThree, size: 16)
        }
        .accessibilityLabel("Options for \(name)")
    }

    @ViewBuilder
    private var primaryAction: some View {
        if target.authorizationURL != nil && ["pending", "initiated"].contains(target.state) {
            Button(action: open) {
                Label(opened ? "Reopen browser" : "Authorize in browser", icon: .arrowUpRight)
            }
            .buttonStyle(.dockPrimary)
        } else if target.canRetryAuthorization {
            Button("Refresh authorization", action: retry)
                .buttonStyle(.dockPrimary)
        } else if target.canApprove {
            Button("Review change") { confirmsSetup = true }
                .buttonStyle(.dockPrimary)
                .disabled(fields.contains { $0.required && inputs[$0.name, default: ""].isEmpty })
        }
    }

    private var technicalDetail: String {
        let details = [
            target.launch?.previousTarget.map { "Previous target · \(displayAddress($0))" },
            target.launch?.cwd.map { "Working directory · \($0)" },
            target.sha.map { "Revision · \($0)" },
            target.scan?.summary,
        ]
        return details.compactMap { $0 }.filter { !$0.isEmpty }.map(DockModel.safeUserDiagnostic).joined(
            separator: "\n")
    }

    private func displayAddress(_ raw: String) -> String {
        // Show the destination without disclosing URL credentials, path, or query values.
        if let address = URLComponents(string: raw), ["http", "https"].contains(address.scheme?.lowercased() ?? ""),
            let host = address.host, !host.isEmpty
        {
            return host
        }
        return DockModel.safeUserDiagnostic(raw)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            if !single { targetHeading }
            if let detail = target.detail ?? target.description, !detail.isEmpty {
                DockExpandableText(DockModel.safeUserDiagnostic(detail), lineLimit: 2)
            }
            if let launch = target.launch {
                let isCommand = launch.kind == "stdio"
                let label = isCommand ? "Command" : "Server"
                let destination =
                    isCommand ? DockModel.safeUserDiagnostic(launch.target) : displayAddress(launch.target)
                DockExpandableText("\(label) · \(destination)", lineLimit: 2, monospaced: isCommand)
            }
            if let repo = target.repo {
                let label = target.tier.map { "\($0.capitalized) catalog" } ?? "Source"
                DockExpandableText("\(label) · \(displayAddress(repo))", lineLimit: 2)
            } else if let tier = target.tier {
                Text("\(tier.capitalized) catalog")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            if !technicalDetail.isEmpty {
                DockCalloutDisclosure(title: "Technical details", text: technicalDetail)
            }
            if isOpen && (target.canSkip || single) {
                if target.canApprove {
                    ForEach(fields) { field in
                        VStack(alignment: .leading, spacing: DockSpacing.tight) {
                            Text(field.required ? "\(field.name) · Required" : field.name)
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockSecondaryText)
                                .accessibilityHidden(true)
                            SecureField(
                                "Enter value",
                                text: Binding(
                                    get: { inputs[field.name, default: ""] },
                                    set: { inputs[field.name] = $0 }
                                )
                            )
                            .textFieldStyle(.dockGlass)
                            .accessibilityLabel(field.required ? "\(field.name), required" : field.name)
                        }
                    }
                }
                DockCalloutActions(alignment: .trailing) {
                    DockChipFlow(spacing: DockSpacing.control, hugsContent: true) {
                        if single { endSetupMenu }
                        if target.canSkip {
                            Button("Skip") {
                                inputs.removeAll()
                                answer(.skip(target.id))
                            }
                            .buttonStyle(.dockSecondary)
                            .accessibilityLabel("Skip \(name)")
                            primaryAction
                        }
                    }
                }
            }
        }
        .confirmationDialog(actionTitle, isPresented: $confirmsSetup, titleVisibility: .visible) {
            Button(actionTitle) {
                let submitted = inputs.filter { !$0.value.isEmpty }
                inputs.removeAll()
                answer(.approve(target.id, env: submitted))
            }
        } message: {
            Text("Apply this change to the \(profile ?? "default") Hermes Agent profile.")
        }
        .onChange(of: target) { old, new in
            confirmsSetup = false
            if old.state != new.state || old.requiredEnv != new.requiredEnv { inputs.removeAll() }
        }
        .onChange(of: isOpen) { _, open in
            if !open { inputs.removeAll() }
        }
    }
}
