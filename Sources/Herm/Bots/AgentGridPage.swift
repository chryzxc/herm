import SwiftUI

/// Every agent across the listed gateways as cards, shown in the conversation area beside the
/// session list, each with its configuration. Choosing a card opens that agent's main chat.
struct AgentGridPage: View {
    let sources: [GatewayBotListSource]
    let style: DockThemePalette
    let onOpen: (GatewayBotListSource, BotSummary) -> Void

    var body: some View {
        let showsGateway = sources.count > 1
        let entries = sources.flatMap { source in
            source.bots.visibleBots.map { (source: source, bot: $0, cardID: source.id + "/" + $0.id) }
        }
        ScrollView {
            if entries.isEmpty {
                DockEmptyState(title: "No agents", detail: "Agents you create appear here.", icon: .robot) {}
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockPadding(DockSpacing.inspectorInset)
            } else {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 4),
                    spacing: 12
                ) {
                    // The same profile ID can exist on several gateways, so key by both.
                    ForEach(entries, id: \.cardID) { source, bot, _ in
                        AgentGridCard(
                            bot: bot, roster: source.bots, gatewayName: showsGateway ? source.name : nil,
                            isLocal: source.isLocal, style: style
                        ) { onOpen(source, bot) }
                    }
                }
                .dockPadding(DockSpacing.inspectorInset)
            }
        }
        .task {
            // Cached per bot; only the first open reads each profile's config. Gateways load together.
            await withTaskGroup(of: Void.self) { group in
                for source in sources { group.addTask { await source.bots.loadRuntimeConfigs() } }
            }
        }
    }
}

private struct AgentGridCard: View {
    let bot: BotSummary
    @ObservedObject var roster: BotModeModel
    let gatewayName: String?
    let isLocal: Bool
    let style: DockThemePalette
    let action: () -> Void
    @State private var hovered = false
    @State private var showsProfile = false

    var body: some View {
        let status = roster.activity.status(of: bot.id)
        let config = roster.runtimeConfigs[bot.id]
        let counts = roster.capabilityCounts[bot.id]
        let failed = config == nil && roster.runtimeConfigUnavailable.contains(bot.id)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    BotAvatarView(
                        bot: bot, imageData: roster.avatarImages[bot.id], size: 40, animatesToolRing: true,
                        mood: roster.activity.mood(for: bot.id))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bot.name).dockFont(.rowTitle).foregroundStyle(style.primaryText)
                        HStack(spacing: 4) {
                            if let gatewayName {
                                DockIcon(isLocal ? .desktop : .globe, size: 10, color: Color.dockMetadataText)
                                    .help(gatewayName)
                                    .accessibilityLabel(gatewayName)
                            }
                            Text(bot.title ?? "Agent")
                        }
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if status == .blocked || status == .working {
                        Text(status == .blocked ? "Waiting" : "Working")
                            .dockStatusPill(tint: status == .blocked ? style.warning : style.success, compact: true)
                    }
                }
                Text(bot.description ?? "No description")
                    .dockFont(.metadata)
                    .foregroundStyle(bot.description == nil ? Color.dockMetadataText : style.secondaryText)
                    .lineLimit(2, reservesSpace: true)
                // Placeholder shapes, not values, until Hermes answers.
                VStack(alignment: .leading, spacing: 8) {
                    modelBlock(config)
                    fallbackLine(config, failed: failed)
                }
                .dockPadding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockWell(radius: 8)
                HStack(spacing: 14) {
                    stat(.bookOpen, counts?.skills, "skills")
                    stat(.stackSimple, counts?.toolsets, "toolsets")
                    stat(.hardDrives, counts?.mcpServers, "MCP")
                }
                .dockFont(.metadata)
                .lineLimit(1)
                .redacted(reason: counts == nil ? .placeholder : [])
                .dockPadding(.trailing, 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockCard(isActive: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .onHover { hovered = $0 }
        .help("Open \(bot.name)")
        .accessibilityLabel(gatewayName.map { "Open \(bot.name) on \($0)" } ?? "Open \(bot.name)")
        .overlay(alignment: .bottomTrailing) {
            Button {
                showsProfile = true
            } label: {
                DockIcon(.info, size: 14, color: .dockSecondaryText)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help("Inspect \(bot.name)’s profile")
            .accessibilityLabel("Inspect \(bot.name)’s profile")
            .popover(isPresented: $showsProfile) {
                let live = roster.botsByID[bot.id]
                let recent = live?.recentSession ?? live?.chat.flatMap { $0.lastActive != nil ? $0 : nil }
                BotWorkPortrait(
                    name: live?.name ?? bot.name, profile: bot.id, gateway: gatewayName,
                    description: live?.description, capabilities: counts?.label,
                    current: live != nil && roster.inventory.availability == .ready, busy: live?.liveBusy,
                    recent: recent?.title.map { DockModel.safeUserDiagnostic($0) }, lastActive: recent?.lastActive
                )
                .dockFont(.body).foregroundStyle(Color.dockPrimaryText)
                .dockPadding(16).frame(width: 340).dockMenuSurface()
            }
        }
    }

    /// The pinned model, else the profile's configured one; "Default model" only once Hermes says neither.
    private func modelBlock(_ config: BotRuntimeConfig?) -> some View {
        let pinned = bot.model.flatMap { $0.isEmpty ? nil : $0 }
        let configured = roster.configuredModels[bot.id] ?? config?.model
        let model = pinned ?? configured?.model
        let provider = (pinned != nil ? bot.provider : configured?.provider).flatMap { $0.isEmpty ? nil : $0 }
        let known = config != nil || roster.capabilityCounts[bot.id] != nil
        return HStack(spacing: 8) {
            mark(model: model, provider: provider, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(model ?? (known ? "Default model" : "model-name"))
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(model == nil ? Color.dockMetadataText : style.primaryText)
                    .truncationMode(.middle)
                Text(provider ?? (known ? "Profile default" : "provider"))
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if let effort = config?.reasoningEffort {
                HStack(spacing: 3) {
                    DockIcon(.brain, size: 11, color: Color.dockMetadataText)
                    Text(effort)
                }
                .dockPill()
                .help("Reasoning effort")
            }
        }
        .redacted(reason: model == nil && !known ? .placeholder : [])
    }

    private func fallbackLine(_ config: BotRuntimeConfig?, failed: Bool) -> some View {
        let first = config?.fallbacks.first
        return HStack(spacing: 6) {
            DockIcon(.arrowBendDownRight, size: 12, color: Color.dockMetadataText)
            if let first { mark(model: first.model, provider: first.provider, size: 14) }
            Text(fallback(config) ?? (failed ? "Fallback unavailable" : "fallback-model"))
                .foregroundStyle(first != nil ? style.secondaryText : Color.dockMetadataText)
                .truncationMode(.middle)
        }
        .dockFont(.metadata)
        .lineLimit(1)
        .help(config.map { $0.fallbacks.map(\.model).joined(separator: " → ") } ?? "Fallback models")
        .redacted(reason: config == nil && !failed ? .placeholder : [])
    }

    /// The model maker's mark (as session rows show it), else the provider's; a chip icon, never a guessed letter.
    @ViewBuilder
    private func mark(model: String?, provider: String?, size: CGFloat) -> some View {
        let byProvider = provider.flatMap { name -> ProviderMark? in
            let mark = ProviderMark(hermesProvider: name)
            if case .monogram = mark { return nil }
            return mark
        }
        if let mark = model.flatMap({ ProviderMark(modelName: $0) }) ?? byProvider {
            ProviderMarkBadge(mark: mark, size: size)
        } else {
            DockIcon(.cpu, size: size * 0.7, color: Color.dockMetadataText).frame(width: size, height: size)
        }
    }

    private func stat(_ icon: Ph, _ count: Int?, _ noun: String) -> some View {
        HStack(spacing: 4) {
            DockIcon(icon, size: 12, color: Color.dockMetadataText)
            Text("\(count ?? 0)").foregroundStyle(count == 0 ? Color.dockMetadataText : style.primaryText)
            Text(noun).foregroundStyle(Color.dockMetadataText)
        }
        .accessibilityElement(children: .combine)
    }

    private func fallback(_ config: BotRuntimeConfig?) -> String? {
        guard let config else { return nil }
        guard let first = config.fallbacks.first else { return "No fallback" }
        return config.fallbacks.count > 1 ? "\(first.model) +\(config.fallbacks.count - 1)" : first.model
    }
}
