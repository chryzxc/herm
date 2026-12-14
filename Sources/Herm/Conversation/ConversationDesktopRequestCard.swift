import SwiftUI

struct ConversationDesktopRequestCard: View {
    let model: DockModel
    let request: HermesDesktopCardRequest
    @State private var name = ""
    @State private var sending = false

    private var title: String {
        switch request.kind {
        case .name: "What should Herm call you?"
        case .build: "Choose a first task"
        case .tour: "Guided tour"
        case .unavailable(let title, _): title
        }
    }

    private var icon: Ph {
        if case .name = request.kind { return .userCircle }
        return .listChecks
    }

    private var showsSkip: Bool {
        if case .tour(let options) = request.kind { return options.isEmpty }
        return true
    }

    var body: some View {
        DockCallout(
            tone: .info, icon: icon, title: title,
            message: request.question.flatMap { $0 == title ? nil : DockModel.safeUserDiagnostic($0) },
            badge: sending ? "Sending…" : nil
        ) {
            VStack(alignment: .leading, spacing: DockSpacing.control) {
                switch request.kind {
                case .name:
                    Text("Name")
                        .dockFont(.body, weight: .medium)
                        .foregroundStyle(Color.dockSecondaryText)
                        .accessibilityHidden(true)
                    DockTextField("Your name", text: $name)
                        .textFieldStyle(.dockGlass)
                        .accessibilityLabel("Name")
                        .onSubmit { send(.name(name)) }
                case .build(let options), .tour(let options):
                    if case .tour = request.kind {
                        DockExpandableText("The guided tour follows the Hermes Desktop workspace.")
                    }
                    VStack(spacing: DockSpacing.tight) {
                        ForEach(options) { option in
                            Button {
                                send(.choice(option.id))
                            } label: {
                                HStack(spacing: DockSpacing.control) {
                                    Text(DockModel.safeUserDiagnostic(option.label))
                                        .dockFont(.body)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    DockIcon(.arrowRight, size: 12, color: .dockAccent).accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.dockSecondary)
                        }
                    }
                case .unavailable(_, let detail):
                    DockExpandableText(detail)
                }
                if showsSkip {
                    DockCalloutActions(alignment: .trailing) {
                        Button("Skip this step") { send(.skip) }
                            .buttonStyle(.dockSecondary)
                        if case .name = request.kind {
                            Button("Save name") { send(.name(name)) }
                                .buttonStyle(.dockPrimary)
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .disabled(sending || !model.isHermesConnected || model.isGatewayNetworkOffline)
        }
        .dockButtonSize(.compact)
    }

    private func send(_ answer: HermesDesktopCardRequest.Answer) {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                try await model.answerDesktopCard(request, answer: answer)
            } catch {
                DockActionErrorCenter.shared.report("Couldn’t answer setup request", error: error)
            }
        }
    }
}
