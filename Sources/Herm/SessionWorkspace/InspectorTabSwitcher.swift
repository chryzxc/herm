import SwiftUI

struct InspectorTabSwitcher: ViewModifier {
    let tabs: [SessionInspectorTabItem]
    let workspace: String
    @Environment(\.dockHostVisible) private var visible
    @State private var recent: [String] = []
    @State private var candidate: String?
    @State private var origin = WorkspaceFocusReturn()
    @FocusState private var focused: Bool

    private var ordered: [SessionInspectorTabItem] {
        recent.compactMap { id in tabs.first { $0.id == id } } + tabs.filter { !recent.contains($0.id) }
    }

    private func move(_ delta: Int) {
        let list = ordered
        guard !list.isEmpty else { return }
        let index = list.firstIndex { $0.id == candidate } ?? 0
        candidate = list[(index + delta + list.count) % list.count].id
    }

    func body(content: Content) -> some View {
        content
            .background(
                WorkspaceRegion(kind: .inspector, visible: visible) {
                    origin.capture()
                    move(1)
                }
            )
            .onChange(of: tabs.first(where: \.isSelected)?.id, initial: true) { _, id in
                guard let id else { return }
                recent = [id] + recent.filter { old in old != id && tabs.contains { $0.id == old } }
            }
            .onChange(of: workspace) { _, _ in
                recent = tabs.filter(\.isSelected).map(\.id)
                candidate = nil
            }
            .onChange(of: visible) { if !visible { candidate = nil } }
            .dockPopover(isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } })) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Switch tabs").dockFont(.body, weight: .semibold)
                    if let item = tabs.first(where: { $0.id == candidate }) {
                        InspectorTabPreview(tab: item)
                            .dockPadding(8).dockWell(.sunken)
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 2) {
                                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, tab in
                                    Button {
                                        candidate = nil
                                        tab.select()
                                    } label: {
                                        HStack {
                                            DockIcon(tab.icon)
                                            Text(
                                                tab.safeTitle
                                                    ?? (tab.miniature == .concealed
                                                        ? "Private tab \(index + 1)" : tab.title)
                                            )
                                            .lineLimit(1)
                                            Spacer()
                                            if candidate == tab.id { DockIcon(.check) }
                                        }.dockPadding(6).contentShape(Rectangle())
                                    }.buttonStyle(.dockHover).id(tab.id)
                                }
                            }
                        }.frame(maxHeight: 240)
                            .onChange(of: candidate) { if let candidate { proxy.scrollTo(candidate) } }
                    }
                    Text("↑ ↓ to cycle · Return to open · Esc to cancel").dockFont(.metadata)
                }
                .dockPadding(10).frame(width: 296)
                .focusable().focusEffectDisabled().focused($focused).onAppear { focused = true }
                .onKeyPress(.downArrow) {
                    move(1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    move(-1)
                    return .handled
                }
                .onKeyPress(.return) {
                    let item = tabs.first { $0.id == candidate }
                    candidate = nil
                    item?.select()
                    return .handled
                }
                .onExitCommand { candidate = nil }
                .onDisappear { origin.restore() }
            }
    }
}
