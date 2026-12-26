import SwiftUI

/// The Status bar settings page: the master switch, every item by group, and
/// how the bar behaves. Unavailable items say why instead of hiding.
struct WorkspaceStatusBarSettings: View {
    @ObservedObject private var preferences = StatusBarPreferences.shared
    @ObservedObject private var gateways = GatewayConnectionStore.shared

    @State private var enabledOnly = false
    var compact = false

    var body: some View {
        if compact {
            quickHeader
            ScrollView {
                VStack(alignment: .leading, spacing: DockSpacing.section) {
                    groups
                    behavior
                }
                .dockPadding(DockSpacing.section)
            }
        } else {
            master
            groups
            behavior
        }
    }

    private var quickHeader: some View {
        VStack(spacing: DockSpacing.control) {
            HStack {
                Text("Show status bar").dockFont(.navigation, weight: .semibold)
                Spacer()
                Toggle(isOn: $preferences.isEnabled) { EmptyView() }.switchStyle()
                    .accessibilityLabel("Show status bar")
            }
            HStack {
                Text("\(preferences.enabledItems.count) of \(StatusBarItem.allCases.count) enabled")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).monospacedDigit()
                Spacer()
                Button(enabledOnly ? "Show all" : "Enabled only") { enabledOnly.toggle() }
                    .buttonStyle(.dockSecondary)
            }
        }
        .dockPadding(.horizontal, DockSpacing.section)
        .dockPadding(.top, DockSpacing.group)
    }

    private var master: some View {
        SettingsSection(
            title: "Status bar",
            subtitle:
                "Items appear as data becomes available. Open +N to see more in narrow windows.",
            tint: .dockAccent
        ) {
            SettingsPreferenceRow(title: "Show status bar", detail: "Along the bottom edge of the workspace window") {
                Toggle(isOn: $preferences.isEnabled) { EmptyView() }.switchStyle()
                    .accessibilityLabel("Show status bar")
            }
        }
    }

    private var groups: some View {
        ForEach(StatusBarItem.Group.allCases, id: \.self) { group in
            let items = StatusBarItem.allCases.filter { $0.group == group && (!enabledOnly || preferences.isOn($0)) }
            if !items.isEmpty {
                if compact {
                    VStack(alignment: .leading, spacing: DockSpacing.micro) {
                        Text(group.rawValue).dockFont(.rowTitle, weight: .semibold)
                            .foregroundStyle(Color.dockSecondaryText).accessibilityAddTraits(.isHeader)
                        Color.dockBorder.frame(height: DockLayout.hairline)
                        ForEach(items) { item in itemRow(item) }
                    }
                } else {
                    SettingsSection(title: group.rawValue, subtitle: "", tint: .dockAccent) {
                        ForEach(items) { item in itemRow(item) }
                    }
                }
            }
        }
    }

    private var behavior: some View {
        SettingsSection(title: "Behavior", subtitle: "", tint: .dockAccent) {
            SettingsPreferenceRow(title: "Show in floating panel", detail: "Show the status bar when space allows") {
                Toggle(isOn: $preferences.showsInFloating) { EmptyView() }.switchStyle()
                    .accessibilityLabel("Show in floating panel")
            }
            SettingsPreferenceRow(title: "Summary when you come back", detail: "What changed while you were idle") {
                DockMenuPicker(
                    title: preferences.returnSummaryMinutes == 0
                        ? "Off" : "After \(preferences.returnSummaryMinutes) min",
                    selection: $preferences.returnSummaryMinutes
                ) {
                    DockMenuOption("Off", value: 0)
                    ForEach([5, 15, 30, 60], id: \.self) { DockMenuOption("After \($0) min", value: $0) }
                }
            }
        }
    }

    private func itemRow(_ item: StatusBarItem) -> some View {
        let access = BackendReach.access(item.resource, mode: gateways.selected.mode)
        return HStack(spacing: DockSpacing.control) {
            DockIcon(item.icon, size: 15, color: .dockSecondaryText).accessibilityHidden(true)
            if compact && access.isAvailable {
                Text(item.title).dockFont(.body).foregroundStyle(Color.dockPrimaryText)
                Spacer(minLength: DockSpacing.micro)
                controls(item, available: true)
            } else {
                SettingsPreferenceRow(title: item.title, detail: access.reason ?? item.detail) {
                    controls(item, available: access.isAvailable)
                }
            }
        }
        .frame(minHeight: 30)
        .help(access.reason ?? item.detail)
        .accessibilityHint(access.reason ?? item.detail)
        .opacity(access.isAvailable ? 1 : 0.55)
    }

    @ViewBuilder private func controls(_ item: StatusBarItem, available: Bool) -> some View {
        if item == .stalled {
            DockMenuPicker(title: "After \(preferences.stalledMinutes) min", selection: $preferences.stalledMinutes) {
                ForEach([2, 5, 10, 20], id: \.self) { DockMenuOption("After \($0) min", value: $0) }
            }
            .disabled(!preferences.isOn(item))
        }
        if item.isLocked {
            Text("Always on").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).dockPill()
        } else {
            Toggle(isOn: preferences.binding(for: item)) {
                EmptyView()
            }
            .switchStyle()
            .disabled(!available)
            .accessibilityLabel(item.title)
        }
    }

    struct QuickMenu: View {
        var body: some View {
            VStack(spacing: DockSpacing.control) {
                WorkspaceStatusBarSettings(compact: true)
            }
            .frame(width: 400, height: 440)
        }
    }
}

extension Toggle {
    @MainActor
    fileprivate func switchStyle() -> some View {
        toggleStyle(.dockSwitch).controlSize(.small).tint(Color.dockAccent)
    }
}
