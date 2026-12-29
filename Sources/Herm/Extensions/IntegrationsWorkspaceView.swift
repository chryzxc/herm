import SwiftUI

struct IntegrationsWorkspaceView: View {
    @ObservedObject var state: IntegrationsWorkspaceState
    var gatewayPicker: GatewayPagePicker?
    @State private var exploring = false
    @State private var mapping = false

    var body: some View {
        DockExpandedPage(
            title: "Integrations", subtitle: state.status, showsClose: false, close: {}, trailing: { headerActions }
        ) {
            VStack(spacing: 0) {
                categoryNavigation
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                if state.category == .messaging {
                    MessagingWorkspaceView(workspace: state)
                } else if let section = state.category.section {
                    WorkflowIntegrationView(workspace: state, section: section)
                }
            }
        }
        .dockFont(.body)
        .dockSheet(isPresented: $exploring) {
            KnowledgeExplorer(service: state.workflow.service, presented: $exploring)
                .id(ObjectIdentifier(state.workflow.service))
        }
        .task(id: state.category) { await state.load() }
        .dockSheet(isPresented: $mapping) {
            IntegrationMap(service: state.workflow.service, presented: $mapping)
                .id(ObjectIdentifier(state.workflow.service))
        }
        .task {
            let profiles = await BotService(client: state.workflow.client).rosterList().bots
            guard !Task.isCancelled else { return }
            state.profiles = profiles
        }
        .onDisappear { state.close() }
        .confirmationDialog("Discard unsaved integration changes?", isPresented: $state.showsLeaveConfirmation) {
            Button("Keep editing", role: .cancel) { state.keepEditing() }
            Button("Discard changes", role: .destructive) { state.discardAndLeave() }
        } message: {
            Text("Your changes have not been saved. Keep editing to save them, or discard them before leaving.")
        }
    }

    private var headerActions: some View {
        HStack(spacing: 8) {
            if let gatewayPicker { gatewayPicker.disabled(state.busy) }
            if state.category == .skills {
                Button("Knowledge") { exploring = true }.buttonStyle(.dockSecondary).disabled(state.navigationLocked)
            } else if state.category == .tools || state.category == .connectors {
                Button("Map") { mapping = true }.buttonStyle(.dockSecondary).disabled(state.navigationLocked)
                    .help("Explore connected apps and automation dependencies")
            }
            if state.category == .connectors {
                Text("Account connections").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            } else {
                DockMenu {
                    DockMenuSection("Configure profile") {
                        profileOption("Launch profile", nil)
                        ForEach(state.profiles) { profile in profileOption(profile.name, profile.id, bot: profile) }
                    }
                } label: {
                    DockIconLabel(state.profileName, icon: .user)
                }
                .buttonStyle(.dockSecondary).disabled(state.navigationLocked)
                .help("Choose which Hermes profile to configure")
            }
            DockIconButton(
                icon: .arrowsClockwise, label: "Refresh integrations", isBusy: state.busy, hasBackground: false
            ) {
                Task { await state.load(force: true) }
            }
            .disabled(state.navigationLocked)
        }
        .dockButtonSize(.compact)
    }

    private func profileOption(_ title: String, _ id: String?, bot: BotSummary? = nil) -> some View {
        Button {
            Task { await state.useProfile(id) }
        } label: {
            HStack(spacing: 8) {
                if let bot { BotMenuAvatar(bot: bot) }
                Text(title)
                if state.profileID == id { DockIcon(.check) }
            }
        }
    }

    private func categoryLabel(_ category: IntegrationsCategory) -> String {
        guard let count = state.count(category) else { return category.title }
        return "\(category.title) · \(count.formatted())"
    }

    private var categoryNavigation: some View {
        let categories: [IntegrationsCategory] = [.skills, .plugins, .tools, .connectors, .mcp, .messaging]
        let selection = Binding(get: { state.category }, set: { state.selectCategory($0) })
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) {
                ForEach(categories) { category in
                    DockTabButton(
                        title: categoryLabel(category), icon: category.icon, isSelected: state.category == category,
                        font: .body
                    ) { state.selectCategory(category) }
                }
            }
            .dockTabTrack()
            DockTabBar(options: categories, selection: selection, title: categoryLabel)
            DockMenuPicker(title: categoryLabel(state.category), selection: selection) {
                ForEach(categories) { category in
                    DockMenuOption(categoryLabel(category), value: category)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(state.navigationLocked)
        .dockPadding(.horizontal, 20).dockPadding(.vertical, 8)
    }
}
