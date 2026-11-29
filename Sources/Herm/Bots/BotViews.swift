import AppKit
import Combine
import SwiftUI

/// Runtime ownership is part of a roster card's identity, even for equal profile IDs.
struct BotRosterSource: Identifiable {
    let option: GatewayPagePicker.Option
    let runtime: DockModel

    var id: String { option.id ?? "" }
    @MainActor var bots: BotModeModel { runtime.botMode }

    static func visible(_ sources: [Self], selection: String?) -> [Self] {
        sources.first(where: { $0.id == selection }).map { [$0] } ?? sources
    }
}

struct BotRosterEntry: Identifiable {
    let source: BotRosterSource
    let bot: BotSummary

    struct ID: Hashable {
        let runtime: ObjectIdentifier
        let profile: String
    }

    var id: ID { ID(runtime: ObjectIdentifier(source.runtime), profile: bot.id) }

    func matches(_ query: String) -> Bool {
        query.isEmpty
            || [bot.name, bot.id, bot.title, bot.description, source.option.name].compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// Bot profiles in one adaptive card grid.
struct BotRosterPage: View {
    @Environment(\.dockHostVisible) private var hostVisible
    let sources: [BotRosterSource]
    var activeGatewayID: String?
    let onOpenChat: (BotRosterSource, BotSummary) -> Void
    let onOpenRecentSession: (BotRosterSource, BotSummary, BotChatReference) -> Void
    @State private var gatewayID: String?
    @State private var search = ""
    @State private var revision = 0
    @State private var creatingOn: BotRosterSource?
    @State private var avatarOwner: BotRosterSource?
    @State private var isPopulatingAvatars = false
    @State private var avatarResult: String?
    @State private var showsAvatarTip = false
    @State private var confirmsRegenerateAll = false
    @State private var editingBot: BotRosterEntry?
    @State private var duplicatingBot: BotRosterEntry?
    @State private var showsHiddenBots = false
    @State private var activityBot: BotRosterEntry?
    @State private var activityFilter: BotRosterActivityFilter = .all
    @State private var pendingBotDeletion: BotRosterEntry?

    private var visibleSources: [BotRosterSource] { BotRosterSource.visible(sources, selection: gatewayID) }
    private var showsGatewayBadges: Bool { sources.count > 1 && visibleSources.count > 1 }
    private var singleSource: BotRosterSource? { visibleSources.count == 1 ? visibleSources.first : nil }
    private var unavailableSources: [BotRosterSource] {
        visibleSources.filter { !$0.runtime.isHermesConnected || $0.bots.inventory.availability != .ready }
    }
    private var hasAnyRoster: Bool {
        visibleSources.contains { $0.bots.inventory.availability == .ready || !$0.bots.bots.isEmpty }
    }
    private var connectedSourceIDs: [ObjectIdentifier] {
        visibleSources.filter { $0.runtime.isHermesConnected }.map { ObjectIdentifier($0.runtime) }
    }
    private func owns(_ source: BotRosterSource) -> Bool {
        sources.contains { $0.runtime === source.runtime }
    }

    private var rosterChanges: AnyPublisher<Void, Never> {
        Publishers.MergeMany(
            sources.flatMap { source in
                [
                    source.bots.objectWillChange.eraseToAnyPublisher(),
                    source.runtime.$isHermesConnected.removeDuplicates().dropFirst().map { _ in () }
                        .eraseToAnyPublisher(),
                ]
            }
        ).receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    private func generateAvatars(all: Bool) {
        showsAvatarTip = false
        guard let source = avatarOwner, owns(source), source.runtime.isHermesConnected else { return }
        Task {
            isPopulatingAvatars = true
            let result = await source.bots.populateAvatars(all: all)
            avatarResult = "\(source.option.name) · \(result)"
            isPopulatingAvatars = false
        }
    }

    var body: some View {
        let _ = revision
        VStack(alignment: .leading, spacing: 0) {
            readyContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.dockCanvas)
        .onReceive(rosterChanges) { _ in revision &+= 1 }
        .onChange(of: sources.map { ObjectIdentifier($0.runtime) }) { _, _ in
            if let gatewayID, !sources.contains(where: { $0.id == gatewayID }) { self.gatewayID = nil }
            if let creatingOn, !owns(creatingOn) { self.creatingOn = nil }
            if let editingBot, !owns(editingBot.source) { self.editingBot = nil }
            if let duplicatingBot, !owns(duplicatingBot.source) { self.duplicatingBot = nil }
            if let pendingBotDeletion, !owns(pendingBotDeletion.source) { self.pendingBotDeletion = nil }
            if let activityBot, !owns(activityBot.source) { self.activityBot = nil }
            if let avatarOwner, !owns(avatarOwner) {
                self.avatarOwner = nil
                self.showsAvatarTip = false
                self.confirmsRegenerateAll = false
            }
        }
        .alert(
            "Generate Avatars",
            isPresented: Binding(get: { avatarResult != nil }, set: { if !$0 { avatarResult = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(avatarResult ?? "")
        }
        .dockSheet(item: $creatingOn) { source in
            BotCreationSheet(model: source.bots, roster: source.bots.bots)
        }
        .dockSheet(item: $editingBot) { entry in
            BotProfileEditorSheet(model: entry.source.bots, bot: entry.bot) {
                Task {
                    await entry.source.bots.refreshNow(force: true)
                    await entry.source.bots.loadAvatars()
                    await entry.source.bots.loadRuntimeConfigs(force: true)
                }
            }
        }
        .dockSheet(item: $duplicatingBot) { entry in
            BotDuplicateSheet(model: entry.source.bots, bot: entry.bot)
        }
        .dockSheet(item: $activityBot) { entry in
            BotActivityHistorySheet(
                bot: entry.bot,
                runtime: entry.source.runtime,
                onOpenChat: {
                    activityBot = nil
                    onOpenChat(entry.source, entry.bot)
                }
            )
        }
        .confirmationDialog(
            "Delete Bot?",
            isPresented: Binding(get: { pendingBotDeletion != nil }, set: { if !$0 { pendingBotDeletion = nil } }),
            presenting: pendingBotDeletion
        ) { entry in
            Button("Delete \(entry.bot.name)", role: .destructive) {
                pendingBotDeletion = nil
                Task {
                    guard owns(entry.source), entry.source.runtime.isHermesConnected else { return }
                    await entry.source.bots.deleteBot(entry.bot)
                }
            }
            Button("Cancel", role: .cancel) { pendingBotDeletion = nil }
        } message: { entry in
            Text(
                "Permanently delete \(entry.bot.name) (@\(entry.bot.id)) on \(entry.source.option.name)"
                    + " and all its settings, credentials, memories, sessions, skills, and routines?"
                    + " This also stops its running gateway and affects any active sessions for this Bot."
                    + " This cannot be undone."
            )
        }
        .alert(
            "Bot Deletion Needs Attention",
            isPresented: Binding(
                get: { sources.contains { $0.bots.botDeletionError != nil } },
                set: { if !$0 { for source in sources { source.bots.botDeletionError = nil } } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sources.compactMap { $0.bots.botDeletionError }.first ?? "The Bot could not be deleted.")
        }
        .task(id: connectedSourceIDs) {
            await refresh(visibleSources, force: false)
        }
        .task(id: hostVisible ? visibleSources.map { ObjectIdentifier($0.runtime) } : nil) {
            guard hostVisible else { return }
            let visible = visibleSources
            while !Task.isCancelled {
                for source in visible where source.runtime.isHermesConnected {
                    guard !Task.isCancelled else { return }
                    await source.bots.refreshNow(probeCapability: true, minimumInterval: 5)
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    private func refresh(_ sources: [BotRosterSource], force: Bool) async {
        await withTaskGroup(of: Void.self) { group in
            for source in sources {
                let runtime = source.runtime
                group.addTask { await Self.refreshRuntime(runtime, force: force) }
            }
        }
    }

    private static func refreshRuntime(_ runtime: DockModel, force: Bool) async {
        guard runtime.isHermesConnected, !Task.isCancelled else { return }
        let bots = runtime.botMode
        if force || bots.inventory.availability != .ready {
            await bots.refreshNow(force: true)
        }
        guard !Task.isCancelled else { return }
        await bots.loadAvatars()
        await bots.loadRuntimeConfigs()
        await bots.loadBotDeletionCapability()
    }

    private var rosterActions: some View {
        HStack(spacing: 10) {
            ownerAction("New Bot", icon: .plus, primary: true, canUse: { $0.bots.canCreateBots }) { creatingOn = $0 }
                .help("Create a Bot on a gateway")
            ownerAction(isPopulatingAvatars ? "Generating…" : "Generate Avatars", icon: nil) {
                avatarOwner = $0
                showsAvatarTip = true
            }
            .disabled(isPopulatingAvatars)
            .dockPopover(isPresented: $showsAvatarTip, arrowEdge: .bottom) {
                if let source = avatarOwner {
                    VStack(alignment: .leading, spacing: 8) {
                        if sources.count > 1 { DockSectionLabel(title: source.option.name) }
                        BotAvatarGeneratorTip(
                            pending: source.bots.bots.filter { !$0.hasCustomAvatar && !$0.hasAvatar },
                            onFillMissing: { generateAvatars(all: false) },
                            onRegenerateAll: {
                                showsAvatarTip = false
                                confirmsRegenerateAll = true
                            }
                        )
                    }
                }
            }
            .confirmationDialog("Regenerate all avatars?", isPresented: $confirmsRegenerateAll) {
                Button("Regenerate All") { generateAvatars(all: true) }
            } message: {
                Text(
                    "Every Bot on \(avatarOwner?.option.name ?? "the selected gateway") gets its Herm face,"
                        + " replacing uploaded and generated images."
                )
            }
            DockIconButton(
                icon: .arrowsClockwise, label: "Refresh Bots", isBusy: visibleSources.contains { $0.bots.isRefreshing },
                hasBackground: false, style: DockThemePalette(theme: DockThemeRuntime.current)
            ) {
                Task { await refresh(visibleSources, force: true) }
            }
            if hasAnyRoster, !unavailableSources.isEmpty {
                let status = unavailableSources.map {
                    "\($0.option.name) · \(rosterStatusMessage($0))"
                }.joined(separator: "  ·  ")
                Text(status)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(1)
                    .help(status)
            }
        }
        .dockButtonSize(.compact)
    }

    @ViewBuilder
    private func ownerAction(
        _ title: String, icon: Ph?, primary: Bool = false, canUse: (BotRosterSource) -> Bool = { _ in true },
        action: @escaping (BotRosterSource) -> Void
    ) -> some View {
        let available = Set(visibleSources.filter { $0.runtime.isHermesConnected && canUse($0) }.map(\.id))
        if let source = singleSource {
            let button = Button {
                action(source)
            } label: {
                ownerActionLabel(title, icon: icon)
            }
            .disabled(!available.contains(source.id))
            if primary { button.buttonStyle(.dockPrimary) } else { button.buttonStyle(.dockSecondary) }
        } else {
            DockMenu(outlined: !primary, primary: primary) {
                ForEach(visibleSources) { source in
                    Button(source.option.name, icon: source.option.icon) { action(source) }
                        .disabled(!available.contains(source.id))
                }
            } label: {
                ownerActionLabel(title, icon: icon)
            }
            .disabled(available.isEmpty)
        }
    }

    @ViewBuilder
    private func ownerActionLabel(_ title: String, icon: Ph?) -> some View {
        if let icon { DockIconLabel(title, icon: icon) } else { Text(title) }
    }

    private var readyContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            botFilters
                .dockPadding(.horizontal, DockLayout.contentInset)
                .dockPadding(.vertical, DockLayout.tight)
            rosterActions
                .dockPadding(.horizontal, DockLayout.contentInset)
                .dockPadding(.bottom, DockLayout.tight)
            botsContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var botFilters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DockSpacing.control) {
                botSearch
                botFilterActions.fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: DockSpacing.control) {
                botSearch
                botFilterActions
            }
        }
    }

    private var botSearch: some View {
        DockSearchField(placeholder: "Search Bots", text: $search)
            .frame(minWidth: 140, maxWidth: .infinity)
    }

    private var botFilterActions: some View {
        HStack(spacing: DockSpacing.control) {
            if sources.count > 1 {
                GatewayPagePicker(options: [.all] + sources.map(\.option), selection: $gatewayID).filterButton
            }

            DockMenu {
                ForEach(BotRosterActivityFilter.allCases) { filter in
                    Button {
                        activityFilter = filter
                    } label: {
                        if filter == activityFilter {
                            Label(filter.title, icon: .check)
                        } else {
                            Text(filter.title)
                        }
                    }
                }
            } label: {
                Label(activityFilter == .all ? "All activity" : activityFilter.title, icon: .pulse)
            }
            .buttonStyle(.dockSecondary)
            .help("Filter Bots by activity")

            DockMenu {
                Button {
                    showsHiddenBots = false
                } label: {
                    if !showsHiddenBots { Label("Visible only", icon: .check) } else { Text("Visible only") }
                }
                Button {
                    showsHiddenBots = true
                } label: {
                    if showsHiddenBots { Label("Include hidden", icon: .check) } else { Text("Include hidden") }
                }
            } label: {
                Label(showsHiddenBots ? "All Bots" : "Visible", icon: .eye)
            }
            .buttonStyle(.dockSecondary)
            .disabled(!visibleSources.contains { !$0.bots.hiddenBots.isEmpty })
            .help("Choose whether hidden Bots are included")

            if showsHiddenBots || activityFilter != .all {
                Button("Clear") {
                    showsHiddenBots = false
                    activityFilter = .all
                }
                .buttonStyle(.dockCompact)
                .foregroundStyle(Color.dockAccent)
                .fixedSize()
            }
        }
        .dockButtonSize(.compact)
    }

    private var botsContent: some View {
        GeometryReader { proxy in
            let gridWidth = max(0, proxy.size.width - DockLayout.contentInset * 2)
            let entries = shownBots
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !hasAnyRoster {
                        ForEach(unavailableSources) { source in
                            rosterStatus(source)
                        }
                    }
                    if entries.isEmpty {
                        if hasAnyRoster {
                            if !showsHiddenBots && query.isEmpty && activityFilter == .all
                                && visibleSources.contains(where: { !$0.bots.hiddenBots.isEmpty })
                            {
                                hiddenOnlyRoster
                            } else {
                                emptyRoster(isSearching: !query.isEmpty || activityFilter != .all)
                            }
                        }
                    } else {
                        LazyVGrid(columns: BotRosterGrid.columns(for: gridWidth), alignment: .leading, spacing: 12) {
                            ForEach(entries) { entry in botCard(entry) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.horizontal, DockLayout.contentInset)
                .dockPadding(.vertical, DockLayout.tight)
            }
        }
    }

    private func botCard(_ entry: BotRosterEntry) -> some View {
        let source = entry.source
        let bot = entry.bot
        let model = source.bots
        return SessionNavBotRow(
            bot: bot,
            avatarData: model.avatarImages[bot.id],
            runtime: model.runtimeConfigs[bot.id],
            counts: model.capabilityCounts[bot.id],
            isSelected: (activeGatewayID ?? sources.first?.id) == source.id && model.selectedProfileID == bot.id,
            gateway: showsGatewayBadges ? source.option : nil,
            onSelect: { onOpenChat(source, bot) },
            onOpenChat: { onOpenChat(source, bot) },
            onOpenRecentSession: bot.liveWorkerChat != nil || bot.recentSession != nil
                ? {
                    if let session = bot.liveWorkerChat ?? bot.recentSession {
                        onOpenRecentSession(source, bot, session)
                    }
                } : nil,
            onEdit: { editingBot = entry },
            onShowActivity: { activityBot = entry },
            onDuplicate: { duplicatingBot = entry },
            onToggleHidden: {
                Task { await model.setHidden(!bot.isHidden, for: bot) }
            },
            onDelete: { pendingBotDeletion = entry },
            canDelete: model.canDeleteBot(bot),
            isDeleting: model.deletingBotID == bot.id
        )
        .equatable()
        .environment(\.botActivityPresentation, model.activityPresentation)
        .disabled(!source.runtime.isHermesConnected)
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var shownBots: [BotRosterEntry] {
        visibleSources.flatMap { source -> [BotRosterEntry] in
            source.bots.bots.compactMap { bot -> BotRosterEntry? in
                let entry = BotRosterEntry(source: source, bot: bot)
                guard
                    (showsHiddenBots || !bot.isHidden) && entry.matches(query)
                        && (activityFilter == .all || activityFilter.includes(bot, board: source.bots.activity))
                else { return nil }
                return entry
            }
        }.sorted {
            let order = $0.bot.name.localizedStandardCompare($1.bot.name)
            return order == .orderedSame ? $0.source.id < $1.source.id : order == .orderedAscending
        }
    }

    private func emptyRoster(isSearching: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(BotRosterPresentation.emptyStateTitle(isSearching: isSearching))
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Text(
                isSearching
                    ? "Try a different name, role, description, or gateway."
                    : "Create a Bot to give it its own model, memory, skills, and chat."
            )
            .dockFont(.body)
            .foregroundStyle(Color.dockSecondaryText)
        }
        .dockPadding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hiddenOnlyRoster: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No visible Bots")
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Button("Reveal hidden Bots", icon: .eye) { showsHiddenBots = true }
                .controlSize(.small)
        }
        .dockPadding(.horizontal, DockLayout.compactInset)
        .dockPadding(.vertical, 12)
    }

    private func rosterStatus(_ source: BotRosterSource) -> some View {
        DockIconLabel("\(source.option.name) · \(rosterStatusMessage(source))", icon: source.option.icon)
            .dockFont(.body)
            .foregroundStyle(Color.dockSecondaryText)
    }

    private func rosterStatusMessage(_ source: BotRosterSource) -> String {
        if !source.runtime.isHermesConnected { return "Gateway is unavailable" }
        if source.bots.isRefreshing { return "Loading Bots…" }
        if source.bots.inventory.availability == .unsupported { return "This gateway does not support Bots" }
        return "Could not load Bots"
    }

}

/// One New Bot form for Settings' modal and the Bots page: the Hermes
/// `profiles.create` quick path (name, title, description, clone/skip skills)
/// plus an optional model pinned right after through `profiles.configure`.
@MainActor
final class BotCreationDraft: ObservableObject {
    @Published var name = ""
    @Published var role = ""
    @Published var purpose = ""
    @Published var cloneFrom = ""
    @Published var skipsSkills = false
    /// Nil keeps Hermes' launch default.
    @Published var primary: BotRuntimeConfig.ModelRef?
    @Published var fallbacks: [BotRuntimeConfig.ModelRef] = []
    @Published private(set) var modelChoices: [(provider: String, models: [String])] = []
    @Published var modelConfirmation: String?
    @Published private(set) var modelError: String?
    @Published private(set) var isSettingModel = false
    /// Set once the bot exists and its model is settled; views open or dismiss on it.
    @Published private(set) var finished: BotSummary?
    /// A bot whose model step failed; Create retries only that step.
    private var created: BotSummary?
    private var pendingRoleProfileID: String?
    private var acceptedProfileID: String?
    private var creationClientID: ObjectIdentifier?
    private var admissionUnconfirmed = false

    var slug: String { BotCreationSheet.profileSlug(from: name) }

    func isTaken(in model: BotModeModel) -> Bool { created == nil && model.bots.contains { $0.id == slug } }

    func canCreate(in model: BotModeModel) -> Bool {
        guard !admissionUnconfirmed else { return false }
        if let creationClientID {
            guard let client = model.integrationClient, ObjectIdentifier(client) == creationClientID else {
                return false
            }
        }
        if let pendingRoleProfileID {
            return model.partialCreatedBotID == pendingRoleProfileID && !model.isCreatingBot && !isSettingModel
        }
        if acceptedProfileID != nil { return !model.isCreatingBot && !isSettingModel }
        return BotCreationSheet.isValidProfileName(slug) && !isTaken(in: model) && !model.isCreatingBot
            && !isSettingModel
    }

    func loadModels(_ model: BotModeModel) async {
        modelChoices = await model.newBotModelOptions(cloneFrom: cloneFrom)
        let offered = { (ref: BotRuntimeConfig.ModelRef) in
            self.modelChoices.contains { $0.provider == ref.provider && $0.models.contains(ref.model) }
        }
        if let primary, !offered(primary) { self.primary = nil }
        fallbacks.removeAll { !offered($0) }
    }

    func create(_ model: BotModeModel) async {
        guard canCreate(in: model) else { return }
        if created == nil {
            let id = pendingRoleProfileID ?? acceptedProfileID ?? slug
            if pendingRoleProfileID != nil {
                guard await model.finishBotRole(profileID: id, title: role) else { return }
                pendingRoleProfileID = nil
                acceptedProfileID = id
            } else if acceptedProfileID != nil {
                await model.refreshNow(force: true)
            } else {
                creationClientID = model.integrationClient.map(ObjectIdentifier.init)
                let accepted = await model.createBot(
                    name: id, title: role, description: purpose, cloneFrom: cloneFrom.isEmpty ? nil : cloneFrom,
                    skipsSkills: skipsSkills)
                if !accepted {
                    pendingRoleProfileID = model.partialCreatedBotID
                    admissionUnconfirmed = model.creationAdmissionUnconfirmed
                    return
                }
                acceptedProfileID = id
            }
            guard let bot = model.bots.first(where: { $0.id == id }) else {
                model.botCreationError =
                    "Created \(id), but the roster could not confirm it. Retry to refresh the roster."
                return
            }
            model.botCreationError = nil
            created = bot
        }
        await applyModel(model, confirm: false)
    }

    func applyModel(_ model: BotModeModel, confirm: Bool) async {
        guard let bot = created else { return }
        isSettingModel = true
        defer { isSettingModel = false }
        if let primary {
            switch await model.setModel(
                profileID: bot.id, provider: primary.provider, model: primary.model, confirm: confirm)
            {
            case .applied: break
            case .needsConfirmation(let message):
                modelConfirmation = message
                return
            case .failed(let message):
                modelError = "Created \(bot.id), but its model was not set. \(message)"
                return
            }
        }
        await applyFallbacks(model, to: bot)
    }

    /// Declining an expensive model keeps the new bot on the default.
    func keepDefaultModel(_ model: BotModeModel) async {
        guard let bot = created else { return }
        primary = nil
        await applyFallbacks(model, to: bot)
    }

    private func applyFallbacks(_ model: BotModeModel, to bot: BotSummary) async {
        if !fallbacks.isEmpty, let message = await model.setFallbacks(fallbacks, for: bot) {
            modelError = "Created \(bot.id), but its fallbacks were not set. \(message)"
            return
        }
        finished = model.bots.first { $0.id == bot.id } ?? bot
    }
}

/// The New Bot fields, shared by `BotCreationSheet` and `BotCreationPage`.
struct BotCreationFields: View {
    @ObservedObject var draft: BotCreationDraft
    @ObservedObject var model: BotModeModel
    @State private var showsAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            labeledField("Name", hint: draft.slug.isEmpty || draft.slug == draft.name ? nil : "Profile \(draft.slug)") {
                DockTextField("e.g. Trip Planner", text: $draft.name)
                    .textFieldStyle(.dockGlass)
            }
            if draft.isTaken(in: model) {
                ModalNote(text: "A bot named \(draft.slug) already exists.", icon: .warning, tone: .dockWarning)
            } else if !draft.name.isEmpty && draft.slug.isEmpty {
                ModalNote(text: "Use at least one letter or number.", icon: .warning, tone: .dockWarning)
            }
            BotIdentityFields(role: $draft.role, purpose: $draft.purpose)
            labeledField("Model") {
                BotModelCard(
                    choices: draft.modelChoices, primary: $draft.primary, unsetTitle: "Hermes default",
                    fallbacks: $draft.fallbacks)
            }
            DisclosureGroup(isExpanded: $showsAdvanced) {
                VStack(alignment: .leading, spacing: 10) {
                    DockMenuPicker(
                        "Clone from", title: model.bots.first { $0.id == draft.cloneFrom }?.name ?? "Fresh profile",
                        selection: $draft.cloneFrom
                    ) {
                        DockMenuOption("Fresh profile", value: "")
                        ForEach(model.bots.filter { !$0.isDefault }) { DockMenuOption(bot: $0) }
                    }
                    Toggle("Start without bundled skills", isOn: $draft.skipsSkills)
                        .toggleStyle(.dockCheckbox)
                }
                .dockPadding(.top, 8)
            } label: {
                Text("Advanced")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            .disclosureGroupStyle(DockDisclosureGroupStyle())
            if let error = draft.modelError ?? model.botCreationError {
                ModalNote(text: error, icon: .warning, tone: .dockWarning)
            }
        }
        .task(id: draft.cloneFrom) { await draft.loadModels(model) }
        .onDisappear { model.botCreationError = nil }
        .alert(
            "Confirm Model",
            isPresented: Binding(
                get: { draft.modelConfirmation != nil }, set: { if !$0 { draft.modelConfirmation = nil } })
        ) {
            Button("Keep Default", role: .cancel) { Task { await draft.keepDefaultModel(model) } }
            Button("Use This Model") { Task { await draft.applyModel(model, confirm: true) } }
        } message: {
            Text(draft.modelConfirmation ?? "")
        }
    }
}

/// Settings › Bots' New Bot modal. The body scrolls so the header and footer
/// stay on screen in a short window.
struct BotCreationSheet: View {
    @ObservedObject var model: BotModeModel
    let roster: [BotSummary]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft = BotCreationDraft()

    static func isValidProfileName(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 64
            && value.allSatisfy { ($0.isLetter && $0.isLowercase) || $0.isNumber || "-_".contains($0) }
    }

    /// A Hermes profile id from a display name: "Trip Planner!" → "trip-planner".
    static func profileSlug(from name: String) -> String {
        let words = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber || "_".contains($0))) }
        return String(words.joined(separator: "-").prefix(64))
    }

    var body: some View {
        DockModal(
            badge: AnyView(BotFaceMark(id: draft.slug.isEmpty ? "new-bot" : draft.slug, size: 32, animated: true)),
            title: "New Bot", subtitle: "A Hermes profile with its own identity and skills.", width: 460,
            contentPadding: 0
        ) {
            ScrollView {
                BotCreationFields(draft: draft, model: model).dockPadding(20)
            }
            .frame(minHeight: 160, idealHeight: 400, maxHeight: 400)
        } footer: {
            modalActions(
                primaryTitle: "Create Bot", pendingTitle: "Creating…", isDisabled: !draft.canCreate(in: model),
                isPending: model.isCreatingBot || draft.isSettingModel, onCancel: { dismiss() }
            ) {
                Task { await draft.create(model) }
            }
        }
        .onChange(of: draft.finished?.id) { _, id in if id != nil { dismiss() } }
    }
}

/// New Bot in the Bots page's chat area: a live face preview over the shared form.
struct BotCreationPage: View {
    @ObservedObject var model: BotModeModel
    let onCreated: (BotSummary) -> Void
    let onCancel: () -> Void
    @StateObject private var draft = BotCreationDraft()

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                BotFaceMark(id: draft.slug.isEmpty ? "new-bot" : draft.slug, size: 96, animated: true)
                    .animation(.spring(response: 0.35, dampingFraction: 0.7), value: draft.slug)
                BotCreationFields(draft: draft, model: model)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.dockSecondary)
                        .keyboardShortcut(.cancelAction)
                    Button(model.isCreatingBot || draft.isSettingModel ? "Creating…" : "Create Bot") {
                        Task { await draft.create(model) }
                    }
                    .buttonStyle(.dockPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!draft.canCreate(in: model))
                }
                .dockButtonSize(.compact)
            }
            .frame(maxWidth: 440)
            .dockPadding(.horizontal, 24)
            .dockPadding(.vertical, 40)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: draft.finished?.id) { _, _ in if let bot = draft.finished { onCreated(bot) } }
    }
}

/// Displays the Dock's retained records for explicit work dispatched to one
/// Bot. Hermes does not provide a full activity-feed contract here, so this
/// deliberately does not present chat previews as a complete audit trail.
private struct BotActivityHistorySheet: View {
    let bot: BotSummary
    let runtime: DockModel
    let onOpenChat: () -> Void
    @State private var records: [BotActivityRecord] = []

    var body: some View {
        DockModal(
            title: "\(bot.name) activity", subtitle: "Work Herm dispatched to this Bot",
            width: nil, contentPadding: 0
        ) {
            if records.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("No recorded Bot activity")
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                    Text("Herm has not dispatched work to \(bot.name) in the retained session history.")
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .dockPadding(DockLayout.contentInset)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(records) { record in
                            activityRow(record)
                            if record.id != records.last?.id {
                                Divider().overlay(Color.dockBorderLight)
                            }
                        }
                    }
                    .dockPadding(.horizontal, DockLayout.contentInset)
                }
            }
        } footer: {
            Spacer()
            Button("Open Chat", action: onOpenChat)
                .buttonStyle(.dockPrimary)
        }
        .frame(minWidth: 500, minHeight: 360)
        .onReceive(runtime.$botActivityBySessionID) { bySession in
            records = bySession.values.flatMap { $0 }
                .filter { $0.botID == bot.id && !$0.isKanbanReference }
                .sorted {
                    $0.updatedAt == $1.updatedAt ? $0.id > $1.id : $0.updatedAt > $1.updatedAt
                }
        }
    }

    private func activityRow(_ record: BotActivityRecord) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Circle()
                .fill(statusColor(for: record.state))
                .frame(width: 7, height: 7)
                .dockPadding(.top, 6)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text(record.state.label.uppercased())
                        .dockFont(.compactStatus, weight: .semibold, design: .monospaced)
                        .foregroundStyle(statusColor(for: record.state))
                    Spacer(minLength: 8)
                    Text(record.updatedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                        .foregroundStyle(Color.dockMetadataText)
                }
                Text(record.summary)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockPrimaryText)
                    .textSelection(.enabled)
                if let result = record.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
                    Text(result)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
            }
        }
        .dockPadding(.vertical, 10)
    }

    private func statusColor(for state: BotActivityState) -> Color {
        switch state {
        case .completed: Color.dockSuccess
        case .failed: Color.dockDestructive
        case .canceled: Color.dockMetadataText
        case .queued: DockStatusTone.queued.color
        case .working: DockStatusTone.working.color
        case .waiting: DockStatusTone.attention.color
        }
    }
}

enum BotRosterActivityFilter: String, CaseIterable, Identifiable {
    case all
    case active
    case working

    var id: Self { self }
    var title: String { rawValue.capitalized }

    func includes(_ bot: BotSummary, board: BotActivityBoard) -> Bool {
        switch self {
        case .all: true
        case .active: bot.isRecentlyActive || board.isBusy(bot.id)
        case .working: board.isBusy(bot.id)
        }
    }
}

enum BotRosterRowLayout {
    static let minimumCardWidth: CGFloat = 280
    static let columnSpacing: CGFloat = 12

    static func columnCount(contentWidth: CGFloat) -> Int {
        if contentWidth >= 900 { return 3 }
        if contentWidth >= 600 { return 2 }
        return 1
    }
}

private enum BotRosterGrid {
    static func columns(for contentWidth: CGFloat) -> [GridItem] {
        Array(
            repeating: GridItem(
                .flexible(minimum: BotRosterRowLayout.minimumCardWidth), spacing: BotRosterRowLayout.columnSpacing),
            count: BotRosterRowLayout.columnCount(contentWidth: contentWidth)
        )
    }
}

struct BotRosterMetadata: Equatable {
    let model: String?
    let lastActive: String?

    var values: [String] {
        [model, lastActive]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

struct SessionNavBotRow: View, Equatable {
    let bot: BotSummary
    let avatarData: Data?
    var runtime: BotRuntimeConfig?
    var counts: BotCapabilityCounts?
    var isSelected = false
    let onSelect: () -> Void
    let gateway: GatewayPagePicker.Option?
    var onOpenChat: (() -> Void)?
    var onOpenRecentSession: (() -> Void)?
    var onEdit: (() -> Void)?
    var onShowActivity: (() -> Void)?
    var onDuplicate: (() -> Void)?
    var onToggleHidden: (() -> Void)?
    var onDelete: (() -> Void)?
    var canDelete = false
    var isDeleting = false
    @FocusState private var isFocused: Bool
    @State private var isHovering = false
    @Environment(\.botActivityPresentation) private var activityPresentation
    @Environment(\.botActivity) private var board

    init(
        bot: BotSummary, avatarData: Data? = nil, runtime: BotRuntimeConfig? = nil, counts: BotCapabilityCounts? = nil,
        isSelected: Bool = false, gateway: GatewayPagePicker.Option? = nil, onSelect: @escaping () -> Void,
        onOpenChat: (() -> Void)? = nil,
        onOpenRecentSession: (() -> Void)? = nil, onEdit: (() -> Void)? = nil, onShowActivity: (() -> Void)? = nil,
        onDuplicate: (() -> Void)? = nil, onToggleHidden: (() -> Void)? = nil, onDelete: (() -> Void)? = nil,
        canDelete: Bool = false, isDeleting: Bool = false
    ) {
        self.bot = bot
        self.avatarData = avatarData
        self.runtime = runtime
        self.counts = counts
        self.isSelected = isSelected
        self.gateway = gateway
        self.onSelect = onSelect
        self.onOpenChat = onOpenChat
        self.onOpenRecentSession = onOpenRecentSession
        self.onEdit = onEdit
        self.onShowActivity = onShowActivity
        self.onDuplicate = onDuplicate
        self.onToggleHidden = onToggleHidden
        self.onDelete = onDelete
        self.canDelete = canDelete
        self.isDeleting = isDeleting
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bot == rhs.bot && lhs.avatarData == rhs.avatarData && lhs.runtime == rhs.runtime && lhs.counts == rhs.counts
            && lhs.gateway == rhs.gateway && lhs.isSelected == rhs.isSelected && lhs.canDelete == rhs.canDelete
            && lhs.isDeleting == rhs.isDeleting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                BotAvatarView(bot: bot, imageData: avatarData, size: 44)
                identity
                    .frame(maxWidth: .infinity, alignment: .leading)
                actions
            }
            activity
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            footer
            runtimeDetails
        }
        .dockPadding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(rowBackground)
        .disabled(isDeleting)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .dockHoverable().dockTapAction(perform: onSelect)
        .onKeyPress(.return) {
            onSelect()
            return .handled
        }
        .onKeyPress(.space) {
            onSelect()
            return .handled
        }
        .focusable()
        .focused($isFocused)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(bot.isHidden ? "Hidden Bots cannot be selected" : "Switches the active Bot")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .dockContextMenu {
            Button("Open Chat") { onOpenChat?() }
            if let onOpenRecentSession {
                Button("Open Recent Session", action: onOpenRecentSession)
            }
            Button("Show Activity") { onShowActivity?() }
            Button("Edit Profile…") { onEdit?() }
            Button("Duplicate…") { onDuplicate?() }
            Divider()
            Button(bot.isHidden ? "Unhide Bot" : "Hide Bot") { onToggleHidden?() }
            deleteAction
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(gateway.map { "\(bot.name) Bot on \($0.name)" } ?? "\(bot.name) Bot")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(bot.name)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(bot.isHidden ? Color.dockSecondaryText : Color.dockPrimaryText)
                    .lineLimit(1)
                if isSelected { chip("Selected", color: Color.dockAccent) }
                if bot.isDefault { chip("Default", color: Color.dockMetadataText) }
                if bot.isHidden { chip("Hidden", color: Color.dockMetadataText) }
            }
            HStack(spacing: 6) {
                Text(BotRosterPresentation.role(for: bot))
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(1)
                if let gateway {
                    GatewaySessionPill(name: gateway.name, isLocal: gateway.isLocal)
                }
            }
        }
    }

    /// Config and counts retain their slot while the runtime inventory loads.
    private var runtimeDetails: some View {
        HStack(spacing: 6) {
            if let effort = runtime?.reasoningEffort {
                Text("Thinking \(effort.capitalized)")
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let counts {
                Text(counts.label)
                    .lineLimit(1)
                    .help(counts.label)
            }
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockMetadataText)
        .frame(height: 18)
    }

    private var modelHelp: String {
        var lines = [bot.provider, modelLabel].compactMap { $0 }
        if let runtime {
            lines += runtime.fallbacks.map { "Fallback: \($0.provider) / \($0.model)" }
        }
        return lines.joined(separator: "\n")
    }

    /// The shared board's status; the roster flags only outside a Herm root.
    private var status: BotActivityStatus {
        (activityPresentation?.board ?? board)?.status(of: bot.id) ?? (bot.isWorkingNow ? .working : .idle)
    }
    private var isBusy: Bool { status >= .working }
    private var isActive: Bool { isBusy || bot.isRecentlyActive }

    private var activity: some View {
        Text(BotRosterPresentation.activity(for: bot))
            .dockFont(.body)
            .foregroundStyle(bot.recentSession == nil && !isActive ? Color.dockMetadataText : Color.dockSecondaryText)
            .lineLimit(2)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if let modelLabel {
                ProviderLabel(
                    bot.provider, title: [bot.provider, modelLabel].compactMap { $0 }.joined(separator: " · ")
                )
                .foregroundStyle(Color.dockSecondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(modelHelp)
            }
            Spacer(minLength: 8)
            if status == .blocked {
                DockActivityIndicator(state: .approval, role: .compact)
            } else if isActive {
                DockActivityIndicator(state: .running, role: .compact)
            }
            Group {
                if status == .blocked {
                    Text("Waiting on you")
                } else if isBusy {
                    Text("Working")
                } else if let lastActive = bot.lastActive {
                    Text(lastActive, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                } else {
                    Text("Never active")
                }
            }
            .foregroundStyle(isActive ? Color.dockAccent : Color.dockMetadataText)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
        .dockFont(.metadata)
    }

    private func chip(_ text: String, color: Color, monospaced: Bool = false) -> some View {
        Text(text)
            .dockFont(.compactStatus, weight: .medium, design: monospaced ? .monospaced : .default)
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .dockPill(tint: color)
    }

    private var modelLabel: String? {
        let model = bot.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return model.isEmpty ? nil : model
    }

    @ViewBuilder
    private var deleteAction: some View {
        if let onDelete {
            Button(isDeleting ? "Deleting…" : "Delete Bot…", role: .destructive, action: onDelete)
                .disabled(!canDelete)
                .help(
                    bot.isDefault || bot.id.lowercased() == "default"
                        ? "The default Bot cannot be deleted" : "Permanently delete this Hermes profile and its data")
        }
    }

    private var actions: some View {
        DockMenu {
            Button("Open Chat", icon: .chatText) { onOpenChat?() }
            if let onOpenRecentSession {
                Button("Open Recent Session", icon: .clock, action: onOpenRecentSession)
            }
            Button("Show Activity", icon: .clockCounterClockwise) { onShowActivity?() }
            Button("Edit Profile…", icon: .gear) { onEdit?() }
            Button("Duplicate…", icon: .copy) { onDuplicate?() }
            Divider()
            Button(bot.isHidden ? "Unhide Bot" : "Hide Bot", icon: bot.isHidden ? .eye : .eyeSlash) {
                onToggleHidden?()
            }
            deleteAction
        } label: {
            Group {
                if isDeleting { DockLoadingIndicator().controlSize(.small) } else { DockIcon(.dotsThree) }
            }
            .dockFont(.conversation, weight: .medium)
            .foregroundStyle(Color.dockSecondaryText)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .dockHitTarget()
        .help("More actions for \(bot.name)")
        .accessibilityLabel("More actions for \(bot.name)")
        .foregroundStyle(Color.dockSecondaryText)
    }

    private var rowBackground: some View {
        DockThemeShape(cornerRadius: DockLayout.controlRadius)
            .dockSurfaceFill(
                isHovering || isFocused ? Color.dockSurface4 : Color.dockSurface2,
                stroke: isFocused || isSelected ? Color.dockAccent : Color.dockBorderLight,
                lineWidth: isFocused || isSelected ? 1.5 : DockLayout.hairline,
                strokeOnGlass: isFocused || isSelected)
    }

}

/// Live preview for Generate Avatars: the exact Hermes faces it will save,
/// or shuffleable samples when every Bot already has one. Hover a face to
/// set it working; click a sample for a new one. Opens on click and offers
/// the two generate modes.
private struct BotAvatarGeneratorTip: View {
    let pending: [BotSummary]
    let onFillMissing: () -> Void
    let onRegenerateAll: () -> Void
    @State private var samples = (0..<4).map { _ in UUID().uuidString }
    @State private var hovered: String?

    var body: some View {
        let faces =
            pending.isEmpty
            ? samples.map { ($0, nil as String?) } : pending.prefix(4).map { ($0.id, Optional($0.name)) }
        VStack(alignment: .leading, spacing: 10) {
            Text("Herm faces for your Bots")
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            HStack(spacing: 12) {
                ForEach(faces, id: \.0) { id, name in
                    VStack(spacing: 4) {
                        BotFaceMark(id: id, size: 48, mood: hovered == id ? .happy : .idle)
                            .onHover { hovered = $0 ? id : (hovered == id ? nil : hovered) }
                            .dockTapAction {
                                guard pending.isEmpty, let i = samples.firstIndex(of: id) else { return }
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.6)) {
                                    samples[i] = UUID().uuidString
                                }
                            }
                            .transition(.scale.combined(with: .opacity))
                        if let name {
                            Text(name).dockFont(.compactStatus, weight: .regular).foregroundStyle(
                                Color.dockSecondaryText
                            ).lineLimit(1)
                        }
                    }
                    .frame(width: 56)
                }
            }
            Text(
                pending.isEmpty
                    ? "Faces blink and glance, and a star orbits them while their Bot works. Click a sample to shuffle."
                    : "Faces blink and glance, and a star orbits them while their Bot works."
            )
            .dockFont(.metadata)
            .foregroundStyle(Color.dockSecondaryText)
            .fixedSize(horizontal: false, vertical: true)
            Label("Uploaded images stay still. Animations only work on Herm faces.", icon: .info)
                .dockFont(.compactStatus, weight: .regular)
                .foregroundStyle(Color.dockMetadataText)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(spacing: 6) {
                BotAvatarOptionCard(
                    title: "Fill Missing",
                    detail: pending.isEmpty
                        ? "Every Bot already has an avatar." : "Only Bots still using the placeholder.",
                    icon: .userCirclePlus, badge: pending.isEmpty ? nil : "\(pending.count)",
                    done: pending.isEmpty, action: onFillMissing)
                BotAvatarOptionCard(
                    title: "Regenerate All", detail: "Replace every avatar so all Bots match and animate.",
                    icon: .arrowsClockwise, action: onRegenerateAll)
            }
        }
        .dockPadding(14)
        .frame(width: 280, alignment: .leading)
    }
}

/// One Generate Avatars mode: icon tile, title and detail, with a count badge
/// or an "All set" check when there is nothing left to do.
private struct BotAvatarOptionCard: View {
    let title: String
    let detail: String
    let icon: Ph
    var badge: String?
    var done = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                DockIcon(icon, size: 14, color: done ? .dockMetadataText : .dockAccent)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(done ? Color.dockSurface4 : Color.dockAccent.opacity(hovering ? 0.22 : 0.14))
                    )
                    .rotationEffect(.degrees(hovering && !done ? (icon == .arrowsClockwise ? 90 : 12) : 0))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title).dockFont(.body, weight: .semibold)
                            .foregroundStyle(done ? Color.dockSecondaryText : Color.dockPrimaryText)
                        if let badge {
                            Text(badge).dockFont(.compactStatus, weight: .semibold, design: .rounded)
                                .foregroundStyle(Color.dockAccent)
                                .dockPill(tint: .dockAccent)
                        }
                    }
                    Text(detail).dockFont(.compactStatus, weight: .regular).foregroundStyle(Color.dockSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if done {
                    DockIconLabel("All set", icon: .check)
                        .dockFont(.compactStatus, weight: .medium)
                        .foregroundStyle(Color.dockSuccess)
                } else {
                    DockIcon(.caretRight, size: 10, color: .dockMetadataText)
                        .offset(x: hovering ? 2 : 0)
                }
            }
            .dockPadding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
                    .fill(hovering && !done ? Color.dockSurface6.opacity(0.8) : Color.dockSurface2.opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
                    .stroke(
                        hovering && !done ? Color.dockAccent.opacity(0.5) : Color.dockBorderLight,
                        lineWidth: DockLayout.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(done)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: hovering)
        .accessibilityHint(detail)
    }
}
