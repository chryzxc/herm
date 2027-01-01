import SwiftUI

struct AgentDirectoryActions: View {
    let page: BotChatsPage
    let style: DockThemePalette
    let createAgent: ((String?) -> Void)?
    let createFolder: (GatewayBotListSource) -> Void
    /// Whether Agents & Groups splits into gateway sections; nil when only one gateway is listed.
    var byGateway: Binding<Bool>?
    @State private var roomOwner: GatewayBotListSource?

    private var sources: [GatewayBotListSource] {
        [page.activeGateway].compactMap { $0 } + page.peerGateways
    }

    var body: some View {
        DockToolGroup {
            DockMenu {
                if let createAgent {
                    creationItem(
                        "New Agent", icon: .robot,
                        gateways: [page.activeGateway].compactMap { $0 } + page.groupPeerGateways,
                        enabled: { $0.bots.canCreateBots && $0.runtime?.isHermesConnected != false }
                    ) {
                        createAgent($0.gatewayID)
                    }
                }
                creationItem(
                    "New Group Chat", icon: .usersThree, gateways: sources,
                    enabled: { $0.bots.groupChats.isAvailable && $0.runtime?.isHermesConnected != false }
                ) {
                    roomOwner = $0
                }
                creationItem(
                    "New Folder", icon: .folderSimplePlus, gateways: sources,
                    enabled: { $0.runtime?.isHermesConnected != false }, action: createFolder)
            } label: {
                DockIconButtonLabel(icon: .plus, hasBackground: false, size: DockLayout.iconControlSize, style: style)
            }
            .fixedSize()
            .accessibilityLabel("New agent, group chat or folder")
            .help("New agent, group chat or folder")
            AgentFacesMenu(sources: sources, style: style, byGateway: byGateway, showsGrid: page.showsAgentGrid)
        }
        .dockSheet(item: $roomOwner) { source in
            NewGroupChatSheet(
                store: source.bots.groupChats, botMode: source.bots, bots: source.bots.visibleBots,
                ownerName: source.name,
                peerGateways: GatewayBotListSource.peers(
                    [page.activeGateway].compactMap { $0 } + page.groupPeerGateways, excluding: source.gatewayID)
            ) { id in
                if page.activeGateway == source { page.openRoom(id) } else { page.onOpenPeerRoom(source, id) }
            }
        }
    }

    @ViewBuilder private func creationItem(
        _ title: String, icon: Ph, gateways: [GatewayBotListSource],
        enabled: @escaping (GatewayBotListSource) -> Bool, action: @escaping (GatewayBotListSource) -> Void
    ) -> some View {
        if gateways.count > 1 {
            DockMenu(title, icon: icon) {
                ForEach(gateways) { gateway in
                    Button(gateway.name, icon: gateway.isLocal ? .desktop : .globe) { action(gateway) }
                        .disabled(!enabled(gateway))
                }
            }
        } else if let gateway = gateways.first {
            Button(title, icon: icon) { action(gateway) }.disabled(!enabled(gateway))
        }
    }
}

struct AgentFacesMenu: View {
    let sources: [GatewayBotListSource]
    let style: DockThemePalette
    var byGateway: Binding<Bool>?
    var showsGrid: Binding<Bool>? = nil
    @State private var faceReplacement:
        (source: GatewayBotListSource, client: HermesRPCClientProtocol, includeAccessories: Bool)?
    @State private var includesFaceAccessories = true
    @State private var isGeneratingFaces = false
    @State private var faceGenerationResult: String?
    var body: some View {
        DockMenu {
            if let byGateway {
                DockMenuSection("Gateways") {
                    DockMenuChoices(selection: byGateway) {
                        DockMenuOption(
                            "Mixed", value: false,
                            detail: "Every gateway in one list. An icon on each avatar marks its gateway.")
                        DockMenuOption(
                            "Separate by gateway", value: true,
                            detail: "A collapsible section for each gateway, with its own count.")
                    }
                }
                Divider()
            }
            if let showsGrid {
                Button(showsGrid.wrappedValue ? "Hide all agents" : "Show all agents", icon: .squaresFour) {
                    showsGrid.wrappedValue.toggle()
                }
            }
            DockMenu("Agent appearance", icon: .palette) {
                BotAppearanceSettings()
                    .frame(width: 288)
                    .dockMenuKeepOpen()
            }
            DockMenu("Generate Herm Faces", icon: .smiley) {
                ForEach(sources) { source in
                    if let client = source.profileClient {
                        DockMenuSection(source.name) {
                            Toggle("Include Accessories", isOn: $includesFaceAccessories)
                                .dockMenuKeepOpen()
                            Divider()
                            Button("Fill Missing", icon: .userCirclePlus) {
                                generateFaces(
                                    on: source, client: client, all: false, includeAccessories: includesFaceAccessories)
                            }
                            .disabled(!source.bots.bots.contains { !$0.hasAvatar && !$0.hasCustomAvatar })
                            Button("Regenerate All…", icon: .arrowsClockwise) {
                                faceReplacement = (source, client, includesFaceAccessories)
                            }
                        }
                    }
                }
            }
            .disabled(!sources.contains { $0.profileClient != nil && !$0.bots.bots.isEmpty })
        } label: {
            DockIconButtonLabel(
                icon: .dotsThree, isBusy: isGeneratingFaces, hasBackground: false, size: DockLayout.iconControlSize,
                style: style)
        }
        .fixedSize()
        .disabled(isGeneratingFaces)
        .help("More agent actions")
        .accessibilityLabel("More agent actions")
        .dockConfirmation(
            "Regenerate all Herm faces?",
            isPresented: Binding(get: { faceReplacement != nil }, set: { if !$0 { faceReplacement = nil } }),
            presenting: faceReplacement
        ) { target in
            Button("Regenerate All", role: .destructive) {
                generateFaces(
                    on: target.source, client: target.client, all: true, includeAccessories: target.includeAccessories)
            }
            Button("Cancel", role: .cancel) { faceReplacement = nil }
        } message: { target in
            let message =
                "Replace all agent avatars on \(target.source.name) with Herm faces, including uploaded images?"
            Text(
                message
                    + (target.includeAccessories
                        ? " Agents without a saved choice will get an accessory."
                        : " Accessories will be removed from their live faces too.")
            )
        }
        .dockAlert(
            "Generate Herm Faces",
            isPresented: Binding(
                get: { faceGenerationResult != nil }, set: { if !$0 { faceGenerationResult = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(faceGenerationResult ?? "")
        }
    }

    private func generateFaces(
        on source: GatewayBotListSource, client: HermesRPCClientProtocol, all: Bool, includeAccessories: Bool
    ) {
        guard !isGeneratingFaces else { return }
        guard sources.contains(source), source.profileClient === client else {
            faceGenerationResult = "Herm face generation is no longer available on \(source.name)."
            return
        }
        isGeneratingFaces = true
        Task {
            let result = HermesDiagnosticsService.safeSummary(
                await source.bots.populateAvatars(all: all, includeAccessories: includeAccessories))
            faceGenerationResult = "\(source.name) · \(result)"
            isGeneratingFaces = false
        }
    }

}
