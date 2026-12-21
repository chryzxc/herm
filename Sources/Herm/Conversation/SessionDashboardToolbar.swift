import SwiftUI

struct SessionDashboardToolbar<Choices: View>: View {
    let picker: GatewayPagePicker?
    let isLoading: Bool
    let isRefreshing: Bool
    let onRefresh: () -> Void
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                refreshButton
                newChatButton
                picker
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    refreshButton
                    picker
                }
                newChatButton
            }
        }
        .dockButtonSize(.compact)
    }

    private var refreshButton: some View {
        DockIconButton(
            icon: .arrowsClockwise, label: "Refresh chats", isBusy: isRefreshing, hasBackground: false,
            size: DockControlMetrics.compactHeight,
            style: DockThemePalette(theme: DockThemeRuntime.current), action: onRefresh)
    }

    private var newChatButton: some View {
        DockMenu(primary: true, content: choices) {
            DockIconLabel("New chat", icon: .plus)
        }
        .fixedSize(horizontal: true, vertical: false)
        .disabled(isLoading)
    }
}

/// The gateway is picked before the profile. Opening a submenu never changes the active chat.
@MainActor
struct SessionNewChatDestinations {
    let primary: DockModel
    let bots: BotModeModel
    let store: WorkspaceStore
    let gateways: GatewayWorkspaces
    let onRemote: (SecondaryGatewayWorkspace, String) -> Void

    @ViewBuilder func menu(onPrimary: @escaping (String) -> Void) -> some View {
        if gateways.workspaces.isEmpty {
            GatewaySidebarBotRoster(bots: bots) { roster in
                agents(roster: roster, gateway: nil, onPrimary: onPrimary)
            }
        } else {
            DockMenu(primary.gatewaySettings.name, icon: primary.gatewaySettings.mode == .local ? .desktop : .globe) {
                GatewaySidebarBotRoster(bots: bots) { roster in
                    agents(roster: roster, gateway: nil, onPrimary: onPrimary)
                }
            }
            .disabled(!primary.isHermesConnected)
            ForEach(gateways.workspaces) { gateway in
                DockMenu(gateway.settings.name, icon: gateway.settings.mode == .local ? .desktop : .globe) {
                    GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                        agents(roster: roster, gateway: gateway, onPrimary: onPrimary)
                    }
                }
                .disabled(!gateway.canStartChat)
            }
        }
    }

    @ViewBuilder func agents(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, onPrimary: @escaping (String) -> Void
    ) -> some View {
        let order = (gateway?.workspaceStore ?? store).profilePickerOrder
        let choices = BotChatChoice.newChatChoices(
            bots: order.ordered(roster.bots), avatars: roster.avatarImages, gatewayID: gateway?.id)
        if choices.isEmpty {
            DockEmptyState(
                title: roster.isRefreshing ? "Loading agents…" : "No agents to show",
                detail: roster.inventory.diagnostic
            )
            .dockPadding(12)
            .frame(width: 240)
        } else {
            BotChatPickerRows(choices: choices) { choice in
                guard roster.bots.contains(where: { $0.id == choice.bot.id && !$0.isHidden }) else { return }
                if let gateway {
                    guard gateways.workspace(gateway.id) === gateway, gateway.canStartChat else { return }
                    onRemote(gateway, choice.bot.id)
                } else {
                    onPrimary(choice.bot.id)
                }
            }
            .frame(width: 190)
        }
    }
}
