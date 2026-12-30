import SwiftUI

/// Changes the read/write owner of a page without switching any connection.
struct GatewayPagePicker: View {
    struct Option: Equatable {
        let id: String?
        let name: String
        var isLocal = false
        var isAll = false

        static var all: Self { .init(id: nil, name: "All", isAll: true) }

        var icon: Ph {
            if isAll { return .stack }
            return isLocal ? .desktop : .globe
        }

        var title: String { isAll ? "All gateways" : name }
    }

    let options: [Option]
    @Binding var selection: String?

    private var currentOption: Option? { options.first { $0.id == selection } ?? options.first }
    private var filterHelp: String {
        currentOption.map { "Filter by gateway · \($0.title)" } ?? "Filter by gateway"
    }

    var body: some View { trigger(reservedTitles: []) }

    var sidebarTrigger: some View { trigger(reservedTitles: options.map(\.title), quietChip: true) }

    private func trigger(reservedTitles: [String], quietChip: Bool = false) -> some View {
        DockMenuPicker(
            title: currentOption?.title ?? "Gateway", selection: $selection,
            leading: currentOption.map { AnyView(gatewayIcon($0)) }, maxTitleWidth: quietChip ? 118 : 138,
            reservedTitles: reservedTitles, quietChip: quietChip
        ) {
            optionRows
        }
        .help(filterHelp)
        .accessibilityLabel("Filter by gateway")
        .accessibilityValue(currentOption?.title ?? "")
    }

    func compactScope(style: DockThemePalette) -> some View {
        DockMenu {
            DockMenuChoices(selection: $selection) { optionRows }
        } label: {
            if let option = currentOption, !option.isAll {
                HStack(spacing: 4) {
                    DockIcon(option.icon, size: 15)
                    Text(option.title)
                        .dockFont(.metadata, weight: .medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 70)
                }
                .foregroundStyle(style.primaryText)
                .dockPadding(.horizontal, 6)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            } else {
                DockIconButtonLabel(icon: .stack, hasBackground: false, size: 32, style: style)
            }
        }
        .help(filterHelp).accessibilityLabel("Filter by gateway").accessibilityValue(currentOption?.title ?? "")
    }

    func railTrigger(style: DockThemePalette, isSelected: Bool) -> some View {
        DockMenu {
            DockMenuChoices(selection: $selection) { optionRows }
        } label: {
            VStack(spacing: 2) {
                DockIcon(currentOption?.icon ?? .stack, size: 20, color: style.primaryText)
                Text("All").dockFont(.compactStatus, weight: .semibold)
            }
            .foregroundStyle(style.primaryText)
            .frame(width: DockBotRailMetrics.rowSize, height: DockBotRailMetrics.rowSize)
            .dockSelectionBackground(
                DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius), active: isSelected,
                fill: style.selectedFill, allowsInvert: false, theme: style.theme
            )
        }
        .help(filterHelp)
        .accessibilityLabel("Filter by gateway")
        .accessibilityValue(currentOption?.title ?? "")
    }

    var filterButton: some View {
        DockMenu {
            DockMenuChoices(selection: $selection) { optionRows }
        } label: {
            DockIconButtonLabel(icon: .funnelSimple, isProminent: selection != nil)
        }
        .fixedSize()
        .help(filterHelp)
        .accessibilityLabel("Filter by gateway")
        .accessibilityValue(currentOption?.title ?? "")
    }

    private var optionRows: some View {
        ForEach(options, id: \.id) {
            DockMenuOption($0.title, value: $0.id, leading: AnyView(gatewayIcon($0)))
        }
    }

    private func gatewayIcon(_ option: Option) -> some View {
        DockIcon(option.icon, size: 13, color: .dockSecondaryText)
    }
}

extension ControlTab {
    var usesGatewayScope: Bool {
        switch self {
        case .usage, .quota, .automations, .kanban, .tasks, .projects, .search, .calendar, .officePreview, .core: true
        case .changes, .integrations: false
        }
    }
}

/// Each report section owns its data and account actions, even for identical provider names.
struct GatewayReportSource: Identifiable {
    let id: String
    let name: String
    let control: ControlCenterModel

    /// Replacing a transport keeps the gateway selection but starts a new report lifetime.
    struct ReportID: Hashable {
        let gateway: String
        let owner: ObjectIdentifier
    }

    var reportID: ReportID { ReportID(gateway: id, owner: ObjectIdentifier(control)) }

    @MainActor var option: GatewayPagePicker.Option {
        .init(id: id, name: name, isLocal: control.usesMacSources)
    }

    static func visible(_ sources: [Self], selection: String?) -> [Self] {
        guard let selected = sources.first(where: { $0.id == selection }) else { return sources }
        return [selected]
    }

    @MainActor static func macControl(in sources: [Self], fallback: ControlCenterModel) -> ControlCenterModel? {
        if sources.isEmpty { return fallback.usesMacSources ? fallback : nil }
        return sources.first(where: { $0.control.usesMacSources })?.control
    }
}

struct GatewayReportSection<Content: View>: View {
    let control: ControlCenterModel
    let title: String?
    @ViewBuilder let content: (ControlCenterModel) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { DockSectionLabel(title: title) }
            content(control)
        }
    }
}

struct GatewaySearchResults<Content: View>: View {
    let control: ControlCenterModel
    let query: String
    @ViewBuilder let content: ([ControlSearchResult], Bool) -> Content
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var generation: UUID?
    @State private var results: [ControlSearchResult] = []
    @State private var searching = false

    var body: some View {
        content(results, searching)
            .onReceive(control.$searchResults.removeDuplicates()) { results = $0 }
            .onReceive(control.$isSearching.removeDuplicates()) { searching = $0 }
            .onChange(of: hostVisible ? query : nil, initial: true) { _, value in
                if let value {
                    control.search(value)
                    generation = control.searchGeneration
                } else {
                    control.cancelSearch(ifCurrent: generation)
                }
            }
            .onDisappear { control.cancelSearch(ifCurrent: generation) }
    }
}
