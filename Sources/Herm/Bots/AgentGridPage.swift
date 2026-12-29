import SwiftUI

/// Gateway membership is not delegation. Only the session graph shows worker edges.
struct AgentGridPage: View {
    let sources: [GatewayBotListSource]
    let style: DockThemePalette
    let onOpen: (GatewayBotListSource, BotSummary) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if sources.isEmpty {
                        DockEmptyState(
                            title: "No gateways", detail: "Connect a gateway to see its agents.", icon: .globe)
                    }
                    ForEach(sources) { source in
                        AgentGatewayRoster(source: source, roster: source.bots, style: style, proxy: proxy) {
                            onOpen(source, $0)
                        }
                    }
                }
                .dockPadding(DockSpacing.inspectorInset)
            }
        }
    }
}

private struct AgentGatewayRoster: View {
    private struct Target: Hashable {
        let gateway: String
        let profile: String
    }

    let source: GatewayBotListSource
    @ObservedObject var roster: BotModeModel
    let style: DockThemePalette
    let proxy: ScrollViewProxy
    let open: (BotSummary) -> Void
    @State private var expanded = true
    @State private var selected: String?
    @State private var collapsed = false
    @FocusState private var focus: String?
    @AccessibilityFocusState private var spokenFocus: String?

    var body: some View {
        let bots = roster.visibleBots
        let ready = roster.inventory.availability == .ready
        let current = collapsed ? nil : bots.first(where: { $0.id == selected }) ?? bots.first
        VStack(alignment: .leading, spacing: 0) {
            source.header(count: ready ? bots.count : nil, isExpanded: $expanded, style: style)
            if expanded {
                if !ready && !bots.isEmpty {
                    Text("Showing saved agents. Check the gateway connection.")
                        .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                } else if bots.isEmpty {
                    DockEmptyState(
                        title: roster.isRefreshing
                            ? "Loading agents…" : ready ? "No visible agents" : "Agents unavailable",
                        detail: roster.isRefreshing
                            ? "Checking this gateway’s roster."
                            : ready ? "Clear filters or refresh the roster." : "Check the gateway connection.",
                        icon: .robot
                    ) {
                        if !roster.searchText.isEmpty {
                            Button("Clear filter") { roster.searchText = "" }.buttonStyle(.dockLink)
                        }
                        Button("Refresh") {
                            Task { await roster.refreshNow(force: true) }
                        }.buttonStyle(.dockLink).disabled(roster.isRefreshing)
                    }.dockPadding(12)
                }
                ForEach(bots, id: \.id) { bot in
                    let active = current?.id == bot.id
                    AgentRosterRow(
                        bot: bot, roster: roster, style: style, selected: active, focus: $focus,
                        spokenFocus: $spokenFocus,
                        inspect: {
                            collapsed = active
                            selected = active ? nil : bot.id
                        }, action: { open(bot) }
                    )
                    .id(Target(gateway: source.id, profile: bot.id))
                    if active {
                        AgentProfile(
                            bot: bot, gateway: source.name, roster: roster, visible: bots, style: style,
                            inspect: { selected = $0 })
                    }
                }
            }
        }
        .onChange(of: selected) { _, id in
            guard let id else { return }
            proxy.scrollTo(Target(gateway: source.id, profile: id), anchor: .top)
            focus = id
            spokenFocus = id
        }
        .task(id: ready ? roster.inventory.bots.map(\.id) : []) {
            if ready { await roster.loadRuntimeConfigs() }
        }
    }
}

private struct AgentProfile: View {
    let bot: BotSummary
    let gateway: String
    @ObservedObject var roster: BotModeModel
    let visible: [BotSummary]
    let style: DockThemePalette
    let inspect: (String) -> Void

    var body: some View {
        let recent = bot.recentSession ?? bot.chat.flatMap { $0.lastActive != nil ? $0 : nil }
        let portrait = VStack(alignment: .leading, spacing: 12) {
            BotWorkPortrait(
                name: bot.name, profile: bot.id, gateway: gateway, description: bot.description,
                capabilities: roster.capabilityCounts[bot.id]?.label,
                current: roster.inventory.availability == .ready, busy: bot.liveBusy,
                recent: recent?.title.map { DockModel.safeUserDiagnostic($0) }, lastActive: recent?.lastActive)
            AgentConfiguration(bot: bot, roster: roster, style: style)
        }
        let map = AgentConnectionMap(
            bot: bot, visible: visible, images: roster.avatarImages, groups: roster.groupChats, inspect: inspect)
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                portrait.frame(width: 280)
                map.frame(minWidth: 250)
            }
            VStack(alignment: .leading, spacing: 16) {
                portrait
                map
            }
        }
        .dockFont(.body).foregroundStyle(Color.dockPrimaryText)
        .dockPadding(12)
        Divider()
    }
}

private struct AgentRosterRow: View {
    let bot: BotSummary
    @ObservedObject var roster: BotModeModel
    let style: DockThemePalette
    let selected: Bool
    let focus: FocusState<String?>.Binding
    let spokenFocus: AccessibilityFocusState<String?>.Binding
    let inspect: () -> Void
    let action: () -> Void

    var body: some View {
        let status = roster.activity.status(of: bot.id)
        let counts = roster.capabilityCounts[bot.id]
        let configuration = AgentConfiguration(bot: bot, roster: roster, style: style)
        HStack(spacing: 4) {
            Button(action: inspect) {
                HStack(alignment: .center, spacing: 10) {
                    DockIcon(selected ? .caretDown : .caretRight, size: 12, color: .dockSecondaryText)
                    BotAvatarView(
                        bot: bot, imageData: roster.avatarImages[bot.id], size: 40, animatesToolRing: true,
                        mood: roster.activity.mood(for: bot.id))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bot.name).dockFont(.rowTitle).foregroundStyle(style.primaryText)
                        if let role = bot.title ?? bot.description {
                            Text(role).dockFont(.metadata).foregroundStyle(style.secondaryText)
                        }
                        if roster.inventory.availability == .ready, status == .blocked || status == .working {
                            let tone: DockStatusTone = status == .blocked ? .attention : .working
                            Text(status == .blocked ? "Waiting" : "Working")
                                .dockStatusPill(tint: tone.color, compact: true)
                        }
                    }.lineLimit(1).frame(minWidth: 74, maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            if !selected { configuration.frame(width: 210) }
                            if let counts {
                                HStack(spacing: 12) {
                                    stat(.bookOpen, counts.skills, "skills")
                                    stat(.stackSimple, counts.toolsets, "toolsets")
                                    stat(.hardDrives, counts.mcpServers, "MCP")
                                }.dockFont(.metadata).fixedSize()
                            }
                        }
                        if !selected { configuration.frame(width: 180) }
                        Color.clear.frame(width: 0, height: 0)
                    }.layoutPriority(1)
                }
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .focused(focus, equals: bot.id)
            .accessibilityFocused(spokenFocus, equals: bot.id)
            .help(selected ? "Collapse profile" : "Inspect \(bot.name)’s profile")
            .accessibilityValue(selected ? "Profile expanded" : "Profile collapsed")
            .accessibilityAddTraits(selected ? .isSelected : [])
            DockIconButton(
                icon: .chatCircle, label: "Open \(bot.name)’s main chat", size: 28, style: style, action: action
            ).disabled(roster.inventory.availability != .ready)
        }.dockListRow(isHighlighted: selected)
    }

    private func stat(_ icon: Ph, _ count: Int, _ noun: String) -> some View {
        HStack(spacing: 4) {
            DockIcon(icon, size: 12, color: Color.dockMetadataText)
            Text("\(count)").foregroundStyle(count == 0 ? Color.dockMetadataText : style.primaryText)
            Text(noun).foregroundStyle(Color.dockMetadataText)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AgentConfiguration: View {
    let bot: BotSummary
    @ObservedObject var roster: BotModeModel
    let style: DockThemePalette

    var body: some View {
        let config = roster.runtimeConfigs[bot.id]
        let unavailable = roster.runtimeConfigUnavailable.contains(bot.id) || roster.inventory.availability != .ready
        let failed = config == nil && unavailable
        VStack(alignment: .leading, spacing: 4) {
            modelBlock(config, failed: failed)
            fallbackLine(config, failed: failed)
        }
    }

    /// The pinned model, else the profile's configured one; "Default model" only once Hermes says neither.
    private func modelBlock(_ config: BotRuntimeConfig?, failed: Bool) -> some View {
        let pinned = bot.model.flatMap { $0.isEmpty ? nil : $0 }
        let configured = roster.configuredModels[bot.id] ?? config?.model
        let model = pinned ?? configured?.model
        let provider = (pinned != nil ? bot.provider : configured?.provider).flatMap { $0.isEmpty ? nil : $0 }
        let known = config != nil || roster.capabilityCounts[bot.id] != nil
        return HStack(spacing: 8) {
            mark(model: model, provider: provider, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(model ?? (known ? "Default model" : failed ? "Model unavailable" : "Loading model…"))
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(model == nil ? Color.dockMetadataText : style.primaryText)
                    .truncationMode(.middle)
                Text(provider ?? (known ? "Profile default" : ""))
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

    }

    private func fallbackLine(_ config: BotRuntimeConfig?, failed: Bool) -> some View {
        let first = config?.fallbacks.first
        return HStack(spacing: 6) {
            DockIcon(.arrowBendDownRight, size: 12, color: Color.dockMetadataText)
            if let first { mark(model: first.model, provider: first.provider, size: 14) }
            Text(fallback(config) ?? (failed ? "Fallback unavailable" : "Loading fallback…"))
                .foregroundStyle(first != nil ? style.secondaryText : Color.dockMetadataText)
                .truncationMode(.middle)
        }
        .dockFont(.metadata)
        .lineLimit(1)
        .help(config.map { $0.fallbacks.map(\.model).joined(separator: " → ") } ?? "Fallback models")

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

    private func fallback(_ config: BotRuntimeConfig?) -> String? {
        guard let config else { return nil }
        guard let first = config.fallbacks.first else { return "No fallback" }
        return config.fallbacks.count > 1 ? "\(first.model) +\(config.fallbacks.count - 1)" : first.model
    }
}
